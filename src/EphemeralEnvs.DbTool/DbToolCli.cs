using System.Diagnostics;

using EphemeralEnvs.Data;
using EphemeralEnvs.DbTool.Backfills;
using EphemeralEnvs.DbTool.Seeding;
using EphemeralEnvs.ServiceDefaults;

using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

using Npgsql;

using OpenTelemetry.Metrics;
using OpenTelemetry.Trace;

namespace EphemeralEnvs.DbTool;

/// <summary>
/// Entry point of the tool. Commands: <c>seed</c>, <c>seed --restore</c>, <c>backfill [name]</c>.
/// Config (env vars): <c>ConnectionStrings__Default</c>, <c>App__EnvironmentName</c> (seed only), <c>Backfill__BatchSize</c>, <c>Backfill__BatchDelayMs</c>.
/// Seed sets: <c>Seeding/Sets</c>, backfills: <c>Backfills</c> (C# classes).
/// Exit codes: 0 success, 1 failure, 2 usage error.
/// </summary>
public static partial class DbToolCli
{
    public const int Success = 0;
    public const int Failure = 1;
    public const int UsageError = 2;

    /// <summary>Rows per backfill batch unless <c>Backfill:BatchSize</c> says otherwise.</summary>
    public const int DefaultBackfillBatchSize = 5000;

    /// <summary>ActivitySource of the tool's own spans (one span per command, e.g. <c>seed</c>).</summary>
    public const string ActivitySourceName = "EphemeralEnvs.DbTool";

    private static readonly ActivitySource Source = new(ActivitySourceName);

    private const string Usage = """
        Usage: EphemeralEnvs.DbTool seed [--restore] | backfill [name]
          seed            apply seed sets that are not applied to this database yet
          seed --restore  also re-insert seed data that was deleted (never overwrites changed rows)
          backfill        run the backfills that are not applied yet (or only the one named), in batches
        Config: ConnectionStrings__Default; seed: App__EnvironmentName (required, not production/prod);
                backfill: Backfill__BatchSize (default 5000), Backfill__BatchDelayMs (pause after a batch, default 0).
                A production env is backfilled, never seeded.
        """;

    // PostgreSQL "undefined_table" / "undefined_column": the schema is not migrated or is behind the seed code.
    private const string UndefinedTable = "42P01";
    private const string UndefinedColumn = "42703";

    /// <param name="args">Command-line arguments (commands only; config comes from env vars).</param>
    /// <param name="configOverrides">Extra config on top of env vars (tests).</param>
    /// <param name="configureHost">Extra host setup after the defaults, e.g. a log collector (tests).</param>
    /// <param name="ct">Cancellation.</param>
    public static async Task<int> RunAsync(
        string[] args,
        IReadOnlyDictionary<string, string?>? configOverrides = null,
        Action<IHostApplicationBuilder>? configureHost = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(args);

        if (!TryParse(args, out var command))
        {
            await Console.Error.WriteLineAsync(Usage);
            return UsageError;
        }

        // Args are not passed to the host: they are commands, not configuration.
        var builder = Host.CreateApplicationBuilder(new HostApplicationBuilderSettings { ContentRootPath = AppContext.BaseDirectory });
        if (configOverrides is not null)
        {
            builder.Configuration.AddInMemoryCollection(configOverrides);
        }

        builder.AddServiceDefaults();
        // One trace per run: the command's own span, the Npgsql commands under it.
        builder.Services.ConfigureOpenTelemetryTracerProvider(t => t.AddSource(ActivitySourceName));

        // Same registration style as the API: EF Core gets the host's logging. The connection string is read lazily,
        // so a missing one is reported below (with a log line) before any DbContext is resolved.
        builder.Services.AddDbContext<AppDbContext>((sp, options) =>
            options.UseNpgsql(sp.GetRequiredService<IConfiguration>().GetConnectionString("Default")));
        builder.Services.AddSingleton(TimeProvider.System);
        builder.Services.AddScoped<SeedRunner>();
        builder.Services.AddScoped<BackfillRunner>();
        configureHost?.Invoke(builder);

        using var host = builder.Build();
        // The host is never started: a started host installs ConsoleLifetime, and Ctrl+C / docker stop would then only
        // request a graceful stop this command does not observe. The telemetry providers, normally created on start,
        // are created here instead; disposing the host flushes them, so spans and logs are exported before exit.
        _ = host.Services.GetService<TracerProvider>();
        _ = host.Services.GetService<MeterProvider>();
        return await RunCommandAsync(host, command, ct);
    }

    private static async Task<int> RunCommandAsync(IHost host, Command command, CancellationToken ct)
    {
        var config = host.Services.GetRequiredService<IConfiguration>();
        // DbToolCli is static, so ILogger<DbToolCli> is not possible; the category name is the same.
        var logger = host.Services.GetRequiredService<ILoggerFactory>().CreateLogger(typeof(DbToolCli));

        // Only demo data needs a non-production env: a backfill is how a production database gets its own data migrated.
        var environmentName = config["App:EnvironmentName"];
        if (command.WritesDemoData && !SeedGuard.IsAllowed(environmentName))
        {
            LogGuardRefused(logger, environmentName ?? "(not set)");
            return Failure;
        }

        var connectionString = config.GetConnectionString("Default");
        if (string.IsNullOrWhiteSpace(connectionString))
        {
            LogNoConnectionString(logger);
            return Failure;
        }

        using var activity = Source.StartActivity(command.Name);
        try
        {
            await using var scope = host.Services.CreateAsyncScope();
            // Every command is named here: a new CommandKind that is not added fails at its first run, it does not run as another.
            return command.Kind switch
            {
                CommandKind.Seed => await RunSeedAsync(scope.ServiceProvider, command, environmentName!, logger, ct),
                CommandKind.Backfill => await RunBackfillsAsync(scope.ServiceProvider, config, command, logger, ct),
                _ => throw new UnreachableException($"Command kind {command.Kind} is not handled."),
            };
        }
        catch (PostgresException ex) when (ex.SqlState is UndefinedTable or UndefinedColumn)
        {
            MarkFailed(activity, ex);
            LogSchemaMissing(logger, command.Name, ex);
            return Failure;
        }
#pragma warning disable CA1031 // A deploy step must turn any failure into a non-zero exit code with a log line.
        catch (Exception ex)
#pragma warning restore CA1031
        {
            MarkFailed(activity, ex);
            LogFailed(logger, command.Name, ex);
            return Failure;
        }
    }

    private static async Task<int> RunSeedAsync(
        IServiceProvider services, Command command, string environmentName, ILogger logger, CancellationToken ct)
    {
        Activity.Current?.SetTag("seed.mode", command.Mode.ToString());

        var sets = SeedSetCatalog.Discover(typeof(DbToolCli).Assembly);
        await services.GetRequiredService<SeedRunner>().RunAsync(sets, command.Mode, ct);

        LogDone(logger, environmentName);
        return Success;
    }

    private static async Task<int> RunBackfillsAsync(
        IServiceProvider services, IConfiguration config, Command command, ILogger logger, CancellationToken ct)
    {
        var batchSize = config.GetValue<int?>("Backfill:BatchSize") ?? DefaultBackfillBatchSize;
        if (batchSize < 1)
        {
            await Console.Error.WriteLineAsync("Backfill__BatchSize must be at least 1.");
            return UsageError;
        }

        var batchDelay = TimeSpan.FromMilliseconds(config.GetValue<int?>("Backfill:BatchDelayMs") ?? 0);
        if (batchDelay < TimeSpan.Zero)
        {
            await Console.Error.WriteLineAsync("Backfill__BatchDelayMs must not be negative.");
            return UsageError;
        }

        // Those of this assembly, and any registered in the host (the tests'): deleted once the column they read is gone,
        // there may be none, and then there is nothing to do.
        var all = BackfillCatalog.Order(BackfillCatalog.Discover(typeof(DbToolCli).Assembly).Concat(services.GetServices<IBackfill>()));
        var selected = command.BackfillName is null ? all : all.Where(b => string.Equals(b.Name, command.BackfillName, StringComparison.Ordinal)).ToList();
        if (command.BackfillName is not null && selected.Count == 0)
        {
            await Console.Error.WriteLineAsync(
                $"No backfill named '{command.BackfillName}'. Known: {string.Join(", ", all.Select(b => b.Name))}.");
            return UsageError;
        }

        await services.GetRequiredService<BackfillRunner>().RunAsync(selected, batchSize, batchDelay, ct);

        LogBackfillDone(logger);
        return Success;
    }

    private static void MarkFailed(Activity? activity, Exception exception)
    {
        activity?.SetStatus(ActivityStatusCode.Error, exception.Message);
        activity?.AddException(exception);
    }

    private static bool TryParse(string[] args, out Command command)
    {
        command = new Command(CommandKind.Seed, SeedMode.Normal, null);
        switch (args)
        {
            case ["seed"]:
                return true;
            case ["seed", "--restore"]:
                command = command with { Mode = SeedMode.Restore };
                return true;
            case ["backfill"]:
                command = command with { Kind = CommandKind.Backfill };
                return true;
            case ["backfill", var name] when !name.StartsWith('-'):
                command = command with { Kind = CommandKind.Backfill, BackfillName = name };
                return true;
            default:
                return false;
        }
    }

    private enum CommandKind
    {
        Seed = 0,
        Backfill = 1,
    }

    private sealed record Command(CommandKind Kind, SeedMode Mode, string? BackfillName)
    {
        /// <summary>The name of the command as typed, and of its span: <c>seed</c>, <c>backfill</c>.</summary>
        public string Name => Kind.ToString().ToLowerInvariant();

        /// <summary>Whether it puts demo data into the database (and so must not run in production).</summary>
        public bool WritesDemoData => Kind == CommandKind.Seed;
    }
    [LoggerMessage(Level = LogLevel.Error,
        Message = "Seeding refused: App__EnvironmentName is '{EnvironmentName}'. Set a non-production environment name (production/prod are never seeded)")]
    private static partial void LogGuardRefused(ILogger logger, string environmentName);

    [LoggerMessage(Level = LogLevel.Error, Message = "ConnectionStrings__Default is not set")]
    private static partial void LogNoConnectionString(ILogger logger);

    [LoggerMessage(Level = LogLevel.Error, Message = "The {Command} failed: the schema is missing or out of date. Run the migrations (efbundle) first")]
    private static partial void LogSchemaMissing(ILogger logger, string command, Exception exception);

    [LoggerMessage(Level = LogLevel.Error, Message = "The {Command} failed")]
    private static partial void LogFailed(ILogger logger, string command, Exception exception);

    [LoggerMessage(Level = LogLevel.Information, Message = "Backfill finished")]
    private static partial void LogBackfillDone(ILogger logger);

    [LoggerMessage(Level = LogLevel.Information, Message = "Seed finished for environment {EnvironmentName}")]
    private static partial void LogDone(ILogger logger, string environmentName);
}

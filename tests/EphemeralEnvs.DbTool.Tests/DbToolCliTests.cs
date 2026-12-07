using System.Diagnostics;

using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

using OpenTelemetry.Trace;

namespace EphemeralEnvs.DbTool.Tests;

/// <summary>The CLI runs the seed sets shipped in the DbTool assembly (today: <c>0001-products</c>, 5 products).</summary>
[Collection(PostgresGroup.Name)]
public sealed class DbToolCliTests(PostgresDatabaseFixture postgres)
{
    private const int ShippedProducts = 5;

    [Fact]
    public async Task Cli_Seed_Returns0_AndSeeds()
    {
        var cs = await postgres.CreateDatabaseAsync();

        var exitCode = await DbToolCli.RunAsync(["seed"], Config(cs));

        Assert.Equal(DbToolCli.Success, exitCode);
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        Assert.Equal(ShippedProducts, await db.Products.CountAsync());
        Assert.Equal("0001-products", (await db.DbToolHistory.SingleAsync()).Name);
    }

    [Fact]
    public async Task Cli_SeedRestore_EmptyDb_Returns0_AndSeeds()
    {
        var cs = await postgres.CreateDatabaseAsync();

        var exitCode = await DbToolCli.RunAsync(["seed", "--restore"], Config(cs));

        Assert.Equal(DbToolCli.Success, exitCode);
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        Assert.Equal(ShippedProducts, await db.Products.CountAsync());
        Assert.Equal("0001-products", (await db.DbToolHistory.SingleAsync()).Name);
    }

    // A production env has no seed data, but it does get its backfills: they are how it gets its own data migrated.
    [Theory]
    [InlineData("prod")]
    [InlineData("production")]
    [InlineData("test")]
    public async Task Cli_Backfill_Returns0_AlsoInAProductionEnv(string environmentName)
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertOldProductAsync(cs);

        var exitCode = await DbToolCli.RunAsync(["backfill"], Config(cs, environmentName), WithTestBackfill);

        Assert.Equal(DbToolCli.Success, exitCode);
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        Assert.Equal(2.00m, (await db.Products.SingleAsync()).Price);
        var entry = await db.DbToolHistory.SingleAsync();
        Assert.Equal((PriceBackfill.JournalName, "backfill"), (entry.Name, entry.Kind));
    }

    [Fact]
    public async Task Cli_Seed_IsStillRefusedInAProductionEnv()
    {
        var cs = await postgres.CreateDatabaseAsync();

        Assert.Equal(DbToolCli.Failure, await DbToolCli.RunAsync(["seed"], Config(cs, "prod")));
    }

    // The deploy runs `backfill` after every release; once the last backfill is deleted there is nothing to run, and that is fine.
    [Fact]
    public async Task Cli_BackfillWithNothingToRun_Returns0()
    {
        var cs = await postgres.CreateDatabaseAsync();

        Assert.Equal(DbToolCli.Success, await DbToolCli.RunAsync(["backfill"], Config(cs, "prod")));
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        Assert.Empty(await db.DbToolHistory.ToListAsync());
    }

    [Fact]
    public async Task Cli_BackfillByName_RunsThatOne_AndAnUnknownNameIsAUsageError()
    {
        var cs = await postgres.CreateDatabaseAsync();
        await InsertOldProductAsync(cs);

        Assert.Equal(DbToolCli.UsageError, await DbToolCli.RunAsync(["backfill", "no-such"], Config(cs), WithTestBackfill));
        await using (var before = PostgresDatabaseFixture.CreateContext(cs))
        {
            Assert.Empty(await before.DbToolHistory.ToListAsync());
        }

        Assert.Equal(DbToolCli.Success, await DbToolCli.RunAsync(["backfill", PriceBackfill.JournalName], Config(cs), WithTestBackfill));
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        Assert.Single(await db.DbToolHistory.ToListAsync());
    }

    [Fact]
    public async Task Cli_BackfillBatchSize_IsConfigurable_AndMustBePositive()
    {
        var cs = await postgres.CreateDatabaseAsync();
        var config = Config(cs);
        config["Backfill:BatchSize"] = "0";

        Assert.Equal(DbToolCli.UsageError, await DbToolCli.RunAsync(["backfill"], config));
    }

    [Theory]
    [InlineData("-1", DbToolCli.UsageError)]
    [InlineData("0", DbToolCli.Success)]
    [InlineData("20", DbToolCli.Success)]
    public async Task Cli_BackfillBatchDelay_CannotBeNegative(string milliseconds, int expected)
    {
        var cs = await postgres.CreateDatabaseAsync();
        var config = Config(cs);
        config["Backfill:BatchDelayMs"] = milliseconds;

        Assert.Equal(expected, await DbToolCli.RunAsync(["backfill"], config, WithTestBackfill));
    }

    [Theory]
    [InlineData]
    [InlineData("migrate")]
    [InlineData("seed", "--force")]
    public async Task Cli_UnknownCommand_Returns2(params string[] args)
    {
        Assert.Equal(DbToolCli.UsageError, await DbToolCli.RunAsync(args, Config("Host=unused")));
    }

    [Theory]
    [InlineData("production")]
    [InlineData("")]
    public async Task Cli_GuardRefuses_Returns1_AndWritesNothing(string environmentName)
    {
        var cs = await postgres.CreateDatabaseAsync();

        var exitCode = await DbToolCli.RunAsync(["seed"], Config(cs, environmentName));

        Assert.Equal(DbToolCli.Failure, exitCode);
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        Assert.Equal(0, await db.Products.CountAsync());
    }

    [Fact]
    public async Task Cli_NoConnectionString_Returns1()
    {
        Assert.Equal(DbToolCli.Failure, await DbToolCli.RunAsync(["seed"], Config(connectionString: null)));
    }

    [Fact]
    public async Task Cli_SchemaMissing_Returns1_AndSaysRunMigrations()
    {
        var cs = await postgres.CreateDatabaseAsync(migrate: false);
        var logs = new CollectingLoggerProvider();

        Assert.Equal(DbToolCli.Failure, await DbToolCli.RunAsync(["seed"], Config(cs), logs.AddTo));

        Assert.Contains(logs.Errors, m => m.Contains("Run the migrations", StringComparison.Ordinal));
    }

    // The message names the command that failed: a backfill that fails is not a "seed" failure.
    [Fact]
    public async Task Cli_BackfillOnAnUnmigratedDatabase_Returns1_AndNamesTheBackfill()
    {
        var cs = await postgres.CreateDatabaseAsync(migrate: false);
        var logs = new CollectingLoggerProvider();

        Assert.Equal(DbToolCli.Failure, await DbToolCli.RunAsync(["backfill"], Config(cs), b => { WithTestBackfill(b); logs.AddTo(b); }));

        var error = Assert.Single(logs.Errors, m => m.Contains("Run the migrations", StringComparison.Ordinal));
        Assert.Contains("backfill failed", error, StringComparison.Ordinal);
        Assert.DoesNotContain("Seed", error, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Cli_SchemaBehind_Returns1_AndSaysRunMigrations()
    {
        // The database misses the latest migration: the table exists, a column does not (42703).
        var cs = await postgres.CreateDatabaseAsync();
        await using (var db = PostgresDatabaseFixture.CreateContext(cs))
        {
            await db.Database.ExecuteSqlRawAsync("ALTER TABLE products DROP COLUMN price");
        }

        var logs = new CollectingLoggerProvider();

        Assert.Equal(DbToolCli.Failure, await DbToolCli.RunAsync(["seed"], Config(cs), logs.AddTo));

        Assert.Contains(logs.Errors, m => m.Contains("Run the migrations", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Cli_Seed_IsOneTrace_WithDbSpansUnderIt()
    {
        var cs = await postgres.CreateDatabaseAsync();
        var spans = new List<Activity>();

        var exitCode = await DbToolCli.RunAsync(["seed"], Config(cs),
            b => b.Services.ConfigureOpenTelemetryTracerProvider(t => t.AddInMemoryExporter(spans)));

        // The process ends right after RunAsync: the spans must already be exported (host stopped = flushed).
        Assert.Equal(DbToolCli.Success, exitCode);
        var seed = Assert.Single(spans, s => s.Source.Name == DbToolCli.ActivitySourceName && s.DisplayName == "seed");
        var db = spans.Where(s => s.Source.Name == "Npgsql" && s.TraceId == seed.TraceId).ToList();
        Assert.NotEmpty(db);
        Assert.All(db, s => Assert.True(IsUnder(s, seed, spans), $"{s.DisplayName} is not under the seed span"));
    }

    // The span is named after the command and carries only what belongs to it: seed.mode means something for seed only.
    [Theory]
    [InlineData("seed", true)]
    [InlineData("seed --restore", true)]
    [InlineData("backfill", false)]
    public async Task Cli_Command_IsOneSpanNamedAfterIt_WithSeedModeOnlyForSeed(string command, bool seedMode)
    {
        var cs = await postgres.CreateDatabaseAsync();
        var spans = new List<Activity>();

        var exitCode = await DbToolCli.RunAsync(command.Split(' '), Config(cs),
            b => b.Services.ConfigureOpenTelemetryTracerProvider(t => t.AddInMemoryExporter(spans)));

        Assert.Equal(DbToolCli.Success, exitCode);
        var span = Assert.Single(spans, s => s.Source.Name == DbToolCli.ActivitySourceName);
        Assert.Equal(command.Split(' ')[0], span.DisplayName);
        Assert.Equal(seedMode, span.GetTagItem("seed.mode") is not null);
    }

    // A started host installs ConsoleLifetime: Ctrl+C / SIGTERM (docker stop) then only request a graceful stop,
    // which the seed does not observe, so a hanging seed could not be interrupted; it also prints lifetime lines.
    [Fact]
    public async Task Cli_Seed_DoesNotStartTheHost()
    {
        var cs = await postgres.CreateDatabaseAsync();
        var probe = new StartProbe();

        var exitCode = await DbToolCli.RunAsync(["seed"], Config(cs),
            b => b.Services.AddSingleton<Microsoft.Extensions.Hosting.IHostedService>(probe));

        Assert.Equal(DbToolCli.Success, exitCode);
        Assert.False(probe.Started, "the tool started its host (hosted services ran)");
    }

    private sealed class StartProbe : Microsoft.Extensions.Hosting.IHostedService
    {
        public bool Started { get; private set; }

        public Task StartAsync(CancellationToken cancellationToken)
        {
            Started = true;
            return Task.CompletedTask;
        }

        public Task StopAsync(CancellationToken cancellationToken) => Task.CompletedTask;
    }

    private static bool IsUnder(Activity span, Activity ancestor, List<Activity> all)
    {
        for (var parent = span; parent is not null; parent = all.FirstOrDefault(s => s.SpanId == parent.ParentSpanId))
        {
            if (parent.ParentSpanId == ancestor.SpanId)
            {
                return true;
            }
        }

        return false;
    }

    // The tool runs the backfills of its own assembly and those registered in the host: the tests' own is registered.
    private static void WithTestBackfill(Microsoft.Extensions.Hosting.IHostApplicationBuilder builder) =>
        builder.Services.AddSingleton<EphemeralEnvs.DbTool.Backfills.IBackfill>(new PriceBackfill());

    /// <summary>A row the test backfill still has to do: the price 1.00.</summary>
    private static async Task InsertOldProductAsync(string cs)
    {
        await using var db = PostgresDatabaseFixture.CreateContext(cs);
        await db.Database.ExecuteSqlAsync(
            $"INSERT INTO products (id, title, price, created_at) VALUES (gen_random_uuid(), 'Old pen', 1.00, now())");
    }

    private static Dictionary<string, string?> Config(string? connectionString, string environmentName = "test") => new()
    {
        ["ConnectionStrings:Default"] = connectionString,
        ["App:EnvironmentName"] = environmentName,
    };
}

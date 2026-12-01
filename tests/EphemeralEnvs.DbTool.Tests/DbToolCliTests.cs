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

    private static Dictionary<string, string?> Config(string? connectionString, string environmentName = "test") => new()
    {
        ["ConnectionStrings:Default"] = connectionString,
        ["App:EnvironmentName"] = environmentName,
    };
}

using System.Diagnostics;
using System.Net;

using Npgsql;

namespace EphemeralEnvs.Api.Tests;

/// <summary>
/// Stage R1: EF Core retries transient DB failures (a killed pooled connection after <c>db-reset</c>, a restart).
/// </summary>
public sealed class DbRetryTests(PostgresFixture postgres) : IClassFixture<PostgresFixture>
{
    private const string NoDbFast = "Host=localhost;Port=1;Database=x;Username=x;Password=x;Timeout=1";

    [Fact]
    public async Task Products_AfterServerKilledPooledConnections_Succeed()
    {
        var response = await GetProductsAfterKillingConnectionsAsync(extra: null);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
    }

    [Fact]
    public async Task RetryCountFromConfig_ZeroDisablesRetries()
    {
        var response = await GetProductsAfterKillingConnectionsAsync(
            new Dictionary<string, string?> { ["Resilience:Db:MaxRetryCount"] = "0" });

        Assert.Equal(HttpStatusCode.InternalServerError, response.StatusCode);
    }

    [Theory]
    [InlineData("Resilience:Db:MaxRetryCount", "abc")]
    [InlineData("Resilience:Db:MaxRetryDelay", "soon")]
    public async Task InvalidRetrySetting_StopsTheAppAtStart(string key, string value)
    {
        await using var factory = new ApiFactory(postgres.ConnectionString, new Dictionary<string, string?> { [key] = value });

        var ex = Record.Exception(() => factory.CreateClient());

        Assert.NotNull(ex);
        Assert.Contains(key, ex.ToString(), StringComparison.Ordinal);
    }

    private async Task<HttpResponseMessage> GetProductsAfterKillingConnectionsAsync(IDictionary<string, string?>? extra)
    {
        await using var factory = new ApiFactory(postgres.ConnectionString, extra);
        using var client = factory.CreateClient();
        var warm = await client.GetAsync(new Uri("/products", UriKind.Relative));
        Assert.Equal(HttpStatusCode.OK, warm.StatusCode);

        var database = new NpgsqlConnectionStringBuilder(postgres.ConnectionString).Database;
        await using (var admin = new NpgsqlConnection(postgres.ConnectionString))
        {
            await admin.OpenAsync();
            await using var kill = new NpgsqlCommand(
                "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = @db AND pid <> pg_backend_pid()", admin);
            kill.Parameters.AddWithValue("db", database!);
            await kill.ExecuteNonQueryAsync();
        }

        return await client.GetAsync(new Uri("/products", UriKind.Relative));
    }

    [Fact]
    public async Task HealthReady_DbDown_Answers503Quickly()
    {
        await using var factory = new ApiFactory(NoDbFast);
        using var client = factory.CreateClient();

        var stopwatch = Stopwatch.StartNew();
        var response = await client.GetAsync(new Uri("/health/ready", UriKind.Relative));
        stopwatch.Stop();

        Assert.Equal(HttpStatusCode.ServiceUnavailable, response.StatusCode);
        Assert.True(stopwatch.Elapsed < TimeSpan.FromSeconds(3), $"readiness took {stopwatch.Elapsed}");
    }
}

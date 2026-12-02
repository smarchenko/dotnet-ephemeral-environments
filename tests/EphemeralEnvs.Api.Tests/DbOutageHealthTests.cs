using System.Diagnostics;
using System.Net;

namespace EphemeralEnvs.Api.Tests;

/// <summary>
/// Readiness after the database was up and then went away: a probe that reuses a pooled connection keeps answering
/// "ready" (the pool hands out an idle connection without contacting the server). Its own class: it stops the container.
/// </summary>
public sealed class DbOutageHealthTests(PostgresFixture postgres) : IClassFixture<PostgresFixture>
{
    [Fact]
    public async Task Ready_DatabaseStoppedAfterBeingUp_Answers503()
    {
        await using var factory = new ApiFactory(postgres.ConnectionString);
        using var client = factory.CreateClient();
        var up = await client.GetAsync(new Uri("/health/ready", UriKind.Relative));
        Assert.Equal(HttpStatusCode.OK, up.StatusCode);

        await postgres.StopAsync();

        var stopwatch = Stopwatch.StartNew();
        var down = await client.GetAsync(new Uri("/health/ready", UriKind.Relative));
        stopwatch.Stop();

        Assert.Equal(HttpStatusCode.ServiceUnavailable, down.StatusCode);
        Assert.True(stopwatch.Elapsed < TimeSpan.FromSeconds(5), $"readiness took {stopwatch.Elapsed}");
    }
}

using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Diagnostics.HealthChecks;

using Npgsql;

namespace EphemeralEnvs.Application;

public static class HealthChecksBuilderExtensions
{
    /// <summary>
    /// "Can the app reach its database" check for the readiness probe. Lives here because the API
    /// cannot see the DB layer; the API only decides which probe uses it (via tags). It opens a plain connection
    /// instead of going through a DbContext: the contexts retry transient failures (stage R1), and a probe has to
    /// answer "not ready" at once, not after the retries.
    /// </summary>
    public static IHealthChecksBuilder AddDatabaseCheck(this IHealthChecksBuilder builder, params string[] tags) =>
        builder.Add(new HealthCheckRegistration(
            "database",
            sp =>
            {
                var connectionString = sp.GetRequiredService<IConfiguration>().GetConnectionString("Default");
                return new DatabaseHealthCheck(connectionString);
            },
            failureStatus: null,
            tags: tags));

    private sealed class DatabaseHealthCheck(string? connectionString) : IHealthCheck
    {
        public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancellationToken = default)
        {
            try
            {
                // Not pooled: the pool hands out an idle connection without contacting the server, so a pooled probe
                // keeps saying "ready" after the database went away (EF's own CanConnect does the same).
                var unpooled = new NpgsqlConnectionStringBuilder(connectionString) { Pooling = false, Multiplexing = false };
                await using var connection = new NpgsqlConnection(unpooled.ConnectionString);
                await connection.OpenAsync(cancellationToken);
                return HealthCheckResult.Healthy();
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                return new HealthCheckResult(context.Registration.FailureStatus, exception: ex);
            }
        }
    }
}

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
                await using var connection = new NpgsqlConnection(connectionString);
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

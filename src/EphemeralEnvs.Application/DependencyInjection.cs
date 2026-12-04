using EphemeralEnvs.Application.Abstractions;
using EphemeralEnvs.Application.Persistence;
using EphemeralEnvs.Application.Products;
using EphemeralEnvs.Contracts;
using EphemeralEnvs.Data;

using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Microsoft.Extensions.Options;

using Npgsql;
using Npgsql.EntityFrameworkCore.PostgreSQL.Infrastructure;

namespace EphemeralEnvs.Application;

public static class DependencyInjection
{
    /// <summary>
    /// Registers the command/query handlers and both DbContexts (write: <c>AppDbContext</c>,
    /// read: <c>ReadDbContext</c> behind <c>IReadDb</c>, on a read-only session). The connection string <c>ConnectionStrings:Default</c> is read when a
    /// context is created (not at startup), so test overrides apply.
    /// </summary>
    public static IServiceCollection AddApplication(this IServiceCollection services)
    {
        services.TryAddSingleton(TimeProvider.System);

        // Read when the host starts (after test overrides are in), and a bad value stops the start like Resilience:Http does.
        services.AddOptions<DbRetryOptions>()
            .Configure<IConfiguration>((options, configuration) => options.Bind(configuration.GetSection(DbRetryOptions.SectionName)))
            .ValidateOnStart();

        services.AddDbContext<AppDbContext>((sp, options) => options.UseNpgsql(GetConnectionString(sp), Retry(sp)));
        services.AddDbContext<ReadDbContext>((sp, options) => options.UseNpgsql(ReadOnly(GetConnectionString(sp)), Retry(sp)));
        services.AddScoped<IReadDb>(sp => sp.GetRequiredService<ReadDbContext>());

        services.AddScoped<ICommandHandler<CreateProductCommand, Guid>, CreateProductHandler>();
        services.AddScoped<IQueryHandler<GetProductsQuery, ProductPageDto>, GetProductsHandler>();
        services.AddScoped<IQueryHandler<GetProductByIdQuery, ProductDto?>, GetProductByIdHandler>();
        services.AddScoped<IQueryHandler<GetProductStatsQuery, ProductStatsDto>, GetProductStatsHandler>();

        return services;
    }

    /// <summary>
    /// Transient DB failures (a pooled connection killed by <c>db-reset</c> or a restart, a failover) are retried.
    /// Tunable by <c>Resilience:Db</c> (<c>MaxRetryCount</c>, default 3; <c>MaxRetryDelay</c>, default 1 s; 0 retries = off).
    /// The delay is exponential, <c>(2^n - 1)</c> s with jitter, capped by <c>MaxRetryDelay</c>: the first retry is immediate.
    /// The queries are idempotent reads, so a retry is safe. A save is a single insert with a client-made id: if the commit
    /// went through but its answer was lost, the retry hits the duplicate key and the request fails although the row exists
    /// (no duplicate, but a misleading error).
    /// </summary>
    private static Action<NpgsqlDbContextOptionsBuilder> Retry(IServiceProvider sp)
    {
        var options = sp.GetRequiredService<IOptions<DbRetryOptions>>().Value;

        return npgsql =>
        {
            if (options.MaxRetryCount > 0)
            {
                npgsql.EnableRetryOnFailure(options.MaxRetryCount, options.MaxRetryDelay, errorCodesToAdd: null);
            }
        };
    }

    private static string? GetConnectionString(IServiceProvider sp) =>
        sp.GetRequiredService<IConfiguration>().GetConnectionString("Default");

    /// <summary>
    /// The read side's connection opens a read-only session: Postgres rejects every write from it
    /// (ExecuteDelete/ExecuteUpdate, raw SQL), not just the ones that go through SaveChanges.
    /// </summary>
    private static string? ReadOnly(string? connectionString)
    {
        if (connectionString is null)
        {
            return null;
        }

        const string readOnlySession = "-c default_transaction_read_only=on";
        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        builder.Options = string.IsNullOrWhiteSpace(builder.Options) ? readOnlySession : $"{builder.Options} {readOnlySession}";
        return builder.ConnectionString;
    }
}

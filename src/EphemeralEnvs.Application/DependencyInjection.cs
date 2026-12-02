using System.Globalization;

using EphemeralEnvs.Application.Abstractions;
using EphemeralEnvs.Application.Persistence;
using EphemeralEnvs.Application.Products;
using EphemeralEnvs.Contracts;
using EphemeralEnvs.Data;

using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;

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

        services.AddDbContext<AppDbContext>((sp, options) => options.UseNpgsql(GetConnectionString(sp), Retry(sp)));
        services.AddDbContext<ReadDbContext>((sp, options) => options.UseNpgsql(ReadOnly(GetConnectionString(sp)), Retry(sp)));
        services.AddScoped<IReadDb>(sp => sp.GetRequiredService<ReadDbContext>());

        services.AddScoped<ICommandHandler<CreateProductCommand, Guid>, CreateProductHandler>();
        services.AddScoped<IQueryHandler<GetProductsQuery, ProductDto[]>, GetProductsHandler>();
        services.AddScoped<IQueryHandler<GetProductByIdQuery, ProductDto?>, GetProductByIdHandler>();
        services.AddScoped<IQueryHandler<GetProductStatsQuery, ProductStatsDto>, GetProductStatsHandler>();

        return services;
    }

    /// <summary>
    /// Transient DB failures (a pooled connection killed by <c>db-reset</c> or a restart, a failover) are retried.
    /// Tunable by <c>Resilience:Db</c> (<c>MaxRetryCount</c>, default 3; <c>MaxRetryDelay</c>, default 1 s; 0 retries = off).
    /// The delay is exponential, <c>(2^n - 1)</c> s with jitter, capped by <c>MaxRetryDelay</c>: the first retry is immediate.
    /// The queries are idempotent reads and a single-insert save, so a retry is safe.
    /// </summary>
    private static Action<NpgsqlDbContextOptionsBuilder> Retry(IServiceProvider sp)
    {
        var section = sp.GetRequiredService<IConfiguration>().GetSection("Resilience:Db");
        var count = ParseOrDefault(section, "MaxRetryCount", 3, (string v, out int r) => int.TryParse(v, CultureInfo.InvariantCulture, out r));
        var maxDelay = ParseOrDefault(section, "MaxRetryDelay", TimeSpan.FromSeconds(1), (string v, out TimeSpan r) => TimeSpan.TryParse(v, CultureInfo.InvariantCulture, out r));

        return npgsql =>
        {
            if (count > 0)
            {
                npgsql.EnableRetryOnFailure(count, maxDelay, errorCodesToAdd: null);
            }
        };
    }

    private delegate bool TryParse<T>(string value, out T result);

    private static T ParseOrDefault<T>(IConfigurationSection section, string key, T fallback, TryParse<T> tryParse)
    {
        var raw = section[key];
        if (string.IsNullOrWhiteSpace(raw))
        {
            return fallback;
        }

        return tryParse(raw, out var value)
            ? value
            : throw new InvalidOperationException($"Configuration '{section.Path}:{key}' has an invalid value '{raw}'.");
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

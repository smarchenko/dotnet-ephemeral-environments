using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

using OpenTelemetry;
using OpenTelemetry.Metrics;
using OpenTelemetry.Resources;
using OpenTelemetry.Trace;

namespace EphemeralEnvs.ServiceDefaults;

public static class ServiceDefaultsExtensions
{
    /// <summary>Standard OpenTelemetry variable: where to send OTLP. Not set (or blank) = nothing is exported.</summary>
    public const string OtlpEndpointKey = "OTEL_EXPORTER_OTLP_ENDPOINT";

    /// <summary>Npgsql's own ActivitySource and Meter (EF Core goes through Npgsql). No extra package needed.</summary>
    private const string NpgsqlSource = "Npgsql";

    private static readonly PathString HealthPath = new("/health");

    public static bool IsOtlpExportEnabled(IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(configuration);
        return !string.IsNullOrWhiteSpace(configuration[OtlpEndpointKey]);
    }

    /// <summary>
    /// Setup shared by every service.
    /// <list type="bullet">
    /// <item>Logs: one JSON object per line on stdout (docker logs, collectors), with scopes and the request's
    /// TraceId/SpanId/ParentId (an incoming W3C <c>traceparent</c> is continued).</item>
    /// <item>OpenTelemetry: traces (incoming requests except <c>/health</c>, HttpClient calls, Npgsql commands, with
    /// exceptions), metrics and logs, tagged with <c>service.name</c> (the application name) and
    /// <c>deployment.environment.name</c> (<c>App:EnvironmentName</c>). Exported over OTLP only when
    /// <c>OTEL_EXPORTER_OTLP_ENDPOINT</c> is set; the providers are always registered, so every request has a trace id.</item>
    /// </list>
    /// </summary>
    public static TBuilder AddServiceDefaults<TBuilder>(this TBuilder builder)
        where TBuilder : IHostApplicationBuilder
    {
        ArgumentNullException.ThrowIfNull(builder);

        builder.Logging.ClearProviders();
        builder.Logging.AddJsonConsole(o => o.IncludeScopes = true);
        builder.Logging.Configure(o => o.ActivityTrackingOptions =
            ActivityTrackingOptions.TraceId | ActivityTrackingOptions.SpanId | ActivityTrackingOptions.ParentId);
        builder.Logging.AddOpenTelemetry(o =>
        {
            o.IncludeScopes = true;
            o.IncludeFormattedMessage = true;
        });

        var telemetry = builder.Services.AddOpenTelemetry()
            .ConfigureResource(r => r
                .AddService(builder.Environment.ApplicationName)
                .AddAttributes([new("deployment.environment.name", builder.Configuration["App:EnvironmentName"] ?? "unknown")]))
            .WithTracing(t => t
                .AddAspNetCoreInstrumentation(o =>
                {
                    o.Filter = context => !context.Request.Path.StartsWithSegments(HealthPath);
                    o.RecordException = true;
                })
                .AddHttpClientInstrumentation(o => o.RecordException = true)
                .AddSource(NpgsqlSource))
            .WithMetrics(m => m
                .AddAspNetCoreInstrumentation()
                .AddHttpClientInstrumentation()
                .AddRuntimeInstrumentation()
                .AddMeter(NpgsqlSource));

        if (IsOtlpExportEnabled(builder.Configuration))
        {
            telemetry.UseOtlpExporter();
        }

        return builder;
    }
}

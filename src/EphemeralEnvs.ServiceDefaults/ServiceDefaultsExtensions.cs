using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Http.Resilience;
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

    /// <summary>Options of the standard HTTP resilience pipeline (<c>HttpStandardResilienceOptions</c>, bound as-is).</summary>
    public const string ResilienceSectionName = "Resilience:Http";

    private static readonly PathString HealthPath = new("/health");

    /// <summary>
    /// The OTLP exporter's own HttpClients: telemetry must not get a time budget, a breaker or resilience noise about
    /// itself. The library keeps these names internal (<c>OpenTelemetry.Exporter.OpenTelemetryProtocol.Implementation
    /// .OtlpExporterHttpClientNames</c>, checked in 1.21.0), so they are copied here; the Web test
    /// <c>OtlpTraceExport_BypassesResiliencePipeline</c> fails if they change. The exporter uses IHttpClientFactory
    /// only with <c>http/protobuf</c>; with gRPC (the default, our envs) it creates its own client.
    /// </summary>
    private static readonly string[] TelemetryClients = ["OtlpTraceExporter", "OtlpMetricExporter", "OtlpLogExporter"];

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
    /// <item>HTTP resilience on every <c>HttpClient</c> except the OTLP exporters': the standard pipeline (timeouts,
    /// retries for safe methods only, circuit breaker) configured from <c>Resilience:Http</c>.</item>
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
                    o.Filter = context => !context.Request.Path.StartsWithSegments(HealthPath, StringComparison.OrdinalIgnoreCase);
                    o.RecordException = true;
                })
                .AddHttpClientInstrumentation(o => o.RecordException = true)
                .AddSource(NpgsqlSource))
            .WithMetrics(m => m
                .AddAspNetCoreInstrumentation()
                .AddHttpClientInstrumentation()
                .AddRuntimeInstrumentation()
                .AddMeter(NpgsqlSource)
                .AddMeter("Polly"));

        if (IsOtlpExportEnabled(builder.Configuration))
        {
            telemetry.UseOtlpExporter();
        }

        // Every HttpClient (a DelegatingHandler inside it): rate limiter -> total timeout -> retry -> circuit breaker -> attempt timeout -> HTTP. Retries only for
        // safe methods (a retried POST could create a product twice). Values: section Resilience:Http.
        // A service without the section (DbTool) keeps the library defaults: binding a missing section throws.
        var resilience = builder.Configuration.GetSection(ResilienceSectionName);
        builder.Services.ConfigureHttpClientDefaults(http =>
        {
            var pipeline = http.AddStandardResilienceHandler();
            if (resilience.Exists())
            {
                pipeline.Configure(resilience);
            }

            pipeline.Configure(o => o.Retry.DisableForUnsafeHttpMethods());
        });
        foreach (var name in TelemetryClients)
        {
            // Experimental API (EXTEXP0001), the only way to take the defaults' pipeline off chosen clients.
#pragma warning disable EXTEXP0001
            builder.Services.AddHttpClient(name).RemoveAllResilienceHandlers();
#pragma warning restore EXTEXP0001
        }

        return builder;
    }
}

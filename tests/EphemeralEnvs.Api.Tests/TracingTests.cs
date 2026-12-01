using System.Diagnostics;
using System.Net;

using EphemeralEnvs.ServiceDefaults;

using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

using OpenTelemetry;
using OpenTelemetry.Trace;

namespace EphemeralEnvs.Api.Tests;

/// <summary>
/// Traces set up by ServiceDefaults (stage O1): what a request leaves in the trace, captured by an in-memory exporter.
/// </summary>
public sealed class TracingTests(PostgresFixture postgres) : IClassFixture<PostgresFixture>
{
    private const string NoDb = "Host=localhost;Port=1;Database=x;Username=x;Password=x;Timeout=2";

    [Fact]
    public async Task ProductsRequest_HasDbSpanUnderServerSpan()
    {
        var spans = await RunAsync(postgres.ConnectionString, "/products", HttpStatusCode.OK);

        var server = Assert.Single(spans, IsServerSpan("/products"));
        var db = spans.Where(s => s.Source.Name == "Npgsql").ToList();
        Assert.NotEmpty(db);
        Assert.All(db, s => Assert.Equal(server.TraceId, s.TraceId));
        Assert.All(db, s => Assert.True(HasAncestor(s, server, spans), $"{s.DisplayName} is not under the server span"));
    }

    [Fact]
    public async Task DbDown_FailingDbStepHasException_UnderErrorServerSpan()
    {
        var spans = await RunAsync(NoDb, "/products", HttpStatusCode.InternalServerError);

        // The API's exception handler turns the exception into a 500: the server span is an error, and the exception
        // itself stays on the step that failed (Npgsql could not connect).
        var server = Assert.Single(spans, IsServerSpan("/products"));
        Assert.Equal(ActivityStatusCode.Error, server.Status);
        var failed = Assert.Single(spans, s => s.Source.Name == "Npgsql" && s.Status == ActivityStatusCode.Error);
        Assert.Contains(failed.Events, e => e.Name == "exception");
        Assert.True(HasAncestor(failed, server, spans), "the failed DB step is not under the server span");
    }

    [Fact]
    public async Task HealthProbes_AreNotTraced()
    {
        var spans = await RunAsync(NoDb, "/health/live", HttpStatusCode.OK);

        Assert.DoesNotContain(spans, IsServerSpan("/health/live"));
    }

    [Fact]
    public async Task Spans_CarryServiceAndEnvironment()
    {
        await using var factory = new ApiFactory(NoDb, new Dictionary<string, string?> { ["App:EnvironmentName"] = "o1-test" });

        var attributes = factory.Services.GetRequiredService<TracerProvider>().GetResource().Attributes
            .ToDictionary(a => a.Key, a => a.Value);

        Assert.Equal("EphemeralEnvs.Api", attributes["service.name"]);
        Assert.Equal("o1-test", attributes["deployment.environment.name"]);
    }

    [Theory]
    [InlineData(null, false)]
    [InlineData("", false)]
    [InlineData(" ", false)]
    [InlineData("http://localhost:4317", true)]
    public void IsOtlpExportEnabled_OnlyWithEndpoint(string? endpoint, bool expected)
    {
        var configuration = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?> { [ServiceDefaultsExtensions.OtlpEndpointKey] = endpoint })
            .Build();

        Assert.Equal(expected, ServiceDefaultsExtensions.IsOtlpExportEnabled(configuration));
    }

    /// <summary>
    /// Sends one request with its own <c>traceparent</c> and returns the spans of that trace only: the ActivitySources
    /// are process-wide, so the exporter also sees spans of tests running in parallel.
    /// </summary>
    private static async Task<List<Activity>> RunAsync(string connectionString, string path, HttpStatusCode expected)
    {
        var spans = new List<Activity>();
        var traceId = ActivityTraceId.CreateRandom();
        await using (var factory = new ApiFactory(
            connectionString,
            configureServices: services => services.ConfigureOpenTelemetryTracerProvider(b => b.AddInMemoryExporter(spans))))
        {
            using var client = factory.CreateClient();
            using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(path, UriKind.Relative));
            request.Headers.Add("traceparent", $"00-{traceId.ToHexString()}-{ActivitySpanId.CreateRandom().ToHexString()}-01");
            using var response = await client.SendAsync(request);
            Assert.Equal(expected, response.StatusCode);
            factory.Services.GetRequiredService<TracerProvider>().ForceFlush();
        }

        lock (spans)
        {
            return spans.Where(s => s.TraceId == traceId).ToList();
        }
    }

    private static Predicate<Activity> IsServerSpan(string path) => s =>
        s.Kind == ActivityKind.Server && Equals(s.GetTagItem("url.path"), path);

    private static bool HasAncestor(Activity span, Activity ancestor, List<Activity> all)
    {
        for (var parentId = span.ParentSpanId; parentId != default;)
        {
            if (parentId == ancestor.SpanId)
            {
                return true;
            }

            var parent = all.FirstOrDefault(s => s.SpanId == parentId);
            if (parent is null)
            {
                return false;
            }

            parentId = parent.ParentSpanId;
        }

        return false;
    }
}

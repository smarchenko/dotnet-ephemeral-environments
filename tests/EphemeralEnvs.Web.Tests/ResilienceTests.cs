using System.Net;

using EphemeralEnvs.ServiceDefaults;

using Microsoft.Extensions.DependencyInjection;

using OpenTelemetry.Trace;

namespace EphemeralEnvs.Web.Tests;

/// <summary>
/// The standard resilience pipeline that ServiceDefaults puts on every HttpClient (stage R1): retries only for safe
/// methods, values from configuration, none for the telemetry exporters' own clients.
/// </summary>
public sealed class ResilienceTests
{
    private const string TestClient = "resilience-test";

    [Fact]
    public async Task Get_503_IsRetried_TwoTimes()
    {
        var calls = await SendAsync(TestClient, HttpMethod.Get);

        Assert.Equal(3, calls);
    }

    [Fact]
    public async Task Post_503_IsNotRetried()
    {
        var calls = await SendAsync(TestClient, HttpMethod.Post);

        Assert.Equal(1, calls);
    }

    [Theory]
    [InlineData("OtlpTraceExporter")]
    [InlineData("OtlpMetricExporter")]
    [InlineData("OtlpLogExporter")]
    public async Task OtlpExporterClients_HaveNoResilience(string clientName)
    {
        var calls = await SendAsync(clientName, HttpMethod.Get);

        Assert.Equal(1, calls);
    }

    /// <summary>
    /// Guards the client names in ServiceDefaults without using them: the real OTLP exporter sends a span, and the
    /// request must not carry a resilience context (it would if the library renamed its clients). Counting attempts
    /// would not tell: the exporter POSTs, and POST is never retried. Needs <c>http/protobuf</c>: only then does the
    /// exporter take its client from IHttpClientFactory.
    /// </summary>
    [Fact]
    public async Task OtlpTraceExport_BypassesResiliencePipeline()
    {
        var exports = 0;
        var throughPipeline = 0;
        var collector = new StubApiHandler(request =>
        {
            if (request.RequestUri!.AbsolutePath == "/v1/traces")
            {
                Interlocked.Increment(ref exports);
                if (request.GetResilienceContext() is not null)
                {
                    Interlocked.Increment(ref throughPipeline);
                }
            }

            return new HttpResponseMessage(HttpStatusCode.OK);
        });
        await using var factory = new WebFactory(
            new Dictionary<string, string?>
            {
                [ServiceDefaultsExtensions.OtlpEndpointKey] = "http://otlp.test",
                ["OTEL_EXPORTER_OTLP_PROTOCOL"] = "http/protobuf",
            },
            configureServices: services =>
                services.ConfigureHttpClientDefaults(http => http.ConfigurePrimaryHttpMessageHandler(() => collector)));

        using var client = factory.CreateClient();
        using var page = await client.GetAsync(new Uri("/", UriKind.Relative));
        Assert.True(factory.Services.GetRequiredService<TracerProvider>().ForceFlush(10_000));

        Assert.True(exports > 0, "The exporter sent nothing; the test proves nothing.");
        Assert.Equal(0, throughPipeline);
    }

    [Fact]
    public async Task RetryCount_ComesFromConfig()
    {
        var calls = await SendAsync(TestClient, HttpMethod.Get, new Dictionary<string, string?>
        {
            ["Resilience:Http:Retry:MaxRetryAttempts"] = "1",
        });

        Assert.Equal(2, calls);
    }

    /// <summary>Sends one request through the named client whose server always answers 503; returns how many reached it.</summary>
    private static async Task<int> SendAsync(string clientName, HttpMethod method, IDictionary<string, string?>? settings = null)
    {
        var calls = 0;
        var server = new StubApiHandler(_ =>
        {
            Interlocked.Increment(ref calls);
            return new HttpResponseMessage(HttpStatusCode.ServiceUnavailable);
        });
        await using var factory = new WebFactory(settings, configureServices: services =>
            services.AddHttpClient(clientName).ConfigurePrimaryHttpMessageHandler(() => server));

        using var client = factory.Services.GetRequiredService<IHttpClientFactory>().CreateClient(clientName);
        using var request = new HttpRequestMessage(method, new Uri("http://api.test/products"));
        using var response = await client.SendAsync(request);

        Assert.Equal(HttpStatusCode.ServiceUnavailable, response.StatusCode);
        return calls;
    }
}

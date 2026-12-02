using System.Net;

using EphemeralEnvs.ServiceDefaults;

using Microsoft.Extensions.DependencyInjection;

using OpenTelemetry.Trace;

using Polly.Timeout;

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
        // The server span ends after the client has its response, so the first flush can be too early: flush until sent.
        var tracer = factory.Services.GetRequiredService<TracerProvider>();
        for (var attempt = 0; attempt < 50 && Volatile.Read(ref exports) == 0; attempt++)
        {
            Assert.True(tracer.ForceFlush(10_000));
            await Task.Delay(100);
        }

        Assert.True(exports > 0, "The exporter sent nothing; the test proves nothing.");
        Assert.Equal(0, throughPipeline);
    }

    /// <summary>
    /// Two timeouts on one client (we had both before R1: <c>HttpClient.Timeout</c> and the pipeline's): the shorter wins,
    /// and the outer <c>HttpClient.Timeout</c> cancels the caller's token, which Polly does not treat as a failure to retry.
    /// </summary>
    [Fact]
    public async Task HttpClientTimeout_ShorterThanPipeline_CancelsWithoutRetry()
    {
        var (error, calls) = await HangAsync(client => client.Timeout = TimeSpan.FromMilliseconds(300), settings: null);

        Assert.IsType<TaskCanceledException>(error);
        Assert.IsType<TimeoutException>(error.InnerException);
        Assert.Equal(1, calls);
    }

    [Fact]
    public async Task PipelineTotalTimeout_ThrowsTimeoutRejected_AfterRetries()
    {
        var (error, calls) = await HangAsync(configureClient: null, new Dictionary<string, string?>
        {
            ["Resilience:Http:AttemptTimeout:Timeout"] = "00:00:00.2",
            ["Resilience:Http:TotalRequestTimeout:Timeout"] = "00:00:01",
        });

        Assert.IsType<TimeoutRejectedException>(error);
        Assert.True(calls > 1, $"Expected retries, got {calls} call(s).");
    }

    /// <summary>Sends a GET to an API that never answers; returns what the caller got and how many attempts reached the API.</summary>
    private static async Task<(Exception Error, int Calls)> HangAsync(Action<HttpClient>? configureClient, IDictionary<string, string?>? settings)
    {
        var api = new HangingApi(_ => true);
        await using var factory = new WebFactory(settings, configureServices: services =>
            services.AddHttpClient(TestClient)
                .ConfigureHttpClient(client => configureClient?.Invoke(client))
                .ConfigurePrimaryHttpMessageHandler(() => api));

        using var client = factory.Services.GetRequiredService<IHttpClientFactory>().CreateClient(TestClient);
        var error = await Assert.ThrowsAnyAsync<Exception>(() => client.GetAsync(new Uri("http://api.test/products")));
        return (error, api.Calls);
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

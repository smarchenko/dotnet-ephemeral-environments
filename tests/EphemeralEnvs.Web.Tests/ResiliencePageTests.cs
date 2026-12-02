using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;

using EphemeralEnvs.Contracts;
using EphemeralEnvs.Web.Controllers;

namespace EphemeralEnvs.Web.Tests;

/// <summary>
/// What the page does with every outcome of the resilience pipeline (stage R1): an API that hangs, an open circuit
/// breaker, a hanging POST, hanging stats. The pipeline's times are shrunk so the tests take a second, not a minute.
/// </summary>
public sealed class ResiliencePageTests
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    [Fact]
    public async Task Index_ApiHangs_ShowsUnavailable_WithinTotalTimeout()
    {
        var api = new HangingApi(_ => true);
        await using var factory = new WebFactory(Fast(), api);
        using var client = factory.CreateClient();

        var clock = Stopwatch.StartNew();
        using var response = await client.GetAsync(new Uri("/", UriKind.Relative));
        clock.Stop();

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Contains(HomeController.ApiUnavailableMessage, await response.Content.ReadAsStringAsync(), StringComparison.Ordinal);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(3), $"The page took {clock.Elapsed}.");
    }

    [Fact]
    public async Task Index_BreakerOpen_ShowsUnavailable_WithoutCallingApi()
    {
        var api = new StubApiHandler(_ => new HttpResponseMessage(HttpStatusCode.ServiceUnavailable));
        await using var factory = new WebFactory(Fast(), api);
        using var client = factory.CreateClient();
        for (var i = 0; i < 3; i++)
        {
            await client.GetStringAsync(new Uri("/", UriKind.Relative));
        }

        var callsWhileClosed = api.Requests.Count;
        var html = await client.GetStringAsync(new Uri("/", UriKind.Relative));

        Assert.True(callsWhileClosed >= 2, "The API was never called, so the test proves nothing.");
        Assert.Contains(HomeController.ApiUnavailableMessage, html, StringComparison.Ordinal);
        Assert.Equal(callsWhileClosed, api.Requests.Count);
    }

    [Fact]
    public async Task Create_Post_ApiHangs_ShowsUnavailable_AndIsNotRetried()
    {
        var api = new HangingApi(_ => true);
        await using var factory = new WebFactory(Fast(), api);
        using var client = factory.CreateClient();
        var (token, _) = await WebFactory.GetFormTokenAsync(client);

        using var response = await client.PostAsync(new Uri("/Home/Create", UriKind.Relative), CreateProductFormTests.Form("Tea", "4.20", token));

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Contains(HomeController.ApiUnavailableMessage, await response.Content.ReadAsStringAsync(), StringComparison.Ordinal);
        Assert.Equal(1, api.Calls);
    }

    [Fact]
    public async Task Stats_Hang_ShowsStatsUnavailable_AndProducts()
    {
        var products = new[] { new ProductDto(Guid.NewGuid(), "Fresh", 1.00m, DateTimeOffset.UtcNow) };
        var api = new HangingApi(
            request => request.RequestUri!.AbsolutePath == "/products/stats",
            _ => new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(JsonSerializer.Serialize(products, Json), Encoding.UTF8, "application/json"),
            });
        // Minimum throughput high: the stats failures alone must not open the breaker under the products call.
        var settings = Fast(minimumThroughput: 100);
        settings["FeatureManagement:ProductStats"] = "true";
        await using var factory = new WebFactory(settings, api);
        using var client = factory.CreateClient();

        var html = await client.GetStringAsync(new Uri("/", UriKind.Relative));

        Assert.Contains(HomeController.StatsUnavailableMessage, html, StringComparison.Ordinal);
        Assert.Contains("Fresh", html, StringComparison.Ordinal);
        Assert.DoesNotContain(HomeController.ApiUnavailableMessage, html, StringComparison.Ordinal);
    }

    /// <summary>The legacy setting is gone (the pipeline's timeouts replaced it); env files that still set it must not break the start.</summary>
    [Fact]
    public async Task LegacyTimeoutSetting_IsIgnored()
    {
        await using var factory = new WebFactory(new Dictionary<string, string?> { ["Api:TimeoutSeconds"] = "0" });
        using var client = factory.CreateClient();

        using var response = await client.GetAsync(new Uri("/", UriKind.Relative));

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
    }

    /// <summary>
    /// Pipeline times shrunk (attempt 0.2 s, total 1 s: three attempts and the pauses fit, so nothing is cut short by
    /// design); the breaker opens after <paramref name="minimumThroughput"/> calls and stays open for the test.
    /// </summary>
    private static Dictionary<string, string?> Fast(int minimumThroughput = 2) => new()
    {
        ["Resilience:Http:AttemptTimeout:Timeout"] = "00:00:00.2",
        ["Resilience:Http:TotalRequestTimeout:Timeout"] = "00:00:01",
        ["Resilience:Http:CircuitBreaker:SamplingDuration"] = "00:00:02",
        ["Resilience:Http:CircuitBreaker:MinimumThroughput"] = minimumThroughput.ToString(System.Globalization.CultureInfo.InvariantCulture),
        ["Resilience:Http:CircuitBreaker:BreakDuration"] = "00:00:30",
    };

    /// <summary>An API that does not answer, until the caller gives up, on the requests <paramref name="hangs"/> accepts.</summary>
    private sealed class HangingApi(
        Func<HttpRequestMessage, bool> hangs,
        Func<HttpRequestMessage, HttpResponseMessage>? otherwise = null) : HttpMessageHandler
    {
        private int _calls;

        public int Calls => Volatile.Read(ref _calls);

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Interlocked.Increment(ref _calls);
            if (hangs(request))
            {
                await Task.Delay(Timeout.Infinite, cancellationToken);
            }

            return otherwise!(request);
        }
    }
}

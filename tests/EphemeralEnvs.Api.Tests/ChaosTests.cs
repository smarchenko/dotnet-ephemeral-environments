using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;

using Microsoft.AspNetCore.Hosting;
using Microsoft.Extensions.DependencyInjection;

using OpenTelemetry.Trace;

namespace EphemeralEnvs.Api.Tests;

/// <summary>
/// The chaos switch (stage R1): a runtime endpoint that makes the API flaky or slow on purpose. No database is needed:
/// the injected failure answers before the controllers, and the other cases use /features.
/// </summary>
public sealed class ChaosTests
{
    private const string NoDb = "Host=localhost;Port=1;Database=x;Username=x;Password=x;Timeout=2";
    private const string AllowedOrigin = "http://localhost:5080";

    private static readonly Dictionary<string, string?> Enabled = new() { ["Chaos:Enabled"] = "true" };

    [Fact]
    public async Task Chaos_ExplicitlyDisabled_EndpointIs404()
    {
        await using var factory = new ApiFactory(NoDb, new Dictionary<string, string?> { ["Chaos:Enabled"] = "false" });
        using var client = factory.CreateClient();

        using var response = await client.GetAsync(Rel("/chaos"));

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
    }

    /// <summary>The production default: appsettings.json says off, and Production does not read appsettings.Development.json.</summary>
    [Fact]
    public async Task Chaos_ByDefault_InProduction_IsOff_AndDoesNotInject()
    {
        await using var factory = new ApiFactory(NoDb).WithWebHostBuilder(b => b.UseEnvironment("Production"));
        using var client = factory.CreateClient();

        using var put = await Put(client, """{"failureRate":1,"paths":["/features"]}""");
        using var features = await client.GetAsync(Rel("/features"));

        Assert.Equal(HttpStatusCode.NotFound, put.StatusCode);
        Assert.Equal(HttpStatusCode.OK, features.StatusCode);
    }

    [Fact]
    public async Task Chaos_Get_WhenNeverSet_ReturnsDefaultsMeaningOff()
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();

        using var response = await client.GetAsync(Rel("/chaos"));

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        var json = await Read(response);
        Assert.Equal(0, json.GetProperty("failureRate").GetDouble());
        Assert.Equal(0, json.GetProperty("delayMs").GetInt32());
        Assert.Equal(503, json.GetProperty("statusCode").GetInt32());
        Assert.Equal(["/products"], json.GetProperty("paths").EnumerateArray().Select(p => p.GetString()));
        // The wire format is the four settings only; helpers of the record (IsOn) must not leak into it.
        Assert.Equal(["failureRate", "delayMs", "statusCode", "paths"], json.EnumerateObject().Select(p => p.Name));
    }

    [Fact]
    public async Task Chaos_Put_Then_Get_ReturnsSettings_WithDefaultsForMissingFields()
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();

        using var put = await Put(client, """{"failureRate":0.3,"delayMs":50,"statusCode":502,"paths":["/products","/features"]}""");
        using var get = await client.GetAsync(Rel("/chaos"));
        using var partial = await Put(client, """{"failureRate":0.2}""");

        Assert.Equal(HttpStatusCode.OK, put.StatusCode);
        var json = await Read(get);
        Assert.Equal(0.3, json.GetProperty("failureRate").GetDouble());
        Assert.Equal(50, json.GetProperty("delayMs").GetInt32());
        Assert.Equal(502, json.GetProperty("statusCode").GetInt32());
        Assert.Equal(["/products", "/features"], json.GetProperty("paths").EnumerateArray().Select(p => p.GetString()));

        // A PUT replaces everything: fields left out fall back to their defaults.
        var replaced = await Read(partial);
        Assert.Equal(0.2, replaced.GetProperty("failureRate").GetDouble());
        Assert.Equal(0, replaced.GetProperty("delayMs").GetInt32());
        Assert.Equal(503, replaced.GetProperty("statusCode").GetInt32());
        Assert.Equal(["/products"], replaced.GetProperty("paths").EnumerateArray().Select(p => p.GetString()));
    }

    [Fact]
    public async Task Chaos_FailureRate1_ProductsReturnInjectedStatus_WithCorsHeaders()
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();
        using var put = await Put(client, """{"failureRate":1,"statusCode":503}""");

        using var request = new HttpRequestMessage(HttpMethod.Get, Rel("/products"));
        request.Headers.Add("Origin", AllowedOrigin);
        using var response = await client.SendAsync(request);

        Assert.Equal(HttpStatusCode.ServiceUnavailable, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        // Without it the widget would report a CORS error instead of the injected 503.
        Assert.Equal(AllowedOrigin, Assert.Single(response.Headers.GetValues("Access-Control-Allow-Origin")));
    }

    [Fact]
    public async Task Chaos_Delete_TurnsItOff()
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();
        using var put = await Put(client, """{"failureRate":1,"paths":["/features"]}""");
        using var failing = await client.GetAsync(Rel("/features"));

        using var delete = await client.DeleteAsync(Rel("/chaos"));
        using var working = await client.GetAsync(Rel("/features"));

        Assert.Equal(HttpStatusCode.ServiceUnavailable, failing.StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, delete.StatusCode);
        Assert.Equal(HttpStatusCode.OK, working.StatusCode);
    }

    [Fact]
    public async Task Chaos_DoesNotTouchHealthChaosOrOtherPaths()
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();
        using var put = await Put(client, """{"failureRate":1,"paths":["/products"]}""");

        using var live = await client.GetAsync(Rel("/health/live"));
        using var features = await client.GetAsync(Rel("/features"));
        using var chaos = await client.GetAsync(Rel("/chaos"));

        Assert.Equal(HttpStatusCode.OK, live.StatusCode);
        Assert.Equal(HttpStatusCode.OK, features.StatusCode);
        Assert.Equal(HttpStatusCode.OK, chaos.StatusCode);
    }

    /// <summary>Even when the paths say "everything": the switch must stay reachable and the probes must stay honest.</summary>
    [Fact]
    public async Task Chaos_PathsEverything_StillSparesHealthAndChaos()
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();
        using var put = await Put(client, """{"failureRate":1,"paths":["/"]}""");

        using var live = await client.GetAsync(Rel("/health/live"));
        using var chaos = await client.GetAsync(Rel("/chaos"));
        using var features = await client.GetAsync(Rel("/features"));

        Assert.Equal(HttpStatusCode.OK, live.StatusCode);
        Assert.Equal(HttpStatusCode.OK, chaos.StatusCode);
        Assert.Equal(HttpStatusCode.ServiceUnavailable, features.StatusCode);
    }

    [Fact]
    public async Task Chaos_Delay_IsApplied()
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();
        using var put = await Put(client, """{"delayMs":300,"paths":["/features"]}""");

        var clock = Stopwatch.StartNew();
        using var response = await client.GetAsync(Rel("/features"));
        clock.Stop();

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.True(clock.ElapsedMilliseconds >= 250, $"The request took {clock.ElapsedMilliseconds} ms.");
    }

    [Theory]
    [InlineData("""{"failureRate":2}""", "failureRate")]
    [InlineData("""{"failureRate":-0.1}""", "failureRate")]
    [InlineData("""{"delayMs":60001}""", "delayMs")]
    [InlineData("""{"delayMs":-1}""", "delayMs")]
    [InlineData("""{"statusCode":200}""", "statusCode")]
    [InlineData("""{"statusCode":600}""", "statusCode")]
    [InlineData("""{"paths":["products"]}""", "paths")]
    [InlineData("""{"paths":[]}""", "paths")]
    [InlineData("""{"paths":null}""", "paths")]
    public async Task Chaos_InvalidSettings_400_AndUnchanged(string body, string field)
    {
        await using var factory = new ApiFactory(NoDb, Enabled);
        using var client = factory.CreateClient();
        using var valid = await Put(client, """{"failureRate":0.5,"paths":["/features"]}""");

        using var response = await Put(client, body);
        using var get = await client.GetAsync(Rel("/chaos"));

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.True((await Read(response)).GetProperty("errors").TryGetProperty(field, out _), $"No error for '{field}'.");
        Assert.Equal(0.5, (await Read(get)).GetProperty("failureRate").GetDouble());
    }

    [Fact]
    public async Task Chaos_InjectedFailure_IsTaggedOnSpan()
    {
        var spans = new List<Activity>();
        var traceId = ActivityTraceId.CreateRandom();
        await using (var factory = new ApiFactory(
            NoDb,
            Enabled,
            services => services.ConfigureOpenTelemetryTracerProvider(b => b.AddInMemoryExporter(spans))))
        {
            using var client = factory.CreateClient();
            using var put = await Put(client, """{"failureRate":1}""");

            using var request = new HttpRequestMessage(HttpMethod.Get, Rel("/products"));
            request.Headers.Add("traceparent", $"00-{traceId.ToHexString()}-{ActivitySpanId.CreateRandom().ToHexString()}-01");
            using var response = await client.SendAsync(request);
            Assert.Equal(HttpStatusCode.ServiceUnavailable, response.StatusCode);
        }

        // The factory is disposed: the providers have flushed, so the server span (it ends after the response) is in.
        Activity server;
        lock (spans)
        {
            server = Assert.Single(spans, s => s.TraceId == traceId && s.Kind == ActivityKind.Server);
        }

        Assert.Equal("failure", server.GetTagItem("chaos.injected"));
    }

    private static Uri Rel(string path) => new(path, UriKind.Relative);

    private static Task<HttpResponseMessage> Put(HttpClient client, string json) =>
        client.PutAsync(Rel("/chaos"), new StringContent(json, Encoding.UTF8, "application/json"));

    private static async Task<JsonElement> Read(HttpResponseMessage response)
    {
        using var document = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        return document.RootElement.Clone();
    }
}

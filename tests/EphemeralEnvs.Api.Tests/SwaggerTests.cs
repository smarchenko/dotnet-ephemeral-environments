using System.Net;
using System.Text.Json;

using EphemeralEnvs.Contracts;

namespace EphemeralEnvs.Api.Tests;

/// <summary>Swagger is switched by the Swagger:Enabled flag, not by the ASP.NET Core environment. No DB needed.</summary>
public sealed class SwaggerTests
{
    private const string NoDb = "Host=localhost;Port=1;Database=x;Username=x;Password=x;Timeout=2";

    [Fact]
    public async Task Enabled_ServesDocWithEnvironmentName()
    {
        await using var factory = new ApiFactory(NoDb, new Dictionary<string, string?>
        {
            ["Swagger:Enabled"] = "true",
            ["App:EnvironmentName"] = "test-env",
        });
        using var client = factory.CreateClient();

        var doc = await client.GetAsync(new Uri("/openapi/v1.json", UriKind.Relative));
        var ui = await client.GetAsync(new Uri("/swagger/index.html", UriKind.Relative));

        Assert.Equal(HttpStatusCode.OK, doc.StatusCode);
        Assert.Contains("Environment: test-env", await doc.Content.ReadAsStringAsync(), StringComparison.Ordinal);
        Assert.Equal(HttpStatusCode.OK, ui.StatusCode);
    }

    [Fact]
    public async Task Doc_ShowsRequestLimits()
    {
        // Clients (and Swagger UI) see the same limits the API validates: [ProductName] and [Price].
        await using var factory = new ApiFactory(NoDb, new Dictionary<string, string?> { ["Swagger:Enabled"] = "true" });
        using var client = factory.CreateClient();

        using var doc = JsonDocument.Parse(await client.GetStringAsync(new Uri("/openapi/v1.json", UriKind.Relative)));
        var schema = doc.RootElement.GetProperty("components").GetProperty("schemas")
            .GetProperty(nameof(CreateProductRequest));
        var properties = schema.GetProperty("properties");

        // Without "required" a renamed or removed field is not a breaking change for the contract check.
        Assert.Equal(["name", "price"], schema.GetProperty("required").EnumerateArray().Select(r => r.GetString()));

        Assert.Equal(ProductNameAttribute.MaxLength, properties.GetProperty("name").GetProperty("maxLength").GetInt32());
        Assert.Equal(0.01m, properties.GetProperty("price").GetProperty("minimum").GetDecimal());
        Assert.Equal(9_999_999_999_999_999.99m, properties.GetProperty("price").GetProperty("maximum").GetDecimal());
    }

    [Fact]
    public async Task Doc_OffersOnlyJson()
    {
        // JSON in and out. Every extra media type makes oasdiff report (and an exception allow) one change once more.
        await using var factory = new ApiFactory(NoDb, new Dictionary<string, string?>
        {
            ["FeatureManagement:ProductStats"] = "true",
            ["Chaos:Enabled"] = "false",
        });
        using var client = factory.CreateClient();

        using var doc = JsonDocument.Parse(await client.GetStringAsync(new Uri("/openapi/v1.json", UriKind.Relative)));

        var mediaTypes = new SortedSet<string>(StringComparer.Ordinal);
        foreach (var operation in doc.RootElement.GetProperty("paths").EnumerateObject()
            .SelectMany(path => path.Value.EnumerateObject()))
        {
            var bodies = operation.Value.GetProperty("responses").EnumerateObject().Select(r => r.Value).ToList();
            if (operation.Value.TryGetProperty("requestBody", out var requestBody))
            {
                bodies.Add(requestBody);
            }

            foreach (var body in bodies)
            {
                if (body.TryGetProperty("content", out var content))
                {
                    mediaTypes.UnionWith(content.EnumerateObject().Select(c => c.Name));
                }
            }
        }

        Assert.Equal(["application/json"], mediaTypes);
    }

    [Fact]
    public async Task Doc_FlagOff_HidesGatedEndpoint()
    {
        var paths = await DocPaths(new Dictionary<string, string?>
        {
            ["Swagger:Enabled"] = "true",
            ["FeatureManagement:ProductStats"] = "false",
        });

        Assert.DoesNotContain("/products/stats", paths);
        Assert.Contains("/products", paths);
        Assert.Contains("/products/{id}", paths);
    }

    [Fact]
    public async Task Doc_FlagOn_ShowsGatedEndpoint()
    {
        var paths = await DocPaths(new Dictionary<string, string?>
        {
            ["Swagger:Enabled"] = "true",
            ["FeatureManagement:ProductStats"] = "true",
        });

        Assert.Contains("/products/stats", paths);
    }

    private static async Task<List<string>> DocPaths(Dictionary<string, string?> settings)
    {
        await using var factory = new ApiFactory(NoDb, settings);
        using var client = factory.CreateClient();

        using var doc = JsonDocument.Parse(await client.GetStringAsync(new Uri("/openapi/v1.json", UriKind.Relative)));
        return doc.RootElement.GetProperty("paths").EnumerateObject().Select(p => p.Name).ToList();
    }

    [Fact]
    public async Task Disabled_Returns404()
    {
        await using var factory = new ApiFactory(NoDb, new Dictionary<string, string?> { ["Swagger:Enabled"] = "false" });
        using var client = factory.CreateClient();

        var doc = await client.GetAsync(new Uri("/openapi/v1.json", UriKind.Relative));
        var ui = await client.GetAsync(new Uri("/swagger/index.html", UriKind.Relative));

        Assert.Equal(HttpStatusCode.NotFound, doc.StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, ui.StatusCode);
    }
}

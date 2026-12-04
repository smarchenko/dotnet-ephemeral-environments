using System.Net;
using System.Text;
using System.Text.Json;

using EphemeralEnvs.Contracts;

using Microsoft.AspNetCore.Mvc.Testing;

namespace EphemeralEnvs.Web.Tests;

/// <summary>
/// The server-side product list shows one page from the API and turns its cursors into links. The Web does not know how
/// the API pages: it passes cursors back as they are.
/// </summary>
public sealed class ProductPagingPageTests
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    private static readonly ProductDto[] Two =
    [
        new(Guid.NewGuid(), "First item", 1m, DateTimeOffset.UnixEpoch.AddMinutes(2)),
        new(Guid.NewGuid(), "Second item", 1m, DateTimeOffset.UnixEpoch.AddMinutes(1)),
    ];

    [Fact]
    public async Task Index_AsksForTheNewestPage_WithoutParameters()
    {
        var api = Api(new ProductPageDto(Two, null, null));

        await GetOk(api, "/");

        Assert.Equal(["/products"], api.Urls);
    }

    [Fact]
    public async Task Index_NoCursors_NoPagerLinks()
    {
        var html = await GetOk(Api(new ProductPageDto(Two, null, null)), "/");

        Assert.Contains("Second item", html, StringComparison.Ordinal);
        Assert.DoesNotContain("cursor=", html, StringComparison.Ordinal);
        Assert.DoesNotContain(">Newest<", html, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(null, "old-1", new[] { "old-1" })]
    [InlineData("new-1", "old-1", new[] { "new-1", "old-1" })]
    [InlineData("new-1", null, new[] { "new-1" })]
    public async Task Index_LinksExactlyTheCursorsOfTheAnswer(string? newer, string? older, string[] expected)
    {
        var html = await GetOk(Api(new ProductPageDto(Two, newer, older)), "/");

        Assert.Equal(expected.Length, html.Split("href=\"/?cursor=").Length - 1);
        Assert.All(expected, cursor => Assert.Contains($"href=\"/?cursor={cursor}\"", html, StringComparison.Ordinal));
        Assert.Equal(newer is not null, html.Contains(">Newer<", StringComparison.Ordinal));
        Assert.Equal(older is not null, html.Contains(">Older<", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Index_Cursor_IsPassedToTheApi_AndOffersNewest()
    {
        var api = Api(new ProductPageDto(Two, "new-1", null));

        var html = await GetOk(api, "/?cursor=abc-123_x");

        Assert.Equal(["/products?cursor=abc-123_x"], api.Urls);
        Assert.Contains(">Newest<", html, StringComparison.Ordinal);
    }

    // Nothing newer = this already is the newest page, even though a cursor led here: "Newest" would change nothing.
    [Fact]
    public async Task Index_CursorButNothingNewer_HasNoNewestLink()
    {
        var html = await GetOk(Api(new ProductPageDto(Two, null, "old-1")), "/?cursor=abc");

        Assert.Contains(">Older<", html, StringComparison.Ordinal);
        Assert.DoesNotContain(">Newest<", html, StringComparison.Ordinal);
    }

    // Whatever is typed into the address bar reaches the API as one value, never as extra parameters.
    [Fact]
    public async Task Index_Cursor_IsEscaped()
    {
        var api = Api(new ProductPageDto(Two, null, null));

        await GetOk(api, "/?cursor=a%26limit%3D1");

        Assert.Equal(["/products?cursor=a%26limit%3D1"], api.Urls);
    }

    [Fact]
    public async Task Index_EmptyPageBehindACursor_OffersNewest_NotNoProductsYet()
    {
        var html = await GetOk(Api(new ProductPageDto([], null, null)), "/?cursor=abc");

        Assert.Contains(">Newest<", html, StringComparison.Ordinal);
        Assert.DoesNotContain("No products yet", html, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Index_CursorRejectedByTheApi_RedirectsToTheFirstPage()
    {
        var api = BadRequest("""{"errors":{"cursor":["Not a cursor returned by this API."]}}""");
        await using var factory = new WebFactory(apiHandler: api);
        using var client = factory.CreateClient(new WebApplicationFactoryClientOptions { AllowAutoRedirect = false });

        using var response = await client.GetAsync(new Uri("/?cursor=stale", UriKind.Relative));

        Assert.Equal(HttpStatusCode.Redirect, response.StatusCode);
        Assert.Equal("/", response.Headers.Location?.OriginalString);
    }

    // A 400 about something else is our own bug or a changed API: it must not be hidden behind a redirect.
    [Theory]
    [InlineData("""{"errors":{"limit":["The cursor already carries the page size: send only the cursor."]}}""", "application/problem+json")]
    [InlineData("""{"title":"Bad Request"}""", "application/problem+json")]
    [InlineData("Bad Request", "text/plain")]
    [InlineData("not json at all", "application/problem+json")]
    [InlineData("", "text/plain")]
    public async Task Index_OtherBadRequestWithACursor_ShowsUnavailable(string body, string contentType)
    {
        var html = await GetOk(BadRequest(body, contentType), "/?cursor=abc");

        Assert.Contains("API is unavailable right now.", html, StringComparison.Ordinal);
    }

    // Without a cursor there is nothing to fall back to: a redirect would loop.
    [Fact]
    public async Task Index_ApiBadRequestWithoutCursor_ShowsUnavailable()
    {
        var html = await GetOk(BadRequest("""{"errors":{"cursor":["?"]}}"""), "/");

        Assert.Contains("API is unavailable right now.", html, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Index_Heading_HasNoCount()
    {
        var html = await GetOk(Api(new ProductPageDto(Two, null, null)), "/");

        Assert.Contains("<h1>Products</h1>", html, StringComparison.Ordinal);
    }

    private static StubApiHandler BadRequest(string body, string contentType = "application/problem+json") =>
        new(_ => new HttpResponseMessage(HttpStatusCode.BadRequest)
        {
            Content = new StringContent(body, Encoding.UTF8, contentType),
        });

    private static StubApiHandler Api(ProductPageDto page) => new(_ => new HttpResponseMessage(HttpStatusCode.OK)
    {
        Content = new StringContent(JsonSerializer.Serialize(page, Json), Encoding.UTF8, "application/json"),
    });

    private static async Task<string> GetOk(StubApiHandler api, string url)
    {
        await using var factory = new WebFactory(apiHandler: api);
        // No following of redirects: a page that redirects away must not pass as the page asked for.
        using var client = factory.CreateClient(new WebApplicationFactoryClientOptions { AllowAutoRedirect = false });
        using var response = await client.GetAsync(new Uri(url, UriKind.Relative));
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        return await response.Content.ReadAsStringAsync();
    }
}

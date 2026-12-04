using System.Net;
using System.Net.Http.Json;
using System.Text.Json;

using EphemeralEnvs.Contracts;

using Microsoft.Extensions.DependencyInjection;

namespace EphemeralEnvs.Api.Tests;

/// <summary>
/// GET /products as a keyset iterator. The tests share one database and run one after another; each gets a clock later
/// than every earlier one, so its own products are the newest while it runs.
/// </summary>
public sealed class ProductPagingTests : IClassFixture<PostgresFixture>, IDisposable
{
    private static int s_tests;

    private readonly TestClock _clock = new(new DateTimeOffset(2100 + Interlocked.Increment(ref s_tests), 1, 1, 0, 0, 0, TimeSpan.Zero));
    private readonly ApiFactory _factory;
    private readonly HttpClient _client;

    public ProductPagingTests(PostgresFixture postgres)
    {
        _factory = new ApiFactory(postgres.ConnectionString, configureServices: services => services.AddSingleton<TimeProvider>(_clock));
        _client = _factory.CreateClient();
    }

    public void Dispose()
    {
        _client.Dispose();
        _factory.Dispose();
    }

    [Fact]
    public async Task Limit_ReturnsTheNewestFirst_WithACursorToOlder_AndNoneToNewer()
    {
        var ids = await CreateAsync(5);

        var page = await GetAsync("/products?limit=3");

        Assert.Equal([ids[4], ids[3], ids[2]], Ids(page));
        Assert.Null(page.NewerCursor);
        Assert.NotNull(page.OlderCursor);
    }

    [Fact]
    public async Task OlderCursor_WalksAllOfThem_WithEqualCreatedAt()
    {
        var ids = await CreateAsync(5, step: TimeSpan.Zero);

        var first = await GetAsync("/products?limit=2");
        var second = await FollowAsync(first.OlderCursor);
        var third = await FollowAsync(second.OlderCursor);

        // The cursor carries the page size. The third page holds the fifth one, then older products if there are any.
        Assert.Equal([2, 2], new[] { first.Items.Length, second.Items.Length });
        var walked = Ids(first).Concat(Ids(second)).Concat(Ids(third)).Take(5).ToArray();
        Assert.Equal(ids.Order(), walked.Order());
    }

    [Fact]
    public async Task NewerCursor_ReturnsThePageBefore_AndNoCursorPastTheNewest()
    {
        await CreateAsync(4);
        var first = await GetAsync("/products?limit=2");
        var second = await FollowAsync(first.OlderCursor);

        var back = await FollowAsync(second.NewerCursor);

        Assert.Equal(Ids(first), Ids(back));
        Assert.Null(back.NewerCursor);
        Assert.NotNull(back.OlderCursor);
    }

    // Reading upwards with more above: the page is the one adjacent to where we came from, not the newest one.
    [Fact]
    public async Task NewerCursor_WithMoreAbove_ReturnsTheAdjacentPage()
    {
        var ids = await CreateAsync(5);
        var first = await GetAsync("/products?limit=2");
        var second = await FollowAsync(first.OlderCursor);
        var third = await FollowAsync(second.OlderCursor);

        var back = await FollowAsync(third.NewerCursor);

        Assert.Equal([ids[2], ids[1]], Ids(back));
        Assert.NotNull(back.NewerCursor);
        Assert.NotNull(back.OlderCursor);
    }

    // Pages are anchored to positions, so going up after a product was added leaves a rest of one above. The reader
    // wants "the newest" there: a full page of them, even if it repeats some of what was just read.
    [Fact]
    public async Task NewerCursor_ReachingTheTopWithLessThanAPage_ReturnsTheNewestPage()
    {
        var ids = await CreateAsync(4);
        var first = await GetAsync("/products?limit=2");
        var second = await FollowAsync(first.OlderCursor);
        var added = (await CreateAsync(1))[0];

        var back = await FollowAsync(second.NewerCursor);
        var top = await FollowAsync(back.NewerCursor);

        Assert.Equal([ids[3], ids[2]], Ids(back));
        Assert.Equal([added, ids[3]], Ids(top));
        Assert.Null(top.NewerCursor);
        Assert.Equal([ids[2], ids[1]], Ids(await FollowAsync(top.OlderCursor)));
    }

    [Fact]
    public async Task NewProducts_DoNotShiftTheOlderPage()
    {
        await CreateAsync(5);
        var first = await GetAsync("/products?limit=2");
        var before = await FollowAsync(first.OlderCursor);

        await CreateAsync(1);
        var after = await FollowAsync(first.OlderCursor);

        Assert.Equal(Ids(before), Ids(after));
    }

    [Fact]
    public async Task NoLimit_Returns50()
    {
        await CreateAsync(ProductPaging.DefaultLimit + 1);

        var page = await GetAsync("/products");

        Assert.Equal(50, page.Items.Length);
        Assert.NotNull(page.OlderCursor);
    }

    [Theory]
    [InlineData("limit=0", "limit")]
    [InlineData("limit=201", "limit")]
    [InlineData("cursor=garbage", "cursor")]
    [InlineData("cursor=b3wwfDB8MA", "cursor")]
    public async Task BadQuery_Returns400ProblemDetails(string query, string field) => await AssertBadAsync(query, field);

    // The cursor carries the page size: a second source of it would be ambiguous.
    [Fact]
    public async Task CursorWithLimit_Returns400()
    {
        await CreateAsync(3);
        var first = await GetAsync("/products?limit=2");

        await AssertBadAsync($"limit=10&cursor={first.OlderCursor}", "limit");
    }

    private async Task AssertBadAsync(string query, string field)
    {
        var response = await _client.GetAsync(new Uri($"/products?{query}", UriKind.Relative));

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        using var problem = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        Assert.Contains(
            problem.RootElement.GetProperty("errors").EnumerateObject(),
            error => string.Equals(error.Name, field, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>Creates products one <paramref name="step"/> apart (default 1 s); ids oldest first.</summary>
    private async Task<Guid[]> CreateAsync(int count, TimeSpan? step = null)
    {
        var ids = new Guid[count];
        for (var i = 0; i < count; i++)
        {
            _clock.Now += step ?? TimeSpan.FromSeconds(1);
            var response = await _client.PostAsJsonAsync("/products", new CreateProductRequest { Name = $"Item {i}", Price = 1m });
            response.EnsureSuccessStatusCode();
            ids[i] = (await response.Content.ReadFromJsonAsync<ProductDto>())!.Id;
        }

        return ids;
    }

    private async Task<ProductPageDto> GetAsync(string url) =>
        (await _client.GetFromJsonAsync<ProductPageDto>(new Uri(url, UriKind.Relative)))!;

    private Task<ProductPageDto> FollowAsync(string? cursor)
    {
        Assert.NotNull(cursor);
        return GetAsync($"/products?cursor={cursor}");
    }

    private static Guid[] Ids(ProductPageDto page) => page.Items.Select(p => p.Id).ToArray();

    private sealed class TestClock(DateTimeOffset start) : TimeProvider
    {
        public DateTimeOffset Now { get; set; } = start;

        public override DateTimeOffset GetUtcNow() => Now;
    }
}

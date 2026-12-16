using System.Net;
using System.Text.Json;

using EphemeralEnvs.Contracts;

namespace EphemeralEnvs.Web.Services;

/// <summary>Typed client for the API, used server-side. BaseAddress and timeout are set in Program.cs.</summary>
public sealed class ProductsApiClient(HttpClient http)
{
    /// <summary>
    /// GET /products: the newest page, or the one <paramref name="cursor"/> (from an earlier page) points to.
    /// Only a 400 that blames the cursor is <see cref="GetProductsResult.CursorRejected"/>; any other 400 means our own
    /// request is wrong, so it throws.
    /// </summary>
    /// <exception cref="HttpRequestException">API unreachable or returned another non-success status.</exception>
    /// <exception cref="TaskCanceledException">Timeout (or the request was aborted).</exception>
    public async Task<GetProductsResult> GetProductsAsync(string? cursor, CancellationToken ct)
    {
        var path = cursor is null ? "products" : $"products?cursor={Uri.EscapeDataString(cursor)}";
        using var response = await http.GetAsync(new Uri(path, UriKind.Relative), ct);
        if (response.StatusCode == HttpStatusCode.BadRequest && cursor is not null && await BlamesTheCursorAsync(response, ct))
        {
            return new GetProductsResult.CursorRejected();
        }

        response.EnsureSuccessStatusCode();
        var page = await response.Content.ReadFromJsonAsync<ProductPageDto>(ct)
            ?? throw new HttpRequestException("GET products returned an empty body.");
        return new GetProductsResult.Success(page);
    }

    /// <summary>GET /products/stats. <c>null</c> when the API answers 404 (its ProductStats flag is off).</summary>
    /// <exception cref="HttpRequestException">API unreachable or returned another non-success status.</exception>
    /// <exception cref="TaskCanceledException">Timeout (or the request was aborted).</exception>
    public async Task<ProductStatsDto?> GetStatsAsync(CancellationToken ct)
    {
        using var response = await http.GetAsync(new Uri("products/stats", UriKind.Relative), ct);
        if (response.StatusCode == HttpStatusCode.NotFound)
        {
            return null;
        }

        response.EnsureSuccessStatusCode();
        return await response.Content.ReadFromJsonAsync<ProductStatsDto>(ct)
            ?? throw new HttpRequestException("GET products/stats returned an empty body.");
    }

    /// <summary>POST /products. 201 → created; 400 → the API's field errors; anything else throws.</summary>
    /// <exception cref="HttpRequestException">API unreachable or returned another non-success status.</exception>
    /// <exception cref="TaskCanceledException">Timeout (or the request was aborted).</exception>
    public async Task<CreateProductResult> CreateProductAsync(CreateProductRequest request, CancellationToken ct)
    {
        using var response = await http.PostAsJsonAsync(new Uri("products", UriKind.Relative), request, ct);
        if (response.StatusCode == HttpStatusCode.BadRequest)
        {
            var problem = await response.Content.ReadFromJsonAsync<HttpValidationProblemDetails>(ct);
            return new CreateProductResult(false, new Dictionary<string, string[]>(problem?.Errors ?? new Dictionary<string, string[]>(StringComparer.Ordinal), StringComparer.Ordinal));
        }

        response.EnsureSuccessStatusCode();
        return CreateProductResult.Success;
    }

    /// <summary>The API's ValidationProblemDetails names the cursor. Anything unreadable does not.</summary>
    private static async Task<bool> BlamesTheCursorAsync(HttpResponseMessage response, CancellationToken ct)
    {
        if (!string.Equals(response.Content.Headers.ContentType?.MediaType, "application/problem+json", StringComparison.Ordinal))
        {
            return false;
        }

        try
        {
            var problem = await response.Content.ReadFromJsonAsync<HttpValidationProblemDetails>(ct);
            return problem?.Errors.ContainsKey(ProductPaging.CursorField) == true;
        }
        catch (JsonException)
        {
            return false;
        }
    }
}

using EphemeralEnvs.Contracts;

namespace EphemeralEnvs.Web.Services;

/// <summary>What GET /products answered. Failures of the API itself are exceptions, not a case here.</summary>
public abstract record GetProductsResult
{
    private GetProductsResult()
    {
    }

    public sealed record Success(ProductPageDto Page) : GetProductsResult;

    /// <summary>
    /// The API does not accept the cursor (400): a broken or hand-edited link, or one from before the cursor format
    /// changed. The API works; only the link is useless.
    /// </summary>
    public sealed record CursorRejected : GetProductsResult;
}

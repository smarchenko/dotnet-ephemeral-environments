namespace EphemeralEnvs.Contracts;

/// <summary>
/// Page sizes of GET /products, a keyset iterator: the first request takes <c>limit</c>, every next one only the
/// <c>cursor</c> from the previous answer (see <see cref="ProductPageDto"/>), which carries the size too.
/// </summary>
public static class ProductPaging
{
    public const int DefaultLimit = 50;
    public const int MaxLimit = 200;

    /// <summary>
    /// The query parameter of the cursor, and the key of <c>errors</c> in the 400 that rejects one: how a client tells
    /// a bad cursor from any other bad request.
    /// </summary>
    public const string CursorField = "cursor";
}

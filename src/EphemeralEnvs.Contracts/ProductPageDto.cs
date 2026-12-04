namespace EphemeralEnvs.Contracts;

/// <summary>
/// One page of GET /products, newest first. The cursors are opaque strings to send back as <c>?cursor=</c>;
/// <c>null</c> = there is nothing in that direction.
/// </summary>
public sealed record ProductPageDto(ProductDto[] Items, string? NewerCursor, string? OlderCursor);

using EphemeralEnvs.Application.Abstractions;
using EphemeralEnvs.Application.Persistence;
using EphemeralEnvs.Contracts;
using EphemeralEnvs.Domain;

using Microsoft.EntityFrameworkCore;

namespace EphemeralEnvs.Application.Products;

/// <summary>
/// One page of products, newest first. Without a cursor: the newest <paramref name="Limit"/> (default
/// <see cref="ProductPaging.DefaultLimit"/>). With a <paramref name="Cursor"/> from a previous page: the page it points
/// to, in the size it carries. Keyset paging on (CreatedAt, Id): a page costs the same however deep it is, and
/// products added meanwhile do not shift it. Exception: going newer past the top gives the newest page, full.
/// </summary>
public sealed record GetProductsQuery(int? Limit = null, string? Cursor = null);

internal sealed class GetProductsHandler(IReadDb db) : IQueryHandler<GetProductsQuery, ProductPageDto>
{
    /// <exception cref="DomainValidationException">The cursor is not one of this API.</exception>
    public async Task<ProductPageDto> HandleAsync(GetProductsQuery query, CancellationToken cancellationToken)
    {
        var cursor = query.Cursor is null
            ? null
            : ProductCursor.TryDecode(query.Cursor)
                ?? throw new DomainValidationException(ProductPaging.CursorField, "Not a cursor returned by this API.");

        var limit = cursor?.Limit ?? query.Limit ?? ProductPaging.DefaultLimit;
        var upwards = cursor?.Newer == true;
        var products = db.Products;

        if (cursor is not null)
        {
            // A row comparison, (created_at, id) < (@at, @id): PostgreSQL seeks straight to it in the index.
            products = upwards
                ? products.Where(p => EF.Functions.GreaterThan(
                    ValueTuple.Create(p.CreatedAt, p.Id), ValueTuple.Create(cursor.CreatedAt, cursor.Id)))
                : products.Where(p => EF.Functions.LessThan(
                    ValueTuple.Create(p.CreatedAt, p.Id), ValueTuple.Create(cursor.CreatedAt, cursor.Id)));
        }

        // The page just above a cursor is read upwards from it, then turned back to newest first.
        var ordered = upwards
            ? products.OrderBy(p => p.CreatedAt).ThenBy(p => p.Id)
            : products.OrderByDescending(p => p.CreatedAt).ThenByDescending(p => p.Id);

        // One more than the page: it only says that there is more in the direction of reading (no COUNT query).
        var rows = await ordered
            .Take(limit + 1)
            // Switch step of the rename name -> title: the title, and the name for a row the previous release wrote
            // without one (while this release rolled out, or after a rollback). The fallback goes when the name does.
            .Select(p => new ProductDto(p.Id, p.Title ?? p.Name, p.Price, p.CreatedAt))
            .ToListAsync(cancellationToken);

        // Reading upwards reached the top with less than a page: the reader wants the newest ones, so give a full page of
        // them (it repeats some of the page just left), not the rest of one or two added since.
        if (upwards && rows.Count < limit)
        {
            return await HandleAsync(new GetProductsQuery(limit), cancellationToken);
        }

        var more = rows.Count > limit;
        var page = rows.Take(limit).ToArray();
        if (upwards)
        {
            Array.Reverse(page);
        }

        // The side the cursor came from is known to have products: those of the page it was taken from.
        var hasNewer = upwards ? more : cursor is not null;
        var hasOlder = upwards || more;

        return new ProductPageDto(
            page,
            hasNewer && page.Length > 0 ? CursorAt(page[0], newer: true) : null,
            hasOlder && page.Length > 0 ? CursorAt(page[^1], newer: false) : null);

        string CursorAt(ProductDto product, bool newer) =>
            new ProductCursor(newer, product.CreatedAt, product.Id, limit).Encode();
    }
}

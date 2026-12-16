using System.Buffers.Text;
using System.Globalization;
using System.Text;

using EphemeralEnvs.Contracts;

namespace EphemeralEnvs.Application.Products;

/// <summary>
/// Everything needed to read the next page of the product list: the direction, the position in the order
/// (CreatedAt, Id) and the page size. Sent to clients as an opaque base64url string, so the format may change.
/// Not signed: a hand-made cursor only names a position in a list anyone may read, and its values are checked.
/// </summary>
internal sealed record ProductCursor(bool Newer, DateTimeOffset CreatedAt, Guid Id, int Limit)
{
    public string Encode() => Base64Url.EncodeToString(Encoding.UTF8.GetBytes(string.Create(
        CultureInfo.InvariantCulture,
        $"{(Newer ? 'n' : 'o')}|{CreatedAt.UtcTicks}|{Id:N}|{Limit}")));

    /// <returns><c>null</c> if <paramref name="text"/> is not a cursor made by <see cref="Encode"/>.</returns>
    public static ProductCursor? TryDecode(string text)
    {
        if (!Base64Url.IsValid(text))
        {
            return null;
        }

        return Encoding.UTF8.GetString(Base64Url.DecodeFromChars(text)).Split('|') is [var direction, var ticks, var id, var limit]
            && direction is "n" or "o"
            && long.TryParse(ticks, NumberStyles.None, CultureInfo.InvariantCulture, out var utcTicks)
            && utcTicks <= DateTimeOffset.MaxValue.UtcTicks
            && Guid.TryParseExact(id, "N", out var guid)
            && int.TryParse(limit, NumberStyles.None, CultureInfo.InvariantCulture, out var size)
            && size is >= 1 and <= ProductPaging.MaxLimit
                ? new ProductCursor(string.Equals(direction, "n", StringComparison.Ordinal), new DateTimeOffset(utcTicks, TimeSpan.Zero), guid, size)
                : null;
    }
}

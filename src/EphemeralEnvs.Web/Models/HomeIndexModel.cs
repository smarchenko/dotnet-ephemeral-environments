using EphemeralEnvs.Contracts;

namespace EphemeralEnvs.Web.Models;

/// <summary>
/// The products page. <paramref name="ShowStats"/> = the Web's ProductStats flag; then either <paramref name="Stats"/>
/// or <paramref name="StatsMessage"/> (API flag off, or the call failed) is set.
/// </summary>
public sealed record HomeIndexModel(
    IReadOnlyList<ProductDto> Products,
    bool ShowStats,
    ProductStatsDto? Stats,
    string? StatsMessage)
{
    /// <summary>NewBadge marks products created within this window.</summary>
    public static readonly TimeSpan NewWindow = TimeSpan.FromHours(24);

    public static bool IsNew(ProductDto product, DateTimeOffset now) => product.CreatedAt >= now - NewWindow;

    /// <summary>The page was reached through a cursor: offer the way back to the newest products.</summary>
    public bool ShowNewest { get; init; }

    /// <summary>The API's cursor to newer products; <c>null</c> = nothing newer.</summary>
    public string? NewerCursor { get; init; }

    /// <summary>The API's cursor to older products; <c>null</c> = nothing older.</summary>
    public string? OlderCursor { get; init; }
}

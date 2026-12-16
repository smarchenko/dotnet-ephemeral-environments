using System.Text.Json.Serialization;

namespace EphemeralEnvs.Api.Chaos;

/// <summary>
/// What the chaos switch does to requests whose path starts with one of <see cref="Paths"/>: wait <see cref="DelayMs"/>,
/// then fail with <see cref="StatusCode"/> with probability <see cref="FailureRate"/>. The defaults mean "off"
/// (no failures, no delay); a PUT replaces everything, so fields left out fall back to them.
/// </summary>
public sealed record ChaosSettings
{
    public const int MaxDelayMs = 60_000;

    /// <summary>0 = never fail, 1 = always.</summary>
    public double FailureRate { get; init; }

    /// <summary>Added before the request is handled (and before a failure is answered).</summary>
    public int DelayMs { get; init; }

    public int StatusCode { get; init; } = 503;

    /// <summary>Path prefixes (segment-wise, case-insensitive), each starting with <c>/</c>.</summary>
    public string[] Paths { get; init; } = ["/products"];

    [JsonIgnore]
    public bool IsOn => FailureRate > 0 || DelayMs > 0;

    public bool Applies(PathString path) =>
        Paths.Any(prefix => path.StartsWithSegments(new PathString(prefix.Length > 1 ? prefix.TrimEnd('/') : string.Empty), StringComparison.OrdinalIgnoreCase));

    /// <summary>Field name (as in the JSON) → what is wrong; empty = valid.</summary>
    public IReadOnlyDictionary<string, string[]> Validate()
    {
        var errors = new Dictionary<string, string[]>(StringComparer.Ordinal);
        if (double.IsNaN(FailureRate) || FailureRate is < 0 or > 1)
        {
            errors["failureRate"] = ["Must be between 0 and 1."];
        }

        if (DelayMs is < 0 or > MaxDelayMs)
        {
            errors["delayMs"] = [$"Must be between 0 and {MaxDelayMs}."];
        }

        if (StatusCode is < 400 or > 599)
        {
            errors["statusCode"] = ["Must be an error status, 400 to 599."];
        }

        if (Paths is not { Length: > 0 } || Paths.Any(p => p is null || !p.StartsWith('/')))
        {
            errors["paths"] = ["Must be a non-empty list of path prefixes, each starting with '/'."];
        }

        return errors;
    }
}

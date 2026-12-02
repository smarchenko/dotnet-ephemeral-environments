namespace EphemeralEnvs.Web.Options;

/// <summary>
/// Section <c>Api</c>: where the API is, as seen from the server and from the browser. Timeouts and retries of the
/// server-side calls are not here: the resilience pipeline owns them (section <c>Resilience:Http</c>).
/// </summary>
public sealed class ApiOptions
{
    public const string SectionName = "Api";

    /// <summary>Server-side calls (inside the Docker network, e.g. <c>http://api:8080</c>).</summary>
    public Uri? InternalBaseUrl { get; set; }

    /// <summary>
    /// Browser calls from <c>widget.js</c> (e.g. <c>http://localhost:5081</c>). Written into a meta tag at runtime,
    /// so the image has no build-time config.
    /// </summary>
    public Uri? PublicBaseUrl { get; set; }

    public static bool IsValid(ApiOptions options) =>
        options.InternalBaseUrl is { IsAbsoluteUri: true }
        && options.PublicBaseUrl is { IsAbsoluteUri: true };
}

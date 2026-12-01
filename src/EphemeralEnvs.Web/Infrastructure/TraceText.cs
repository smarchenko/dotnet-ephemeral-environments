using System.Diagnostics;

namespace EphemeralEnvs.Web.Infrastructure;

/// <summary>
/// Error messages carry the request's trace id, so the user (or QA, in a bug report) can find the failed request in
/// the telemetry dashboard (stage O1).
/// </summary>
public static class TraceText
{
    /// <returns><c>"&lt;message&gt; (trace &lt;32 hex&gt;)"</c>; the message unchanged when there is no trace id.</returns>
    public static string WithTraceId(string message, Activity? activity) =>
        activity is null || activity.TraceId == default ? message : $"{message} (trace {activity.TraceId.ToHexString()})";
}

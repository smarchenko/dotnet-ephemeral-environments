using Polly;

namespace EphemeralEnvs.Web.Services;

/// <summary>
/// Which exceptions of a server-side API call mean "the API is unavailable": the page then renders with a message
/// instead of failing. Besides the HttpClient's own errors, the resilience pipeline (stage R1) adds its own: a timeout
/// (attempt or total) and an open circuit breaker (<see cref="ExecutionRejectedException"/> covers both). A request the
/// user aborted is not an API failure: it propagates.
/// </summary>
public static class ApiFailures
{
    public static bool IsApiFailure(Exception exception, CancellationToken requestAborted) =>
        !requestAborted.IsCancellationRequested
        && exception is HttpRequestException or OperationCanceledException or ExecutionRejectedException;
}

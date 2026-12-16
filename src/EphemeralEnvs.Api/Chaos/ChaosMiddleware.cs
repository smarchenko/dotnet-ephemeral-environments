using System.Diagnostics;
using System.Diagnostics.CodeAnalysis;

namespace EphemeralEnvs.Api.Chaos;

/// <summary>
/// Makes the requests chosen by <see cref="ChaosSettings"/> slow and/or failing, and says so on the request's span
/// (<c>chaos.injected</c> = <c>delay</c> | <c>failure</c>) and in the log, so a trace shows the failure was made on
/// purpose. Placed after CORS: an injected failure still carries the CORS headers, so the browser widget sees the
/// status, not a CORS error. <c>/chaos</c> and <c>/health</c> are never touched.
/// </summary>
public sealed partial class ChaosMiddleware(RequestDelegate next, ChaosState state, ILogger<ChaosMiddleware> logger)
{
    public const string SpanTag = "chaos.injected";

    private static readonly PathString[] Exempt = [new("/chaos"), new("/health")];

    [SuppressMessage("Security", "CA5394", Justification = "Chaos fault injection needs a cheap random number, not a cryptographic one.")]
    public async Task InvokeAsync(HttpContext context)
    {
        ArgumentNullException.ThrowIfNull(context);

        var settings = state.Current;
        var path = context.Request.Path;
        if (!settings.IsOn || Exempt.Any(path.StartsWithSegments) || !settings.Applies(path))
        {
            await next(context);
            return;
        }

        if (settings.DelayMs > 0)
        {
            Activity.Current?.SetTag(SpanTag, "delay");
            LogDelay(path, settings.DelayMs);
            await Task.Delay(settings.DelayMs, context.RequestAborted);
        }

        if (Random.Shared.NextDouble() < settings.FailureRate)
        {
            Activity.Current?.SetTag(SpanTag, "failure");
            LogFailure(path, settings.StatusCode);
            await Results.Problem(statusCode: settings.StatusCode, title: "Chaos: injected failure").ExecuteAsync(context);
            return;
        }

        await next(context);
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "Chaos: delaying {Path} by {DelayMs} ms")]
    private partial void LogDelay(PathString path, int delayMs);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Chaos: failing {Path} with {StatusCode} on purpose")]
    private partial void LogFailure(PathString path, int statusCode);
}

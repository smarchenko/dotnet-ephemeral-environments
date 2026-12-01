using System.Diagnostics;

using EphemeralEnvs.Web.Infrastructure;

namespace EphemeralEnvs.Web.Tests;

/// <summary>The trace id appended to error messages, so the user can find the request in the telemetry dashboard.</summary>
public sealed class TraceTextTests
{
    public const string TraceId = "4bf92f3577b34da6a3ce929d0e0e4736";

    /// <summary>A W3C traceparent with <see cref="TraceId"/>: the Web continues it, so its trace id is known.</summary>
    public const string TraceParent = $"00-{TraceId}-00f067aa0ba902b7-01";

    private const string Message = "API is unavailable right now.";

    [Fact]
    public void WithTraceId_AppendsTheActivityTraceId()
    {
        using var activity = new Activity("test");
        activity.SetParentId(TraceParent);
        activity.Start();

        Assert.Equal($"{Message} (trace {TraceId})", TraceText.WithTraceId(Message, activity));
    }

    [Fact]
    public void WithTraceId_NoActivity_MessageUnchanged()
    {
        Assert.Equal(Message, TraceText.WithTraceId(Message, null));
    }

    [Fact]
    public void WithTraceId_ZeroTraceId_MessageUnchanged()
    {
        using var activity = new Activity("not started");

        Assert.Equal(default, activity.TraceId);
        Assert.Equal(Message, TraceText.WithTraceId(Message, activity));
    }
}

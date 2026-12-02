using System.Text.Json;

using EphemeralEnvs.Web.Services;

using Polly.CircuitBreaker;
using Polly.Timeout;

namespace EphemeralEnvs.Web.Tests;

/// <summary>Which exceptions of an API call mean "the API is unavailable" (the page renders with a message).</summary>
public sealed class ApiFailuresTests
{
    public static TheoryData<Exception> Failures() => new()
    {
        new HttpRequestException("refused"),
        new TaskCanceledException("HttpClient timeout"),
        new TimeoutRejectedException("attempt or total timeout"),
        new BrokenCircuitException("breaker open"),
        new IsolatedCircuitException("breaker isolated"),
    };

    [Theory]
    [MemberData(nameof(Failures))]
    public void ApiFailure_WhenTheRequestIsNotAborted(Exception exception)
    {
        Assert.True(ApiFailures.IsApiFailure(exception, CancellationToken.None));
    }

    [Theory]
    [MemberData(nameof(Failures))]
    public void NotAnApiFailure_WhenTheUserAbortedTheRequest(Exception exception)
    {
        Assert.False(ApiFailures.IsApiFailure(exception, new CancellationToken(canceled: true)));
    }

    [Fact]
    public void OtherExceptions_AreNotApiFailures()
    {
        Assert.False(ApiFailures.IsApiFailure(new InvalidOperationException(), CancellationToken.None));
        Assert.False(ApiFailures.IsApiFailure(new JsonException(), CancellationToken.None));
    }
}

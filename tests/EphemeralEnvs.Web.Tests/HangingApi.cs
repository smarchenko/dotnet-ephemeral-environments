namespace EphemeralEnvs.Web.Tests;

/// <summary>An API that does not answer, until the caller gives up, on the requests <paramref name="hangs"/> accepts.</summary>
internal sealed class HangingApi(
    Func<HttpRequestMessage, bool> hangs,
    Func<HttpRequestMessage, HttpResponseMessage>? otherwise = null) : HttpMessageHandler
{
    private int _calls;

    public int Calls => Volatile.Read(ref _calls);

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        Interlocked.Increment(ref _calls);
        if (hangs(request))
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
        }

        return otherwise!(request);
    }
}

namespace EphemeralEnvs.Web.Tests;

/// <summary>Stands in for the API: answers every request with <paramref name="respond"/> and records what it saw.</summary>
public sealed class StubApiHandler(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
{
    public IList<(HttpMethod Method, string Path, string Body)> Requests { get; } = [];

    /// <summary>Path and query of every request, in order.</summary>
    public IList<string> Urls { get; } = [];

    /// <summary>Behaves like an API that cannot be reached.</summary>
    public static StubApiHandler Unreachable() => new(_ => throw new HttpRequestException("Connection refused"));

    /// <summary>The OTLP exporter sends synchronously.</summary>
    protected override HttpResponseMessage Send(HttpRequestMessage request, CancellationToken cancellationToken) =>
        SendAsync(request, cancellationToken).GetAwaiter().GetResult();

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var body = request.Content is null ? string.Empty : await request.Content.ReadAsStringAsync(cancellationToken);
        Urls.Add(request.RequestUri!.PathAndQuery);
        Requests.Add((request.Method, request.RequestUri!.AbsolutePath, body));
        return respond(request);
    }
}

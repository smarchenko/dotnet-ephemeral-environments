# Resilience (stage R1)

What happens when a dependency is slow, flaky or down, and how the setup copes: timeouts, retries and a circuit breaker
on the Web's calls to the API, retries on the API's calls to the database, and a **chaos switch** in the API to break it
on purpose. Run the experiments on the `dev` env (`./deploy/deploy.ps1 -Env dev`); the numbers below were measured there.
Timings and counts below were measured; the descriptions of what a trace shows follow from the design and the tests
(`TracingTests`, `DbRetryTests`) and are for you to confirm in the dashboard.
Design: [spec](superpowers/specs/2026-12-01-stage-r1-resilience-design.md). Configuration keys:
[development.md](development.md#run-the-web-locally).

## Who retries what

| Layer | Mechanism | Covers | Config | Visible as |
|---|---|---|---|---|
| Web → API (every `HttpClient`) | `Microsoft.Extensions.Http.Resilience` (Polly) standard handler, set up in `ServiceDefaults` | timeouts, retries (GET only), circuit breaker | `Resilience:Http` | log lines of category `Polly`, Polly metrics, several `HTTP GET` spans under one server span |
| API → Postgres | EF Core's execution strategy (`EnableRetryOnFailure` of Npgsql), in `AddApplication` | a killed pooled connection (`db-reset`, a restart), other transient Postgres errors | `Resilience:Db` | several Npgsql spans (the failed ones with an exception) under one server span; **no metrics** |
| Browser → API (widget) | nothing | | | the widget shows "unavailable" |
| `DbTool` (migrate, seed) | nothing: its seed runs in a manual transaction with an advisory lock, which a retrying strategy does not allow | | | |

The Polly package works only for `HttpClient`; the database has its own mechanism in EF, so the two never share
settings. The readiness probe (`/health/ready`) opens a plain connection without retries: it must say "not ready"
at once.

## The HTTP pipeline

Polly is not a wrapper around `HttpClient`: it is one `DelegatingHandler` **inside** it. `HttpClient` stays the outer shell
(its own `Timeout`, 100 s by default, runs over the whole call), and the request travels through the handler chain
that `IHttpClientFactory` builds:

```
HttpClient                               <- Timeout (100 s) covers the whole SendAsync
  └─ ResilienceHandler (DelegatingHandler, added by AddStandardResilienceHandler)
       rate limiter -> total timeout -> retry -> circuit breaker -> attempt timeout
       └─ other DelegatingHandlers (logging, telemetry)
            └─ SocketsHttpHandler        <- the real request on the network
```

The caller of `client.GetAsync(...)` does not know Polly is there. The pipeline does not touch `HttpClient.Timeout`; the two
timers are independent and the shorter wins (see the lessons).

Order, outside in: **(concurrency rate limiter, 1000 permits) → total timeout → retry → circuit breaker → attempt timeout →
HTTP call**. Our values (`Resilience:Http` in `appsettings.json`; env var `Resilience__Http__Retry__MaxRetryAttempts` etc.):

| | Library default | Ours | Why |
|---|---|---|---|
| Total timeout | 30 s | **5 s** | a person waits for the page |
| Attempt timeout | 10 s | **1.5 s** | a healthy API answers in tens of ms |
| Retries | 3, first pause 2 s | **2**, first pause 100 ms (exponential, jitter) | short pauses; retries only for safe methods (GET, HEAD, OPTIONS, TRACE) |
| Circuit breaker | 10 % failures, 100 calls | **50 %, 5 calls** in 30 s | opens within one page load on a small PoC |
| Break duration | 5 s | **15 s** | |

Library defaults suit busy service-to-service traffic; ours come from the waiting user and the measured time of a
healthy call, and are to be reviewed against p99 and Polly events after the first week on the server (stage 6a/6b).

**Time budget:** total ≥ attempts × attempt timeout + pauses: 3 × 1.5 s + ~0.3 s ≈ 4.8 s ≤ 5 s, so the last attempt is
not cut short by design (experiment 2b breaks the rule on purpose).

## The chaos switch

`PUT /chaos` on the API (on in every env; off by default elsewhere; no authentication, so it is secured in stage 6a).
Fields `failureRate` (0..1), `delayMs`, `statusCode` (default 503), `paths` (default `["/products"]`); a `PUT`
replaces everything, `DELETE` turns it off, `GET` shows it. Details: [development.md](development.md#run-the-api-locally).
In PowerShell use `curl.exe` (`Invoke-RestMethod` does not resolve `*.localhost`):

```powershell
$chaos = 'http://dev-api.localhost:8080/chaos'
'{"failureRate":0.3}' | curl.exe -s -X PUT $chaos -H "Content-Type: application/json" -d '@-'
curl.exe -s -X DELETE $chaos
```

After an experiment turn chaos off. The breaker stays open for 15 s after the last failure: wait before the next one,
or the first page of the next experiment is "unavailable" for the wrong reason.

Where to look: the page <http://dev.localhost:8080>; the trace id in the "unavailable" message opens
`http://localhost:18888/traces/detail/<id>` ([telemetry](environments.md#telemetry-traces-logs-metrics)); the Web's log
(`docker logs ee-dev-web-1`) has the Polly events. An injected failure has the span tag `chaos.injected` on the API's span.

## Experiments

### 1. A flaky API

```powershell
'{"failureRate":0.3}' | curl.exe -s -X PUT $chaos -H "Content-Type: application/json" -d '@-'
```

Reload the page many times. Measured: 60 loads, 59 show the products, 1 "unavailable" (a direct `GET /products`
fails 6 of 30 times). In the trace of a page that took a bit longer expect 2-3 `HTTP GET` spans under the Web's
request: the failed ones (503, `chaos.injected=failure` on the API side) and the one that succeeded. Retries hide a
flaky dependency, **until the breaker counts the failures**: with 30 % chaos the breaker can still open now and then
(ratio ≥ 50 % of ≥ 5 calls in the window), and the page is "unavailable" for up to 15 s.

### 2. A slow API

```powershell
'{"delayMs":3000}' | curl.exe -s -X PUT $chaos -H "Content-Type: application/json" -d '@-'
```

Measured: the first load takes **4.8 s** (3 attempts × 1.5 s + pauses), then "unavailable" with a trace id; the
next one 1.6 s (one more attempt, the breaker opens); then the pages fail in **5 ms**. Expect in the trace: every `HTTP GET`
span ends at about 1.5 s with a cancellation, while the API's own spans still run their 3 s (**a timeout does not
stop the server's work**).

### 2b. Total timeout below attempts × attempt timeout

Break the budget rule on the Web run from the IDE. Run the API in `Development` too (`dotnet run --project
src/EphemeralEnvs.Api`, `http://localhost:5136`) and send the chaos `PUT` **there**, not to `$chaos`:

```powershell
$env:Resilience__Http__TotalRequestTimeout__Timeout = '00:00:02'
dotnet run --project src/EphemeralEnvs.Web
'{"delayMs":3000}' | curl.exe -s -X PUT http://localhost:5136/chaos -H "Content-Type: application/json" -d '@-'
# open http://localhost:5080; afterwards:
curl.exe -s -X DELETE http://localhost:5136/chaos
Remove-Item Env:Resilience__Http__TotalRequestTimeout__Timeout
```

Measured: the page fails at **2.02 s**: the first attempt timed out at 1.5 s, the second was cut at 2 s by the total
timeout (`TimeoutRejectedException`). The third attempt would never start. Keep the rule, or the configuration
promises retries it cannot make.

### 3. The API is down

```powershell
docker stop ee-dev-api-1
```

Measured: **4.7 s**, 4.7 s, 1.6 s, then 4 ms. Why not instant: stopping a container removes its network alias, but
DNS needs 4-5 s to answer "no such host", so every attempt runs into the 1.5 s attempt timeout. A refused
connection or a Traefik 503 fails at once. After the breaker opens (3 failed pages), pages fail **without any HTTP
call** (no `HTTP GET` span: the log says `The circuit is now open and is not allowing calls`). `docker start ee-dev-api-1`:
after the 15 s break the next page is a probe (half-open); the API answered, the circuit closed (0.46 s, products back).

### 4. A POST under chaos

```powershell
'{"failureRate":1}' | curl.exe -s -X PUT $chaos -H "Content-Type: application/json" -d '@-'
```

Open <http://dev.localhost:8080/Home/Create>, submit a product. The form comes back with "API is unavailable right now.
(trace …)" in ~70 ms: **one attempt, no retries** (a POST is not retried, the product could have been created
twice). Expect a single `HTTP POST` span in the trace.

### 5. Layers multiply: `db-reset` and a real database outage

```powershell
./deploy/db-reset.ps1 -Env dev            # kills the API's pooled connections
curl.exe -s -o NUL -w "%{http_code} %{time_total}s`n" http://dev-api.localhost:8080/products
```

Measured: **200 in 0.5-0.65 s** (before R1: 500). Expect in the trace a failed Npgsql span (a closed connection) and a
successful one: EF retried at once (the first retry has no pause) inside the same request. The Web never noticed. The
same with the API in the IDE: the first request after `db-reset` no longer fails.

A real outage is different (`docker stop ee-platform-postgres-1`): the first page took **4.7 s** and the next ones
5-20 ms (breaker). Each Web attempt of 1.5 s contains EF's own retries, which the attempt timeout cuts, so on a real
outage EF's retries mostly add noise: they pay off only for short blips. Each layer retries as if it were alone;
together: Web attempts × EF retries (3 × 4 DB attempts here). That is the reason to keep the inner layer's total
**below** the outer layer's attempt timeout. Start the database again: `docker start ee-platform-postgres-1`.

EF's pause is exponential, `(2^n − 1)` s with jitter, **capped** by `Resilience:Db:MaxRetryDelay` (1 s): retry 1 at
once, retry 2 after ~1 s, retry 3 after 1 s. With the Web's 1.5 s attempt timeout retries 2 and 3 are cut when the
database is really down; shorten `MaxRetryDelay` or the count (`Resilience__Db__MaxRetryCount=1`, `0` = off) if that
bothers you. EF has no metrics: tune from traces (several Npgsql spans in one request) and from how often a request
needed more than one.

### 6. Two API replicas

```powershell
./deploy/deploy.ps1 -Env dev -ApiReplicas 2 -WebReplicas 2
'{"failureRate":1}' | curl.exe -s -X PUT $chaos -H "Content-Type: application/json" -d '@-'
1..10 | ForEach-Object { curl.exe -s $chaos }
```

Measured: `GET /chaos` answers `failureRate 1` five times and `0` five times: the `PUT` reached **one** replica (the
state is in memory per instance), and Traefik alternates. The pages: 20 of 20 show products, because the Web calls
the API by its network alias (Docker DNS), a retry usually lands on the healthy replica. Each Web replica has its
**own** breaker (state is per process). Turn chaos off on both: `DELETE` twice, or redeploy with `-ApiReplicas 1`.

## Lessons

- **One owner of time per call.** `HttpClient.Timeout` wraps the whole handler chain and the pipeline sits inside:
  the shorter wins. The outer one cancels the caller's token (`TaskCanceledException` with a `TimeoutException`
  inside, **not retried**); the pipeline's own total timeout gives `TimeoutRejectedException` after the retries. Above
  100 s the default `HttpClient.Timeout` caps `TotalRequestTimeout`. We had `Api__TimeoutSeconds` next to the pipeline
  and removed it. Pinned by `HttpClientTimeout_ShorterThanPipeline_CancelsWithoutRetry` and
  `PipelineTotalTimeout_ThrowsTimeoutRejected_AfterRetries`.
- **Budget per user action:** total ≥ attempts × attempt timeout + pauses (experiment 2b).
- **Library defaults are not yours** (table above): take them from the waiting user and measured p99; review after
  real traffic.
- **Idempotent is not safe to retry.** DELETE/PUT are idempotent by the HTTP spec, but a retry after a lost response
  gets 404/412 and side effects (audit, events) repeat; a timeout does not stop the server's work. We disable retries
  for all unsafe methods (`DisableForUnsafeHttpMethods`); enable them per endpoint, on purpose, and give POST an
  idempotency key first if it must be retried.
- **The breaker opens inside one page load** (2 calls × 3 attempts = 6 failures ≥ `MinimumThroughput` 5), so the
  caller must handle `BrokenCircuitException` and `TimeoutRejectedException` (`ApiFailures` in the Web), or the page is a
  500. Say what to show the user and add the trace id.
- **How the dependency fails sets how fast.** A stopped container takes 4-5 s to become "no such host"; connection
  refused and a Traefik 503 are immediate. The Web calls the API by network alias, **not through Traefik**, so
  Traefik's health-based rotation does not help it (the widget in the browser does go through Traefik).
- **Layers multiply** (experiment 5): give each layer its budget, the inner one smaller than the outer's attempt.
- **Jitter** keeps many callers from retrying in lockstep; **the breaker is per instance** (experiment 6).
- **Config traps:** binding a missing `Resilience:Http` section throws (`DbTool` has none, so the section is applied
  only when it exists); `RemoveAllResilienceHandlers` is experimental (`EXTEXP0001`, suppressed with a comment); the
  OTLP exporter gets its client from `IHttpClientFactory` only with `http/protobuf` (gRPC creates its own), so
  excluding telemetry's clients from the pipeline matters only there; the client names are internal to the OTel
  library (test `OtlpTraceExport_BypassesResiliencePipeline`).
- **A retried connection is not free to observe:** EF's retries are visible only as repeated spans, so a test or a
  dashboard that expects one failed DB span per request has to expect several.

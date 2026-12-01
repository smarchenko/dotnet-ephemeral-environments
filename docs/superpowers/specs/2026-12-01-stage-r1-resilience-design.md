# Stage R1: Resilience (retries, circuit breaker, controlled chaos)

Status: design, 2026-12-01. Parent: [branch deployment design](2026-11-11-branch-deployment-design.md), roadmap row R1
in `docs/STATUS.md`. Size: a project (new library, a chaos switch in the API, experiments and docs).

## 1. Intent

The user wants **hands-on experience with retries and a circuit breaker**: configure them, watch them under real
failures, and learn the nuances — what to watch for, what breaks, what to put into a design from the start. The
deliverable is working resilience in the app **plus a set of experiments and a "what to watch for" write-up**, each
experiment visible in the traces from O1.

## 2. Goals, non-goals, anti-goals

- **Goals:**
  - Every `HttpClient` (today: the Web's client to the API) gets the standard resilience pipeline: total timeout,
    retries with backoff and jitter **only for safe methods**, circuit breaker, attempt timeout; all values from
    configuration. Replaces `Api__TimeoutSeconds`.
  - Retries, timeouts and breaker state are visible in traces (one span per attempt), logs and metrics.
  - The Web keeps its promise from stage 0: the page always renders; an API failure, a timeout or an **open
    breaker** shows "API is unavailable right now. (trace …)", never an error page.
  - A **chaos switch in the API**, changed at runtime, to make the API flaky or slow on purpose.
  - EF Core retries transient database failures in the API (the connection killed by `db-reset`, a short restart).
  - Experiments documented step by step, with what the trace shows, and a list of design lessons.
- **Non-goals:** retries in the browser widget (it keeps failing fast with its message); a shared breaker across
  replicas; idempotency keys for POST (discussed in the lessons, not built); rate limiting / hedging; resilience
  for DbTool (it has a manual transaction, see 4.4).
- **Anti-goals:**
  - A POST that creates a product twice because it was retried.
  - Retries that make the page wait much longer than today (5 s) before it says "unavailable".
  - A chaos switch that can be on without anyone deciding so, or that exists in production.

## 3. Approaches (user picked)

Resilience pipeline:

| | What | Trade-off |
|---|---|---|
| **a (picked)** | `AddStandardResilienceHandler` for every `HttpClient` in ServiceDefaults, values from config | least code, what most projects use; its defaults are traps worth seeing (retries POST, 30 s total, breaker tuned for high traffic) and get fixed here |
| b | Own pipeline, strategy by strategy (`AddResilienceHandler`) | every knob and the effect of order explicit; more code, rarer in real projects |

Failures for experiments:

| | What | Trade-off |
|---|---|---|
| A | Docker only (`docker stop`/`pause`, stop Postgres) | no code, realistic, but no "fails 30 % of the time" |
| **B (picked)** | A + controlled chaos in the API | realistic flakiness where retries and the breaker matter; extra code that must be off by default |
| C | A + chaos strategies in the Web's client pipeline | less code, but synthetic: invisible in the API and its traces |

Chaos switch: **runtime endpoint** (picked) rather than start-up config, so modes change in seconds without a
redeploy.

## 4. Design

### 4.1 HTTP resilience (ServiceDefaults)

- `AddServiceDefaults()` calls `ConfigureHttpClientDefaults(h => h.AddStandardResilienceHandler())`, options bound
  from the configuration section `Resilience:Http` (the standard options' own shape, so every knob can be set by
  env var, e.g. `Resilience__Http__Retry__MaxRetryAttempts`).
- Retries **disabled for unsafe methods** (POST, PUT, PATCH, DELETE): `DisableForUnsafeHttpMethods()`.
- Defaults chosen for a page that waits synchronously, and they **obey the budget rule** of 4.5 (total ≥ attempts ×
  attempt timeout + backoff), so a third attempt is never cut short by design (Claude's call): total timeout **5 s**
  (as today), attempt timeout **1.5 s**, **2** retries, exponential backoff with jitter, base **100 ms**
  (3 × 1.5 s + ~0.3 s ≈ 4.8 s); circuit breaker: failure ratio 0.5, minimum throughput 5, sampling 30 s (≥ 2 ×
  attempt timeout, as the standard handler's validation requires), break 15 s. The builder keeps the standard
  handler's validation happy. Experiment 2 shows what happens when the rule is broken on purpose (total cut below
  the sum).
- **Telemetry's own HTTP clients are excluded** (Claude's call): the OTLP exporter gets its client from
  `IHttpClientFactory` (named clients like `OtlpTraceExporter`), so `ConfigureHttpClientDefaults` would give it a
  5 s budget and a breaker and add resilience noise about telemetry itself. Those clients get no resilience handler;
  a test pins it.
- The pipeline order (fixed by the standard handler) is documented: total timeout → retry → circuit breaker →
  attempt timeout → HTTP.
- `Api:TimeoutSeconds` and `HttpClient.Timeout` handling are removed from the Web; old branches' compose files that
  still set `Api__TimeoutSeconds` keep working (the value is ignored).
- Metrics: Polly's meter added to the metrics in ServiceDefaults; resilience events (retry, breaker opened/closed)
  appear in logs.

### 4.2 The Web copes with every resilience outcome

The Web today catches `HttpRequestException` and `TaskCanceledException`. The pipeline adds other exceptions (a
rejected attempt or total timeout, a broken circuit). All of them must lead to the same "unavailable" message with
the trace id and a warning log; a request aborted by the user still propagates. Stats keep their own message.

### 4.3 Chaos switch (API)

- Exists only when `Chaos:Enabled=true`. Default `false` in `appsettings.json` (production has no endpoint);
  `true` in `appsettings.Development.json` and in `deploy/env/compose.yml`, i.e. in **every env** (user decision:
  all envs are local today; the endpoint has no auth, so turning it off or protecting it on the server is added to
  stage 6a's "secure the platform's local-only parts").
- Endpoint `/chaos`: `GET` current settings, `PUT` new settings, `DELETE` off. Settings: `failureRate` (0..1),
  `delayMs` (added before handling), `statusCode` (default 503), `paths` (path prefixes the chaos applies to;
  default `["/products"]`). `/chaos` itself and `/health/*` are never affected.
- Implemented as middleware early in the pipeline; an injected failure or delay is marked on the request's span
  (e.g. tag `chaos.injected`) and logged, so a trace says the failure was made on purpose.
- State is in memory **per instance**: with `-ApiReplicas 2` a `PUT` reaches one replica (documented as one of the
  nuances). Off after a restart.
- Hidden from nothing: it shows in Swagger when enabled. Not a feature flag (flags are temporary; this is a
  permanent dev/QA tool, like `Swagger__Enabled`).

### 4.4 EF Core retries (API)

- `AppDbContext` and `ReadDbContext` in the API use Npgsql's retrying execution strategy (`EnableRetryOnFailure`)
  with a small retry count and delay, so a killed pooled connection (`db-reset`, `57P01`) or a short database
  restart is retried. The builder verifies which Postgres errors count as transient and that the `db-reset`
  case is among them.
- DbTool is not changed: its seed uses a manual transaction with an advisory lock, which the retrying strategy
  does not allow without restructuring; documented as a nuance.

### 4.5 Experiments and lessons (docs)

`docs/environments.md` (or a new `docs/resilience.md` if it grows; builder's call) gets a walkthrough per experiment,
each with the command, what the page does and what the trace shows:

1. Flaky API (`failureRate 0.3`): most page loads succeed; traces with 1–3 attempts.
2. Slow API (`delayMs` > attempt timeout): attempt timeouts, retries, then "unavailable" at the total timeout.
3. API down (`docker stop`): breaker opens after a few failures, then the page fails **instantly** without an HTTP
   attempt; after the break a probe (half-open), recovery when the API is back.
4. POST under chaos: not retried; the form shows the message with the trace id.
5. Layers multiply: `db-reset` with the API in the IDE now recovers inside the request (EF retry); the cost of
   stacking Web retries × EF retries on a real outage.
6. Two API replicas: chaos on one replica only; each Web replica has its own breaker.

Lessons (what to design in from the start): idempotency (keys for POST if it must be retried), a time budget per
user action (total ≥ attempts × attempt timeout + backoff), retries per layer and their multiplication, jitter,
breaker per instance, interplay with health checks (Traefik takes an unhealthy API out of rotation and answers 503
itself), exception types the caller must handle, and what to show the user.

## 5. Constraints

- Never commit (CLAUDE.md); small tasks, each stops for the user's review; docs and `docs/STATUS.md` after every
  task; decisions that hold go to `docs/decisions.md`.
- Build: `TreatWarningsAsErrors`, central package versions, NuGet audit, `dotnet format` clean, `dotnet test` and
  Pester green; architecture tests hold (ServiceDefaults depends on nothing of ours).
- Env contract changes only by adding (removing `Api__TimeoutSeconds` from the env file is safe: old images read it,
  new images ignore it).

## 6. Left to the builder

- Exact package (`Microsoft.Extensions.Http.Resilience`) version, option names, exact defaults within 4.1's budget.
- How the chaos settings are validated and returned; middleware placement details.
- EF retry count and delay.
- Test approach: Web tests through the existing stub handler (retry on a GET 503, no retry on POST, open breaker
  and timeouts still render the page); API tests for the chaos endpoint (absent when disabled, PUT/GET/DELETE,
  path filter, 100 % rate).
- Task order, as long as each task leaves a working setup.

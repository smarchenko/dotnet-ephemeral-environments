# Stage R1: Resilience — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Retries, timeouts and a circuit breaker for HTTP calls and EF Core, a runtime chaos switch in the API, and documented experiments that show their nuances in the O1 traces.

**Architecture:** `AddServiceDefaults()` puts the standard resilience handler (Microsoft.Extensions.Http.Resilience / Polly v8) on every `HttpClient` except the OTLP exporters', configured from `Resilience:Http`, retries only for safe methods. The Web turns every pipeline outcome into its "unavailable" message. The API gets a `/chaos` endpoint (only when `Chaos:Enabled`) and a middleware that injects failures/delays; EF Core in the API retries transient Npgsql failures.

**Tech Stack:** .NET 10, Microsoft.Extensions.Http.Resilience (Polly v8), EF Core + Npgsql retrying execution strategy, OpenTelemetry (O1), xUnit + Testcontainers, PowerShell docs walkthroughs.

**Spec:** `docs/superpowers/specs/2026-12-01-stage-r1-resilience-design.md`

## Global Constraints

- **Never commit** (CLAUDE.md): every task ends with "Stop and report" (what was added, how it works; the test guide only after the user's review, in Ukrainian). The user commits, then says to continue. `docs/STATUS.md` after every task (short); decisions that hold -> `docs/decisions.md`.
- Config section `Resilience:Http` binds `HttpStandardResilienceOptions` as-is (env vars like `Resilience__Http__Retry__MaxRetryAttempts`).
- Defaults, verbatim: total timeout **5 s**, attempt timeout **1.5 s**, **2** retries, exponential backoff with jitter, base delay **100 ms**; circuit breaker failure ratio **0.5**, minimum throughput **5**, sampling **30 s**, break **15 s**. Retries **disabled for unsafe methods** (`DisableForUnsafeHttpMethods()`).
- OTLP exporter clients get **no** resilience handler.
- `Api:TimeoutSeconds` removed (options, validation, appsettings, compose, docs); old env files that still set it are harmless.
- Chaos: endpoint `/chaos` (`GET`, `PUT`, `DELETE`) exists only when `Chaos:Enabled=true`; default `false` in `appsettings.json`; `true` in Api `appsettings.Development.json` and `deploy/env/compose.yml`. Settings `failureRate` (0..1), `delayMs` (0..60000), `statusCode` (400..599, default 503), `paths` (prefixes starting with `/`, default `["/products"]`). Never affects `/chaos` or `/health`. Span tag `chaos.injected` = `failure` | `delay`. State per instance, in memory.
- The Web's page always renders: any API failure, timeout or open breaker -> "API is unavailable right now. (trace <id>)" (stats: their own message); a user-aborted request still propagates.
- EF retry only in the API (`AddApplication`); DbTool unchanged.
- Build: `TreatWarningsAsErrors`, central versions (pick the newest `Microsoft.Extensions.Http.Resilience` whose dependencies stay on the 10.0.x line: no MSB3277/NU warnings), NuGet audit, `dotnet format --verify-no-changes`, `dotnet test`, Pester green; architecture tests hold. When the user's IDE locks `bin`, build/test with `--artifacts-path .superpowers/sdd/<plan>/artifacts`.

## Review Focus

1. Database down -> `/health/ready` must still answer **503 within ~3 s** (Traefik probes every 5 s); an EF retry wrapped around the health check would make it slow or flap. Pinned: test in Task 4.
2. Chaos responses must carry **CORS headers** (middleware after `UseCors`), otherwise the widget sees a CORS error instead of the injected 503. Pinned: test in Task 3.
3. Breaker open -> the Web renders the page instantly with the message and **does not call** the API. Pinned: test in Task 2.
4. EF retry changes O1's `DbDown` trace (several failed attempts, each with its exception) and makes NoDb tests slower; existing tests must be adapted, not deleted. Pinned: Task 4 step.
5. `PUT /chaos` with nonsense (`failureRate 2`, `paths ["products"]`, `statusCode 200`) -> 400 with field errors, chaos unchanged. Pinned: test in Task 3.

---

### Task 1: Standard resilience handler in ServiceDefaults

**Files:**
- Modify: `Directory.Packages.props`, `src/EphemeralEnvs.ServiceDefaults/EphemeralEnvs.ServiceDefaults.csproj`, `src/EphemeralEnvs.ServiceDefaults/ServiceDefaultsExtensions.cs`, Api and Web `appsettings.json` (section `Resilience:Http` with the defaults above)
- Test: `tests/EphemeralEnvs.Web.Tests/ResilienceTests.cs` (new)

**Interfaces:**
- Produces: `ServiceDefaultsExtensions.ResilienceSectionName = "Resilience:Http"`; every factory-made `HttpClient` has the pipeline; metrics include the Polly meter (`Polly`).

- [ ] **Step 1: Failing tests** (through `WebFactory`'s DI: `factory.Services.GetRequiredService<IHttpClientFactory>()`, named clients whose primary handler is a counting stub returning 503, added with `services.AddHttpClient(name).ConfigurePrimaryHttpMessageHandler(...)` in the factory's `ConfigureTestServices`):
  - `Get_503_IsRetried_TwoTimes` -> stub called **3** times.
  - `Post_503_IsNotRetried` -> stub called **1** time.
  - `OtlpExporterClients_HaveNoResilience` (Theory over the OTLP exporter client names, read from the exporter's source/package, e.g. `OtlpTraceExporter`) -> GET 503 called **1** time.
  - `RetryCount_ComesFromConfig` -> setting `Resilience:Http:Retry:MaxRetryAttempts = 1` -> **2** calls.
- [ ] **Step 2: Run** `dotnet test tests/EphemeralEnvs.Web.Tests --filter ResilienceTests`. Expected: FAIL (1 call everywhere / constant missing).
- [ ] **Step 3: Implement** in `AddServiceDefaults()`: `ConfigureHttpClientDefaults(h => h.AddStandardResilienceHandler().Configure(section).Configure(o => o.Retry.DisableForUnsafeHttpMethods()))` (or equivalent), the OTLP clients' handlers removed (`RemoveAllResilienceHandlers()` on those names), `AddMeter("Polly")`. Defaults in both `appsettings.json` files (Global Constraints values).
- [ ] **Step 4: Run** `dotnet test`, `dotnet format --verify-no-changes`. Expected: PASS, clean.
- [ ] **Step 5: STATUS, stop and report.**

### Task 2: The Web copes with every pipeline outcome; `Api:TimeoutSeconds` removed

**Files:**
- Create: `src/EphemeralEnvs.Web/Services/ApiFailures.cs`
- Modify: `src/EphemeralEnvs.Web/Controllers/HomeController.cs` (three catch filters), `src/EphemeralEnvs.Web/Options/ApiOptions.cs`, `src/EphemeralEnvs.Web/Program.cs` (timeout, validation text), `src/EphemeralEnvs.Web/appsettings.json`, `deploy/env/compose.yml` (drop `Api__TimeoutSeconds`)
- Test: `tests/EphemeralEnvs.Web.Tests/ResilienceTests.cs` (page cases), existing tests that reference `TimeoutSeconds`

**Interfaces:**
- Produces: `public static class ApiFailures { public static bool IsApiFailure(Exception exception, CancellationToken requestAborted); }` -> true for `HttpRequestException`, `TaskCanceledException`/`OperationCanceledException` when `requestAborted` is not cancelled, Polly `TimeoutRejectedException`, `BrokenCircuitException` (incl. `IsolatedCircuitException`); also `JsonException` stays handled where it is today (stats).

- [ ] **Step 1: Failing tests** (page level, `WebFactory` with settings that shrink time: attempt timeout `00:00:00.2`, total `00:00:01`, breaker sampling `00:00:02`, minimum throughput `2`, break `00:00:30`):
  - `Index_ApiHangs_ShowsUnavailable_WithinTotalTimeout` (stub delays 5 s) -> 200, contains `ApiUnavailableMessage`, elapsed < 3 s.
  - `Index_BreakerOpen_ShowsUnavailable_WithoutCallingApi` (stub 503): load `/` until the stub count stops growing, then one more load -> 200 with the message and **no new stub call**.
  - `Create_Post_ApiHangs_ShowsUnavailable` -> form with the message.
  - `Stats_Timeout_ShowsStatsUnavailable` (flag on, stats stub hangs, products OK) -> products listed + stats message.
- [ ] **Step 2: Run** the Web tests. Expected: the new tests FAIL (500 / exceptions escape).
- [ ] **Step 3: Implement** `ApiFailures.IsApiFailure`, use it in the three catch filters; remove `TimeoutSeconds` (options, `IsValid`, validation message, `http.Timeout` line, appsettings, compose) and update the doc comments.
- [ ] **Step 4: Run** `dotnet test`, format. Expected: PASS, clean.
- [ ] **Step 5: Check:** `./deploy/deploy.ps1 -Env dev`; `docker stop ee-dev-api-1`; reload <http://dev.localhost:8080> 5+ times -> first loads take ~seconds, later loads are instant (breaker open), all with the message; dashboard: early traces show 3 HTTP attempts, later ones none; `docker start ee-dev-api-1`, after the break the page recovers.
- [ ] **Step 6: STATUS, stop and report.**

### Task 3: Chaos switch in the API

**Files:**
- Create: `src/EphemeralEnvs.Api/Chaos/ChaosSettings.cs`, `ChaosState.cs`, `ChaosMiddleware.cs`, `ChaosEndpoints.cs` (minimal API, `MapChaos()`), `ChaosOptions.cs` (`Chaos:Enabled`)
- Modify: `src/EphemeralEnvs.Api/Program.cs` (register when enabled; middleware right after `UseCors`), Api `appsettings.json` (`"Chaos": { "Enabled": false }`), `appsettings.Development.json` (`true`), `deploy/env/compose.yml` (`Chaos__Enabled: "true"` for `api`)
- Test: `tests/EphemeralEnvs.Api.Tests/ChaosTests.cs` (new; no DB needed for most: NoDb string; `/products` cases use `failureRate 1`)

**Interfaces:**
- Produces: `public sealed record ChaosSettings(double FailureRate, int DelayMs, int StatusCode, string[] Paths)` (JSON camelCase, defaults `0, 0, 503, ["/products"]`); `GET /chaos` -> current settings (all zero = off); `PUT /chaos` -> 200 + settings, 400 ValidationProblem on invalid input; `DELETE /chaos` -> 204 (off).

- [ ] **Step 1: Failing tests:**
  - `Chaos_Disabled_EndpointIs404` (default config).
  - `Chaos_Put_Then_Get_ReturnsSettings`; `Chaos_Delete_TurnsItOff` (after a `failureRate 1` PUT, `/products` works again -> not the injected status).
  - `Chaos_FailureRate1_ProductsReturnInjectedStatus` (`statusCode 503`) and the response has `Access-Control-Allow-Origin` for `http://localhost:5080` (Review Focus 2).
  - `Chaos_DoesNotTouchHealthOrOtherPaths` (`paths ["/products"]`, rate 1 -> `/health/live` 200, `/features` 200).
  - `Chaos_Delay_IsApplied` (`delayMs 300` -> elapsed ≥ 300 ms).
  - `Chaos_InvalidSettings_400_AndUnchanged` (Theory: `failureRate 2`, `paths ["products"]`, `statusCode 200`) (Review Focus 5).
  - `Chaos_InjectedFailure_IsTaggedOnSpan` (in-memory exporter + own `traceparent`, as in `TracingTests`) -> server span tag `chaos.injected = failure`.
- [ ] **Step 2: Run** `dotnet test tests/EphemeralEnvs.Api.Tests --filter ChaosTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** Middleware: skip `/chaos` and `/health`; when a path prefix matches: delay first (if any), then with probability `failureRate` (`Random.Shared`) write ProblemDetails with `statusCode` and title `Chaos: injected failure`; tag the span, log a warning. `ChaosState` holds the current settings (thread-safe swap).
- [ ] **Step 4: Run** `dotnet test`, format. Expected: PASS, clean; architecture tests unchanged.
- [ ] **Step 5: Check:** deploy `dev`; `curl.exe -X PUT http://dev-api.localhost:8080/chaos -H "Content-Type: application/json" -d '{"failureRate":0.3}'`; reload the Web a few times -> mostly OK; dashboard shows traces with 1-3 attempts and `chaos.injected`; `DELETE`.
- [ ] **Step 6: STATUS, stop and report.**

### Task 4: EF Core retries in the API

**Files:**
- Modify: `src/EphemeralEnvs.Application/DependencyInjection.cs` (both contexts), `src/EphemeralEnvs.Application/HealthChecksBuilderExtensions.cs` only if Review Focus 1 needs it, `tests/EphemeralEnvs.Api.Tests/TracingTests.cs` (DbDown expectations)
- Test: `tests/EphemeralEnvs.Api.Tests/DbRetryTests.cs` (new, PostgresFixture)

**Interfaces:**
- Produces: `EnableRetryOnFailure(maxRetryCount: 3, maxRetryDelay: 1 s)` on `AppDbContext` and `ReadDbContext` (values may be tuned, keep the total under the Web's 1.5 s attempt timeout where possible and say so in docs).

- [ ] **Step 1: Failing tests:**
  - `Products_AfterServerKilledPooledConnections_Succeed`: `GET /products` (warms the pool), then from a separate superuser connection `SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '<db>' AND pid <> pg_backend_pid()`, then `GET /products` -> **200** (today: 500, the `db-reset` case).
  - `HealthReady_DbDown_Answers503Quickly` (NoDb string with `Timeout=1`) -> 503 within 3 s (Review Focus 1).
- [ ] **Step 2: Run.** Expected: the first FAILS (500); note whether the second passes before the change (it should) and fails after it.
- [ ] **Step 3: Implement** retries on both contexts. If the health test then fails, give the health check its own non-retrying context options (e.g. a dedicated `DbContextOptions` or a plain `NpgsqlConnection` open) and keep the test green.
- [ ] **Step 4: Adapt** `TracingTests.DbDown_*`: the failed DB attempts (more than one) each carry an exception under the error server span; keep the test meaningful.
- [ ] **Step 5: Run** `dotnet test`, format. Expected: PASS, clean.
- [ ] **Step 6: Check:** API from the IDE + `./deploy/db-reset.ps1 -Env dev` -> the next request 200 (no 500); dashboard shows the retried command.
- [ ] **Step 7: STATUS, stop and report.**

### Task 5: Experiments and lessons (docs)

**Files:**
- Create: `docs/resilience.md` (experiments + lessons; linked from README docs table and `CLAUDE.md` docs list)
- Modify: `docs/development.md` (Web config table without `Api__TimeoutSeconds`, `Resilience__Http__*`, `Chaos__Enabled`, EF retry note), `docs/environments.md` (env compose: chaos on, link), `docs/architecture.md` (ServiceDefaults row, Api `Chaos/` row), `docs/decisions.md`, parent spec R1 row -> **Done**, `docs/STATUS.md`

- [ ] **Step 1: Write** `docs/resilience.md`: the pipeline and its order, the defaults and the time budget, how to use `/chaos`; experiments 1-6 from spec 4.5, each: commands, what the page does, what the trace shows; plus experiment 2b (total timeout below attempts × attempt timeout -> the last attempt is cut); lessons list from spec 4.5.
  Lessons found while building (add to the list; each is pinned by a test or was measured):
  - **Nested timeouts:** `HttpClient.Timeout` wraps the whole handler chain, the pipeline sits inside. The shorter wins; the outer one cancels the caller's token (`TaskCanceledException` with a `TimeoutException` inside, **not retried**), the pipeline's own gives `TimeoutRejectedException` after retries. Above 100 s the default `HttpClient.Timeout` caps `TotalRequestTimeout`. One owner of time per call (we had `Api__TimeoutSeconds` and the pipeline). Pinned: `ResilienceTests.HttpClientTimeout_ShorterThanPipeline_CancelsWithoutRetry`, `PipelineTotalTimeout_ThrowsTimeoutRejected_AfterRetries`.
  - **Defaults table** (library default -> ours -> why): total 30 s -> 5 s, attempt 10 s -> 1.5 s, 3 retries from 2 s -> 2 from 100 ms, breaker 10 % / 100 calls -> 50 % / 5, open 5 s -> 15 s. Library defaults are for busy service-to-service traffic; values come from the waiting user and measured p99, review them after the first week on Hetzner (STATUS 6a/6b).
  - **Idempotent is not safe to retry:** DELETE/PUT are idempotent by the HTTP spec, but a retry after a lost response gets 404/412 and side effects (audit, events) repeat; the attempt timeout does not stop the server's work. We disable retries for all unsafe methods (`DisableForUnsafeHttpMethods`); enable per endpoint on purpose.
  - **The breaker opens inside one page load** (2 calls x 3 attempts = 6 failures >= `MinimumThroughput` 5): the caller must handle `BrokenCircuitException`/`TimeoutRejectedException` (our `ApiFailures`), or the page is a 500.
  - **How the dependency fails sets how fast:** `docker stop` of the API removes its network alias, so DNS takes 4-5 s to say NXDOMAIN and every attempt runs into the 1.5 s attempt timeout; a Traefik 503 or connection refused fails at once. The Web calls the API by network alias, **not through Traefik**.
  - **Layers multiply:** Web 3 attempts x EF retries; budgets per layer.
  - **Config traps:** binding a missing `Resilience:Http` section throws (DbTool has none); `RemoveAllResilienceHandlers` is experimental; the OTLP exporter uses `IHttpClientFactory` only with `http/protobuf` (gRPC creates its own client), so excluding its clients matters only there; the client names are internal to the library (test `OtlpTraceExport_BypassesResiliencePipeline`).
- [ ] **Step 2: Verify:** run every experiment exactly as written on env `dev` (and the IDE for 5); every relative link/anchor resolves; `grep -rn "TimeoutSeconds" src deploy docs README.md` -> only history.
- [ ] **Step 3: Stop and report.** Then the final whole-stage review.

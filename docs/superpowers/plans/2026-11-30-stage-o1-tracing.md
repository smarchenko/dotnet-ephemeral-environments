# Stage O1: Tracing — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Open one failed request in a dashboard and see its whole path (Web -> API -> Postgres), the failing step and the exception; the trace id is shown next to every "unavailable" message.

**Architecture:** A standalone Aspire Dashboard runs in the platform (network name `otel`, OTLP gRPC 4317). `AddServiceDefaults()` adds OpenTelemetry tracing, logs and metrics to Api, Web and DbTool and exports OTLP only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set (env compose: `http://otel:4317`; IDE launch profiles: `http://localhost:4317`). The widget sends a fresh `traceparent` per API call; Web and widget append `(trace <id>)` to their error messages.

**Tech Stack:** .NET 10, OpenTelemetry .NET (Extensions.Hosting, OTLP exporter, ASP.NET Core / HttpClient / Runtime instrumentation, InMemory exporter for tests), Npgsql's built-in `ActivitySource`/`Meter` "Npgsql", Aspire Dashboard image, Docker Compose, PowerShell 7.2 + Pester, vanilla JS.

**Spec:** `docs/superpowers/specs/2026-11-30-stage-o1-tracing-design.md`

## Global Constraints

- **Never commit** (CLAUDE.md): every task ends with "Stop and report" (what was added, how it works; the test guide only after the user's review, in Ukrainian). The user commits, then says to continue. `docs/STATUS.md` after every task.
- Contract name, verbatim: OTLP gRPC at `http://otel:4317` on network `ee-platform`. Env contract changes only by adding.
- Host ports on `127.0.0.1` only: dashboard UI `18888` (`EE_OTEL_DASHBOARD_PORT`), OTLP gRPC `4317` (`EE_OTLP_PORT`). Dashboard without login, local only.
- Export only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set and not blank; the providers (tracing, logs, metrics) are always registered, so `Activity.Current` exists in every request (tests included).
- Resource: `service.name` = `builder.Environment.ApplicationName` (`EphemeralEnvs.Api`, `EphemeralEnvs.Web`, `EphemeralEnvs.DbTool`); `deployment.environment.name` = `App:EnvironmentName` (current semantic-convention name; the spec's `deployment.environment` is the deprecated spelling).
- Requests to `/health/*` are not traced.
- Npgsql via `AddSource("Npgsql")` / `AddMeter("Npgsql")`, not the `Npgsql.OpenTelemetry` package (keeps Npgsql out of the Web's dependencies).
- Error text format, verbatim: `<message> (trace <32 lowercase hex>)`; no suffix when there is no trace id (no Activity or all-zero id).
- Widget: a new trace id per API call, made with `crypto.getRandomValues` (works on `http://` origins, unlike `crypto.randomUUID`); `traceparent` = `00-<32 hex>-<16 hex>-01`.
- Out of scope: HTTP/EF resilience, browser spans, Collector, `Api__TimeoutSeconds` unchanged.
- Build: `TreatWarningsAsErrors`, central versions in `Directory.Packages.props` (latest stable OpenTelemetry packages, one version line for the core packages), NuGet audit clean, `dotnet format --verify-no-changes`, `dotnet test`, Pester green; architecture tests unchanged and green. Scripts ASCII-only, logic in the module.

## Review Focus

1. Dashboard not running (IDE F5 without the platform, or platform down) -> the apps answer normally and the console log is not flooded with export errors. Pinned: manual step in Task 2.
2. An env deployed from a commit before O1 (its `deploy/env/compose.yml` has no `OTEL_*`) -> deploys and runs, just no telemetry. Pinned: manual step in Task 1.
3. A request without an Activity (or an all-zero trace id) -> the message has no `(trace …)` suffix, never zeros. Pinned: unit tests in Task 3.
4. The widget on `http://dev.localhost:8080` (insecure origin) -> `traceparent` is generated and sent; CORS preflight accepts it. Pinned: manual browser step in Task 4.
5. DbTool is short-lived -> its seed spans reach the dashboard before the process exits (the host must start/stop the telemetry providers). Pinned: manual step in Task 2.

---

### Task 1: Aspire Dashboard in the platform

**Files:**
- Modify: `deploy/platform/compose.yml` (service + header comment), `deploy/platform.ps1` (print UI URL), `deploy/lib/EphemeralEnvs.Deploy.psm1` (deploy summary line `Telemetry  http://localhost:<port>`)

**Interfaces:**
- Produces: on `ee-platform`, OTLP gRPC at `otel:4317`; host `127.0.0.1:${EE_OTLP_PORT:-4317}` -> OTLP gRPC, `127.0.0.1:${EE_OTEL_DASHBOARD_PORT:-18888}` -> UI.

- [ ] **Step 1: Add the service** `otel` (image `mcr.microsoft.com/dotnet/aspire-dashboard:<pinned exact version>`): anonymous UI, OTLP gRPC listening on container port 4317, network alias `otel`, ports as above, `restart: unless-stopped`. Header comment lists the two new ports.
- [ ] **Step 2: Print** the UI URL in `platform.ps1 up` output and in the deploy summary (after `Dashboard`).
- [ ] **Step 3: Run** Pester. Expected: 62/62 (no logic change), module ASCII-only.
- [ ] **Step 4: Check in Docker:** `./deploy/platform.ps1 down`, then `up` -> `otel` running; <http://localhost:18888> opens without login (no data yet); `docker exec ee-platform-traefik-1 wget -qO- http://otel:18888` or an equivalent shows `otel` resolves on the network. `./deploy/deploy.ps1 -Env dev` -> summary shows Telemetry. Review Focus 2: `git switch --detach fb77f36`, `./deploy/deploy.ps1 -Env o1-old`, page loads; `git switch -`, `./deploy/destroy.ps1 -Env o1-old`.
- [ ] **Step 5: STATUS, stop and report.**

### Task 2: OpenTelemetry in ServiceDefaults; endpoint for envs and the IDE

**Files:**
- Modify: `Directory.Packages.props`, `src/EphemeralEnvs.ServiceDefaults/EphemeralEnvs.ServiceDefaults.csproj`, `src/EphemeralEnvs.ServiceDefaults/ServiceDefaultsExtensions.cs`, `deploy/env/compose.yml` (`OTEL_EXPORTER_OTLP_ENDPOINT: http://otel:4317` for `api`, `web`, `seed`), `src/EphemeralEnvs.Api/Properties/launchSettings.json`, `src/EphemeralEnvs.Web/Properties/launchSettings.json` (`OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4317`), `src/EphemeralEnvs.DbTool/DbToolCli.cs` only if Review Focus 5 needs the host started/stopped
- Test: `tests/EphemeralEnvs.Api.Tests/TracingTests.cs` (new; `OpenTelemetry.Exporter.InMemory` added to the test project)

**Interfaces:**
- Produces: `ServiceDefaultsExtensions.OtlpEndpointKey = "OTEL_EXPORTER_OTLP_ENDPOINT"`; `public static bool IsOtlpExportEnabled(IConfiguration configuration)` (true when the key is set and not blank); tracer/logger/meter providers registered by `AddServiceDefaults()`.

- [ ] **Step 1: Failing tests** in `TracingTests` (spans captured by `services.ConfigureOpenTelemetryTracerProvider(b => b.AddInMemoryExporter(list))` via `ApiFactory`'s `configureServices`; force-flush the provider before asserting):
  - `ProductsRequest_HasDbSpanUnderServerSpan` (PostgresFixture): `GET /products` -> a server span `GET /products` and a span from source `Npgsql` with the same `TraceId` whose parent chain reaches the server span.
  - `DbDown_ServerSpanIsError_WithException` (NoDb string as in `FeaturesTests`): `GET /products` -> 500; the server span has `Status == ActivityStatusCode.Error` and an `exception` event.
  - `HealthProbes_AreNotTraced`: `GET /health/live` -> no server span for `/health/live`.
  - `Spans_CarryServiceAndEnvironment`: extra setting `App:EnvironmentName = "o1-test"` -> resource `service.name = EphemeralEnvs.Api`, `deployment.environment.name = o1-test`.
  - `IsOtlpExportEnabled_OnlyWithEndpoint` (Theory: `null`, `""`, `" "` -> false; `http://localhost:4317` -> true).
- [ ] **Step 2: Run** `dotnet test tests/EphemeralEnvs.Api.Tests --filter TracingTests`. Expected: FAIL (no spans / method missing).
- [ ] **Step 3: Implement** in `AddServiceDefaults()`: `AddOpenTelemetry()` with resource (Global Constraints), tracing (ASP.NET Core with `/health` filter and exception recording, HttpClient, `Npgsql`), metrics (ASP.NET Core, HttpClient, runtime, `Npgsql`), `builder.Logging.AddOpenTelemetry` (scopes + formatted message) next to the JSON console; `UseOtlpExporter()` only if `IsOtlpExportEnabled`. Update the class's doc comment and the csproj comment.
- [ ] **Step 4: Run** `dotnet test` (all), `dotnet format --verify-no-changes`, `LoggingTests` unchanged. Expected: PASS, clean, test count +8.
- [ ] **Step 5: Check:** `./deploy/deploy.ps1 -Env dev`; load <http://dev.localhost:8080> -> dashboard shows a trace `EphemeralEnvs.Web` -> `EphemeralEnvs.Api` -> Npgsql with SQL, resource `deployment.environment.name = dev`, logs of that trace visible; seed run appears (`EphemeralEnvs.DbTool`, Review Focus 5; if absent, start/stop the host around the run and re-check). F5-equivalent host run (`dotnet run` with the launch profile) -> traces with `local`. Review Focus 1: `docker stop` only the `otel` container (`platform.ps1 down` would stop Postgres too), use the IDE apps and the env for a minute -> pages work, console shows no export error spam; `docker start` it.
- [ ] **Step 6: STATUS, stop and report.**

### Task 3: Trace id next to the Web's error messages

**Files:**
- Create: `src/EphemeralEnvs.Web/Infrastructure/TraceText.cs`
- Modify: `src/EphemeralEnvs.Web/Controllers/HomeController.cs` (Index error, Create error, stats "unavailable" message)
- Test: `tests/EphemeralEnvs.Web.Tests/TraceTextTests.cs`, `tests/EphemeralEnvs.Web.Tests/FeatureFlagPageTests.cs` / `CreateProductFormTests.cs` (one case each)

**Interfaces:**
- Produces: `public static class TraceText { public static string WithTraceId(string message, Activity? activity); }` -> `"<message> (trace <activity.TraceId hex>)"`, or `message` when `activity` is null or its trace id is all zeros.

- [ ] **Step 1: Failing tests:**
  - `TraceTextTests`: activity with trace id `4bf92f3577b34da6a3ce929d0e0e4736` -> `"API is unavailable right now. (trace 4bf92f3577b34da6a3ce929d0e0e4736)"`; `null` -> message unchanged; default (zero) trace id -> unchanged.
  - Page: request `/` with header `traceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01` and `StubApiHandler.Unreachable()` -> HTML contains `API is unavailable right now. (trace 4bf92f3577b34da6a3ce929d0e0e4736)`. Same for POST `/Home/Create` (form test) and the stats "unavailable" panel (500 from the stats stub).
- [ ] **Step 2: Run** `dotnet test tests/EphemeralEnvs.Web.Tests`. Expected: the new tests FAIL, the rest pass.
- [ ] **Step 3: Implement** `TraceText.WithTraceId` and use it with `Activity.Current` where the three messages are set. "Statistics are not available (feature off in the API)." (404) is a state, not a failure: no suffix.
- [ ] **Step 4: Run** `dotnet test`, `dotnet format --verify-no-changes`. Expected: PASS, clean (existing `Contains(message)` assertions still hold).
- [ ] **Step 5: Check:** `deploy.ps1 -Env dev`; `docker stop` the env's api container (`ee-dev-api-1`), load <http://dev.localhost:8080> -> message with a trace id; paste it into the dashboard search -> trace Web -> failed HttpClient span with the exception; `docker start ee-dev-api-1`.
- [ ] **Step 6: STATUS, stop and report.**

### Task 4: Widget sends `traceparent` and shows the trace id

**Files:**
- Modify: `src/EphemeralEnvs.Web/wwwroot/js/widget.js`

**Interfaces:**
- Produces (inside the widget): `newTrace()` -> `{ traceId, header }`; every `fetch` to the API sends `traceparent: header`; `showError` for the two "API is unavailable" cases and the stats "unavailable" text append `(trace <traceId>)` of the failed call.

- [ ] **Step 1: Implement** with `crypto.getRandomValues` (16 bytes trace id, 8 bytes span id, lowercase hex, retry if all zero). No test framework for JS (unchanged decision): checked by hand.
- [ ] **Step 2: Run** `dotnet test tests/EphemeralEnvs.Web.Tests`, `dotnet format --verify-no-changes`. Expected: PASS (static file only).
- [ ] **Step 3: Check in the browser** (Review Focus 4), `deploy.ps1 -Env dev`, <http://dev.localhost:8080/Home/Widget>: DevTools -> each API request has `traceparent`, preflight OK; add a product -> dashboard shows an `EphemeralEnvs.Api` trace with that trace id (parent span missing, expected) and the INSERT; `docker stop ee-dev-api-1`, add a product -> "API is unavailable (trace …)"; `docker start ee-dev-api-1`. Also from the IDE (Web 5080 + API 5136).
- [ ] **Step 4: STATUS, stop and report.**

### Task 5: Docs

**Files:**
- Modify: `docs/environments.md` (platform table: two ports, local only; contract line "OTLP gRPC at `otel:4317`"; walkthrough "Find a failed request"; requirements unchanged), `docs/development.md` (what `AddServiceDefaults` adds; IDE traces via launch profile; turn export off by removing/clearing the variable; Logs paragraph), `docs/architecture.md` (ServiceDefaults row: OpenTelemetry now), `README.md` (URL table: dashboard), parent spec O1 row (resilience moved out to a new row "R1 HTTP/EF resilience", O1 **Done** + link), `docs/STATUS.md` (roadmap O1 done, R1 added after O1).

- [ ] **Step 1: Write** the docs. Walkthrough: `docker stop ee-platform-postgres-1`, load <http://dev.localhost:8080>, copy the trace id from "API is unavailable right now. (trace …)", find it in <http://localhost:18888> -> Web request -> HttpClient call (500) -> API request (error) -> Npgsql/connection exception; `docker start ee-platform-postgres-1`.
- [ ] **Step 2: Verify:** every relative link and anchor resolves; follow the walkthrough exactly as written. Expected: each step matches.
- [ ] **Step 3: Stop and report.** Then the final whole-stage review.

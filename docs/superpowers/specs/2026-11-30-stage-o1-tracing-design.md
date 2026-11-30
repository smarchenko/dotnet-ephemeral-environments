# Stage O1: Tracing (OpenTelemetry + Aspire Dashboard)

Status: design, 2026-11-30. Parent: [branch deployment design](2026-11-11-branch-deployment-design.md), roadmap row O1
in `docs/STATUS.md`. Size: a project (new technology, five small tasks).

## 1. Intent

The user wants to open one failed request and see **its whole path through the services, where it failed and why**.
Today only JSON console logs carry a `TraceId`; following a request means grepping the logs of every container.
The deliverable is distributed tracing, viewed in a dashboard, for every env (`dev`, branch envs) and for the apps
run from the IDE.

## 2. Goals, non-goals, anti-goals

- **Goals:**
  - Every request is a trace: Web incoming request -> Web's HTTP call to the API -> API incoming request -> Postgres
    commands (with SQL text). A failed step is marked as an error and keeps the exception (type, message, stack).
  - Logs written during a request are attached to its trace (visible from the trace in the dashboard).
  - Every trace says which env it came from (`dev`, `kuku`, `local` for the IDE) and which service.
  - The JS widget sends a W3C `traceparent` header with **a new trace id for every API call** (user picked option A:
    the browser itself is not a span, the API span's parent is "missing" in the dashboard, which is expected; and
    one widget action = one trace, not one trace per page load).
  - **The trace id is shown next to an error** (user decision), so the user (or QA, in a bug report) copies it into
    the dashboard's search: the Web's "API is unavailable right now." messages and the widget's error messages get
    `(trace <id>)`.
  - Metrics come along (request count/duration) because they are nearly free, but they are not the focus.
- **Non-goals:**
  - HTTP resilience (timeouts, retries, circuit breaker) and the EF retry for the connection killed by `db-reset`:
    moved out of O1 into a separate next stage (user agreed), so its retries can then be seen in traces.
    `Api__TimeoutSeconds` stays as it is.
  - Browser spans (OpenTelemetry JS, option B), an OpenTelemetry Collector, persistent telemetry storage, Grafana
    (O2), sampling.
- **Anti-goals:**
  - A second way to run the app (.NET Aspire AppHost): it would duplicate `deploy.ps1`, which D1 just made the only one.
  - Tests or machines without the dashboard that fail, slow down or log errors because there is nowhere to export.
  - Changing the env contract in a way old branches break on.

## 3. Approaches (user picked 1, with a stable name)

| | What | Trade-off |
|---|---|---|
| **1 (picked)** | Standalone Aspire Dashboard as a platform container; services export OTLP straight to it | fewest moving parts; data in memory only (lost on dashboard restart) |
| 2 | OpenTelemetry Collector in between, dashboard behind it | prepares O2, but one more container/config and one more place to lose data; nothing for this goal |
| 3 | .NET Aspire AppHost | rejected: second launch mechanism next to `deploy.ps1` |

**Stable name (user decision):** on the `ee-platform` network the dashboard is reachable as **`otel`**, OTLP gRPC on
port **4317**. Envs send to `http://otel:4317`. In O2 a Collector can take over the name `otel` and envs (including
old branches' `deploy/env/compose.yml`) do not change.

## 4. Design

### 4.1 Platform

`deploy/platform/compose.yml` gets a service for the Aspire Dashboard image (`mcr.microsoft.com/dotnet/aspire-dashboard`,
exact version pinned):

- network alias `otel` on `ee-platform`; accepts OTLP gRPC on container port 4317 (configure the dashboard's OTLP
  endpoint to 4317, or map: the contract is `otel:4317` inside the network);
- host ports on `127.0.0.1` only (like the Traefik dashboard and Postgres): UI `18888` (`EE_OTEL_DASHBOARD_PORT`),
  OTLP gRPC `4317` (`EE_OTLP_PORT`) for apps run from the IDE;
- no login (local only, bound to 127.0.0.1), the same reasoning as the Traefik dashboard; documented as local only.
- `platform.ps1 up` starts it with the rest; `deploy.ps1`'s summary and `platform.ps1` print the dashboard URL.

### 4.2 Services (`EphemeralEnvs.ServiceDefaults`)

`AddServiceDefaults()` adds OpenTelemetry for every service that calls it (Api, Web, DbTool):

- Tracing: ASP.NET Core, `HttpClient`, Npgsql (`Npgsql.OpenTelemetry`; EF Core goes through Npgsql). Exceptions are
  recorded on the failing span.
- Logs: OpenTelemetry logging provider **in addition to** the existing JSON console logs (console output unchanged).
- Metrics: ASP.NET Core, `HttpClient`, runtime.
- Resource: `service.name` (`api`, `web`, `dbtool` or the project name: builder's call, consistent across the three),
  `deployment.environment` = `App:EnvironmentName` (`dev`, branch env, `local` in the IDE).
- Export: OTLP, **only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set** (standard variable). Not set -> no exporter (tests,
  a machine without the platform). Set but the dashboard is down -> the app keeps working; export failures must not
  flood the console log.
- Health probes (`/health/*`) are not traced (Traefik and deploy poll them; they would bury real requests).

### 4.3 Where the endpoint comes from

- Env containers: `deploy/env/compose.yml` sets `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel:4317` for `api`, `web`,
  `migrate`/`seed` where the process uses ServiceDefaults (seed does; `efbundle` does not). The platform contract in
  `environments.md` gains "OTLP gRPC at `otel:4317`".
- IDE: the `http` launch profiles of Api and Web set `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4317`, so F5
  traces go to the same dashboard. `dotnet test` does not use launch profiles, so tests export nothing.

### 4.4 Widget

`wwwroot/js/widget.js` adds a `traceparent` header (`00-<32 hex trace id>-<16 hex span id>-01`, random via
`crypto.getRandomValues`) to each of its API `fetch` calls. The API's CORS policy already allows any header; no
change there. Server-side pages need nothing: the Web's `HttpClient` propagates the context to the API.

Who is marked as failed (Claude's call): when the API is down the Web still renders its page, so the Web's
incoming request span stays OK; the red spans are the Web's `HttpClient` call and what is below it. That is exactly
"where it failed"; no extra enrichment code.

### 4.5 Trace id next to errors

- Web (server-side pages `/`, `/Home/Create`, stats panel): where the page shows an "unavailable" message it adds
  `(trace <id>)`, `<id>` = the trace id of the current request (`Activity.Current`), so the trace opens with the Web
  request at its root.
- Widget: its error messages add `(trace <id>)` with the trace id it generated for that call.
- Tests: Web tests check the id in the message equals the request's trace id (or is a 32-hex id when no listener
  exists: then omit it rather than print zeros; builder's call how); the widget part is checked by hand.

### 4.6 Docs

`environments.md`: dashboard in the platform table (ports, local only), contract line, a walkthrough "find a failed
request" (e.g. stop the platform Postgres, load the Web, copy the trace id from the message, find it in the dashboard:
Web -> API -> failed Npgsql step with the error). `development.md`: IDE gets traces with F5, how to turn export off, what `AddServiceDefaults` adds.
`architecture.md`/README where they mention O1. Parent spec O1 row: split note (resilience moved out) and Done at the
end.

## 5. Constraints

- Never commit (CLAUDE.md); small tasks, each stops for the user's review; docs and `docs/STATUS.md` after every task.
- Build: `TreatWarningsAsErrors`, central package versions (`Directory.Packages.props`), NuGet audit, `dotnet format`
  clean, `dotnet test` and Pester green. Architecture tests keep holding (ServiceDefaults depends on nothing of ours).
- Scripts: PowerShell 7.2+, ASCII, logic in the module.
- Env contract changes only by adding (old branches without the variable simply send no telemetry).

## 6. Left to the builder

- Exact package set and versions, dashboard image version and its env var names.
- `service.name` values; whether DbTool's seed run is traced (preferred if it costs nothing extra).
- How the "no endpoint -> no exporter" and "dashboard down -> quiet" behaviour is tested (an in-memory exporter test
  that a failing DB call produces an error span with the exception is the preferred proof of the main goal).
- Task order, as long as each task leaves a working setup.

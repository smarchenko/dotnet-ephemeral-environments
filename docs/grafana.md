# Grafana on the server (stage O2)

On the Hetzner server the telemetry of every env goes to **Grafana's `otel-lgtm`** instead of the Aspire Dashboard. Locally
nothing changes: there it is still the Aspire Dashboard ([environments.md](environments.md#telemetry-traces-logs-metrics)).

The aim of the stage is to **experiment**: what Grafana dashboards can do and what they are good for, on data that is already
there. It is a place to learn on, not a monitoring setup to rely on.

## What it is

One container, `grafana/otel-lgtm` (pinned by tag and digest in `deploy/platform/compose.server.yml`), runs the whole stack:

| Part | Stores | Query language |
|---|---|---|
| **Tempo** | traces | TraceQL |
| **Loki** | logs | LogQL |
| **Prometheus** | metrics | PromQL |
| **Grafana** | nothing: shows the three above | |
| an OpenTelemetry collector | nothing: receives OTLP on `otel:4317` and hands it to the three | |

The apps are not changed: they send to `otel:4317` as before. The data is in the volume `ee-platform-lgtm`, so it **survives a
restart** of the container (Aspire kept it in memory only). The container is limited to 1.5 GiB (about 750 MiB seen on the laptop with 1-2 envs; the server's figure is noted at the acceptance).

## Open it

Grafana listens on the server's `127.0.0.1` only, like the other dashboards. In a separate PowerShell window, which stays open:

```powershell
ssh -N -L 23000:127.0.0.1:13000 ee-server        # Ctrl+C closes the tunnel
```

then open <http://localhost:23000> (`./deploy/platform.ps1 up -Server` prints the whole command). There is **no login**: Grafana runs
with anonymous access as Admin. From outside the server the SSH key is the only way in, **but not from inside**: `otel` is on the
`ee-platform` network that the `api` and `web` of every env join, so code running in an env (a branch's code) can reach `http://otel:3000` as Admin,
change or delete the dashboards and read the telemetry of the other envs. That is accepted on purpose (a one-person PoC, only your own code runs
there); the fix is in the deferred hardening (a separate network for the platform). If a second person ever needs Grafana, turn anonymous access off and set a password.

## Things to try

1. **Explore** (compass icon). Pick a data source and look at the raw data of one env:
   - Prometheus: `http_server_request_duration_seconds_count{deployment_environment_name="dev"}`; the label `deployment_environment_name`
     tells the env, `service_name` the service;
   - Loki: `{deployment_environment_name="dev"}`; add `|= "error"` to filter lines;
   - Tempo: the query type TraceQL, `{ resource.deployment.environment.name = "dev" }`.
2. **From a trace to its logs and back.** The image configures the links between the data sources (read from its data source file, not
   clicked through yet): open a trace in Tempo and use its logs link (a Loki query on the trace id); in Loki a line's `trace_id` field links to the trace.
3. **The dashboard "Environments"** (provisioned from `deploy/platform/grafana/dashboards/ee-overview.json`): pick the env in the
   variable at the top. Requests, 5xx and p95 latency per service, the latest traces, the logs. Click a trace id to open it.
4. **The image's own dashboards:** "RED Metrics" (rate, errors, duration per service). The JVM one is for Java and shows nothing for .NET.
5. **Edit a panel** (panel menu → Edit): change the query or the visualization, add a panel, add a variable. Try breaking
   an env on purpose (the broken-version scenarios of [resilience.md](resilience.md)) and see how it looks on the panels.
6. **Make your own dashboard** (Dashboards → New). Saved in the UI, it lives in the volume: it survives a restart, but it is not in the repository.

## From a dashboard of the UI to a file of the repository

A dashboard is one JSON file. To keep a dashboard made in the UI as code: open it → **Export → Export as JSON** (turn "Export for sharing
externally" off, so the data source uids `prometheus`, `loki`, `tempo` stay), save the file into `deploy/platform/grafana/dashboards/`, and
give it the same three things as `ee-overview.json` has: a `configs` entry with a target in `/var/lib/ee-dashboards/` and a top-level
`configs` entry in `deploy/platform/compose.server.yml`, whose source is a **variable** (`environment: EE_GRAFANA_<NAME>`), and the line that
fills that variable from the file in `Invoke-PlatformCompose` (`deploy/lib/EphemeralEnvs.Deploy.psm1`). Then `./deploy/platform.ps1 up -Server -Recreate`: a hash of the files is a label of `otel`, so an edited file recreates that container (and only it; the data stays in the volume).

Why a variable and not a file path: a `file:` source of a compose config is a **bind mount** of a path of the machine that runs compose, and the
platform runs on the server's engine over SSH, where a path of this repository does not exist. A config from a variable is copied into the container,
so it arrives. (Docker Desktop shares the Windows drives, so a file source would work on this laptop and fail on the server.) The provider file has `allowUiUpdates: true`, so a provisioned dashboard can be edited and
saved in the UI, but that copy lives in Grafana's database and the file stays as it was: export it back to keep the change.

## Not set up (on purpose)

- Alerting and notifications; a login or single sign-on.
- A retention policy of our own: the components run on their defaults. **Not measured:** look at the size of the volume
  (`ssh ee-server docker system df -v`) after a week and decide.
- Profiles (Pyroscope) and the eBPF auto-instrumentation that the image also runs: nothing here uses them.
- Updates of the image: by hand. The pin (tag and digest) is in `compose.server.yml`, and Dependabot's `docker` entries cover only the three Dockerfiles.
  `up -Server` needs Docker Compose 2.24.4 or newer on this machine (the `!reset` and `!override` tags of the override).
- `otel-lgtm` locally, and Aspire next to it on the server. To try the image locally by hand, run it on other ports than the platform's.
- One dashboard per env: one dashboard with the variable `env` does the same.

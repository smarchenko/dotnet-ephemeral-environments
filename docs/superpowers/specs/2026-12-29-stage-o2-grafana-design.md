# Stage O2: Grafana (`otel-lgtm`) on the server

## Overview of changes

| Category | Change | Details |
|---|---|---|
| Contract | None: apps keep sending OTLP to `otel:4317` | [Design](#design) |
| Data | A new volume `ee-platform-lgtm` on the server holds the stored telemetry (traces, logs, metrics) | [Platform](#1-the-platform-on-the-server) |
| Design | On the server `otel` becomes `grafana/otel-lgtm` (Aspire Dashboard stays for local work); one dashboard as code with an environment variable; a short guide for experiments ([alternatives](#alternatives)) | [Design](#design) |
| Security | Grafana is published to `127.0.0.1` only and reached through the SSH tunnel, like the other dashboards | [Access](#2-access) |
| Compatibility | The Aspire UI on the server is gone (its tunnel port stops answering); locally nothing changes | [Platform](#1-the-platform-on-the-server) |
| Performance | One container, about 670 MiB idle (measured), limited to 1.5 GiB on a 4 GB server | [Measurements](#measurements-2026-12-29) |
| Dependencies | `grafana/otel-lgtm` pinned by tag and digest; no new packages or actions | [Platform](#1-the-platform-on-the-server) |
| Tests | 7 Pester scenarios + the user's acceptance on the server | [Test plan](#test-plan) |

**Assumptions (not in the requirements):** see [Assumptions](#assumptions).

**Open questions:** 0.

## Task

The platform's telemetry UI (Aspire Dashboard, O1) keeps everything in memory: a restart clears it, and it has no dashboards
of its own, only a viewer. O2 puts a Grafana stack on the server: telemetry that survives a restart, and Grafana's own
tools (Explore, dashboards, links between a trace and its logs) to try on the real preview envs.

The aim is to **experiment and learn** what Grafana dashboards can do and what they are good for, on a stack that is
already filled with the data of every env; not a monitoring setup to rely on.

Success:
- `./deploy/platform.ps1 up -Server -Recreate` runs `otel-lgtm` instead of the Aspire Dashboard; envs need no change and
  their traces, logs and metrics arrive.
- Grafana opens through the SSH tunnel; its data sources (Tempo, Loki, Prometheus) are healthy.
- One provisioned dashboard shows the requests, errors, latency and logs of one env, chosen by a variable, taken from the
  attribute every app already sends (`deployment.environment.name`).
- Telemetry and the changes made in the Grafana UI survive a restart of the container.
- A short guide says what to try and how to turn a dashboard made in the UI into a file of the repo.

Not done on purpose: `otel-lgtm` locally (Aspire stays the local tool; the same image can be tried locally by hand), a
Collector in front of both backends, alerting and notifications, a login or single sign-on for Grafana, one dashboard per
env (one dashboard with a variable does the same), profiles (Pyroscope) and the eBPF auto-instrumentation that the image
also runs, a retention policy of our own.

## Measurements (2026-12-29)

- `grafana/otel-lgtm` v0.44.0 (Grafana 13.4.0, Tempo 3.1.2, Loki 3.7.11, Prometheus 3.17.0, an OpenTelemetry Collector,
  Pyroscope 2.5.1), image 971 MB. Described by its authors as "a backend for OpenTelemetry intended for development, demo and
  testing environments", which is what this is.
- Started by itself, nothing connected: **670 MiB** of memory, 5% of a core. With the traffic of 1-2 envs it will be more; the
  real figure is measured on the server (acceptance).
- It listens on 3000 (Grafana), 4317 and 4318 (OTLP gRPC and HTTP), 3200 (Tempo), 9090 (Prometheus), 4040 (Pyroscope). All its data is
  under `/data` (`grafana`, `loki`, `prometheus`, `pyroscope`, `tempo`): one volume holds everything.
- Grafana starts with **anonymous access as Admin** (`GF_AUTH_ANONYMOUS_ENABLED` defaults to true). Three dashboards are provisioned
  by the image: RED metrics (two variants) and JVM metrics (not useful for .NET).
- The apps already send traces, logs and metrics over OTLP gRPC with the resource attribute `deployment.environment.name`
  (`EphemeralEnvs.ServiceDefaults`), to `http://otel:4317`.
- No retention setting is in the image's configuration: the components run on their defaults. Not measured.

## Design

### 1. The platform on the server

`deploy/platform/compose.server.yml` (the server-only override of `compose.yml`) changes the service `otel`:

- the image is `grafana/otel-lgtm:<tag>@sha256:<digest>` (v0.44.0; the digest is read from the image on the day of the implementation and
  compared with the version the image reports);
- the Aspire-only settings and the Aspire UI port are removed from the merged service (`!reset` / `!override`: compose **merges** `environment`
  and `ports` of an override into the base, so a plain override would leave Aspire's variables and its published UI port);
- OTLP gRPC stays on `otel:4317` inside the network and on `127.0.0.1:${EE_OTLP_PORT}` for the host, as today;
- Grafana's port 3000 is published to `127.0.0.1:${EE_GRAFANA_PORT:-13000}` only;
- the volume `ee-platform-lgtm` is mounted at `/data`; a `mem_limit` of `1536m`; `restart: unless-stopped`.

`compose.yml` (local) is not changed: locally the Aspire Dashboard remains.

### 2. Access

Grafana listens on the server's `127.0.0.1` only. `platform.ps1 up -Server` prints the SSH tunnel command with one more forward
(`-L 23000:127.0.0.1:13000`) and the address `http://localhost:23000`; the Aspire address (`28888`) is dropped from that output. The image's
anonymous Admin access is kept. From outside the tunnel (the user's SSH key) is the only way in, but **containers of the envs share the network `ee-platform`** and can
reach `otel:3000` as Admin (found by the review of PR #60): a branch's code could change the dashboards or read the other envs' telemetry. Accepted: only the
user's own code runs on the server, and Postgres and Traefik's API have the same exposure today; the fix is the separate network of the deferred hardening.
This is a decision for a one-person PoC; a second user would be a reason to turn anonymous access off and set a password in the settings.

### 3. One dashboard as code

`deploy/platform/grafana/` holds a provider file and `dashboards/ee-overview.json`, delivered into the container next to the
image's own provisioning with compose `configs` whose source is a **variable** (`environment:`), filled with the content of the file by `Invoke-PlatformCompose`; compose copies it into
the container. **Not a bind mount, and not a `file:` config (that is a bind mount too):** the platform runs on the server's engine over SSH
(`DOCKER_HOST`), where a path of this repository does not exist. The dashboard has a variable `env` (the values of `deployment.environment.name` seen in the metrics) and rows:
request rate, error rate and p95 latency per service of that env (Prometheus, from the apps' HTTP metrics), the logs of that env (Loki),
and a table of its latest traces (Tempo) that opens a trace. Dashboards edited in the UI are stored in the volume; the guide shows how to
export one into the folder to keep it as code.

The queries are written against what actually arrives (metric and label names are checked in Explore on the first run), not guessed.

### 4. Docs

A new `docs/grafana.md`: how to open it, what the stack is (Tempo, Loki, Prometheus, the collector), a list of things to try (Explore on each data
source, the link from a trace to its logs, the provisioned dashboards, editing a panel, saving a dashboard as a file, the retention question),
what is not set up. `docs/server.md` (the dashboards table and the tunnel command), `docs/environments.md` (telemetry: stored on the server),
`docs/decisions.md`, `docs/STATUS.md`, `deploy/platform.ps1` (the help and the printed addresses).

## Alternatives

| Option | Trade-off | Chosen | Becomes right when |
|---|---|---|---|
| `otel-lgtm` replaces Aspire on the server, name `otel` kept | One container, one place to look, nothing changes for the apps; the Aspire UI is gone on the server | **Yes** | |
| A Collector at `otel:4317` that sends to both Aspire and `otel-lgtm` | Both UIs on the server; one more component, more memory, a Collector config to keep | No | the quick Aspire view on the server is missed after a month |
| The LGTM parts as separate containers (Grafana, Tempo, Loki, Prometheus, Collector) | Full control of every part and a closer picture of a real setup; about five services and their configs | No | the stack is to be run for real, or its parts tuned separately |
| Grafana Cloud free tier | Nothing to host or size; the telemetry of the previews leaves the server and needs an account and a key | No | the server gets short of memory |
| `otel-lgtm` locally too (opt-in) | Experiments without the server; one more thing in the local platform | No | experiments with dashboards are wanted without a round trip to the server |
| Dashboards only in the UI | Fastest to try; lost with the volume, not reviewable | No | |
| Dashboards as files only | Reproducible and reviewed; slower to try | No | |
| One provisioned dashboard + UI experiments on a persistent volume | A reproducible starting point and freedom to play | **Yes** | |

## Assumptions

- 1-2 envs at a time on the server (the user's word), so 1.5 GiB for the stack leaves room on 4 GB; the real use is measured in the acceptance.
- The metric and label names that the dashboard uses (Prometheus turns `deployment.environment.name` into `deployment_environment_name`) are what the
  apps' OTLP metrics become in this stack; checked on the first run, and the queries are fixed if not.
- The image's default retention keeps the disk in bounds for a PoC; the volume's size is looked at after the first week. Not measured.
- The extra components of the image that we do not use (Pyroscope, the eBPF instrumentation) cost little when idle; if one needs privileges that the server
  does not give, the container is started without it, and the guide says so.
- An extra provider file in `/otel-lgtm/grafana/conf/provisioning/dashboards/` is read next to the image's own one (checked locally on real data in the
  second task), and a config with an `environment:` source is copied into the container, not mounted (checked with Compose 2.30.3: the container's mounts hold only
  the data volume); that it reaches the real remote engine is confirmed by the acceptance on the server.

## Test plan

Level: Pester in `tests/deploy/` (text checks on the files and the script, like the existing `Server.Tests.ps1`), plus the user's
acceptance on the server; what only live data can show (do the queries work) is checked by the user. New tests are written first and seen red.

| # | Scenario | Level |
|---|---|---|
| 1 | `compose.server.yml` sets `otel` to `grafana/otel-lgtm` pinned by tag and digest, mounts the volume `ee-platform-lgtm` at `/data`, and has a `mem_limit` | Pester |
| 2 | The merged service has no `ASPIRE_` variable and no port 18888 (the override removes them, not only adds) | Pester (`docker compose config`; skipped without Docker, as the other tests of that kind) |
| 3 | Every port the override publishes for `otel` is bound to `127.0.0.1` | Pester |
| 4 | `platform.ps1` prints the tunnel command with the Grafana forward and its address, and no longer the Aspire one, for `-Server` | Pester (text of the script) |
| 5 | `deploy/platform/grafana/dashboards/*.json` parse, each has a unique `uid`, a template variable `env`, and the provider file points at the folder that the compose mount makes | Pester |
| 6 | `docs/grafana.md` exists and `server.md` names the Grafana address; `environments.md` no longer says that stored telemetry is to come | Pester |
| 7 | The local `compose.yml` still has the Aspire Dashboard and its ports (nothing changed locally) | Pester |
| - | `tools/workflow-check.ps1`, the whole `script-tests.ps1` stay green | local and CI |
| A | Acceptance on the server: `up -Server -Recreate`; tunnel; Grafana opens and the three data sources are healthy; deploy an env, click through it; its traces, logs and metrics are in Explore; the provisioned dashboard shows it through the variable; restart the container and the data and a dashboard saved in the UI are still there; the memory of the container with 1-2 envs is noted | the user |

## Decisions during implementation

Task 2, the rehearsal on the local platform (the real server override, only the `otel` service, then Aspire put back):

- An extra provider file in `/otel-lgtm/grafana/conf/provisioning/dashboards/` **is read next to the image's own** one: the dashboard "Environments"
  is listed with the image's RED and JVM dashboards.
- The names on real data: metrics `http_server_request_duration_seconds_{count,bucket,sum}` with the labels `deployment_environment_name`,
  `service_name`, `http_response_status_code`, `http_route`; Loki stream labels `deployment_environment_name`, `service_name` (the trace id is a field
  of the line); Tempo `resource.deployment.environment.name`. The data sources have the uids `prometheus`, `loki`, `tempo`.
- **The first version was wrong** (found by the final review, then verified with a probe project): compose `configs` with a `file:` source are **bind
  mounts**, not copies. The local run looked fine only because Docker Desktop shares the Windows drives; on the server's engine the path does not exist.
  Now the source of each config is a variable (`environment:`) that `Invoke-PlatformCompose` fills from the file for the call; verified locally: the
  container's mounts hold only `/data`, the files are copied in, the `$env` of the dashboard is intact. The `mode` of a config is ignored by compose
  outside swarm (a warning on every run), so it is not set and not tested.
- The Logs panel used `{deployment_environment_name="$env"}`, which Loki rejects while `env` is empty (a selector with only empty-compatible matchers);
  it has `service_name=~".+"` as well (verified live: the old selector gives the parse error, the new one an empty result).
- Task 3: `docs/grafana.md` says the image links trace → logs (`tracesToLogsV2`) and log → trace (a derived field on `trace_id`); read in the
  image's data source file, not clicked through.
- Memory of the container, 1-2 envs for a few minutes: about 745 MiB (limit 1.5 GiB). The real figure comes from the server.

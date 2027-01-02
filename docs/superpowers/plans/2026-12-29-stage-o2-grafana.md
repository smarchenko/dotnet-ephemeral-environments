# Stage O2: Grafana (`otel-lgtm`) on the server. Implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On the Hetzner server the platform's `otel` service is `grafana/otel-lgtm` (stored telemetry, Grafana reached through the SSH tunnel) with one dashboard as code, while the local platform keeps the Aspire Dashboard.

**Architecture:** An edit of the server-only override `deploy/platform/compose.server.yml` (the base `compose.yml` stays), a dashboard and its provider file delivered with compose `configs` (not bind mounts: the platform runs on a **remote** Docker engine over SSH, where a repo path does not exist), a changed tunnel text in `deploy/platform.ps1`, and docs. Tests render the merged compose file with `docker compose config` and read the files as text.

**Tech Stack:** Docker Compose v2 (2.24.4+ for `!reset`/`!override`), `grafana/otel-lgtm` v0.44.0, Grafana dashboard JSON, PowerShell 7, Pester 6.2.0.

**Spec:** `docs/superpowers/specs/2026-12-29-stage-o2-grafana-design.md`

## Global Constraints

- **Never commit.** Stop after each task and report in Ukrainian: what was added, how it works, how to run and test it, and a commit message. The user commits.
- Image: `grafana/otel-lgtm:<tag>@sha256:<digest>`, tag v0.44.0 (the tag's name is found in the registry; the image reports `LGTM_VERSION=v0.44.0`), digest read with `docker image inspect <image> --format '{{index .RepoDigests 0}}'` and checked against the version the container reports.
- Service name stays `otel` (apps send to `otel:4317`); volume `ee-platform-lgtm` at `/data`; `mem_limit: 1536m`; `restart: unless-stopped`.
- Every port published for `otel` is bound to `127.0.0.1`: Grafana `127.0.0.1:${EE_GRAFANA_PORT:-13000}:3000`, OTLP gRPC `127.0.0.1:${EE_OTLP_PORT:-4317}:4317`. The Aspire UI port 18888 and the `ASPIRE_*` variables are not in the merged server service.
- Tunnel: local port `23000` to the server's `127.0.0.1:13000`; address `http://localhost:23000`.
- `deploy/platform/compose.yml` (local) is **not changed**.
- Files that reach the container (provider file, dashboard JSON) go through compose `configs`, never a bind mount of a repo path.
- No assertion of an existing test is changed or weakened; report every edited existing test file. Do not change the apps or `deploy/env/*`.
- LF line endings. English in code, comments and docs. PowerShell passes `./tools/script-analysis.ps1` (it may be missing on this machine: say so).

## Review Focus

1. A bind mount of a repo path in the merged `otel` service would work locally and silently mount nothing on the server's engine (Task 2, test on the rendered volumes; Task 1, no `bind` source outside named volumes).
2. Grafana starts with anonymous Admin: any port of `otel` that is not bound to `127.0.0.1` would put it on the internet (Task 1, rendered ports).
3. A compose override merges `environment` and `ports` with the base: Aspire's variables and its UI port would survive a plain override (Task 1, rendered config).
4. The local platform must still start Aspire with its ports (Task 1, scenario 7).
5. The `env` variable of the dashboard is empty when no env has sent data yet: the dashboard must open without errors, and every panel must use the variable (Task 2, structure test; the live check is the acceptance).

---

### Task 1: The server override for `otel`

**Files:**
- Modify: `deploy/platform/compose.server.yml`
- Create: `tests/deploy/PlatformGrafana.Tests.ps1`
- Test: `tests/deploy/PlatformGrafana.Tests.ps1`

**Interfaces:**
- Produces: the merged service `otel` of `-f compose.yml -f compose.server.yml`; Task 2 adds `configs` to it; Task 3's text refers to its ports and volume. Helper in the test file: `Get-PlatformConfig` returning the rendered config as an object (reused in Task 2's tests by dot-sourcing or a copy; keep it small).

- [ ] **Step 1: Write the failing tests** in `tests/deploy/PlatformGrafana.Tests.ps1`. A `BeforeAll` helper `script:Get-PlatformConfig([switch] $Local)` runs `docker compose -f <base> [-f <server>] config --format json` with these set for the child (restore afterwards): `EE_DOMAIN`, `EE_ACME_EMAIL`, `EE_ACME_CA`, `EE_ACME_FILE`, `EE_DNS_TOKEN`, `EE_PG_ADMIN_PASSWORD`, `EE_BASIC_AUTH_USERS` (any simple values), and returns `ConvertFrom-Json`; when `docker compose version` does not answer, the tests that need it call `Set-ItResult -Skipped -Because 'no docker compose'`. Tests (names are the contract):
  - `the server override sets otel to grafana/otel-lgtm pinned by tag and digest` (text of `compose.server.yml`: `image: grafana/otel-lgtm:v?\d+\.\d+\.\d+@sha256:[0-9a-f]{64}`).
  - `otel keeps the data in the volume ee-platform-lgtm at /data, has a memory limit of 1536m and restarts` (rendered: a volume with `target: /data` and source `ee-platform-lgtm`, `mem_limit` 1610612736 or the rendered equivalent, `restart: unless-stopped`).
  - `the merged otel service has no Aspire variable and no port 18888` (rendered: no environment key starting `ASPIRE_`, no published or target port 18888).
  - `every port otel publishes is bound to 127.0.0.1, and Grafana's 3000 and OTLP's 4317 are among them` (rendered `host_ip` is `127.0.0.1` for every entry; targets include 3000 and 4317).
  - `no volume of otel is a bind mount` (rendered: every volume has type `volume`).
  - `the local compose.yml still has the Aspire Dashboard with its ports and variables` (rendered local config: image contains `aspire-dashboard`, target ports 18888 and 4317, `ASPIRE_DASHBOARD_UNSECURED_ALLOW_ANONYMOUS`).

- [ ] **Step 2: Run the tests and see them fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester tests/deploy/PlatformGrafana.Tests.ps1 -Output Detailed"`
Expected: the server tests FAIL; the local-compose test passes (it describes what already holds).

- [ ] **Step 3: Resolve the image** (`docker pull grafana/otel-lgtm:<tag>`, read its digest, run it for a minute and check `env | grep LGTM_VERSION` says v0.44.0, remove the probe container). Ledger the tag and digest.

- [ ] **Step 4: Edit `deploy/platform/compose.server.yml`**: add the service `otel` and the volume `ee-platform-lgtm` as Global Constraints say. `environment` and `ports` use compose's `!reset` / `!override` so the base's Aspire values are removed, not merged; a comment above the service says why (compose merges maps and lists of an override into the base). A comment says that the image's anonymous Admin access is kept because the only way in is the tunnel.

- [ ] **Step 5: Run the tests and see them pass**, then `docker compose -f deploy/platform/compose.yml -f deploy/platform/compose.server.yml config` by eye for the `otel` service (with the settings variables set to dummy values).
Expected: all PASS.

- [ ] **Step 6: Run `./tools/script-tests.ps1`** (and `./tools/script-analysis.ps1` if the analyzer module is here).
Expected: green, apart from a missing analyzer module on this machine.

- [ ] **Step 7: Report to the user** (Ukrainian, with a commit message) and stop.

---

### Task 2: The dashboard as code and its delivery

**Files:**
- Create: `deploy/platform/grafana/ee-dashboards.yaml` (provider), `deploy/platform/grafana/dashboards/ee-overview.json`, `tests/deploy/GrafanaDashboards.Tests.ps1`
- Modify: `deploy/platform/compose.server.yml`

**Interfaces:**
- Consumes: the merged `otel` service from Task 1.
- Produces: top-level `configs` of the server override and their entries in `otel.configs` (source, target, mode `0444`): the provider file at `/otel-lgtm/grafana/conf/provisioning/dashboards/ee-dashboards.yaml` and the dashboard at `/var/lib/ee-dashboards/ee-overview.json`; the provider's `options.path` is `/var/lib/ee-dashboards`.

- [ ] **Step 1: Write the failing tests** in `tests/deploy/GrafanaDashboards.Tests.ps1`:
  - `every dashboard file parses and has a unique uid, a title and a template variable env`.
  - `every panel of ee-overview uses the variable env in its query` (each target's expression/query contains `$env` or `${env}`; a text row or a header is exempt).
  - `the provider file points at the folder the compose configs put the dashboard in` (the provider's `path` equals the directory of the dashboard config's `target` in the rendered `otel` service).
  - `the dashboard and the provider file reach the container as configs, not as bind mounts` (rendered `otel.configs` lists both targets; no bind volume).
  - `the configs are read-only files` (mode 0444 or the rendered equivalent).

- [ ] **Step 2: Run them and see them fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester tests/deploy/GrafanaDashboards.Tests.ps1 -Output Detailed"`
Expected: FAIL (files and configs do not exist).

- [ ] **Step 3: Write the provider file and the dashboard.** Dashboard `ee-overview`: title "Environments", a variable `env` (query on Prometheus label values of `deployment_environment_name`, with an "All" option off), refresh 30 s, time range last 1 h. Rows: request rate, error rate and p95 latency per service of the env (Prometheus, the apps' HTTP server metrics), the logs of the env (Loki, filtered by the same attribute), and a table of the latest traces of the env (Tempo search). The exact metric and label names are **checked on real data first** (Step 4) and then written in; do not guess them.

- [ ] **Step 4: Rehearse locally on real data** (this restarts only the local `otel` container, so the Aspire telemetry in memory is lost: tell the user before, and if the local platform is not running start it with `./deploy/platform.ps1 up`). Put a throwaway override (in the scratchpad, not the repo) that swaps `otel` for the pinned `otel-lgtm` image with Grafana on `127.0.0.1:13000`, run `docker compose -p ee-platform -f deploy/platform/compose.yml -f <throwaway> up -d otel`, deploy the dev env (`./deploy/deploy.ps1 -Env dev`), click through the page, then in Grafana at `http://localhost:13000` look in **Explore** at Prometheus (metric and label names of the HTTP metrics, `deployment_environment_name`), Loki (the logs of the env) and Tempo (traces). Write the real names into the dashboard, mount the provider and the dashboard in the throwaway override the same way the real override will (configs), and check with the Grafana API (`/api/search?query=Environments`) that the dashboard was provisioned next to the image's own ones, and that the `env` variable lists `dev`. **Write what you found (names, whether the provider file was read next to the image's own, any surprise) into the spec's "Decisions during implementation".** If the extra provider file is not read, stop and report: the design needs another delivery. Afterwards restore the local platform: `docker compose -p ee-platform -f deploy/platform/compose.yml up -d otel` (Aspire is back).

- [ ] **Step 5: Add the `configs` to `compose.server.yml`** (top-level `configs` with `file:` sources under `deploy/platform/grafana/`, and the entries in `otel`). Note in a comment that compose injects them into the container, which is why they work on the server's remote engine and a bind mount would not.

- [ ] **Step 6: Run the tests and see them pass**, and the Task 1 tests again.
Expected: all PASS.

- [ ] **Step 7: Run `./tools/script-tests.ps1`**
Expected: green, apart from a missing analyzer module on this machine.

- [ ] **Step 8: Report to the user** (Ukrainian, with a commit message) and stop. Include what Step 4 found.

---

### Task 3: The tunnel text and the docs

**Files:**
- Modify: `deploy/platform.ps1`, `docs/server.md`, `docs/environments.md`, `docs/decisions.md`, `docs/STATUS.md`, the spec ("Decisions during implementation")
- Create: `docs/grafana.md`, `tests/deploy/GrafanaDocs.Tests.ps1`
- Modify (tests): `tests/deploy/PlatformGrafana.Tests.ps1` (scenario 4)

**Interfaces:**
- Consumes: ports, volume and file names of Tasks 1 and 2.

- [ ] **Step 1: Write the failing tests.** In `PlatformGrafana.Tests.ps1`: `platform.ps1 prints the tunnel with the Grafana forward and its address, and not the Aspire one for -Server` (text of the script: `-L 23000:127.0.0.1:13000` and `http://localhost:23000` present in the `-Server` branch, `28888` absent; the local branch still prints the Aspire address). In `GrafanaDocs.Tests.ps1`: `docs/grafana.md` exists with sections for how to open it, what to try and what is not set up; `docs/server.md` names `localhost:23000` and the `-L 23000` forward and no longer says `28888`; `docs/environments.md` no longer says that stored telemetry comes in O2 and says that on the server it is Grafana.

- [ ] **Step 2: Run them and see them fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester tests/deploy/PlatformGrafana.Tests.ps1,tests/deploy/GrafanaDocs.Tests.ps1 -Output Detailed"`
Expected: the new tests FAIL.

- [ ] **Step 3: Edit `deploy/platform.ps1`**: the `-Server` output prints the tunnel with `-L 23000:127.0.0.1:13000` instead of the Aspire forward, and the address list says "Grafana http://localhost:23000"; the help mentions `EE_GRAFANA_PORT` (13000, server) and that on the server the telemetry UI is Grafana.

- [ ] **Step 4: Write `docs/grafana.md`**: what the stack is (Grafana, Tempo, Loki, Prometheus, a collector, in one container; data in the volume), how to open it, a list of things to try (Explore on each data source; the link from a trace to its logs; the image's RED dashboards and ours; editing a panel and exporting the dashboard JSON into `deploy/platform/grafana/dashboards/`; the `env` variable), what is not set up (alerting, login, retention of our own, local use), memory (measured) and the retention question. Update `docs/server.md` (the dashboards table and tunnel command), `docs/environments.md` (telemetry section and the line about the `otel` name), `docs/decisions.md` (the decisions of the spec that still hold, including the delivery by `configs`), `docs/STATUS.md` (implemented, awaiting the user's PR and acceptance). Fill the spec's "Decisions during implementation".

- [ ] **Step 5: Run the new tests, then the whole `./tools/script-tests.ps1` and `./tools/workflow-check.ps1`**
Expected: all PASS, apart from a missing analyzer module on this machine.

- [ ] **Step 6: Report to the user** (Ukrainian, with a commit message): the acceptance steps from the spec (`up -Server -Recreate`, tunnel, data sources healthy, an env deployed and clicked, traces and logs and metrics in Explore, the dashboard through the variable, restart of the container keeps the data and a dashboard saved in the UI, the memory with 1-2 envs noted). Stop.

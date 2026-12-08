# Stage 6a: Hetzner Server Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** From the laptop, create a Hetzner server with Terraform and deploy environments to it over HTTPS behind a password, with the same scripts as locally.

**Architecture:** Terraform (`infra/hetzner/`) creates server, firewall and DNS. Server differences are two compose override files (platform, env) used only with `-Server`. A small module `EphemeralEnvs.Server.psm1` holds settings, URLs, image names and which Docker engine a step uses: build and push locally, everything else over `DOCKER_HOST=ssh://…`.

**Tech Stack:** Terraform + `hcloud` provider, cloud-init, Traefik v3.7.19 (ACME DNS-01 `hetzner`, basicAuth), ghcr.io, PowerShell 7, Pester 5.5+.

**Spec:** [`../specs/2026-12-08-stage-6a-hetzner-server-design.md`](../specs/2026-12-08-stage-6a-hetzner-server-design.md)

## Global Constraints

- **Never commit.** After each task: report in Ukrainian, stop, the user reviews and commits (replaces commit steps). Branch `feature/hetzner-server`, created by the user.
- No secret, token, password or server IP in the repo. The domain is a setting too: docs say `<domain>`, tests use `example.test`.
- Local behaviour is unchanged: `deploy/platform/compose.yml` and `deploy/env/compose.yml` are not edited; without `-Server` no script behaves differently.
- One set of scripts: no copy of a script or compose file for the server.
- Claude does not create accounts, run `terraform apply`/`destroy`, or touch Porkbun. Those are the user's steps.
- Server: x86, shared vCPU, 4 GB RAM, EU, current Ubuntu LTS. Inbound ports 22, 80, 443 only.
- Tool images in CI and scripts are pinned `tag@sha256:…` (latest stable at execution time, as for oasdiff).
- Verify provider attributes and server type names against current Hetzner docs before writing them; do not rely on memory.
- Pester: `pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"` stays green after every task.
- Docs per CLAUDE.md in the task that changes how to run; `docs/STATUS.md` after every task.

## Review Focus

- Settings missing or partial with `-Server` → one error naming every missing key, before any Docker call (Task 3).
- A password with `$`, `#`, `=` or spaces in `server.env` → read literally; login and readiness check work (Task 3).
- A request to the server's IP or with `Host: traefik-ee-platform` → never reaches the Traefik API (Task 3).
- `-Server` deploy of a branch older than this stage (no `compose.server.yml`) → refused before any build (Task 4).
- ghcr.io package still private → deploy fails at pull, says to make the package public, running env untouched (Task 4).

---

### Task 1: Terraform for server, firewall and DNS

**Files:**
- Create: `infra/hetzner/{versions.tf,variables.tf,main.tf,dns.tf,outputs.tf,cloud-init.yaml,terraform.tfvars.example}`, `infra/hetzner/tests/infra.tftest.hcl`, `infra/hetzner/.terraform.lock.hcl` (by `init`)
- Modify: `.gitignore` (add `*.tfvars`), `docs/environments.md` (section "Server: create it with Terraform"), `docs/architecture.md` (layout: `infra/`)

**Interfaces:**
- Produces: variables `hcloud_token`, `dns_token` (sensitive, from `TF_VAR_*`), `domain` (no default), `ssh_public_key`, `preview_label = "preview"`, `server_name = "ee-preview"`, `server_type`, `location`; outputs `server_ip`, `nameservers`.
- Resource addresses: `hcloud_ssh_key.deploy`, `hcloud_firewall.web`, `hcloud_server.preview`, `hcloud_zone.main`, `hcloud_zone_rrset.preview_wildcard`. Providers: default `hcloud` (servers project), `hcloud.dns` (DNS project).

- [ ] **Step 1: Write the failing test** `tests/infra.tftest.hcl` with `mock_provider` for both providers (no credentials), variables `domain = "example.test"`, and runs asserting:
  - firewall inbound rules are exactly TCP `22`, `80`, `443`;
  - the rrset is `*.preview`, type `A`, and its record is the server's IPv4;
  - `hcloud_server.preview.user_data` contains `PasswordAuthentication no`, `PermitRootLogin no`, the public key, and does not contain either token.
- [ ] **Step 2: Run** `terraform -chdir=infra/hetzner init -backend=false; terraform -chdir=infra/hetzner test`. Expected: FAIL (resources not declared).
- [ ] **Step 3: Write the configuration.** `hcloud_zone.main` in mode primary with `lifecycle { prevent_destroy = true }`; zone and rrset use `provider = hcloud.dns`. `cloud-init.yaml` (rendered with `templatefile`): user `deploy` with the key, group `docker`; Docker from Docker's apt repository with the compose plugin; sshd drop-in with the two settings above; `unattended-upgrades`; `/etc/docker/daemon.json` log driver `json-file`, `max-size 10m`, `max-file 3`.
- [ ] **Step 4: Run** `terraform fmt -check -recursive infra; terraform -chdir=infra/hetzner validate; terraform -chdir=infra/hetzner test`. Expected: all pass.
- [ ] **Step 5: Docs.** The user's steps: two Hetzner projects, a Read & Write token in each; SSH key; `TF_VAR_*`; `terraform plan`, `apply`; set the output nameservers at Porkbun; check `nslookup -type=NS <domain>` and `nslookup x.preview.<domain>`; `ssh deploy@<ip> "cloud-init status --wait && docker version"`; state file stays local, keep a private copy; stop paying: `terraform destroy -target=hcloud_server.preview` (the zone stays).
- [ ] **Step 6: Stop.** The user runs the steps; Task 3 needs the server and working DNS.

### Task 2: Infrastructure checks in CI

**Files:**
- Create: `tools/infra-check.ps1`, `infra/hetzner/.tflint.hcl`
- Modify: `.github/workflows/ci.yml` (job `infra-checks`), `docs/development.md`

**Interfaces:**
- Produces: `./tools/infra-check.ps1` runs, each from a pinned Docker image: `terraform fmt -check`, `init -backend=false`, `validate`, `test`, `tflint`, `trivy config`; first failure → non-zero exit and a `::error title=Infra::<check>` annotation when `GITHUB_ACTIONS` is set.

- [ ] **Step 1: Write the script**, mounting `infra/hetzner` and using a temporary copy for `init`, so it does not touch the laptop's `.terraform/` or state.
- [ ] **Step 2: Run it.** Expected: pass, or findings. Fix findings in the Terraform; a finding that is intended (SSH open to any address) is ignored in place with a reason comment.
- [ ] **Step 3: See it fail.** Temporarily break formatting in `main.tf`, run, expect exit code ≠ 0 naming `fmt`; restore.
- [ ] **Step 4: Add job `infra-checks`** (`ubuntu-latest`, `timeout-minutes: 10`, checkout + `pwsh tools/infra-check.ps1`, no secrets). Docs say the user may add it as a required check after its first run.
- [ ] **Step 5: Stop** for review.

### Task 3: Server mode and the platform on the server

**Files:**
- Create: `deploy/lib/EphemeralEnvs.Server.psm1`, `deploy/platform/compose.server.yml`, `deploy/server.env.example`, `tests/deploy/Server.Tests.ps1`
- Modify: `deploy/lib/EphemeralEnvs.Deploy.psm1` (`Use-DockerEnv`, `Invoke-PlatformCompose`, `Start-Platform`, import of the new module), `deploy/platform.ps1`, `docs/environments.md`

**Interfaces:**
- Produces (new module):
  - `Read-ServerSettings([string] $Path) -> hashtable`: `KEY=VALUE`, lines starting `#` skipped, value = everything after the first `=`, literal.
  - `Resolve-ServerSettings([hashtable] $File, [hashtable] $Environment, [switch] $Platform) -> hashtable`: a non-empty environment variable wins over the file. Required: `EE_SERVER_HOST`, `EE_DOMAIN`, `EE_REGISTRY`, `EE_BASIC_AUTH_USER`, `EE_BASIC_AUTH_PASSWORD`; with `-Platform` also `EE_PG_ADMIN_PASSWORD`, `EE_DNS_TOKEN`, `EE_ACME_EMAIL`. `EE_ACME_STAGING` defaults `false`.
  - `Test-ServerTarget() -> bool` (`$env:EE_TARGET -eq 'server'`).
  - `New-BasicAuthUsers([string] $User, [string] $Password) -> string` (`user:<bcrypt>`, via `htpasswd -niB` from a pinned `httpd` image, password on stdin).
  - `Invoke-LocalEngine([scriptblock])`: runs the block with `DOCKER_HOST` removed and `DOCKER_CONTEXT=desktop-linux` if that context exists (a CI runner has none); restores both.
- Produces: `Use-DockerEnv [-Server] [-Platform] <block>`: with `-Server` loads `.ee/server.env`, sets `EE_*`, `EE_TARGET=server`, `DOCKER_HOST=ssh://$EE_SERVER_HOST`, `EE_PROXY_PORT=80`; restores everything afterwards.
- Produces: `platform.ps1 up|down -Server [-Recreate]`.

- [ ] **Step 1: Write failing tests** in `Server.Tests.ps1`:
  - `Read-ServerSettings` returns `p$a#s=s w` unchanged for `EE_BASIC_AUTH_PASSWORD=p$a#s=s w`;
  - `Resolve-ServerSettings @{} @{}` throws a message containing all five required keys; with `-Platform` all eight;
  - environment value beats file value; an empty one does not;
  - `compose.server.yml`'s Traefik `command` contains every flag of the base file's (compose replaces lists, so this guards drift);
  - the Traefik service's labels declare a router whose service is `noop@internal` (without one Traefik creates a default router to itself);
  - `Use-DockerEnv -Server` with no settings file throws before any `docker` call (mock `docker`, assert 0 invocations).
- [ ] **Step 2: Run** Pester on `tests/deploy/Server.Tests.ps1`. Expected: FAIL, functions not found.
- [ ] **Step 3: Implement** the module and the `Use-DockerEnv` change.
- [ ] **Step 4: Write `compose.server.yml`** (override of the base file):
  - `traefik.ports`: add `443:443`; `volumes`: add `acme:/acme`; `environment`: `HETZNER_API_TOKEN: ${EE_DNS_TOKEN:?}`;
  - `traefik.command`: the base flags plus: HTTP→HTTPS redirect on `web`; entrypoint `websecure` `:443` with `certresolver=le` and `tls.domains[0].main=*.${EE_DOMAIN}`; resolver `le` with `dnschallenge.provider=hetzner`, `email=${EE_ACME_EMAIL}`, `caserver=${EE_ACME_CA}`, `storage=/acme/${EE_ACME_FILE}` (separate file for staging and production, set by the module from `EE_ACME_STAGING`);
  - `traefik.labels`: `traefik.enable=true`; `preview-auth.basicauth.users=${EE_BASIC_AUTH_USERS:?}` with `removeheader=true`; router `platform` on `Host(\`ping.${EE_DOMAIN}\`)` with that middleware and service `noop@internal`;
  - `postgres.environment.POSTGRES_PASSWORD: ${EE_PG_ADMIN_PASSWORD:?}`.
- [ ] **Step 5: Platform commands.** `Invoke-PlatformCompose` adds the override when `Test-ServerTarget`. `platform.ps1 up -Server` computes `EE_BASIC_AUTH_USERS`; `-Recreate` drops `--no-recreate`. With a server target `Start-Platform` called by other commands only checks that the platform is running and never creates it (so deploys, and CI in 6b, need no DNS token). `up -Server` prints the SSH tunnel command: local `28888→18888`, `28090→8090`, `25442→5442`.
- [ ] **Step 6: Run** Pester (all). Expected: PASS. Local `./deploy/platform.ps1 up` still works.
- [ ] **Step 7: On the server** (with the user; they fill `.ee/server.env`, `EE_ACME_STAGING=true` first): `platform.ps1 up -Server`. Expected from the laptop: `curl -sk https://ping.preview.<domain>` → `401`; `curl -sk -H "Host: traefik-ee-platform" https://<ip>/api/rawdata` → not `200`; `Test-NetConnection <ip> -Port` 8090, 18888, 5442, 4317 → closed. Then `EE_ACME_STAGING=false`, `up -Server -Recreate`; `curl -s` (no `-k`) → `401`.
- [ ] **Step 8: Stop** for review.

### Task 4: Deploy an environment to the server

**Files:**
- Create: `deploy/env/compose.server.yml`
- Modify: `deploy/deploy.ps1` (`-Server`), `deploy/lib/EphemeralEnvs.Server.psm1`, `deploy/lib/EphemeralEnvs.Deploy.psm1` (`Invoke-EnvDeploy`, `Get-EnvComposeArgs`, `Wait-HttpOk`), `tests/deploy/Server.Tests.ps1`, `docs/environments.md`

**Interfaces:**
- Consumes: Task 3's `Use-DockerEnv -Server`, `Test-ServerTarget`, `Invoke-LocalEngine`.
- Produces:
  - `Get-ImageRef([string] $Image, [string] $Tag) -> string`: `ee/api:<tag>` locally, `$EE_REGISTRY/api:<tag>` on a server.
  - `Get-EnvUrls([string] $EnvName) -> @{ Web; Api; BrowserApi }`: server `https://x.preview.example.test`, `https://x-api.preview.example.test`, `https://x.preview.example.test/_api`; local `http://x.localhost:8080`, `http://x-api.localhost:8080` (twice).
  - `Get-EnvProbe([string] $EnvName, [ValidateSet('api','web')] [string] $Service) -> hashtable` splatted into `Wait-HttpOk -Url -HostName -Headers -TimeoutSeconds -SkipCertificateCheck`: server = public URL, Basic header, 180 s (first certificate), skip check only when staging; local = as today.
  - `Get-EnvComposeArgs` adds `-f <compose dir>/compose.server.yml` on a server.

- [ ] **Step 1: Write failing tests:** `Get-ImageRef`, `Get-EnvUrls`, `Get-EnvProbe` for both targets with the values above (header = `Basic ` + base64 of `qa:p$a#s=s w`); `Get-EnvComposeArgs` includes the override only on a server; a server deploy of code without `deploy/env/compose.server.yml` throws "older than stage 6a" with 0 `docker build` calls; a failed pull throws a message containing `public`.
- [ ] **Step 2: Run** Pester. Expected: FAIL.
- [ ] **Step 3: Write `deploy/env/compose.server.yml`:**
  - `image` of `migrate`, `seed`, `backfill`, `api`, `web`: `${EE_REGISTRY}/{migrator,api,web}:${EE_TAG}`;
  - `api` env `Cors__AllowedOrigins: https://${EE_ENV}.${EE_DOMAIN}`; `web` env `Api__PublicBaseUrl: https://${EE_ENV}.${EE_DOMAIN}/_api`; both `ASPNETCORE_FORWARDEDHEADERS_ENABLED: "true"`;
  - both routers: `entrypoints=websecure`, `tls=true`, `middlewares=preview-auth@docker`;
  - on `api`: router `ee-${EE_ENV}-webapi`, rule `Host(\`${EE_ENV}.${EE_DOMAIN}\`) && PathPrefix(\`/_api\`)`, service `ee-${EE_ENV}-api`, middlewares `preview-auth@docker,ee-${EE_ENV}-strip` (stripprefix `/_api`).
- [ ] **Step 4: Change `Invoke-EnvDeploy` for a server target:** always committed code (current mode behaves as `-Committed`, with a note about ignored local changes); build `--platform linux/amd64` and push inside `Invoke-LocalEngine`, skipped when `docker manifest inspect` finds the tag (unless `-Rebuild`); `docker compose --profile tools pull` before database and migrations; probes and the final summary use the URL functions; no local dashboard URLs, print the tunnel hint.
- [ ] **Step 5: Run** Pester; then locally `./deploy/deploy.ps1`. Expected: PASS and unchanged local output.
- [ ] **Step 6: On the server** (the user first: `docker login ghcr.io`; after the first push make the three packages public): `./deploy/deploy.ps1 -Server -Env demo`. Expected: browser asks the password once, the Web and widget work (create a product in the widget), Swagger "Try it out" calls `https`.
- [ ] **Step 7: Stop** for review.

### Task 5: The rest of the scripts, Bruno, docs

**Files:**
- Modify: `deploy/{destroy,list,db-update,db-reset,db-connect,backfill,prune-images}.ps1` (`-Server`), `deploy/lib/EphemeralEnvs.Deploy.psm1` (`Get-DeployedEnvs`, `Assert-EnvImages`, `Invoke-EnvDbReset`, `Invoke-EnvDbConnect`, `Select-UnusedEnvImages`, `Invoke-EnvImagePrune`), `tests/bruno/opencollection.yml`, `tests/bruno/.env.example`, `tests/bruno/package.json`, `tests/deploy/ImagePrune.Tests.ps1`, `tests/deploy/Server.Tests.ps1`, `README.md`, `docs/{environments,development,architecture,decisions,STATUS}.md`

**Interfaces:**
- Consumes: `Get-ImageRef`, `Get-EnvUrls`, `Get-EnvProbe`.
- Produces: `Select-UnusedEnvImages -Images -UsedTags [-Prefix 'ee']`.

- [ ] **Step 1: Write failing tests:** with `-Prefix ghcr.io/someone/ee` it selects that prefix's unused tags and no `ee/*` ones; every script above declares a `Server` switch (`(Get-Command <path>).Parameters.Keys`).
- [ ] **Step 2: Run** Pester. Expected: FAIL.
- [ ] **Step 3: Implement.** Server target: `list` shows `https` URLs; `Assert-EnvImages` is skipped (compose pulls); `db-reset` waits with `Get-EnvProbe`; `db-connect` prints the tunnel command and port instead of a laptop-local connection string.
- [ ] **Step 4: Bruno:** collection-level Basic auth from `BASIC_AUTH_USER` / `BASIC_AUTH_PASSWORD` (ignored by the apps locally); add `Authorization` to `--reporter-skip-headers`. Verify the syntax against the Bruno 4.4 docs.
- [ ] **Step 5: Run** Pester and `cd tests/bruno; npm test` against local `dev`. Expected: PASS.
- [ ] **Step 6: Acceptance on the server,** the spec's "Done when": Bruno green with `--env-var baseUrl=https://demo-api.preview.<domain> --env-var apiHost=demo-api.preview.<domain>`; `list -Server`, `db-reset -Server -Env demo`, `destroy -Server -Env demo`; local deploy still works.
- [ ] **Step 7: Docs and stop.** README: one line plus link. `docs/environments.md`: server section complete, with troubleshooting (certificate not issued → Traefik logs; package private; SSH key passphrase → `ssh-agent`). `docs/decisions.md`: platform changes on the server only by `platform.ps1 up -Server -Recreate`; server deploys committed code only. `docs/STATUS.md`: 6a done; for 6b: a server env deployed elsewhere has no local worktree, so `db-*` need one; max concurrent envs; image pruning on a schedule.

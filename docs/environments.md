# Ephemeral environments (stage 2: several envs on one machine)

An **environment** (env) is one branch of the app running on its own: Web + API containers and its own
PostgreSQL database, reachable at `http://<env>.localhost:8080` (Web) and `http://<env>-api.localhost:8080` (API).
Any number of envs run side by side on one Docker engine. All of them share a small **platform**: one Traefik
(routes by host name) and one PostgreSQL server (a database per env).

This is the local rehearsal of what CI will do later on a server: the same scripts, pointed at a remote engine.
Day-to-day development uses the same mechanism: your own env is called `dev` (see [The dev env](#the-dev-env)).

- [Requirements](#requirements)
- [Quick start](#quick-start)
- [The dev env](#the-dev-env)
- [The production env `prod`](#the-production-env-prod)
- [Platform](#platform)
- [Deploy](#deploy)
- [Env names](#env-names)
- [Images](#images)
- [List and destroy](#list-and-destroy)
- [Database](#database)
- [Telemetry: traces, logs, metrics](#telemetry-traces-logs-metrics)
- [Scale experiment: Data Protection keys](#scale-experiment-data-protection-keys)
- [How it is built](#how-it-is-built)
- [Troubleshooting](#troubleshooting)

## Requirements

- Docker Desktop with the **Linux engine**. The scripts set `DOCKER_CONTEXT=desktop-linux` themselves (unless
  `DOCKER_HOST` is set), so Docker Desktop may stay in Windows-containers mode.
- **PowerShell 7.2+** (`pwsh`). Windows ships only Windows PowerShell 5.1: `winget install Microsoft.PowerShell`.
  The scripts refuse to start in 5.1 (`#Requires -Version 7.2`).
- **Docker Compose 2.24+** (`docker compose version`; current Docker Desktop has it): `deploy/env/compose.yml`
  uses `env_file` with `required: false`, which older Compose rejects for every env.
- Git. No .NET SDK: images are built inside Docker.

## Quick start

```powershell
./deploy/deploy.ps1                  # the current branch as it is on disk -> http://<branch>.localhost:8080
./deploy/list.ps1                    # what runs where
./deploy/destroy.ps1 -Env <env>      # remove it completely
```

`deploy.ps1` prints the URLs at the end. The first deploy builds three images and takes a few minutes; later
deploys of the same commit take seconds.

Browsers resolve any `*.localhost` to your machine, no hosts file needed. PowerShell's `Invoke-WebRequest` does
not: use `curl.exe` or a `Host` header (see [Troubleshooting](#troubleshooting)).

## The dev env

The developer's env for whatever branch is checked out. You write and debug the code in the IDE against its
database; before a commit you run the same code in its containers, the way QA and CI will.

```
IDE (F5): Web localhost:5080 -> API localhost:5136 -+
                                                     +-> platform Postgres localhost:5442, database ee_dev
Docker:   dev.localhost:8080 -> dev-api.localhost  --+
```

1. `./deploy/deploy.ps1 -Env dev`: platform, database `ee_dev` with migrations and demo data, app containers.
2. Code and debug in the IDE (F5 on Api and Web, see [development.md](development.md#development-workflow)). Both
   use `ee_dev`. Run one of them only to see how the other copes without it (e.g. the Web with the API down).
3. Before a commit, `./deploy/deploy.ps1 -Env dev` again: the same code in containers (Release build, Linux,
   Production settings, Traefik).

- **No owner check for `dev`.** Any other env belongs to the branch that deployed it, and another branch needs
  `-Force`. `dev` follows the checkout: switch branches and deploy, no `-Force` (also from a detached HEAD). The
  summary shows which branch it runs.
- **The database only moves forward.** A deploy applies the branch's new migrations and seed sets, it never rolls
  anything back. If `ee_dev` has migrations the branch does not have (e.g. back on `master` after a branch with a
  new migration), get a clean database of the branch, in this order (`db-reset` uses the deployed images):

  ```powershell
  ./deploy/deploy.ps1 -Env dev
  ./deploy/db-reset.ps1 -Env dev
  ```

  The same two commands give a clean start between test rounds.
- **Coming from `deploy/local`** (removed in stage D1): its containers may still run and hold ports 5080/5081, so
  the Web from the IDE fails with "address already in use". Remove them and the old demo database once:
  `docker compose -p ephemeral-envs-local down --volumes`.
- The `dev` containers may keep running while you use the IDE (a few hundred MB); `./deploy/destroy.ps1 -Env dev`
  removes them with the database.
- After `db-reset`, an API running in the IDE fails the first request (or the first few) with 500, and the Web shows
  "API is unavailable": the reset dropped the database and closed every connection, and the API's connection pool
  still holds them. Npgsql drops a broken connection, so the next request works; no restart needed.

### Check that it works

1. `./deploy/deploy.ps1 -Env dev`. The first build takes a few minutes. Logs of the database steps are printed;
   first run: `Applying migration '..._InitialCreate'` and `applied 0001-products: inserted 5`, later runs:
   `No migrations were applied` and `Skipped 0001-products (already applied)`.
2. <http://dev.localhost:8080>: the 5 demo products, rendered server-side; the footer shows
   `Environment: dev · <container id>`.
3. `/Home/Widget`: add a product; DevTools -> Network shows the cross-origin calls to `dev-api.localhost:8080`.
   `/Home/Create` ("Add (form)"): the same through a server-side form; a blank name shows
   "The Name field is required.", a valid one returns to the list with the new product.
4. F5 on Api and Web in the IDE -> <http://localhost:5080> shows the same products, including the one from step 3.
5. Seed never overwrites: change one demo product and delete another
   (`./deploy/db-connect.ps1 -Env dev -Psql`), then `./deploy/db-update.ps1 -Env dev` -> nothing changes;
   `./deploy/db-update.ps1 -Env dev -Restore` -> the deleted row is back, the changed one stays changed.
6. `./deploy/db-reset.ps1 -Env dev` -> exactly the 5 demo products again.
7. <http://dev-api.localhost:8080/swagger> works; `curl.exe http://dev-api.localhost:8080/health/live` and
   `/health/ready` return 200.
8. Database down (stops it for every env):

   ```powershell
   docker stop ee-platform-postgres-1
   curl.exe -i http://dev-api.localhost:8080/health/ready   # 503
   curl.exe -i http://dev-api.localhost:8080/health/live    # 200
   # http://dev.localhost:8080 -> "API is unavailable right now." (the API returned 500 ProblemDetails)
   docker start ee-platform-postgres-1
   ```

9. Telemetry: the trace id from step 8's message opens its trace in <http://localhost:18888> (see
   [Find a failed request](#find-a-failed-request)); a normal page load shows Web → API → Postgres in one trace.

## The production env `prod`

A long-running env that plays production (stage 4a). The names `prod` and `production` are treated as production by the
scripts:

| Command | On a production env |
|---|---|
| `deploy.ps1`, `db-update.ps1` | migrations as usual, **no seed** |
| `db-update.ps1 -Restore`, `db-reset.ps1` | **refused**: production data is repaired forward, never recreated |
| `destroy.ps1` | needs `-Force` |
| `deploy.ps1` with uncommitted changes | **refused** (`-Committed`, or `-Force`): production runs a commit |
| `platform.ps1 down -RemoveData` | **no guard**: it drops the databases of **all** envs, `prod` included |
| Bruno collection | **never run it against `prod`**: it writes |

Deploy it from an up-to-date `master` (the env belongs to the branch that deployed it):

```powershell
git switch master; git pull
./deploy/deploy.ps1 -Env prod
```

**Data**, once, after the first deploy (1,000,000 products; add `-v count=100000` for fewer; a second run inserts
nothing):

```powershell
$env:DOCKER_CONTEXT = 'desktop-linux'
Get-Content -Raw deploy/prod-data.sql |
    docker compose -p ee-platform -f deploy/platform/compose.yml exec -T postgres psql -U postgres -d ee_prod -v ON_ERROR_STOP=1
```

**Load**, in a second terminal: creates a product, reads it back and reads the first page, every 500 ms; prints each
failed call and the totals every 10 s. Ctrl+C stops. It writes, so the table grows.

```powershell
./deploy/load.ps1 -Env prod
```

**See old code on the new schema:** `./deploy/deploy.ps1 -Env prod -PauseAfterMigrate` stops after the migrations while
the previous version still serves, which is what a rolling update does in real production. Watch the load output and the
telemetry dashboard (<http://localhost:18888>), then press Enter to roll out the new version. Ctrl+C at the prompt
leaves the env like that: new schema, previous version. What a deploy breaks on its own, without any schema change, is
in [migrations.md](migrations.md#baseline-what-a-deploy-does-by-itself-2026-12-04).

## Platform

```powershell
./deploy/platform.ps1 up             # start Traefik, Postgres, the telemetry dashboard (deploy.ps1 does this when needed)
./deploy/platform.ps1 down           # stop them; envs stay deployed but are unreachable until the next up
./deploy/platform.ps1 down -RemoveData   # also drop the Postgres volume = the databases of ALL envs
```

| Port | What | Override |
|---|---|---|
| 8080 | All envs: `<env>.localhost:8080`, `<env>-api.localhost:8080` | `EE_PROXY_PORT` |
| 8090 | Traefik dashboard <http://localhost:8090/dashboard/> (routes, services, replicas) | `EE_DASHBOARD_PORT` |
| 5442 | Shared Postgres for SQL clients and the IDE (database `ee_dev`, see [development.md](development.md#database)) | `EE_PLATFORM_DB_PORT` |
| 18888 | Telemetry dashboard (Aspire) <http://localhost:18888>, see [Telemetry](#telemetry-traces-logs-metrics) | `EE_OTEL_DASHBOARD_PORT` |
| 4317 | OTLP gRPC for apps run from the IDE (envs use `otel:4317` inside the network) | `EE_OTLP_PORT` |

Postgres superuser: `postgres` / `postgres` (override with `EE_PG_ADMIN_PASSWORD`). Both dashboards, Postgres and the
OTLP port listen on `127.0.0.1` only, so other machines on your network cannot reach them; port 8080 is open to the
network. The dashboards (no login), the open Postgres and OTLP ports and this password are **local only**; the server
does not publish them (see below).

On the Hetzner server the same platform runs with `./deploy/platform.ps1 up -Server`: HTTPS with a wildcard certificate,
a password for every env, a real Postgres password, dashboards only through an SSH tunnel
(`deploy/platform/compose.server.yml`, settings in `.ee/server.env`; step by step in [server.md](server.md)).
`-Recreate` applies a changed setting or compose file there.

An env goes to the server with `./deploy/deploy.ps1 -Server -Env <name>`: committed code only, images built locally
and pushed to `EE_REGISTRY`, pulled by the server (`deploy/env/compose.server.yml` is added to the env's compose file),
`https://<env>.preview.<domain>` and `https://<env>-api.preview.<domain>`, both behind the password. The page's script
calls the API as `https://<env>.preview.<domain>/_api`, so the browser already has the password ([server.md](server.md)).

Compose project `ee-platform`, network `ee-platform` (every env joins it), volume `ee-platform-pgdata`.
`platform.ps1 up` never recreates a running container, so it is safe to run at any time. After a change to
`deploy/platform/compose.yml` run `platform.ps1 down`, then `up`: envs keep running and answer again.

## Deploy

Three ways to choose the code:

| Command | Code | Images | Typical use |
|---|---|---|---|
| `./deploy/deploy.ps1` | Current branch **as it is on disk**, uncommitted changes included | Clean tree: `ee/*:<sha12>`, built once per commit. Uncommitted changes: `ee/*:wt-<env>`, rebuilt every time | "Show me what I am working on" |
| `./deploy/deploy.ps1 -Committed` | Current branch's **HEAD commit only**, checked out into `.ee/worktrees/<env>` | `ee/*:<sha12>` | Exactly what CI will deploy |
| `./deploy/deploy.ps1 -Branch <b>` | **Another branch's** commit, in `.ee/worktrees/<env>`; your checkout is not touched | `ee/*:<sha12>` | Look at a colleague's branch |

`-Branch` looks for a local branch first, then `<remote>/<b>` (also accepts `origin/<b>`). It never fetches:
run `git fetch` first if the branch is new. A dirty deploy is labelled `<sha>+dirty` and prints a yellow warning.

Parameters:

| Parameter | What |
|---|---|
| `-Env <name>` | Env name instead of the one derived from the branch. Must already be in normal form (see [Env names](#env-names)) |
| `-Force` | Take over an env that runs another branch (not needed for `dev`) |
| `-Rebuild` | Build the images even if `ee/*:<sha12>` exist |
| `-ApiReplicas <n>`, `-WebReplicas <n>` | Replicas, 1-10 (default 1) |
| `-NoSharedKeys` | Do not share Data Protection keys between Web replicas: for the [scale experiment](#scale-experiment-data-protection-keys) |
| `-Flags <list>` | Feature flag overrides for this env, see [Feature flags](#feature-flags) |

What a deploy does, in order:

1. Resolve the branch and commit, derive the env name. **One env = one branch**: deploying another branch onto
   a name that is taken stops with "Env 'x' was deployed from branch 'y' (you are deploying 'z'). Use -Force to replace it."
   Which branch deployed an env is read from its containers' label `ee.branch`. Env `dev` is the exception, see
   [The dev env](#the-dev-env).
2. Build the images, unless `ee/*:<sha12>` already exist.
3. Start the platform if it is not running.
4. Create the database and role `ee_<env>` if they do not exist (`REVOKE CONNECT ... FROM PUBLIC`: an env role
   cannot open another env's database).
5. Run `migrate`, then `seed` (stage 1 migrator image). The database password is the one the running `api` uses; a
   new random one only when nothing is running (first deploy). A re-deploy never changes it: the previous version
   still serves at this point and would lose its connection to the database.
6. Start (or update) `api` and `web` with the replica counts, remove containers that should not be there.
7. Wait until `/health/ready` (API) and `/` (Web) answer through Traefik.
8. Run the pending **backfills** (`backfill` service; also after `db-update` and `db-reset`): data migrations of old
   rows, only now that the apps of this release are the ones serving. Production envs get them too. A commit from
   before backfills existed has no such service in its compose file and the step is skipped. Then print the URLs.
   `deploy.ps1 -SkipBackfill` leaves them for **`./deploy/backfill.ps1 -Env <env>`**, which runs them on their own
   with progress (`-BatchSize`, `-BatchDelayMs`): the way to run a long one next to `load.ps1`.

Re-deploying an env **keeps its data**: migrations and new seed sets are applied, rows changed by hand stay.
If `migrate` or `seed` fails, steps 6-7 do not run, so the running version keeps serving with its old password.
To start from a clean database use `db-reset` (below).

## Feature flags

Each app declares its flags with their defaults in its `appsettings.json` (section `FeatureManagement`, all off).
`-Flags` turns flags on or off **for one env**, at deploy time; the image stays the same, so envs with different
flags share `ee/*:<sha12>`.

```powershell
./deploy/deploy.ps1 -Env demo -Flags ProductStats,NewBadge     # on in every app that declares them
./deploy/deploy.ps1 -Env demo -Flags Web:ProductStats          # only the Web
./deploy/deploy.ps1 -Env demo -Flags ProductStats,Api:ProductStats=false   # error: set twice for Api
```

| Item | Means |
|---|---|
| `Name` | on, in every app that declares it |
| `Name=false` (`true`) | off (on) |
| `Api:Name`, `Web:Name=false` | only in that app |

- Names and prefixes are case-insensitive (`api:productstats` works). A name no app declares, a prefixed flag the
  app does not declare, a value other than `true`/`false` or a flag given twice for one app **stops the deploy
  before anything is built**, with the list of declared flags. With `-Committed`/`-Branch` the flags are checked
  against the commit itself, before the env's worktree moves, so a failed deploy leaves the env as it was.
- The overrides reach the apps as `FeatureManagement__<Name>=true|false` from `.ee/envs/<env>/api.flags.env` and
  `web.flags.env` (git-ignored, generated) and are recorded in the label `ee.flags`
  (`Api:ProductStats=true;Web:NewBadge=true;...`). `list.ps1` shows it in the **Flags** column; empty = defaults.
- The label is the state: `db-reset` and `db-update` regenerate the files from it, so recreated containers keep
  their flags. A re-deploy **without** `-Flags` goes back to the defaults.
- Flags are fixed for the life of the containers: change them with a new deploy (runtime flags: stage FF2). In the
  IDE, flags come from `appsettings*.json` and switch without a restart (see
  [development.md](development.md#run-with-a-flag-from-the-ide)).
- A commit whose `deploy/env/compose.yml` predates flags deploys fine: `-Flags` is ignored with a yellow warning.

### Walkthrough

The flags of this PoC: `ProductStats` (API `GET /products/stats`, stats panel on the Web's list, stats bar in the
widget) and `NewBadge` (Web only: "New" badge on products created in the last 24 hours; the demo data is older,
add a product to see it).

1. Same code, flags off and on:

   ```powershell
   ./deploy/deploy.ps1 -Env ff-off
   ./deploy/deploy.ps1 -Env ff-on -Flags ProductStats,NewBadge
   ```

   - `http://ff-off.localhost:8080`: no panel, no badge; `/Home/Widget`: no bar;
     `curl.exe -i http://ff-off-api.localhost:8080/products/stats` -> 404, `/features` -> `{"productStats":false}`.
   - `http://ff-on.localhost:8080`: stats panel (`5 products · average 12.52 · newest ...`); add a product
     (`/Home/Widget`) -> it gets the **New** badge and the widget bar updates; `/products/stats` -> 200.
   - On a clean tree both run the same images `ee/*:<sha12>` (a dirty tree builds `wt-<env>` per env).
2. The Web's flag on, the API's off: `./deploy/deploy.ps1 -Env ff-e -Flags Web:ProductStats` -> the panel says
   "Statistics are not available (feature off in the API).", the products are listed.
3. `./deploy/list.ps1` -> the Flags column of the three envs.
4. `./deploy/db-reset.ps1 -Env ff-on` -> the panel is still there.
5. `./deploy/deploy.ps1 -Env ff-on` (no `-Flags`) -> panel gone, Flags column empty.
6. `./deploy/deploy.ps1 -Env ff-x -Flags Nope` -> fails at once: `Unknown flag 'Nope'. Declared: Api: ProductStats; Web: ProductStats, NewBadge.`
7. Clean up: `./deploy/destroy.ps1 -Env ff-off` (and `ff-on`, `ff-e`), then `./deploy/prune-images.ps1`.

### Life cycle of a flag (introduce, release, retire)

The flag `ProductCount` (the count in the heading of the Web's product list, `Products (5)`) went through its whole
life in three commits. To replay it, check out each commit (`git switch --detach <sha>`; a detached HEAD needs
`-Env`), deploy it, and go back with `git switch -`:

| Commit | Default in Web `appsettings.json` | `deploy.ps1 -Env ff-h` | With `-Flags` |
|---|---|---|---|
| `f4fa363` introduce | `false` | `Products` | `-Flags ProductCount` -> `Products (5)` |
| `3247a08` release | `true` | `Products (5)` | `-Flags ProductCount=false` -> `Products` (kill switch) |
| `c5920ab` retire | gone (no flag, no check in code) | `Products (5)` | `-Flags ProductCount` -> `Unknown flag 'ProductCount'. Declared: ...` |

(The count itself was removed later, when the list got paging: it would only have counted the page.)

Release is a config change only, so it can be rolled back without a code change. Retire removes the check, the
constant and the config entry together; the architecture test fails if the config entry is left behind (see
[development.md](development.md#retire-a-flag)).

## Env names

Derived from the branch, or given with `-Env`:

1. A leading `feature/`, `bugfix/`, `hotfix/`, `fix/`, `story/` or `chore/` is dropped (any case).
2. Lowercase; every run of characters other than `a-z0-9` becomes one `-`; no `-` at the start or the end.
3. At most **30** characters. A longer name is cut to 25 characters, back to the last `-` inside them, then
   gets `-` + 4 hex characters of the SHA-1 of the full name, so two long branches never collide.

| Branch | Env |
|---|---|
| `master` | `master` |
| `feature/Add-X_2` | `add-x-2` |
| `feature/14074-introduce-theme-specific-navigation` | `14074-introduce-theme-9dc9` |
| `my/feature/x` | `my-feature-x` |

`platform` is reserved, and a name may not end with `-api`: env `x` serves its API at `x-api.localhost`, so an
env `x-api` would serve its Web at the same host. `-Env` must already be in normal form; otherwise the error
suggests the right one.
The database and role are `ee_<env>` with `-` replaced by `_`.

## Images

- `ee/api`, `ee/web`, `ee/migrator`, tagged `<sha12>` (first 12 characters of the commit) or `wt-<env>` for a
  deploy with uncommitted changes.
- An image is built **once per commit** and reused by every env on that commit. Everything env-specific
  (name, database, URLs, password) comes from environment variables at start-up.
- `destroy` removes `wt-<env>` images but keeps `<sha12>` ones: another env may run the same commit.
  To free the space:

  ```powershell
  ./deploy/prune-images.ps1   # removes ee/* images whose tag no deployed env uses
  ```

  It keeps the migrator image of every deployed env (no container runs it, but `db-update` and `db-reset` need
  it) and never touches images outside `ee/*`. Plain `docker image prune` cannot filter by name.

## List and destroy

```powershell
./deploy/list.ps1
```

One row per env: branch, commit (`+dirty` = uncommitted changes were deployed), deploy time (UTC), running/total
API and Web replicas, flag overrides (`ee.flags`, empty = defaults), Web URL. Everything is read from the
containers' labels, there is no state file. A
database `ee_*` without containers (a deploy that failed half-way) is listed as `(database only)`.

```powershell
./deploy/destroy.ps1 -Env <env>
```

Removes containers, network and volumes of `ee-<env>`, the database and role, the worktree
`.ee/worktrees/<env>`, the generated flag files `.ee/envs/<env>` and the `wt-<env>` images. Every step tolerates "already gone": it cleans up a half-deployed
env, and running it twice is fine. The platform and other envs are not touched.

## Database

```powershell
./deploy/db-connect.ps1 -Env <env>         # connection strings for localhost:5442
./deploy/db-connect.ps1 -Env <env> -Psql   # psql on ee_<env> inside the Postgres container (no port, no password)
./deploy/db-update.ps1 -Env <env>          # new migrations and new seed sets; apps keep running
./deploy/db-update.ps1 -Env <env> -Restore # also re-insert deleted demo rows
./deploy/db-reset.ps1 -Env <env>           # drop -> create -> migrate -> seed, new password, restart api + web
```

- `db-connect` prints two strings: as the env role `ee_<env>` (the password changes with `db-reset`, and with a
  deploy of an env that was not running, so the string is valid until then) and as the superuser `postgres` (local only).
- `db-update` uses the env's deployed migrator image and current password. Seed
  only inserts rows whose key is missing, so data changed by hand is never overwritten. For new code, deploy.
- `db-reset` loses everything in `ee_<env>`. It brings the env back exactly as deployed: same images, replica
  counts, keys mode, feature flags and deploy time. Use it between test rounds.
- These scripts need a deployed env; for a `(database only)` one they say "deploy it first".

| You want | Run | Data changed by hand |
|---|---|---|
| new migrations and seed sets of the deployed code | `db-update.ps1` (a deploy does it too) | untouched |
| deleted demo rows back | `db-update.ps1 -Restore` | edited and added rows untouched |
| a clean start between test rounds | `db-reset.ps1` | all lost: only migrations + seed sets |

### Demo data

Seed set `0001-products` (`src/EphemeralEnvs.DbTool/Seeding/Sets/Seed0001Products.cs`). The ids are fixed, so QA,
tests and later sets can refer to them:

| Id | Name | Price |
|---|---|---|
| `0196a000-0000-7000-8000-000000000001` | Notebook A5 | 4.50 |
| `0196a000-0000-7000-8000-000000000002` | Ballpoint pen | 1.20 |
| `0196a000-0000-7000-8000-000000000003` | Desk lamp | 34.99 |
| `0196a000-0000-7000-8000-000000000004` | USB-C cable 1 m | 9.90 |
| `0196a000-0000-7000-8000-000000000005` | Coffee mug | 12.00 |

- A set runs **once per database**: applied sets are recorded in the journal table `__db_tool_history`
  (`name`, `kind` = `seed`, `applied_at`). Later runs log `Skipped 0001-products (already applied)`.
- It **never updates** existing rows. `seed --restore` (`db-update.ps1 -Restore`) runs every set again and inserts
  only the rows whose id is missing.
- It refuses to run when `App__EnvironmentName` is missing, blank or `production`/`prod`. Exit codes: `0` success,
  `1` failure (guard, database, invalid seed data), `2` usage error.

## Telemetry: traces, logs, metrics

Every service (Api, Web, DbTool's `seed`) sends OpenTelemetry data to the platform's **Aspire Dashboard**,
<http://localhost:18888>: from the envs' containers and from the IDE (F5), see
[development.md](development.md#telemetry). **On the server** the same name `otel` is Grafana's `otel-lgtm` (stored in a
volume, with dashboards): see [grafana.md](grafana.md); this section describes the local Aspire.

- **Traces** (the main thing): one trace per request, with every step: the Web's request, its HTTP call to the API,
  the API's request, the Postgres commands with their SQL. A failed step is red and keeps its exception
  (span → **Events** → `exception`). `/health/*` probes are not traced. A deploy adds one trace
  `EphemeralEnvs.DbTool: seed`.
- **Structured logs**: what the code logs, each line linked to its trace. Successful requests in the envs log
  nothing (levels `Warning` for ASP.NET Core and EF Core), so this list fills up with warnings, errors and
  start-up lines; from the IDE (`Development`) also every EF Core SQL command.
- **Metrics**: request counts and durations, HttpClient, .NET runtime, Npgsql, Polly (retries, breaker events).
- Every item carries `service.name` (`EphemeralEnvs.Api`, `.Web`, `.DbTool`) and `deployment.environment.name` (the
  env, `local` for the IDE). The same service from two places (container and IDE) gets a suffix, e.g.
  `EphemeralEnvs.Api-75aceaad`.
- Data lives **in memory** only: restarting the dashboard (`platform.ps1 down`/`up`, Docker restart) clears it.
  Stored telemetry is on the server, in Grafana (see above). The banner "Endpoint is unsecured" is expected: local only, no auth.

### Find a failed request

Error messages carry the trace id: on the Web's pages "API is unavailable right now. (trace 4bf92f35…)" and
"Statistics are unavailable right now. (trace …)"; in the widget its API errors that got an answer, e.g. a server
error "An error occurred while processing your request. (trace …)". With the id:

| Open | How |
|---|---|
| the trace | `http://localhost:18888/traces/detail/<id>` |
| only its logs | `http://localhost:18888/structuredlogs?traceId=<id>` |
| in the lists | **Filters** → add filter `TraceId contains <id>` (the **Filter…** box searches names, not ids) |

Walkthrough:

1. `docker stop ee-platform-postgres-1` (stops the database of every env).
2. Open <http://dev.localhost:8080>: "API is unavailable right now. (trace …)". Copy the id.
3. Open `http://localhost:18888/traces/detail/<id>`: the Web's `GET` → its `HTTP GET` to `dev-api:8080` (500) →
   the API's `GET products` → the failed Postgres step with its exception: right after the stop it is `postgresql`
   with `57P01: terminating connection due to administrator command` (the API's pooled connection was closed), on
   later requests `CONNECT ee_dev` (the database does not answer). EF retries (stage R1), so the API's span has
   **several** failed Postgres steps, not one. **View logs** on the trace (or the logs URL
   above) shows the Web's warning `API call failed; showing the page without products`.
4. `docker start ee-platform-postgres-1`.

The widget calls the API straight from the browser and the browser sends no spans of its own. When the API does not
answer at all, no service records the call, so the widget shows "API is unavailable" **without** a trace id: the
container is stopped, a network or CORS error, or the API is unhealthy (Postgres down: `/health/ready` fails, Traefik
takes the API out of rotation within ~5 s and answers 503 itself). Use the Web's page instead: its trace starts at
the Web and shows the failed call.

## Check an env with the Bruno collection

`cd tests/bruno; npm ci && npm test` runs the API checks against `dev`; for another env:
`npm test -- --env-var baseUrl=... --env-var apiHost=...`.
The run needs `QA_TOKEN` (any fake value in `tests/bruno/.env`), otherwise it is red.
Details: [development.md](development.md#api-tests-with-bruno).

## Resilience experiments

Flaky, slow and stopped API, a POST under chaos, `db-reset` with EF retries, two API replicas: the chaos switch (`PUT
/chaos`, on in every env) and the walkthroughs are in [resilience.md](resilience.md).

## Scale experiment: Data Protection keys

The Web's server-side form (`/Home/Create`) carries an **antiforgery token**, encrypted with ASP.NET Core Data
Protection keys. Each Web replica creates its own keys unless they are shared, so a token issued by one replica
cannot be read by another one.

1. Deploy two Web replicas **without** shared keys:

   ```powershell
   ./deploy/deploy.ps1 -WebReplicas 2 -NoSharedKeys
   ```

2. Open `http://<env>.localhost:8080/Home/Create`, fill the form, submit. Result: **400 Bad Request**. The footer
   shows which replica (container host name) served the page.

   It fails every time, not "half of the time": Traefik balances round robin, so with one browser the GET (form)
   and the POST (submit) always go to different replicas. With many users it would look random.

3. Deploy again **with** shared keys (the default):

   ```powershell
   ./deploy/deploy.ps1 -WebReplicas 2
   ```

   Submit again: the product is added. Both replicas read the keys from one volume (`dpkeys`, mounted at
   `/keys`, `DataProtection__KeysPath`), so any replica can check any token. The footer still alternates.

The API keeps no such state: `-ApiReplicas 2` just works. On a server with several machines the keys will
need a shared store (database, blob storage), not a Docker volume.

## How it is built

```
deploy/
  deploy.ps1, destroy.ps1, list.ps1,          scripts: parse parameters, call the module
  db-update.ps1, db-reset.ps1, db-connect.ps1,
  platform.ps1, prune-images.ps1
  lib/EphemeralEnvs.Deploy.psm1               all logic (Pester tests: tests/deploy/)
  platform/compose.yml                         project ee-platform: Traefik + Postgres
  env/compose.yml                              project ee-<env>: migrate, seed, api, web
```

Two compose files because they have different lifecycles: the platform is started once and outlives every env;
an env is created and destroyed many times a day. Recreating Traefik or Postgres on every deploy would cut off
all other envs.

An env uses `env/compose.yml` **from the deployed commit** (from the worktree for `-Committed`/`-Branch`), so
older branches keep deploying with the file they were written for. That makes the platform an interface. Its
contract with the env file is:

- network `ee-platform`, Postgres reachable on it as `postgres:5432` with a superuser `postgres`;
- OTLP gRPC reachable on it as `otel:4317` (the Aspire Dashboard locally, Grafana's `otel-lgtm` on the server; the name is the contract);
- Traefik entrypoint `web`, docker provider with `traefik.enable=true` labels;
- variables `EE_ENV`, `EE_DB`, `EE_TAG`, `EE_DOMAIN`, `EE_PROXY_PORT`, `EE_DB_PASSWORD`, `EE_DP_KEYS_PATH`,
  `EE_FLAGS`, `EE_API_FLAGS_FILE`, `EE_WEB_FLAGS_FILE` and the `ee.*` labels the scripts read (`ee.env`,
  `ee.branch`, `ee.commit`, `ee.source`, `ee.deployed-at`, `ee.flags`). The flag files are optional
  (`required: false`), so an env file that reads them also works with a module that does not set them.

**Change the contract only backward-compatibly** (add, do not rename or remove), or every branch created
before the change stops deploying until it is rebased.

## Server (Hetzner)

Environments reachable from the internet run on a server created with Terraform ([server.md](server.md) builds it
from zero). Settings live in `.ee/server.env` (template `deploy/server.env.example`); every script takes `-Server`:

```powershell
./deploy/platform.ps1 up -Server               # once: Traefik + HTTPS certificate + Postgres on the server
./deploy/deploy.ps1 -Server -Env demo           # committed code: build here, push to ghcr.io, the server pulls
./deploy/list.ps1 -Server                       # https URLs
./deploy/db-reset.ps1 -Server -Env demo         # also db-update, backfill
./deploy/db-connect.ps1 -Server -Env demo       # prints the SSH tunnel command; -Psql opens psql on the server
./deploy/destroy.ps1 -Server -Env demo          # containers, database, role, local worktree
./deploy/destroy.ps1 -Server -Branch feature/x  # every env deployed from that branch (exact name; none = nothing to do)
./deploy/list.ps1 -Server -Branch feature/x -Names   # only the env names of that branch, one per line (for scripts)
./deploy/list.ps1 -Server -Json                 # the envs as one JSON array (Env, Branch, Commit, DeployedAt, Flags, Url), for scripts
./deploy/prune-images.ps1 -Server               # images the server pulled and no env uses
```
What differs from local: `https://<env>.preview.<domain>` and `https://<env>-api.preview.<domain>` behind one password
(user `qa`); only the committed code is deployed; the dashboards, Postgres and OTLP are reachable only through an SSH
tunnel ([how](server.md#8-start-the-platform-on-the-server)); the platform changes only with `platform.ps1 up -Server -Recreate`. `destroy` does not delete the images from
the registry (ghcr.io keeps them; delete old ones on GitHub). A `-Server` command on an env needs its worktree
`.ee/worktrees/<env>` on this machine (it is made by the deploy that ran here).

**Bruno against the server** (the password goes through `.env`, see [development.md](development.md#api-tests-with-bruno)):
```powershell
cd tests/bruno; $env:BASIC_AUTH_USER='qa'; $env:BASIC_AUTH_PASSWORD='<password>'
npx bru run --env dev --env-var baseUrl=https://demo-api.preview.<domain> --env-var apiHost=demo-api.preview.<domain> --reporter-skip-headers X-QA-Token Authorization
```

### Preview from GitHub

The workflow **preview** (`.github/workflows/preview.yml`) runs the same scripts on a GitHub runner against the server.
One-time setup (key, Environment `preview`, package access): [server.md](server.md#10-ci-deploy-from-github).

| You do | What happens |
|---|---|
| **Actions > preview > Run workflow**, `deploy`, a branch (env name empty = from the branch) | Builds the commit, pushes to ghcr.io, deploys, runs the Bruno smoke test, posts **one comment** with the links in the open PR of the branch |
| Push to a branch that **has an env** | The env is redeployed, the same comment is edited. A branch with no env: nothing happens (green) |
| Run workflow, `destroy` | Removes the env (or all envs of the branch); the comment says so |
| Run workflow, `list` | Changes nothing: a table of **every env on the server** (env, branch, flags, commit, time, link) in the summary of the run |
| **Close or merge the PR** | Removes every env of the head branch with the scripts of the **base** branch tip; the comment becomes "Preview removed" |

**Flags and several envs of one branch.** The field `flags` of Run workflow takes what `deploy.ps1 -Flags` takes, switching
flags **on**: `ProductStats` (on in Api and Web), `Web:NewBadge` (only Web), `ProductStats=false` (off); empty = the
defaults of `appsettings.json`, all off. With the field `env` that gives variants of one branch to compare, e.g. run
twice from the same branch: `env=flag-on`, `flags=ProductStats` and `env=flag-off`, no flags. Each env has its own
comment (with a `Flags:` line). **A push keeps each env's flags** (read from its label `ee.flags`, the Flags column of
`list`), so it does not turn them off. Change the flags of an env by running `deploy` again with the same `env`.
Keep a few envs per branch: the server has 4 GB and no memory limits yet.

A failed smoke test turns the job red but **the env stays** (to look at); the comment says `failed`. The input `force`
allows an env owned by another branch (deploy over it, or destroy it). A pull request from a fork is ignored. Logs hold no IP, password or key (checked
on the acceptance run; the derived Authorization header is masked). Several runs for one env wait in a queue, none is
cancelled. Locally, `db-*` on an env that CI deployed need its worktree on this machine: deploy it here once, or use
`-Server` only for `list`/`destroy`.

**Server problems.**
- *The certificate is not issued* (the browser warns, `ssh ee-server docker exec ee-platform-traefik-1 ls -la /acme` shows
  0 bytes): `ssh ee-server docker logs ee-platform-traefik-1`; with `EE_ACME_STAGING=true` the certificate is a test one.
- *A CI step fails with `exit code 1` right after a script printed success*: a native command left a non-zero
  `$LASTEXITCODE` (GitHub's pwsh ends a step with it); probes must reset it, like `Test-DockerImage`.
- *The workflow cannot push images (`403`)*: the repository needs **Write** under the package's *Manage Actions access*
  (`ee/api`, `ee/web`, `ee/migrator`).
- *The pull fails*: the packages `api`, `web`, `migrator` on ghcr.io must be public.
- *A push answers 403 on a manifest*: already handled (no attestations); `docker login ghcr.io` again if the token expired.
- *ssh asks for a key passphrase on every command*: load the key once with `ssh-agent`, see [server.md](server.md).
- *The address does not open, `curl --resolve` works*: stale DNS cache of the router, see [server.md](server.md#troubleshooting).

### Nightly cleanup

The workflow **cleanup** (`.github/workflows/cleanup.yml`) removes what is certainly unused on the server and reminds
about the rest. It runs every night at 02:17 UTC (GitHub may start it later), and from **Actions > cleanup > Run workflow**.

| What on the server | When | What happens |
|---|---|---|
| Env `prod` / `production` | always | Nothing, not even a reminder |
| Env with a closed (or merged) PR of its branch | closed after the env's last deploy, and no open PR | **Destroyed**, its preview comment says "removed" |
| Any other env | not deployed for 7 days or more | A **reminder** comment in the open PR (without one: only in the summary). Never removed for its age |
| Database without an env | older than 24 hours | **Dropped**, with its role |
| Images pulled to the server | no env uses the tag | **Removed** |

A dry run lists only the images that are unused now; a real run also removes the images of the envs it destroys first.
An env that was deployed again while the cleanup was running is left alone (the run is red and says so).

Pull requests of forks do not count. A successful deploy or a destroy of the env deletes its reminder, so a later stale
period notifies again. The reminder is one comment per env; later nights only update the number of days.

**Run workflow** is a dry run by default: the summary says what would happen, nothing changes. Switch `dry_run` off to
clean for real; `stale_days=0` reminds about every env (to try it without waiting). From this machine you can look, with
the settings of `.ee/server.env` and a logged-in `gh`:

```powershell
$env:GITHUB_REPOSITORY = '<owner>/<repo>'
./deploy/ci/cleanup.ps1 -DryRun
./deploy/ci/cleanup.ps1 -DryRun -StaleDays 0
```

Clean for real only through the workflow: from your machine the comments would be written under your name, and the
cleanup and the preview workflow only edit and delete comments of `github-actions[bot]`.

If anything cannot be read (envs, databases, pull requests), the run is red and nothing is removed. If one removal
fails, the others still run, the run ends red and the summary names it; GitHub mails about a failed scheduled run.
**GitHub switches a schedule off after 60 days without activity in a public repository**: switch it on again on the
Actions page. The schedule runs the file on the default branch only.

## Troubleshooting

**"Failed executing DbCommand ... `__EFMigrationsHistory`" on the first deploy.** Expected: the migration bundle
first asks for the migration history table, which a new database does not have yet; EF logs that query as
failed, then creates the table and applies the migrations. The deploy succeeds. It appears only on a fresh
database.

**The dev env's database has migrations of another branch.** After a switch from a branch with a new migration,
`ee_dev` still has it: the containers and the IDE usually work, but `dotnet ef migrations list` shows a migration
the branch does not know, and the next migration of this branch may conflict. Get a clean database of the branch:
`./deploy/deploy.ps1 -Env dev`, then `./deploy/db-reset.ps1 -Env dev` (see [The dev env](#the-dev-env)).

**First request from the IDE fails after `db-reset`.** Expected, see [The dev env](#the-dev-env): refresh.

**Port 8080 is taken.** Choose another port for the session and restart the platform with it:

```powershell
$env:EE_PROXY_PORT = '8081'
./deploy/platform.ps1 down
./deploy/deploy.ps1      # starts the platform on 8081, prints http://<env>.localhost:8081
```

Keep the variable set for every later deploy in that shell (or set it as a user environment variable), and
re-deploy envs deployed before the change: the API's CORS origin and the public API URL include the port.

**`*.localhost` does not resolve in PowerShell.** Browsers and `curl.exe` resolve it, the Windows resolver
behind `Invoke-WebRequest` does not. Use either:

```powershell
curl.exe http://master-api.localhost:8080/health/ready
Invoke-WebRequest http://localhost:8080/health/ready -Headers @{ Host = 'master-api.localhost' }
```

**No trace for a trace id.** It arrives a few seconds after the request (sent in batches). Still missing: the
dashboard was restarted since (data in memory), or the API's part is still running (a database connect timeout
takes up to 15 s; spans are sent when they end). See [Find a failed request](#find-a-failed-request).

**404 page not found (plain text).** That is Traefik: no env answers to this host name. Check the name with
`./deploy/list.ps1`; right after a deploy Traefik needs a second or two to pick up the containers.

**"Docker engine is 'windows', expected 'linux'".** `DOCKER_HOST` is set to the Windows engine; unset it (the
scripts use `DOCKER_CONTEXT=desktop-linux` themselves).

**A script stops with a `#requires` error about version 7.2.** You are in Windows PowerShell 5.1: run it from
`pwsh` (see [Requirements](#requirements)).

**Branch not found with `-Branch`.** The scripts never fetch: `git fetch`, then deploy again. A name found on
two remotes needs the remote: `-Branch origin/<b>`.

**Platform stopped while envs were running.** `platform.ps1 down` keeps the network `ee-platform` while env
containers are attached to it; after `platform.ps1 up` the envs answer again, nothing to redeploy.

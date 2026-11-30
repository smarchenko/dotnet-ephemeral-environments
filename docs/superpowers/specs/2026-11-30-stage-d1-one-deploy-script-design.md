# Stage D1: One deploy script (drop `deploy/local`)

Status: design, 2026-11-30. Parent: [branch deployment design](2026-11-11-branch-deployment-design.md), roadmap row D1
in `docs/STATUS.md`. Size: small change (mostly removal, config and docs).

## 1. Intent

Today two setups describe the same app: `deploy/local/docker-compose.yml` (stages 0-1, one env on fixed ports) and
`deploy/env/compose.yml` + `deploy/platform/compose.yml` (stage 2, many envs behind Traefik). Every new env var,
service or healthcheck goes in twice and the two drift (feature flags already work differently in each). The user
also wants to use the env mechanism daily, the same one QA and CI use, so its problems show up for the developer
first. Do it now, before CI (5a) and OpenTelemetry (O1), while there are only two files to merge.

## 2. Goals, non-goals, anti-goals

- **Goals:** `deploy/local/` is gone; the developer's env is an ordinary env, `./deploy/deploy.ps1 -Env dev`; API and
  Web keep running from the IDE (F5, `dotnet watch`) against that env's database; `dotnet ef` works against it too;
  docs describe one way.
- **Non-goals:** debugging inside containers (attach to a container, Debug images); new features in the deploy scripts
  beyond what `dev` needs; changing the platform's ports.
- **Anti-goals:** a second "almost the same" compose file or a special dev-only stack again; a dev setup that needs
  a new password or file after every `db-reset`.

## 3. Approaches (user picked A)

| | Database for the IDE | Trade-off |
|---|---|---|
| **A (picked)** | The `dev` env's database `ee_dev` on the platform Postgres (`localhost:5442`), connected as the platform superuser | fixed connection string; IDE connects as superuser (see 4.2 for how objects stay owned by the env's role) |
| B | The env's own role with its random password, written to `dotnet user-secrets` by a script | IDE exactly like the container, but the secret changes on every `db-reset`/recreate, plus separate wiring for `dotnet ef` |
| C | Keep only the Postgres service of `deploy/local` on 5432 | least change, but a second compose file stays: half the problem |

Debugging (user's question): containers run Release images without a debugger, and every change means an image
rebuild (20-60 s vs 2-3 s with `dotnet watch`), so the IDE stays the place to write and debug code. Before a commit
`./deploy/deploy.ps1 -Env dev` checks the same code in containers (Production settings, Linux, Dockerfile, Traefik),
the way QA and CI will run it.

## 4. Design

### 4.1 Daily loop

```
IDE (F5): Web localhost:5080 -> API localhost:5136 -+
                                                     +-> platform Postgres :5442, database ee_dev
Docker:   dev.localhost:8080 -> dev-api.localhost  --+
```

1. `./deploy/deploy.ps1 -Env dev`: platform, database `ee_dev` with migrations and demo data, and the app containers.
2. Code and debug in the IDE (both apps, or one: the other is then simply unavailable, e.g. to see the Web with the
   API down).
3. Before a commit, `./deploy/deploy.ps1 -Env dev` again: the same code in containers.

`./deploy/db-reset.ps1 -Env dev` resets the database, `./deploy/destroy.ps1 -Env dev` removes it, as for any env.
`deploy.ps1` only moves the database forward (new migrations and seed sets of the branch; nothing is rolled back).
A clean database of the checked-out branch is two existing commands, in this order (db-reset uses the deployed
images): `./deploy/deploy.ps1 -Env dev`, then `./deploy/db-reset.ps1 -Env dev`. No `-ResetDb` switch and no wrapper
script (user decision: a wrapper would repeat deploy's parameters); the docs say when the reset is needed (the
database has migrations the branch does not, e.g. back on `master` after a branch with a new migration).
The `dev` containers may keep running while the IDE is used (a few hundred MB); stopping them keeps the database.

### 4.2 IDE and `dotnet ef` connection

`src/EphemeralEnvs.Api/appsettings.Development.json` and the default of `DesignTimeDbContextFactory` (still
overridable with `EE_DB`) become:

```
Host=localhost;Port=5442;Database=ee_dev;Username=postgres;Password=postgres;Options=-c role=ee_dev
```

- The platform superuser (`postgres/postgres`, already documented) never changes password, so the string is fixed.
- `Options=-c role=ee_dev` makes every session act as the env's role (a superuser may switch to any role). Tables
  created by `dotnet ef database update` from the IDE are owned by `ee_dev`, so the env's own `migrate` step can
  still alter them later; permissions match what the containers have. The read side appends its read-only session
  option to `Options` (it already merges), so the read-only guarantee holds in the IDE too.
- Host-run DbTool (`development.md`) uses the same string through `ConnectionStrings__Default`.

### 4.3 The `dev` env follows the checkout

The owner check (`Env 'x' runs branch 'y'. Use -Force`) would stop `-Env dev` after every branch switch. `dev` is
the developer's env for whatever is checked out, so **the owner check is skipped for env `dev`** (the deploy summary
still shows the branch). A branch literally named `dev` maps to the same env, which is fine for the same reason.
Switching to a branch with other migrations may need the reset from 4.1 (documented in troubleshooting).
*(Claude's call.)*

### 4.4 Live `flags.json` goes away

`deploy/local` was the only place that mounted `config/flags.json`. In the IDE, edits to `appsettings*.json` are
already picked up live (flags are read per request); in containers, flags come from `deploy.ps1 -Flags` and the label
is the truth. Runtime flag changes without a redeploy belong to FF2. So remove `FlagsFileExtensions.AddFlagsFile`,
its calls in Api/Web `Program.cs`, the test `Features_FollowFlagsFileChanges_WithoutRestart` and the related
`.gitignore` entries. *(Claude's call, user agreed.)*

### 4.5 What is removed and what moves

- Remove `deploy/local/` (5 scripts, compose file, `config/`), and `docs/local-environment.md`. The demo database
  `ephemeral_envs` in volume `ephemeral-envs-local_pgdata` is dropped (demo data only): the docs say how
  (`docker compose -p ephemeral-envs-local down --volumes` once).
- `docs/development.md`: development workflow rewritten around 4.1 (IDE + `dev` env), connection strings, `dotnet ef`,
  DbTool from the host, "what to run after which change" table updated; the useful checks from
  `local-environment.md` move to `environments.md`.
- `docs/environments.md`: the `dev` env (4.1, 4.3), troubleshooting for "migrations of another branch", no more
  "two setups" text.
- README quick start: platform + `deploy.ps1 -Env dev` + F5; docs table without `local-environment.md`.
- `CLAUDE.md` docs list, `docs/architecture.md` layout rows, comments that mention `deploy/local`
  (`deploy/platform/compose.yml` port comment, `Program.cs`).
- Parent spec: D1 row Done + link; earlier stage specs stay as history.

## 5. Constraints

- Never commit (CLAUDE.md); small tasks, each stops for the user's review.
- Scripts: PowerShell 7.2+, ASCII only, logic in the module, Pester-tested where it is logic (4.3).
- Build stays green: `TreatWarningsAsErrors`, `dotnet format --verify-no-changes`, `dotnet test`, Pester.

## 6. Left to the builder

- Whether the `dev` exception is a module constant or a parameter of the owner check; exact wording of messages.
- Order of removal vs docs within the plan, as long as every task leaves a working setup.

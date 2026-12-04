# dotnet-ephemeral-environments

Branch-based deployment PoC: ephemeral preview environments per pull request for a .NET app.

A proof of concept for **per-branch preview environments**: QA tests a feature directly from its
branch / pull request in its own environment (Web + API + its own PostgreSQL database), instead of
merging into shared dev/test/uat branches. The environment is created when a PR is opened, updated on
every push and destroyed when the PR is closed.

The PoC is built in small stages: see the design spec
[`docs/superpowers/specs/2026-11-11-branch-deployment-design.md`](docs/superpowers/specs/2026-11-11-branch-deployment-design.md)
and the current progress in [`docs/STATUS.md`](docs/STATUS.md).

## Prerequisites

- [.NET 10 SDK](https://dotnet.microsoft.com/download) (pinned in `global.json`, newer 10.0.x feature bands roll forward)
- Docker Desktop with the **Linux engine**. If you also use Windows containers (e.g. for Sitecore), you do
  not need to switch modes: point the CLI at the Linux engine in the current shell:

  ```powershell
  $env:DOCKER_CONTEXT = 'desktop-linux'
  docker info --format '{{.OSType}}'   # must print: linux
  ```

- Local .NET tools (`dotnet-ef`): `dotnet tool restore`
- For the scripts (`deploy/*.ps1`): **PowerShell 7.2+** (`winget install Microsoft.PowerShell`, run them from `pwsh`)

## Quick start

Your environment is the env `dev` ([docs/environments.md](docs/environments.md#the-dev-env)):

```powershell
./deploy/deploy.ps1 -Env dev           # platform (Traefik + Postgres), database ee_dev: migrations + demo data, containers
# then F5 on EphemeralEnvs.Api and EphemeralEnvs.Web in the IDE (both use the database ee_dev)
./deploy/db-reset.ps1 -Env dev         # database back to the "just deployed" state (between test rounds)
```

| URL | What |
|---|---|
| <http://localhost:5080> | Web from the IDE: product list (5 demo products) |
| <http://localhost:5080/Home/Widget> | JS widget calling the API from the browser |
| <http://localhost:5080/Home/Create> | Server-side form (antiforgery token) adding a product through the Web |
| <http://localhost:5136/swagger> | API from the IDE (Swagger UI) |
| <http://dev.localhost:8080> | The same Web in containers (`dev-api.localhost:8080` for the API) |
| <http://localhost:18888> | Telemetry dashboard: traces, logs, metrics of every env and of the IDE |

Had the old `deploy/local` running? Remove it once: `docker compose -p ephemeral-envs-local down --volumes`.

Several environments side by side, one per branch:

```powershell
./deploy/deploy.ps1                       # the current branch as on disk -> http://<branch>.localhost:8080
./deploy/deploy.ps1 -Branch <other>       # another branch, your checkout untouched
./deploy/deploy.ps1 -Flags ProductStats    # feature flags for this env (see Feature flags)
./deploy/list.ps1                         # what runs where
./deploy/destroy.ps1 -Env <env>           # remove an env with its database
```

## Documentation

| Document | What's inside |
|---|---|
| [docs/environments.md](docs/environments.md) | Envs: the `dev` env and step-by-step checks, the production env `prod` (data, load, pause), platform, `deploy` modes, feature flags (`-Flags`), env names, images, `list`/`destroy`/`db-*`, demo data, the Data Protection scale experiment, troubleshooting |
| [docs/development.md](docs/development.md) | Development workflow (IDE + `dev` env, nothing to publish), API tests with Bruno (`tests/bruno`), CI and pull requests, IDE database connection, changing the model and migrations, adding demo data, running API/Web from the IDE and their configuration, feature flags (add, run with a flag, retire), tests, code quality |
| [docs/migrations.md](docs/migrations.md) | Schema changes (stage 4a): the migration checks, what happened to the production env `prod`, measurements |
| [docs/resilience.md](docs/resilience.md) | Resilience (stage R1): timeouts, retries and circuit breaker of the Web's calls, EF retries, the chaos switch, six experiments with measured results, lessons |
| [docs/architecture.md](docs/architecture.md) | Repository layout, CQRS, naming and validation rules, architecture tests, feature flag rules |
| [docs/STATUS.md](docs/STATUS.md) | Current stage, next step, roadmap status |
| [docs/decisions.md](docs/decisions.md) | Decisions that still hold |
| [docs/superpowers/specs/](docs/superpowers/specs/) | Design specs (overall + per stage) |

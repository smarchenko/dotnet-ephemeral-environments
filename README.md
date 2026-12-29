# dotnet-ephemeral-environments

A .NET playground for practising how a team ships software safely, built in small stages.

The goal is **per-branch preview environments**: QA tests a feature directly from its pull request, in its own
environment (Web + API + its own PostgreSQL database), instead of merging into shared dev/test/uat branches. On the way
there the repository collects what shipping safely needs. It is a proof of concept, kept as close to a real project as
reasonable.

## What is here

| Topic | What you can see | Read |
|---|---|---|
| Environments per branch | One command deploys a branch as its own env with its own database, behind Traefik; list, reset, destroy. Locally or on the server | [environments.md](docs/environments.md) |
| Previews from GitHub | A branch deployed to a Hetzner server by a button, updated on every push, destroyed when its PR closes; a nightly cleanup of what nobody uses | [preview](docs/environments.md#preview-from-github), [cleanup](docs/environments.md#nightly-cleanup), [server.md](docs/server.md) |
| Safe schema changes | Two required PR checks that stop a migration the running version would not survive; a production-like env with a million rows, load and a deploy pause; what happened when a column was simply renamed. The safe rename (expand/contract) done in five releases | [migrations.md](docs/migrations.md) |
| Safe API changes | A PR check that stops a change of the API that breaks running clients, unless it is allowed with a reason | [api-contract.md](docs/api-contract.md) |
| Observability | OpenTelemetry traces, logs and metrics of every env in the Aspire Dashboard (on the server: Grafana, [grafana.md](docs/grafana.md)); a trace id next to error messages | [environments.md](docs/environments.md#telemetry-traces-logs-metrics) |
| Resilience | Timeouts, retries, circuit breaker, database retries; a chaos switch and six experiments with measured results | [resilience.md](docs/resilience.md) |
| Releasing | Feature flags per env; keyset paging with an opaque cursor | [flags](docs/environments.md#feature-flags), [paging](docs/development.md#product-list-paging) |
| Testing and CI | xUnit with Testcontainers, architecture tests, a Bruno collection against a deployed env, GitHub Actions on every PR | [development.md](docs/development.md#tests) |

The app itself is deliberately small: a product list with an ASP.NET Core MVC Web, a JS widget, a Web API (CQRS,
EF Core) and PostgreSQL.

## Not there yet

A preview that starts by itself when a pull request opens (the first deploy is a button), security scanning, Kubernetes,
Azure DevOps. The roadmap and the current step are in [docs/STATUS.md](docs/STATUS.md).

## Prerequisites

- [.NET 10 SDK](https://dotnet.microsoft.com/download) (pinned in `global.json`, newer 10.0.x feature bands roll forward)
- Docker Desktop with the **Linux engine**. If you also use Windows containers (e.g. for Sitecore), you do
  not need to switch modes: point the CLI at the Linux engine in the current shell:

  ```powershell
  $env:DOCKER_CONTEXT = 'desktop-linux'
  docker info --format '{{.OSType}}'   # must print: linux
  ```

- **PowerShell 7.2+** for the scripts (`winget install Microsoft.PowerShell`, run them from `pwsh`)
- Local .NET tools (`dotnet-ef`): `dotnet tool restore`
- **Node.js 24** for the Bruno collection, the `old-version-compat` check and Squawk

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
./deploy/deploy.ps1 -Flags ProductStats    # feature flags for this env
./deploy/list.ps1                         # what runs where
./deploy/destroy.ps1 -Env <env>           # remove an env with its database
```

## Documentation

| Document | What's inside |
|---|---|
| [docs/server.md](docs/server.md) | The Hetzner server from zero (account, SSH key, Terraform, domain), envs on it (`deploy.ps1 -Server`) and preview deploy from GitHub (section 10) |
| [docs/environments.md](docs/environments.md) | Running envs: `dev`, `prod`, platform, deploy and `db-*` scripts, flags, telemetry, troubleshooting |
| [docs/development.md](docs/development.md) | Workflow in the IDE, database and migrations, paging, flags, tests, Bruno, CI and pull requests, code quality |
| [docs/migrations.md](docs/migrations.md) | Schema changes: the PR checks, **the checklist**, the rename in five releases on `prod`, measurements |
| [docs/api-contract.md](docs/api-contract.md) | API changes: the contract check, how to change compatibly or allow a break, what the check does not see |
| [docs/resilience.md](docs/resilience.md) | Resilience: the pipeline, the chaos switch, experiments and lessons |
| [docs/architecture.md](docs/architecture.md) | Repository layout, CQRS, naming and validation rules, architecture tests |
| [docs/STATUS.md](docs/STATUS.md), [docs/decisions.md](docs/decisions.md) | Current step and roadmap; decisions that still hold |
| [docs/superpowers/specs/](docs/superpowers/specs/) | Design specs, starting with the [overall design](docs/superpowers/specs/2026-11-11-branch-deployment-design.md) |


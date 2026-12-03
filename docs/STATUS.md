# STATUS

Read on session start; update after every decision or step (one or two lines, not a log). Decisions:
[decisions.md](decisions.md). Roadmap details: [design spec §3](superpowers/specs/2026-11-11-branch-deployment-design.md#3-stage-roadmap).

## Goal

QA tests a feature **directly from its branch**: a PR gets its own environment (Web + API + its own database) at its
own URL, updated on every push, destroyed when the PR closes; instead of merging into shared dev/test/uat branches.
A PoC, but as close to a real project as reasonable.

## Now

- **Stage 3 (Bruno)**, inline: [spec](superpowers/specs/2026-12-02-stage-3-bruno-design.md),
  [plan](superpowers/plans/2026-12-02-stage-3-bruno.md), ledger `.superpowers/sdd/2026-12-02-stage-3-bruno/`.
- Task 1 committed (e4ad009); the `Host` header works for env `dev` in the Bruno app too (user check, 2026-12-03).
- Task 2 committed (1c13577). Task 3 (the secret example) done in the working tree, awaiting review/commit; the final
  review of stage 3 is not run yet (the user decides); then stage 3 is Done.

## Roadmap

| Stage | What | Status |
|---|---|---|
| 0 | App skeleton: MVC Web, API, EF Core + Postgres, widget, CORS, health | Done |
| 1 | Migrations as a separate step (`migrator` image) + seed | Done ([spec](superpowers/specs/2026-11-16-stage-1-migrations-seed-design.md)) |
| 2 | Several envs locally: Traefik, shared Postgres, `deploy`/`destroy` | Done ([spec](superpowers/specs/2026-11-18-stage-2-multi-env-local-design.md)) |
| FF1 | Feature flags from config, `deploy -Flags` | Done ([spec](superpowers/specs/2026-11-23-stage-ff1-feature-flags-design.md)) |
| D1 | One deploy script, dev env = `deploy.ps1 -Env dev` | Done ([spec](superpowers/specs/2026-11-30-stage-d1-one-deploy-script-design.md)) |
| O1 | Tracing: OpenTelemetry + Aspire Dashboard | Done ([spec](superpowers/specs/2026-11-30-stage-o1-tracing-design.md)) |
| R1 | HTTP resilience (timeouts, retries, circuit breaker) + EF retry after `db-reset` (moved out of O1) | **Done** ([spec](superpowers/specs/2026-12-01-stage-r1-resilience-design.md), [how to use](resilience.md)) |
| 3 | Bruno collection | **In progress** (plan ready) |
| 4a / 4b / 4c | Migration safety, API contract safety (oasdiff), backfill job | |
| 5a / 5b | GitHub Actions PR checks; security & supply chain | |
| Q, AI, X | Review comments -> analyzers; (opt.) AI review; (opt.) E2E, SBOM, PR title, licenses | |
| 6a / 6b | Hetzner VPS (Terraform) incl. securing the platform's local-only parts (dashboards, Postgres/OTLP ports, the API's `/chaos`); preview deploy from GitHub; after the first week, check `Resilience:Http` values against p99 and Polly events in the dashboard | |
| FF2 | (opt.) Runtime flags (OpenFeature) | |
| 7 | Nightly cleanup | |
| K1 / K2 | Kubernetes locally (k3d, Helm); k3s on Hetzner | |
| O2 | Grafana (`otel-lgtm`) on the server | |
| 8, 9, 10 | Azure DevOps; (opt.) Azure hosting; (opt.) Umbraco | |
| C3 | (opt., last) CQRS with a separate read store | |

## Deferred minors (from final reviews; the user decides)

- FF1: the widget shows "unavailable" on a stats 404 instead of hiding (by the user's layout decision); the Web's
  stats call is not cancelled when products fail (extra warning log).
- D1: `feature/dev`, `fix/dev`, `Dev` also map to env `dev` and skip the owner check; `development.md` Database
  section still says "the same locally (compose)"; Pester cases `dev` + null owner / `dev` + `-Force`; README "F5 on
  Api and Web" does not say Visual Studio needs multiple startup projects.
- O1: static files and CORS preflights crowd the trace list (filter like `/health`); every widget GET needs a CORS
  preflight (`SetPreflightMaxAge`); spec 4.2 still says `deployment.environment` (code: `.name`); comment on the
  `lock (spans)` in `TracingTests`.

# STATUS

Read on session start; update after every decision or step (one or two lines, not a log). Decisions:
[decisions.md](decisions.md). Roadmap details: [design spec §3](superpowers/specs/2026-11-11-branch-deployment-design.md#3-stage-roadmap).

## Goal

QA tests a feature **directly from its branch**: a PR gets its own environment (Web + API + its own database) at its
own URL, updated on every push, destroyed when the PR closes; instead of merging into shared dev/test/uat branches.
A PoC, but as close to a real project as reasonable.

## Now

- **Stage 3 (Bruno) closed** (2026-12-03): [spec](superpowers/specs/2026-12-02-stage-3-bruno-design.md), how to use:
  [development.md](development.md#api-tests-with-bruno). Committed (e657e52).
- **Stage 4a (migration safety)**, includes minimal CI and 4c: [spec](superpowers/specs/2026-12-03-stage-4a-migration-safety-design.md)
  approved (2026-12-03). [Plan part 1](superpowers/plans/2026-12-03-stage-4a-part1-migration-safety.md), inline.
- Task 1 done: PR #2 merged, `build-test` green on GitHub, ruleset `protect-master` active. GitHub issue
  [#1](https://github.com/smarchenko/dotnet-ephemeral-environments/issues/1) (PRs say `Part of #1`). Dependabot's
  failing job on `tests/bruno` is accepted for now ([decisions](decisions.md#dependencies)).
- Task 2 done: PR #3 merged.
- Task 3 done: PR #4 merged; `prod` is running from `master` with a million rows.
- Task 4 done: rename (PR #5) broke `prod`, repair (PR #6) merged and deployed; written up in
  [migrations.md](migrations.md). Part 1 of stage 4a is complete.
- Part 1 done (PRs #2-#7). [Plan part 2](superpowers/plans/2026-12-04-stage-4a-part2-expand-contract.md), inline.
- Task 5 done: PR #8 merged, `migration-safety` is a required check.
- Task 6 done: PRs #9, #10; both checks required; the replay (PR #11, closed) went red in both, on Linux too.
  The ruleset is complete (the user's screenshot, 2026-12-07): three required checks and "up to date before merging".
- Task 7 done: merged (PR #12) and deployed to `prod`; no failures in the pause; `title IS NULL` in 1,001,911 of
  1,002,003 rows ([migrations.md](migrations.md#the-rename-in-five-releases)).
- Task 8 done: merged, run on `prod` (a million rows, no failures; under the backfill p95 20 -> 152 ms, max 60 -> 359 ms,
  see [migrations.md](migrations.md#the-rename-in-five-releases)).
- Task 9 done: merged (PR #14) and deployed to `prod`.
- Task 11 done: contract merged and deployed to `prod` (release 5), fast, no errors; the `name` column is gone.
- Task 12 (Squawk on the SQL of new migrations, warnings only; the checklist in [migrations.md](migrations.md#the-checklist))
  in the working tree on `feature/squawk`, awaiting review/commit/PR. That closes stage 4a: next the final review of the
  stage (a subagent, if the user asks), then the issue #1 checklist.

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
| 3 | Bruno collection | **Done** ([spec](superpowers/specs/2026-12-02-stage-3-bruno-design.md)) |
| 4a / 4b / 4c | Migration safety, API contract safety (oasdiff), backfill job | 4a **done** after Task 12 merges (with 4c: the backfill); 4b not started |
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
- Stage 3: the missing-token message does not mention an empty value in `.env`; every non-dev env must pass `apiHost` too
  (could set `Host` only when defined); the `npm test` comment in `development.md` omits the skip flag.
- Flaky on CI once (2026-12-04, PR of the revert): the in-memory span exporter got no span at all; root cause not found
  (not reproduced in 25 local runs on 2 cores). The chaos test no longer needs it; `TracingTests` (and DbTool's) use the
  same pattern and may flake the same way.
- Stage 4a checks (review): `HasData`/comments/extensions count as unsafe; actions pinned by tag, not SHA (stage 5b);
  Pester tests are not in CI; the compat log excerpt is noisy.
- Stage 4a final review: a deploy that is not `-Committed` to a production env is refused; a non-production env whose
  `title` was never backfilled needs `db-reset` before the contract ([migrations.md](migrations.md#releases-in-order)).

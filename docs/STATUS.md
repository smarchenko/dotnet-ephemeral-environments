# STATUS

Read on session start; update after every decision or step (one or two lines, not a log). Decisions:
[decisions.md](decisions.md). Roadmap details: [design spec §3](superpowers/specs/2026-11-11-branch-deployment-design.md#3-stage-roadmap).

## Goal

QA tests a feature **directly from its branch**: a PR gets its own environment (Web + API + its own database) at its
own URL, updated on every push, destroyed when the PR closes; instead of merging into shared dev/test/uat branches.
A PoC, but as close to a real project as reasonable.

## Now

- **Stage 4a closed** (2026-12-07): migration safety lived through, with 4c (backfill) inside it. Issue #1 closed; PRs #2-#17. What it taught: [migrations.md](migrations.md#the-checklist).
- **Stage 4b (API contract safety, oasdiff) done** (2026-12-08): PRs #18-#22, demo PR #23 seen red, then green with
  exceptions, closed unmerged; `api-contract` is a required check ([how to use](api-contract.md),
  [spec](superpowers/specs/2026-12-07-stage-4b-api-contract-safety-design.md)).
  Follow-ups merged (#24): `[Required]` on `POST /products`, failure annotation. Stage 4b closed.
- **Stage 6a closed** (2026-12-09): Hetzner server, platform and envs on it, `-Server` scripts; PRs #25-#2x.
- **Stage 6b-1 done** (2026-12-10, PR #32 acceptance run on the real server): manual deploy/destroy, push updates, close
  destroys, one PR comment, red smoke keeps the env, no IP/password/key in logs. [Spec](superpowers/specs/2026-12-09-stage-6b-preview-deploy-design.md),
  [plan](superpowers/plans/2026-12-09-stage-6b-preview-deploy.md); how to use: [environments.md](environments.md#preview-from-github).
  Fixes found by the run: destroy checked out `base.sha` (now the base branch), `Test-DockerImage` leaked `$LASTEXITCODE`.
- **Stage 6b-2 closed** (2026-12-11, PR #35 merged after the acceptance run): `flags` input, several envs per branch, a push
  keeps each env's flags, action `list`; run logs scanned, no IP/password/key. [Spec](superpowers/specs/2026-12-10-stage-6b2-preview-flags-design.md),
  [plan](superpowers/plans/2026-12-10-stage-6b2-preview-flags.md).
- **Stage 7 closed** (2026-12-14, PRs #37, #38): nightly cleanup of preview envs, [how to use](environments.md#nightly-cleanup),
  [spec](superpowers/specs/2026-12-11-stage-7-nightly-cleanup-design.md), [plan](superpowers/plans/2026-12-12-stage-7-nightly-cleanup.md).
  Acceptance: only the dry run on the real server (log clean of IP, password, key). **Not tried there** (the user closed
  the stage without it): the reminder comment, destroy of a closed PR's env, a real removal; tests cover them with fakes.
  Watch the first scheduled runs (02:17 UTC).
- **Stage 5a, step A closed** (2026-12-15, PR #40 merged after the user's check on GitHub): Pester tests of the scripts
  (job `script-tests`), coverage summary and `dotnet format` in `build-test`, PR template, CODEOWNERS. Real coverage:
  lines 79.6%, branches 70.6%, no threshold. [Spec](superpowers/specs/2026-12-14-stage-5a-pr-checks-design.md),
  [plan](superpowers/plans/2026-12-14-stage-5a-pr-checks.md). Already on: `protect-master` ruleset (5 required checks: `build-test`, `migration-safety`, `old-version-compat`,
  `api-contract`, `script-tests`), secret scanning with
  push protection, Dependabot security updates. In Azure DevOps (stage 8) the template moves to `.azuredevops/` and
  CODEOWNERS becomes a branch policy (automatically included reviewers).
- **Stage 5a, step B1 closed** (2026-12-16, merged to master): C# analyzers (Meziantou, Roslynator, CA2100/CA5394,
  `TName` fix) with a closed list of switched-off rules (`AnalyzerConfig.Tests.ps1`), PSScriptAnalyzer
  (`tools/script-analysis.ps1`, job `script-analysis`). [Spec](superpowers/specs/2026-12-15-stage-5a-b1-analyzers-design.md),
  [plan](superpowers/plans/2026-12-15-stage-5a-b1-analyzers.md). The user skipped the acceptance (adding `script-analysis` to
  the ruleset `protect-master`, throwaway PRs with violations): the job runs, but is not required until it is added.
- **Stage 5a, step B2 closed** (2026-12-16, PR #45 merged): AI review as an experiment, Claude action (own key, no shell,
  reads only the checkout, ~$0.16 a run) + CodeRabbit, comments only. [How to use](ai-review.md),
  [spec](superpowers/specs/2026-12-16-stage-5a-b2-ai-review-design.md). Open: fill the experiment table on the next PRs with code;
  after 8-10 decide to keep both, one or none.
- **Stage 5b-1 closed** (2026-12-20, PRs #47, #53): actions pinned by SHA, zizmor in `workflow-checks` (now required), Dependabot
  on 4 ecosystems, CodeQL default setup. [Spec](superpowers/specs/2026-12-17-stage-5b-1-security-scans-design.md), [plan](superpowers/plans/2026-12-17-stage-5b-1-security-scans.md).
  Acceptance: the first Dependabot run opened 5 NuGet PRs (limit of 5 reached); Microsoft.* 11 majors were red on .NET 10, so majors of NuGet
  are ignored (#53, on purpose, by hand). 4 CodeQL alerts on vendored jQuery in `wwwroot/lib` dismissed as won't fix.
  Open: 5 deferred minors in the ledger (`.superpowers/sdd/2026-12-17-stage-5b-1-security-scans/`, local, not in git); `wwwroot/lib` is outside Dependabot;
  `ai-review` also runs on a push that touches only docs (the path filter looks at the whole PR).
- **Stage 5b-2 closed** (2026-12-29, PRs #55; throwaway #56 and #57 closed unmerged): `image-checks` (hadolint, build with `--pull`, Trivy) is a required check,
  about 2 minutes on a runner. Acceptance seen: `RUN apt-get install curl` is red on hadolint (`DL3008`), a `aspnet:9.0.0` base is red on Trivy (16 + 17 + 61
  fixable HIGH/CRITICAL). [Spec](superpowers/specs/2026-12-21-stage-5b-2-image-scans-design.md), [plan](superpowers/plans/2026-12-21-stage-5b-2-image-scans.md),
  how to use: [development.md](development.md#image-checks). Deferred minors (ledger `.superpowers/sdd/2026-12-21-stage-5b-2-image-scans/`, local, not in git): a missing `docker` makes `finally` throw
  before the temp folder is removed; a cancelled run can leave a container; the scan folder is `a+rwX` on Linux; the `ee-scan` tag is not unique per run; `workflow-check.ps1`
  and `infra-check.ps1` build `$context` as `if ... { @() }` (null on Linux); no maximum horizon for `expired_at`. **Next: to choose** (the roadmap below).
- **Stage O2 closed** (2027-01-02, PR #60 merged): Grafana `otel-lgtm` on the server, one dashboard as code; [spec](superpowers/specs/2026-12-29-stage-o2-grafana-design.md), [plan](superpowers/plans/2026-12-29-stage-o2-grafana.md), how to use: [grafana.md](grafana.md). Acceptance on the server by the user (preview env `grafana`: data in Explore and on the dashboard, restart keeps the data, not reachable from outside); `otel` 530 MiB of 1.5 GiB with 1 env. Accepted on purpose: env containers reach `otel:3000` as Admin (joins the deferred hardening below). Not seen on the server: that an edited dashboard file recreates `otel` (probe service and Pester only). Cleaned up by the user: the hand-made env `demo` destroyed, `grafana` removed with the PR, the token `ee-ghcr-push` renewed (needed only for local `-Server` deploys). **Next: to choose** (the roadmap below).
- **AI review** (2026-12-29): the Claude reviewer is switched off (user's decision, see [ai-review.md](ai-review.md)); CodeRabbit stays. The user disables the
  workflow and revokes the key in GitHub; the workflow file and its test stay.
  Not yet measured: how many envs fit on the 4 GB server (no cap, no memory limits). GitHub settings done: approval of
  workflows from outside contributors for all, actions limited to GitHub-owned and verified; 2FA is on.
  Security review of the spec done (agent, 2026-12-09): small fixes are in the spec; **deferred hardening** (spec
  section "Known risks"): separate edge network + entrypoint-level auth + `pg_hba` (platform vs env code; Grafana's anonymous Admin on `otel:3000` is reachable from env containers too), image
  tags by digest, memory limits and a cap on envs, restricted CI key, required reviewer when a 2nd collaborator appears.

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
| 4a / 4b / 4c | Migration safety, API contract safety (oasdiff), backfill job | 4a and 4c **done** ([spec](superpowers/specs/2026-12-03-stage-4a-migration-safety-design.md), [how to use](migrations.md)); 4b **done** ([how to use](api-contract.md)) |
| 5a / 5b | GitHub Actions PR checks; security & supply chain | 5a **done** (A, B1, B2); 5b **done** (5b-1, 5b-2) |
| Q, AI, X | Q: review comments -> analyzers, **skipped** (2026-12-29: the new project has no reviews yet); AI review is done (5a B2); (opt.) E2E, SBOM, PR title, licenses | X **skipped** (2027-01-02, the user's decision) |
| 6a / 6b | Hetzner VPS (Terraform) incl. securing the platform's local-only parts (dashboards, Postgres/OTLP ports, the API's `/chaos`); preview deploy from GitHub; after the first week, check `Resilience:Http` values against p99 and Polly events in the dashboard | 6a, 6b-1, 6b-2 **done** |
| FF2 / FF2-AB | (opt.) Runtime flags (OpenFeature); then an A/B test on the products page (sticky variant by cookie/user id, variant in the trace, conversion counter per group in the Aspire Dashboard, traffic from a script), once everything else is ready | **Skipped** (2027-01-02, the user's decision) |
| 7 | Nightly cleanup | **Done** ([spec](superpowers/specs/2026-12-11-stage-7-nightly-cleanup-design.md), [how to use](environments.md#nightly-cleanup)) |
| K1 / K2 | Kubernetes locally (k3d, Helm); k3s on Hetzner | |
| O2 | Grafana (`otel-lgtm`) on the server | **Done** ([spec](superpowers/specs/2026-12-29-stage-o2-grafana-design.md), [how to use](grafana.md)) |
| 8, 9, 10 | Azure DevOps; (opt.) Azure hosting; (opt.) Umbraco | **Skipped** (2027-01-02, the user's decision) |
| C3 | (opt., last) CQRS with a separate read store | **Skipped** (2027-01-02, the user's decision) |

## Deferred minors (from final reviews; the user decides)

- 6b-2: bad `flags` are refused by the "Which envs" step, after the SSH key is written to the runner (no connection is
  made); checking them in an earlier step would refuse them before the key exists.

- 6b-1 review (2026-12-10), not fixed: the concurrency group is built from the raw inputs, not the normalised env name,
  and GitHub keeps one waiting run per group, so a queued destroy can be replaced by a later run of that branch (the env
  stays; a server-side lock or the nightly cleanup of stage 7 closes it); if several envs of a branch are destroyed and
  one fails, the others get no "removed" comment; a first deploy that dies before the containers exist leaves a database
  that `destroy -Branch` cannot find (it finds envs by container label); Dependabot PRs get no secrets, so `preview`
  turns red on them (skip the job for that actor when Dependabot is on).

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
- Stage 4a checks (review): `HasData`/comments/extensions count as unsafe; actions pinned by tag, not SHA (done in 5b-1);
  Pester tests are not in CI; the compat log excerpt is noisy.
- Stage 4b: `{"name":null}` on `POST /products` answers the same "required" message twice (was so before); `POST` is
  documented as `200` (it answers `201`), `400`/`404` are not described.
- Stage 4a final review: a deploy that is not `-Committed` to a production env is refused; a non-production env whose
  `title` was never backfilled needs `db-reset` before the contract ([migrations.md](migrations.md#releases-in-order)).

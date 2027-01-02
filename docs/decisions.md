# Decisions

Decisions that still hold, one line each, with the date they were made. Details and alternatives: the
[design spec](superpowers/specs/2026-11-11-branch-deployment-design.md) and the stage specs in
[superpowers/specs/](superpowers/specs/). Progress: [STATUS.md](STATUS.md).

## Scope and way of working

- Phasing (2026-11-11): **A** everything locally first (Docker, `*.localhost`), then **B** real CI and hosting
  reachable by QA (Hetzner VPS ~5-10$/month; Azure if cheap, Bicep there).
- Small stages (2026-11-11): one thing at a time, the user tries it before the next; one spec + one plan per stage.
- App (2026-11-11): generic .NET first (ASP.NET Core MVC Web + Web API + PostgreSQL); Umbraco later on the same
  infra. Sitecore per-branch envs are too heavy (known pattern: shared CM, per-branch rendering host).
- CI (2026-11-11): both GitHub Actions and Azure DevOps. One repo, two remotes (`github`, `azure`); deploy logic in
  `deploy/` scripts, pipelines only call them; env name prefix per platform (`gh-`, `ado-`).
- Repo (2026-11-11): public GitHub, personal account, `dotnet-ephemeral-environments`; public-repo security rules
  in spec §2 (no secrets/IPs in the repo, fork PRs never deploy, SSH key only).

## Environments

- Lifecycle (2026-11-11): env created on PR open (drafts too), updated on push, destroyed on close/merge; manual
  redeploy; nightly cleanup of stale envs.
- Addressing (2026-11-11): Web `<env>.<domain>`, API `<env>-api.<domain>` (one wildcard level: one DNS record,
  one cert); locally `<domain>` = `localhost`.
- Build once, deploy anywhere (2026-11-11): no per-env values in images; everything env-specific from env vars.
- Swagger UI on in preview envs (2026-11-11), switched by `Swagger__Enabled`, not by the ASP.NET Core environment.
- Database (2026-11-11): one shared PostgreSQL server, a database + role per env, created by deploy, dropped by
  destroy.
- Migrations (2026-11-11): a separate deploy step (EF migration bundle, `migrator` image), never on app startup,
  not even in Development; no `EnsureCreated`.
- Seed (2026-11-11): empty schema + deterministic seed sets in the repo, applied once per database, never update rows.
- One deploy script (D1, 2026-11-30): the developer's env is `./deploy/deploy.ps1 -Env dev` (no owner check, follows
  the checkout); IDE and `dotnet ef` use its database `ee_dev` as `postgres` with `Options=-c role=ee_dev`. No
  second compose setup for development.
- Feature flags (FF1, 2026-11-23): Microsoft.FeatureManagement from config; per-env overrides at deploy time
  (`-Flags`, label `ee.flags`); runtime flags only in FF2.
- Telemetry (O1, 2026-11-30): Aspire Dashboard in the platform, OTLP at the stable name `otel:4317` (a Collector
  may take it over in O2); traces are the goal; the widget sends a `traceparent` per call; the trace id is shown
  next to error messages. Local only, no auth: securing it is part of 6a.
- Grafana on the server (O2, 2026-12-29): the platform's `otel` there is `grafana/otel-lgtm` (pinned by digest, data volume,
  1.5 GiB limit) under the same name `otel:4317`, so the apps do not change; Aspire stays local. No Collector in front of
  both: one UI per place. Grafana is on the server's `127.0.0.1` behind the SSH tunnel with anonymous Admin (the key is the
  login; a second user would end that). One provisioned dashboard with an `env` variable, not one per env; dashboards come in with
  compose `configs` whose source is a variable (`environment:`) that `Invoke-PlatformCompose` fills from the file, never a bind mount or a `file:`
  config (that is a bind mount too, and the engine is remote); the final review found this, the first version used `file:`. The aim is to experiment; see [grafana.md](grafana.md).
- Trace id in error messages in every env, production included (2026-12-01): a "reference id" for support, like
  GitHub/Azure request ids; random hex, reveals nothing. Not a setting.

## Hosting and infrastructure

- Hetzner (2026-11-11): one long-lived VPS created once by Terraform (`hcloud` + cloud-init, run from the laptop,
  local git-ignored state); CI deploys envs onto it over SSH. No server per PR.
- The platform's local-only parts (dashboards, Postgres port) get auth or stay unpublished on a server (6a).
- Domain and DNS (2026-12-08): own `.dev` domain registered at Porkbun; DNS zone at Hetzner in a **separate Hetzner
  project** (the token on the server for the wildcard certificate then reaches DNS only); previews under
  `preview.<domain>`, so env names cannot collide with other products on the domain. The zone is created by hand,
  once; this repo's Terraform only adds `*.preview`.
- Image delivery (2026-12-08): GitHub Actions builds and pushes to ghcr.io; the server only pulls and runs (no builds
  on the VPS). Off-the-shelf PaaS (Coolify) rejected: own DB/migrate/seed flow, and the configuration stays visible.
- Preview access (2026-12-08): Traefik Basic Auth, one shared password (hash from a secret); the widget calls the API
  as `<env>.<domain>/_api` (same origin, so the browser sends the password). GitHub login (OAuth) may replace it later.

## Code

- CQRS level 2 (2026-11-13): one database; write side commands -> domain -> `AppDbContext`; read side queries ->
  read-only `ReadDbContext` -> DTO projections; project `EphemeralEnvs.Application`; no MediatR; the API has no
  reference to Data. Level 3 (separate read store) only as optional stage C3.
- Validation (2026-11-13): format on `*Request` contracts (friendly 400), invariants in the domain
  (`DomainValidationException` -> the same 400); contract tests keep the limits in sync.
- Architecture tests (2026-11-13): NetArchTest rules for layers, controllers, CQRS, domain and contracts.
- Product updates later (2026-11-13): `PUT /products/{id}` full replacement, optimistic concurrency via `xmin`
  (ETag / If-Match -> 412), no PATCH (spec §5.3).
- Code quality (2026-11-11): warnings as errors, `.editorconfig` enforced in build, NuGet audit, `dotnet format`
  in CI (5a).

## Resilience (stage R1)

- HTTP (2026-12-01): `Microsoft.Extensions.Http.Resilience` standard handler for every `HttpClient` via `ConfigureHttpClientDefaults`,
  values from `Resilience:Http` (total 5 s, attempt 1.5 s, 2 retries, breaker 50 % / 5 calls); no retries for unsafe
  methods; telemetry's own clients excluded; the Web turns every pipeline outcome into the "unavailable" message. One owner
  of time per call: `Api__TimeoutSeconds` removed.
- Database (2026-12-02): EF `EnableRetryOnFailure` on both API contexts, tunable by `Resilience:Db`; the readiness probe
  opens a plain connection (no retries); `DbTool` is not retried (manual transaction).
- Chaos switch (2026-12-01): runtime `/chaos` endpoint in the API, on in every env (no auth: secured in 6a).
  Experiments and lessons: [resilience.md](resilience.md).

## Bruno collection (stage 3)

- Format and CLI (2026-12-02): OpenCollection YAML in `tests/bruno`, `@usebruno/cli` pinned in its `package.json`; no
  environment file per preview (a preview's URL is a run argument: `--env-var baseUrl=... --env-var apiHost=...`).
- `*.localhost` (2026-12-02): Node cannot resolve it on Windows, so env `dev` connects to `127.0.0.1` and sends `Host`.
- Secrets (2026-12-03): read from `process.env` (git-ignored `.env` locally, the pipeline's secret as an environment
  variable in CI), not Bruno's secret variables (the CLI cannot see them); reports skip the token header.

## Product list

- Paging (2026-12-04): keyset iterator on (`created_at`, `id`). `GET /products` returns
  `{ items, newerCursor, olderCursor }` (cursor `null` = nothing there); the opaque cursor carries direction, position and
  page size; `limit` only on the first request. Going newer with less than a page above returns the full newest page. All paging logic is in the API (it reads limit + 1, no `COUNT`). Breaking
  change of the array response, made while there is no `prod` and all clients are ours. The Web's heading no longer counts.

## Production env

- (2026-12-04) `prod` / `production` are production names for the scripts: no seed, no `db-reset` or `-Restore`,
  `destroy` needs `-Force`. Data by `deploy/prod-data.sql` (by hand), traffic by `deploy/load.ps1`,
  `deploy.ps1 -PauseAfterMigrate` holds old code on the new schema.

## Migration safety check

- (2026-12-04) `tools/EphemeralEnvs.MigrationCheck` over EF operations; unknown = unsafe; the only safe type changes are
  a longer `varchar` and `varchar` -> `text`; uncommitted and untracked files count (usable before a commit).

- (2026-12-04) `old-version-compat` = `tools/compat-check.ps1`: previous API + previous Bruno on the new schema, only
  into a database named `*compat*`, which it drops and recreates. Migrations are new by id, not by file name. A `NOT
  NULL` change with a default is forbidden even with `[ContractMigration]`. The ruleset requires up-to-date branches. Both checks compare with the PR's target branch (enough while every merge is
  deployed before the next).

## Backfills

- (2026-12-07, stage 4c merged into 4a) DbTool `backfill [name]`: classes in `Backfills/`, batches by primary key, one
  transaction each, idempotent, journaled as `backfill` only when finished; run by the deploy after the apps are up, in
  every env (production included, unlike `seed`). Delete a backfill in the release that drops the column it reads.
  The deploy runs pending ones at its end by default; `-SkipBackfill` + `deploy/backfill.ps1` (batch size, pause between
  batches, progress) for a long one. A deploy that waits for a long backfill is the wrong shape for a big table.

- (2026-12-07) Squawk 2.74.0 (pinned with a lockfile, not the day-old 2.75.0) on the SQL of the new migrations, **warnings
  only**: it answers a different question (what the migration does to the database while it runs) and is noisy (a missing
  `lock_timeout` on every statement, `ban-drop-not-null` on the safe stop-writing step). It does not replace
  `migration-safety`: no process rules. Verdicts compared on all five migrations in migrations.md.

## Database password of an env

- (2026-12-04) A re-deploy keeps the running password; new only on a first deploy and `db-reset`. Replaces "new on every
  deploy" (stage 2 spec 4.5): rotating it while the previous containers served broke their new connections. Real
  rotation (two overlapping credentials) is a topic for stage 6.

## Dependencies

- Dependabot (2026-12-03): security updates stay on; their job fails for `tests/bruno` because `@usebruno/cli` (latest,
  4.4.0) pins vulnerable transitive packages. Accepted: dev tool, never shipped; revisit with a new Bruno release or in
  stage 5b. Details: Security -> Dependabot alerts.

## Migration safety (stage 4a)

- Expand/contract (2026-11-11): a .NET tool inspects the new migrations' EF operations against `main`; contract
  (destructive) operations need `[ContractMigration("reason")]` and their own PR (CODEOWNERS on `Migrations/`);
  Squawk on the generated SQL as warnings. Runs as a PR check before the preview deploy.
- Lived demo (2026-12-03, [spec](superpowers/specs/2026-12-03-stage-4a-migration-safety-design.md)): minimal CI first
  (pulled from 5a), a long-running local env `prod` (no seed, no `db-reset`, 1,000,000 rows loaded once by hand, product list paged first) breaks on a direct rename, then the checks (EF operations, old version
  on the new schema, Squawk), then the rename as separate expand/backfill/switch/contract PRs under one GitHub issue.
  Stage 4c (backfill) is part of this stage.
- Backfill (2026-11-16): post-deploy data migration as DbTool `backfill <name>` in the migrator image (stage 4c).

## API contract safety (stage 4b)

- The contract is a committed `docs/api/openapi.json` (2026-12-07), compared with the target branch by oasdiff on the PR.
- It is written **by every build of the API**, not by a test and a script (2026-12-08): a stale-snapshot test only made
  the author regenerate without looking; the review happens in the PR diff and in the oasdiff check. CI keeps the one
  guarantee that matters: the committed file matches the code.
- oasdiff runs from its Docker image pinned by digest (2026-12-08), not a downloaded binary with our own checksum code
  (nor a committed one: ~14 MB per version in history, unreviewable): Docker is already required everywhere.
- The API speaks JSON only (2026-12-08): `text/plain`, `text/json` and `application/*+json` removed from the MVC
  formatters, before the check exists, so no exception is needed; each media type repeated every reported change.
- Errors of oasdiff fail the check, warnings do not (`--fail-on ERR`, its own severities). A break is allowed by a line
  with a reason in `docs/api/breaking-allowed.txt` that the pull request adds (counted against the base, so it is spent
  after the merge). oasdiff 1.41.0, not the then 3 days old 1.42.0.
- A request field the API demands carries `[Required]` (2026-12-08): without "required" in the document a rename passes
  the check. For `name` with `AllowEmptyStrings`, so `[ProductName]` stays the only message for an empty one.

- The server's platform changes only by hand (2026-12-09): `platform.ps1 up -Server -Recreate`. It holds the DNS token
  and the database admin password, so CI never gets them; a normal deploy only checks that the platform runs.
- A server gets committed code only (2026-12-09): images are built from a worktree of the commit, like CI will, so what
  QA tests is what is in git. Images are built on the developer machine/CI and pushed to ghcr.io; the server only pulls
  (public packages, no registry secret on the server).
- One password for every env (2026-12-09): Traefik Basic Auth, a bcrypt hash on the server, the page's script calls the
  API as `/_api` of its own address so the browser already holds the password. Stronger access (OAuth) later.
- The `*.preview` DNS zone is created by hand and only the record is Terraform (2026-12-08); two Hetzner projects, so the
  DNS token on the server cannot touch servers.

- Preview deploy from GitHub (2026-12-10): `workflow_dispatch` plus PR `synchronize` (redeploys only envs the branch already
  has) and `closed` (destroys all envs of the head branch). Not `opened`/labels: a PR does not deploy by itself; labels
  come in 6b-2. A GitHub-hosted runner runs our PowerShell scripts, Docker over SSH to the server, images to ghcr.io with
  `GITHUB_TOKEN`; one PR comment per env, edited on later runs.
- The workflow is injection-safe by rule (2026-12-10): values reach shell only through `env:`, branch names are checked
  (`^[A-Za-z0-9._/-]+$`), no `pull_request_target`, fork PRs ignored, `persist-credentials: false`, `npm ci
  --ignore-scripts` before the key exists, secrets per step, least permissions per job (`packages: write` only for
  deploy), `destroy` runs the scripts of the base branch tip. Pinned by `tests/deploy/PreviewWorkflow.Tests.ps1`.
  The base-branch checkout is **not a security boundary**: on `pull_request` GitHub runs the workflow file of the PR
  itself, so a writer can change it and read the secrets. The real limit is one collaborator + 2FA; the switch to flip
  with a second one is a required reviewer on the Environment.
- A lookup that fails must fail (2026-12-10, review of 6b-1): `Get-DeployedEnvs` throws when `docker ps` fails (else
  closing a PR "found no env" and left it running); a manual `destroy` of an env of another branch needs `force`, like
  deploy (`destroy.ps1 -AsBranch`).
- The CI key is separate from the user's (2026-12-10): no passphrase, `authorized_keys` of `deploy` by hand on the running
  server, `ci_ssh_public_keys` for a rebuilt one; `user_data` is ignored so a new key never replaces the server.

- Preview flags, no labels (2026-12-10): a PR label would only move the button to another place and would let anyone
  with triage rights run code with the secrets, so previews are started from Run workflow. Flags are a form field
  (`flags`) and a push keeps each env's flags from its label `ee.flags` (nothing new is stored). What runs is shown by
  the read-only action `list` (a table in the run summary), not by a web page with Docker access.
- Nightly cleanup (2026-12-11): **an env is never removed because of its age**, an old one only gets a reminder comment.
  Removed without a warning: an env whose PR was closed after its last deploy, a database without an env (older than
  24 h), images no env uses. A scheduled GitHub Actions workflow with the scripts of `preview`, not a timer or a
  controller on the server; the button is a dry run by default. Everything is read before the first change.
- PR checks, step A (2026-12-14): what has an exact answer **blocks the merge** (build with warnings as errors, format,
  .NET tests, Pester tests of the scripts, migrations, API contract); what is a heuristic (coverage) only **reports**, with no
  threshold until the numbers are known (lines 79.6% on 2026-12-15). Checks run as `tools/*.ps1`, the same locally and in CI;
  no third-party actions (only GitHub-owned and verified ones are allowed).
- Analyzers (2026-12-16, stage 5a B1): C# gets Meziantou.Analyzer and Roslynator.Analyzers as `GlobalPackageReference`
  (central, pinned) plus `CA2100` and `CA5394`; all as warnings, which `TreatWarningsAsErrors` makes errors. Off: the
  documentation rules of Roslynator (CS1591 is off already), and a closed list of Meziantou/CA rules that do not fit this
  code; every switch-off has a reason in `AnalyzerConfig.Tests.ps1`. A single wrong hit is a `SuppressMessage` with a
  justification. Roslynator's formatting is not used (one formatter: `dotnet format`). PowerShell gets PSScriptAnalyzer
  (Warning and Error block; Information does not) with a settings file of excluded rules with reasons. Both are gates that
  fail on "nothing checked". On Azure DevOps the same scripts run as a pipeline step.
- AI review of PRs (2026-12-16, stage 5a B2), an experiment for 8-10 PRs ([ai-review.md](ai-review.md)): Claude action and
  CodeRabbit side by side, **comments only, never a required check**. Claude with its own API key, not the token of the
  personal subscription (that would spend personal limits and put an account token into a public repo's secrets). It runs on
  every push of an eligible PR (few pushes per PR, and a manual re-run would be forgotten), capped at about $0.30 a run. **The model gets no shell,
  not even `git` or `gh`**: the key and the token are in the job's environment, the PR text is untrusted and comments are public. One checklist for both: `docs/review-checklist.md`.
- The Claude reviewer is switched off (2026-12-29), after 3 PRs with code: it found 2 real things in the first and nothing in the next two,
  while CodeRabbit found something every time; about $0.15 a run. Switched off in GitHub (Actions -> Disable workflow, key revoked), the file stays so it can
  be turned on again. CodeRabbit stays as the only AI reviewer; the table in [ai-review.md](ai-review.md) goes on for it. A decision on a small sample, reversible.
- Security scans (2026-12-17, stage 5b-1): every action pinned by commit SHA (GitHub's own too: Dependabot updates them, so
  one rule without exceptions is cheaper). zizmor inside the existing workflow check, not as an action. CodeQL by default
  setup, informational, until there is a need for an own workflow. Dependabot weekly and grouped, **no auto-merge**; its PRs
  get no preview.
- Image checks (2026-12-21, stage 5b-2): one script and one CI job, `tools/image-check.ps1` and `image-checks`: hadolint, a build
  of the three images **with `--pull`** (an old local base image gives vulnerabilities a runner never sees) and Trivy on each. Trivy reads a
  `docker save` tar, never a mounted Docker socket. Fails on fixable HIGH and CRITICAL; hadolint from warning. Exceptions only in
  `.trivyignore.yaml`, each with a statement and an expiry date. Runs on every PR (no path filter: the preview of a PR without a Dockerfile change
  uses the same base images). No nightly scan: no image of `master` runs for long, and every PR scans afresh.
- Dashboard files recreate `otel` (2027-01-02, O2 review, PR #60): compose hashes the service definition, not the content behind an `environment:` config
  source (verified on a probe service), so an edited dashboard would not reach a running container. `Invoke-PlatformCompose` puts a SHA-256 of the files in
  `EE_GRAFANA_CONFIG_HASH`, a label of `otel` only. Minimum Compose for `!override` is 2.24.4.
- Grafana stays anonymous Admin (2027-01-02, O2 review, PR #60): env containers share the network `ee-platform` and reach `otel:3000`. Accepted for a one-person PoC; the fix is the separate platform network of the deferred hardening. With a second user: turn anonymous off and set a password.

## Open topics

- QA access to previews (auth), cost and limits, a shared staging env: decide at the stage that needs them.
- Stage Q (review comments into analyzer rules) is skipped (2026-12-29): the new project has no reviews, so there are no recurring comments to turn into rules. It returns if such comments appear.

# Stage 4a, part 1: CI, keyset paging, `prod`, the breaking migration

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reach the moment where a green PR breaks a running production-like env with a million rows (spec steps 1-4).

**Architecture:** A minimal GitHub Actions workflow; a keyset iterator on `GET /products`; env `prod` handled specially by the
deploy scripts (no seed, no reset), with bulk data, a load script and a pause between migration and roll-out; then a plain
column rename shipped through that process.

**Tech Stack:** .NET 10, EF Core + Npgsql 10, xUnit + Testcontainers, PowerShell 7 + Pester, GitHub Actions, Bruno.

**Spec:** `docs/superpowers/specs/2026-12-03-stage-4a-migration-safety-design.md`. Steps 5-11 (checks, expand/contract,
Squawk) get **part 2**, written after Task 4: they depend on what `prod` shows and how CI behaves.

## Global Constraints

- Never commit, push, open or merge a PR, or change GitHub settings: the user does. Stop after each task; report in
  Ukrainian what was added and how it works; give the run-and-test guide when the user has reviewed.
- One task = one branch and PR (user creates the branch before or after; `Part of #N`, never `Closes`).
- The GitHub issue text is shown to the user and created only after their "yes". The repository is public: no secrets.
- TDD for code and script helpers. After each task: `docs/STATUS.md`, and the docs the task names; decisions to `docs/decisions.md`.
- `DOCKER_CONTEXT=desktop-linux`; files LF; code, files and docs in English; build warnings are errors.
- Production env names are `prod` and `production`, any casing (same as `SeedGuard`).
- Paging (changed 2026-12-04, see the spec and Task 2): `{ items, newerCursor, olderCursor }`; `limit` (default 50,
  1..200) only on the first request, then only `cursor`; order (`created_at`, `id`) newest first; no total count.

## Review Focus

1. Many products with the same `created_at`: paging must neither skip nor repeat (Task 2).
2. A stale or hand-typed cursor on the Web page: back to the first page, not "API is unavailable" (Task 2).
3. Products added while someone pages: the next older page is unaffected (Task 2).
4. `db-reset`, `db-update -Restore` or `destroy` aimed at `PROD` by mistake: refused before anything is touched (Task 3).
5. `-PauseAfterMigrate` on a first deploy, and `prod-data.sql` run twice: no hang, no duplicate million (Task 3).

---

### Task 1: Minimal CI

**Files:**
- Create: `.github/workflows/ci.yml`
- Modify: `docs/development.md` (new section "CI and pull requests"), `README.md`, `docs/architecture.md` (layout row), `docs/STATUS.md`

**Interfaces:**
- Produces: workflow `ci`, job `build-test` (the required status check's name; later tasks and part 2 add jobs).

- [ ] **Step 1: Write the workflow.** Triggers `pull_request` and `push` to `master`; `permissions: contents: read`;
  `ubuntu-latest`; `actions/checkout@v4`, `actions/setup-dotnet@v4` with `global-json-file: global.json`; then
  `dotnet build EphemeralEnvs.slnx -c Release` and `dotnet test EphemeralEnvs.slnx -c Release --no-build`.
- [ ] **Step 2: Run the same two commands locally.** Expected: build with 0 warnings, all tests pass.
- [ ] **Step 3: Docs:** the PR flow (branch -> push -> PR -> checks -> merge), what the job runs, and the branch protection
  clicks for the user (Settings -> Rules: require a PR and the status check `build-test` on `master`).
- [ ] **Step 4: Draft the GitHub issue** (title, goal, checklist of spec steps 1-11, link to the spec) and show it to the
  user. After their "yes": `gh issue create`; record the number in STATUS.
- [ ] **Step 5: Stop.** The user pushes a branch and opens the PR. Expected: `build-test` green on GitHub. If it fails on
  Linux (first run ever), diagnose with `gh run view --log-failed` and fix with systematic-debugging; ledger the cause.

### Task 2: Keyset paging

> **Superseded in part (2026-12-04, user's review):** the cursor is an opaque string with direction, position and page
> size; the response is `ProductPageDto(Items, NewerCursor, OlderCursor)`; all paging logic is in the API
> (`GetProductsQuery(int? Limit, string? Cursor)`, `ProductCursor`). The Interfaces and link rules below are history.

**Files:**
- Create: `src/EphemeralEnvs.Contracts/ProductPaging.cs`, migration `AddProductsPagingIndex`,
  `tests/EphemeralEnvs.Api.Tests/ProductPagingTests.cs`, `tests/EphemeralEnvs.Web.Tests/ProductPagingPageTests.cs`,
  `tests/bruno/products/list-older.yml`
- Modify: `GetProducts.cs`, `ProductsController.cs`, `ProductConfiguration.cs`, `Application/DependencyInjection.cs`,
  `ProductsApiClient.cs`, `HomeController.cs`, `HomeIndexModel.cs`, `Views/Home/Index.cshtml`, `Views/Home/Widget.cshtml`,
  `wwwroot/js/widget.js`, `FeatureFlagPageTests.cs`, `DomainValidationTests.cs`, `tests/bruno/products/*.yml`,
  `docs/development.md`, `docs/architecture.md`, `docs/decisions.md`, `docs/STATUS.md`

**Interfaces:**
- Produces: `public static class ProductPaging { public const int DefaultLimit = 50; public const int MaxLimit = 200; }`;
  `record GetProductsQuery(int Limit = ProductPaging.DefaultLimit, Guid? OlderThan = null, Guid? NewerThan = null)`;
  `GET /products?limit=&olderThan=&newerThan=`; index `ix_products_created_at_id`;
  `Task<IReadOnlyList<ProductDto>?> ProductsApiClient.GetProductsAsync(Guid? olderThan, Guid? newerThan, CancellationToken ct)`
  (`null` = the API answered 400); `HomeController.Index(Guid? olderThan, Guid? newerThan)`.

- [ ] **Step 1: Failing API tests** in `ProductPagingTests` (products with controlled times: register a fixed
  `TimeProvider` through `ApiFactory`'s `configureServices`, dates in 2099 so they are the newest):
  - `Limit_ReturnsTheNewestFirst`: 5 products at increasing times; `?limit=3` -> exactly the 3 latest, newest first.
  - `OlderThan_WalksAllOfThem_WithEqualCreatedAt`: 5 with the same time; pages of 2 -> 5 distinct ids, none twice.
  - `NewerThan_ReturnsTheAdjacentPage_NewestFirst`: from the oldest of 5, `limit=2` -> the 2 just above it, newest first.
  - `NewProducts_DoNotShiftTheOlderPage`: take page 1, add a newer product, `olderThan` returns the same ids as before the add.
  - `NoLimit_Returns50`: 51 products -> 50.
  - `BadQuery_Returns400ProblemDetails` (theory): `limit=0`, `limit=201`, both cursors, an unknown id.
- [ ] **Step 2:** `dotnet test tests/EphemeralEnvs.Api.Tests --filter ProductPagingTests`. Expected: FAIL (all rows returned, 200 for bad queries).
- [ ] **Step 3: Implement.** The seek must use PostgreSQL row comparison so the index is used:
  `EF.Functions.LessThan(ValueTuple.Create(p.CreatedAt, p.Id), ValueTuple.Create(cursor.CreatedAt, cursor.Id))`
  (`GreaterThan` + ascending + reverse for `newerThan`), not an `OR` expression. Unknown cursor ->
  `DomainValidationException` (existing handler -> 400); limit range by `[Range]` on the action parameter; both cursors ->
  `ValidationProblem`.
- [ ] **Step 4: Index and migration:** `HasIndex(p => new { p.CreatedAt, p.Id })`, name `ix_products_created_at_id`;
  `dotnet ef migrations add AddProductsPagingIndex --project src/EphemeralEnvs.Data`. Expected: `Up` has only `CreateIndex`.
- [ ] **Step 5:** `dotnet test`. Expected: all pass (`DomainValidationTests` compiles against the new record unchanged in meaning).
- [ ] **Step 6: Failing Web tests** (`StubApiHandler` records the request URI; page size 50):
  - `Index_FullPage_LinksToOlderWithTheLastId`; `Index_ShortFirstPage_HasNoPagerLinks`.
  - `Index_OlderThan_IsPassedToTheApi_AndLinksNewerAndNewest`.
  - `Index_CursorRejectedByTheApi_RedirectsToTheFirstPage` (stub 400 -> 302 to `/`).
  - `Index_Heading_HasNoCount`: `<h1>Products</h1>` (the old count would be the page size); update `FeatureFlagPageTests` line 133.
- [ ] **Step 7:** run them. Expected: FAIL. **Implement** the Web. Links: "Newest" when a cursor was given; "Newer" (first id)
  when a cursor was given and it was `olderThan` or the page is full; "Older" (last id) when the page is full or it was
  `newerThan` and the page is not empty. `dotnet test` -> PASS.
- [ ] **Step 8: Widget:** same three buttons and rules in `Widget.cshtml` / `widget.js` (`textContent` only); after adding a
  product go back to the newest page. No JS test project: verify in the browser on `dev` (Playwright or by hand).
- [ ] **Step 9: Bruno:** `list` uses `?limit=3` and checks length 3 and newest-first order, stores the last id in a runtime
  variable; new `list-older` (seq 2; renumber the rest) checks no overlap and not newer than that id. Run
  `npm --prefix tests/bruno test` twice against a redeployed `dev`. Expected: green both times.
- [ ] **Step 10: Docs** (query parameters, why keyset not offset, index), STATUS; stop. PR `Part of #N`.

### Task 3: Env `prod`, its data, load, pause, baseline

**Files:**
- Create: `deploy/prod-data.sql`, `deploy/load.ps1`, `tests/deploy/ProductionEnv.Tests.ps1`, `docs/migrations.md`
- Modify: `deploy/lib/EphemeralEnvs.Deploy.psm1`, `deploy/deploy.ps1`, `deploy/db-update.ps1`, `deploy/db-reset.ps1`,
  `deploy/destroy.ps1`, `docs/environments.md`, `docs/architecture.md`, `README.md`, `docs/decisions.md`, `docs/STATUS.md`

**Interfaces:**
- Produces: `Test-ProductionEnv -EnvName <string>` -> `[bool]` (exported); `deploy.ps1 -PauseAfterMigrate`;
  `destroy.ps1 -Force`; `deploy/load.ps1 -Env <env> [-IntervalMs 500]`.

- [ ] **Step 1: Failing Pester tests** (no Docker needed: the refusals come before any Docker call):
  - `Test-ProductionEnv` true for `prod`, `production`, `PROD`; false for `dev`, `prod-2`, `preprod`.
  - `Invoke-EnvDbReset -Env PROD` throws `*production*`; `Invoke-EnvDbUpdate -Env prod -Restore` throws `*production*`;
    `Invoke-EnvDestroy -Env prod` without `-Force` throws `*-Force*`.
- [ ] **Step 2:** `pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"`. Expected: the new ones FAIL.
- [ ] **Step 3: Implement** the helper, the refusals, and skipping the seed step (with a message) in deploy and db-update
  for production envs. Run Pester. Expected: all pass.
- [ ] **Step 4: `-PauseAfterMigrate`:** after migrate/seed and before the password rotation, `Read-Host` with a message
  saying that the old version is now running on the new schema. With no running api (first deploy) print that there is
  nothing to observe and do not wait.
- [ ] **Step 5: `prod-data.sql`:** psql variable `count` (default 1000000); `INSERT ... SELECT` from `generate_series`,
  ids `gen_random_uuid()`, names `Prod item <n>`, prices within `Product` limits, `created_at` spread back over about a
  year; inserts nothing if such rows exist; ends with `ANALYZE products`. Run command (docs):
  `Get-Content -Raw deploy/prod-data.sql | docker compose -p ee-platform -f deploy/platform/compose.yml exec -T postgres psql -U postgres -d ee_prod -v ON_ERROR_STOP=1`.
- [ ] **Step 6: `load.ps1`:** until Ctrl+C, each interval: `POST /products`, `GET /products/{id}` of it,
  `GET /products` (the first page), through `http://localhost:<proxy port>` with the env's API `Host` header, 5 s timeout. One line
  per failed call (time, method, path, status or error); totals ok/failed every 10 s.
- [ ] **Step 7: Try it:** deploy `-Env prod`; run the data script twice. Expected: 1,000,000 rows, the second run inserts 0.
  Record how long the load took. `EXPLAIN (ANALYZE)` the paging query for a deep cursor: expected an index scan on
  `ix_products_created_at_id`, milliseconds. `destroy.ps1 -Env prod` without `-Force`: refused.
- [ ] **Step 8: Baseline:** with `load.ps1` running, redeploy `prod` with no schema change. Record the number and kind of
  failed requests in `docs/migrations.md` ("What happened to prod").
- [ ] **Step 9: Docs** (the `prod` rules, data, load, pause, no Bruno against `prod`), STATUS; stop. PR `Part of #N`.

### Task 4: The breaking rename (the lesson)

**Files:**
- Create: migration `RenameProductNameToTitle`; in the repair PR, migration `RenameProductTitleToName`
- Modify: `Product.cs` (property `Name` -> `Title`; `NameMaxLength` and the validation field `Name` stay),
  `ProductConfiguration.cs`, the three query handlers and domain tests that read the property,
  `docs/migrations.md`, `docs/STATUS.md`

**Interfaces:**
- Consumes: `prod`, `load.ps1`, `-PauseAfterMigrate` (Task 3).
- Produces: `docs/migrations.md` account of what broke, for part 2.

- [ ] **Step 1: Make the rename** the way anyone would: property, mapping `HasColumnName("title")`, `ProductDto.Name` and
  API errors unchanged. Add the migration. Expected: `Up` contains `RenameColumn` (if EF scaffolds drop+add, fix it to
  `RenameColumn` and ledger it).
- [ ] **Step 2:** `dotnet test`. Expected: **all green** (that is the point). Stop: the user opens the PR, sees CI green,
  merges.
- [ ] **Step 3 (user, guided): break it.** `load.ps1 -Env prod` running; `deploy.ps1 -Env prod -PauseAfterMigrate`.
  Expected during the pause: failed requests, `column p.name does not exist` in the API logs and Aspire Dashboard.
  Continue: failures stop. Record counts.
- [ ] **Step 4 (user, guided): try rollback.** `git switch --detach <previous commit>`;
  `./deploy/deploy.ps1 -Env prod -Force`. Expected: the old code stays broken on the new schema (deploy may fail its
  readiness or `/` wait: record what it does). `git switch master`.
- [ ] **Step 5: Repair forward** on a new branch: the code back to `Name`, and a **new** migration
  `RenameProductTitleToName` (never delete or revert the applied one). `dotnet test` green. PR, merge, deploy with the
  pause: observe that the repair also breaks the running version for the window.
- [ ] **Step 6: Write it down** in `docs/migrations.md`: what CI saw, what `prod` did, why rollback did not help, why the
  repair is a migration. STATUS: next is writing part 2. Stop.

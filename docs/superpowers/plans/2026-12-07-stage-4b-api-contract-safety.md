# Stage 4b: API contract safety Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A required PR check `api-contract` that fails when the OpenAPI document of a PR breaks existing clients compared with the target branch, unless the break is allowed by an entry with a reason.

**Architecture:** The contract is a committed snapshot `docs/api/openapi.json`, written by an xUnit test that hosts the API with fixed settings (the test also fails when the file is stale). `tools/api-contract-check.ps1` takes the base's snapshot with `git show`, runs a pinned, checksum-verified oasdiff binary, and applies exceptions from `docs/api/breaking-allowed.txt` that the PR itself adds. Pure logic lives in `tools/lib/EphemeralEnvs.ApiContract.psm1` with Pester tests.

**Tech Stack:** .NET 10, xUnit, `WebApplicationFactory`, PowerShell 7 + Pester 5, oasdiff 1.41.0 (Go binary from the GitHub release), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-07-stage-4b-api-contract-safety-design.md`

## Global Constraints

- Never commit, push or create branches (CLAUDE.md): "Commit" means leave the change in the working tree. The user commits.
- oasdiff **v1.41.0**. The sha256 values come from the release's own `checksums.txt` (`gh release download v1.41.0 --repo oasdiff/oasdiff -p checksums.txt`); the plan carries none.
- Snapshot `docs/api/openapi.json`; exceptions `docs/api/breaking-allowed.txt`; binary cache `.tools/oasdiff/<version>/` (git-ignored).
- Exceptions: whole oasdiff line `METHOD /path text`, a `# reason: <text>` line right above each, valid only when the entry is new compared with the base's file; a malformed file fails the check (fail closed).
- `--fail-on ERR`; warnings do not fail. A git failure or an oasdiff exit code above 1 is a failure, never "nothing to check".
- `.ps1`/`.psm1` files are **ASCII-only**. Docs, code and comments in English. Pester tests are not in CI.
- Every check is first seen red (the demo PR, closed unmerged, is prepared by Claude, opened by the user).
- Run all tests with `DOCKER_CONTEXT=desktop-linux` set; `dotnet build -c Release` has warnings as errors; `dotnet format --verify-no-changes` must be clean.

## Review Focus

1. An exceptions file with CRLF line endings (Windows), blank lines between entries, extra spaces, or an entry whose reason is empty (`# reason:`) or separated from it by a blank line: the first two parse, the last two fail.
2. The base has no snapshot (the first PR) or no exceptions file: pass with a message, not an error.
3. The head's snapshot was deleted while the base has one: fail, not "nothing to check".
4. A downloaded archive with a wrong checksum, or a cache directory left half-extracted by an interrupted run: never executed.
5. oasdiff exits with a code above 1 (an invalid file): the check fails; an exception that matches nothing only warns.

---

### Task 1: The snapshot and the test that keeps it fresh

**Files:**
- Create: `tests/EphemeralEnvs.Api.Tests/OpenApiSnapshotTests.cs`, `docs/api/openapi.json` (generated), `tools/update-api-snapshot.ps1`
- Modify: `.gitignore` (add `.tools/`)

**Interfaces:**
- Produces: the file `docs/api/openapi.json`; env var `OPENAPI_SNAPSHOT_UPDATE=1` makes the test write it; `./tools/update-api-snapshot.ps1` runs that test with the variable and prints that the file changed.

- [ ] **Step 1: Write the failing tests** in `OpenApiSnapshotTests` (no database: reuse the `NoDb` string style of `SwaggerTests`):
  - `Snapshot_MatchesTheDocumentOfTheApi`: hosts the API with `ApiFactory`, settings `App:EnvironmentName` = `"contract-snapshot"` and **every** constant of `EphemeralEnvs.Contracts.FeatureFlags` set to `"true"` as `FeatureManagement:<name>` (found by reflection over its public const strings, so a new flag is on without editing the test), reads `/openapi/v1.json`, re-serialises it **indented** (`JsonSerializerOptions { WriteIndented = true }` over a `JsonDocument`/`JsonNode`, LF endings, one trailing newline) and compares it with `docs/api/openapi.json` found by walking up from `AppContext.BaseDirectory` to the folder that holds `EphemeralEnvs.slnx`. Failure message: `The API contract changed. Regenerate the snapshot: ./tools/update-api-snapshot.ps1, review the diff of docs/api/openapi.json (it is what clients see).` With `OPENAPI_SNAPSHOT_UPDATE=1` it writes the file and passes.
  - `Snapshot_HasEveryOperationOfEveryFlag`: the snapshot contains the path `/products/stats` or whichever operation `[FeatureGate(FeatureFlags.ProductStats)]` guards in `ProductsController` (read the path from the controller), proving the flags were on.
- [ ] **Step 2: Run to see RED:** `DOCKER_CONTEXT=desktop-linux dotnet test tests/EphemeralEnvs.Api.Tests --filter OpenApiSnapshotTests`. Expected: first test fails because the file is missing.
- [ ] **Step 3: Implement** `tools/update-api-snapshot.ps1` (sets `OPENAPI_SNAPSHOT_UPDATE=1` for the child only, runs `dotnet test tests/EphemeralEnvs.Api.Tests -c Release --filter Snapshot_MatchesTheDocumentOfTheApi`, restores the variable, exits with the test's exit code) and add `.tools/` to `.gitignore`. Run it to create `docs/api/openapi.json`; read the file: it must show `Environment: contract-snapshot`, the stats operation, and the paging `cursor`/`limit` parameters.
- [ ] **Step 4: Run to see GREEN**, then run it **twice** more: the file must not change (byte-stable).
- [ ] **Step 5: Mutation proof:** temporarily rename a property of `CreateProductRequest`; the first test must fail with the regenerate message; revert and see green. Record the output in the ledger.
- [ ] **Step 6:** `dotnet test EphemeralEnvs.slnx -c Release` and `dotnet format --verify-no-changes`. Expected: green, clean. Leave in the working tree.

### Task 2: The pinned oasdiff binary

**Files:**
- Create: `tools/oasdiff/version.json`, `tools/lib/EphemeralEnvs.ApiContract.psm1`, `tests/deploy/ApiContract.Tests.ps1`

**Interfaces:**
- Produces (module `EphemeralEnvs.ApiContract`, all exported):
  - `Get-OasdiffPlatform -IsWindows <bool> -IsLinux <bool> -Architecture <string> : string` returns `windows_amd64` or `linux_amd64`, throws `Unsupported platform ...` otherwise.
  - `Assert-FileSha256 -Path <string> -Expected <string>` throws `Checksum mismatch ...` (names both values) when the hash differs, case-insensitively equal passes.
  - `Install-Oasdiff -VersionFile <string> -CacheRoot <string> -Platform <string> -Download <scriptblock> : string` returns the path of the executable. `version.json` is `{ "version": "1.41.0", "sha256": { "windows_amd64": "...", "linux_amd64": "..." } }`. The `-Download` scriptblock receives `(url, destinationFile)` (default: `Invoke-WebRequest`; a parameter so tests need no network). URL: `https://github.com/oasdiff/oasdiff/releases/download/v<version>/oasdiff_<version>_<platform>.tar.gz`.
- Behaviour of `Install-Oasdiff`: the archive is kept at `<CacheRoot>/<version>/` and **verified on every run** (cheap); it is extracted into a temporary sibling folder and moved into place, so an interrupted run leaves no half-extracted `oasdiff` that is trusted; extraction uses `tar -xzf`.

- [ ] **Step 1: Fill `version.json`** from the release's `checksums.txt` (both platforms; verify the windows value by also hashing the downloaded file once).
- [ ] **Step 2: Write failing Pester tests** (a tiny `.tar.gz` with a fake `oasdiff`/`oasdiff.exe` file built in `$TestDrive`, its real sha256 put in a temporary version file): `Get-OasdiffPlatform` for both and an unsupported one; `Assert-FileSha256` equal/different/different case; `Install-Oasdiff` downloads once and returns the exe; a **second call does not call `-Download` again**; a wrong checksum throws and **no executable is left**; a leftover half-extracted folder from an earlier run is not trusted (the archive is re-verified, extraction redone).
- [ ] **Step 3: Run RED:** `pwsh -NoProfile -c "Invoke-Pester tests/deploy/ApiContract.Tests.ps1 -Output Detailed"`. Expected: the functions do not exist.
- [ ] **Step 4: Implement** the three functions to the interfaces above.
- [ ] **Step 5: Run GREEN**, then one real call: `Install-Oasdiff` with the real version file into `.tools/oasdiff` and `& <exe> --version` prints `oasdiff version 1.41.0`.

### Task 3: The exceptions file

**Files:**
- Modify: `tools/lib/EphemeralEnvs.ApiContract.psm1`, `tests/deploy/ApiContract.Tests.ps1`
- Create: `docs/api/breaking-allowed.txt` (only a comment header explaining the format and that an entry is valid for the PR that adds it)

**Interfaces:**
- Produces:
  - `Get-ExceptionEntries -Lines <string[]> : object[]` each `{ Change <string>; Reason <string>; Line <int> }`. Blank lines and `#` comments other than `# reason:` are ignored; CRLF and surrounding spaces tolerated; an entry not **immediately** preceded by a `# reason: <non-empty>` line throws `Line <n>: "<entry>" has no reason ...`. The reason applies to the one entry below it.
  - `Get-EffectiveExceptions -BaseLines <string[]> -HeadLines <string[]> : object[]`: entries of the head (validated strictly) whose `Change` is not among the base's entries (the base is read leniently: every non-blank, non-comment line trimmed, no validation). A `$null` base (no file there) means every head entry is new.
  - `Format-BreakingChange -Change <object> : string` returns `"<operation> <path> <text>"` for an element of `oasdiff breaking --format json` (fields `operation`, `path`, `text`).
  - `Get-UnusedExceptions -Entries <object[]> -Changes <object[]> : object[]` the entries that match no change (compared with `Format-BreakingChange`, exact string).

- [ ] **Step 1: Write failing Pester tests**, one per rule of Review Focus 1, plus: two entries with their own reasons; the same entry in base and head is not effective; an entry only in the base is not effective; the reason of the first entry is not borrowed by the second; `Get-UnusedExceptions` returns the unmatched one.
- [ ] **Step 2: Run RED**, **Step 3: implement**, **Step 4: run GREEN** (`Invoke-Pester tests/deploy`, all of them: previous 119 stay green).

### Task 4: The check script, seen red

**Files:**
- Create: `tools/api-contract-check.ps1`

**Interfaces:**
- `./tools/api-contract-check.ps1 -BaseRef <ref>`; exit 0 = pass (or nothing to compare), 1 = breaking changes not allowed, any thrown error = failure.
- Consumes everything from Tasks 2-3. Steps in the script, in order: repository root; `merge-base`; base snapshot by `git show <base>:docs/api/openapi.json` (a non-zero exit **because the path does not exist at that commit** means "no snapshot at the base": print `No API snapshot at <ref>: nothing to compare.` and exit 0; tell that case apart from other git failures by checking with `git cat-file -e <base>:<path>` first); head snapshot is the working file: missing while the base has one throws; base/head exceptions as above; both snapshots written to a temp dir; `Install-Oasdiff`; `oasdiff breaking <base> <head> --format json` (exit code above 1 throws, with the output); errors are the items with `level` 3; effective exceptions are written to a temp ignore file and passed as `--err-ignore`; the final verdict is the **second** run `... --err-ignore <file> --fail-on ERR` (warnings printed, `::warning` in Actions); for each unmatched effective exception print a warning; for each remaining error print the `Format-BreakingChange` line (copy-paste ready for the exceptions file) and the two ways out (docs/api-contract.md); in Actions also `::error title=API contract::...`. Temp files removed in `finally`; the caller's location is restored.

- [ ] **Step 1: Pester test for what is pure** (a function `Get-ApiContractVerdict`-style split is the builder's call): where it is not pure, test by running the script in a throwaway git repository built in `$TestDrive` with two commits (a fake snapshot): no snapshot at the base passes; identical passes; a removed path fails (exit 1) and prints the exact line; the same with an exception added in the head passes; the same exception already in the base does not (exit 1); the head snapshot deleted fails. The throwaway repository needs only `docs/api/*` and the script's module: run the script from the real checkout with `-RepositoryRoot <path>` (add that parameter).
- [ ] **Step 2: Run RED**, **Step 3: implement the script**, **Step 4: run GREEN**.
- [ ] **Step 5: Real runs.**
  1. `./tools/api-contract-check.ps1 -BaseRef master` on the working tree: passes ("no snapshot at the base").
  2. The case that motivated the stage: take the document of the API **before** the paging change (worktree at `bcda160`; run the API there with `Swagger__Enabled=true`, `ConnectionStrings__Default='Host=localhost;Port=1;Database=x;Username=x;Password=x;Timeout=2'`, `Cors__AllowedOrigins=http://localhost:5080`, `ASPNETCORE_URLS=http://localhost:5137`; save `/openapi/v1.json`) and run the pinned oasdiff on it against `docs/api/openapi.json`. Expected: it reports `response-body-type-changed` for `GET /products` (array to object). Record the output in the ledger; remove the worktree.
  3. Mutation of the working copy: delete the `/products/{id}` path from `docs/api/openapi.json` and run with a base that has the snapshot (commit the snapshot in a **temporary local branch of a throwaway clone**, not in this repository): red with the copy-paste line; add that line with a reason to a copy of the exceptions file: green. Revert the mutation.

### Task 5: CI job, documentation

**Files:**
- Modify: `.github/workflows/ci.yml`, `README.md`, `docs/development.md`, `docs/architecture.md`, `docs/decisions.md`, `docs/STATUS.md`
- Create: `docs/api-contract.md`

- [ ] **Step 1: CI.** Add job `api-contract` (comment like the other required checks: the name is a status check; always reports): `ubuntu-latest`, `timeout-minutes: 10`, `actions/checkout@v7` with `fetch-depth: 0`, then on `pull_request` a `shell: pwsh` step `./tools/api-contract-check.ps1 -BaseRef $env:BASE_SHA` with `BASE_SHA` from `github.event.pull_request.base.sha`; outside a PR an echo step. No setup-dotnet or node needed (the script needs `git`, `pwsh`, `tar`, network). Validate the YAML parses.
- [ ] **Step 2: `docs/api-contract.md`:** how it works (the three parts), regenerate the snapshot, how to allow a break (format, reason, valid only for the PR that adds it), what the check sees and does not (the spec's list), the rule for compatible changes (add, never change; new things optional; keep the old field while any client may use it; remove in a later release: the expand/contract shape of 4a), and what failure looks like.
- [ ] **Step 3: other docs.** README row in "What is here" and the Documentation table; `development.md` CI section (the new job, regenerate command) and a line that the Pester suite now also covers `ApiContract`; `architecture.md` tools rows; `decisions.md` (snapshot, pinned binary 1.41.0 and why not 1.42.0, exceptions per-PR, `--fail-on ERR`, flags on by reflection); STATUS (task state, and "add `api-contract` to the `protect-master` ruleset after the first green run", as the user's action).
- [ ] **Step 4: Demo PR preparation (Claude prepares, the user opens and later closes it):** write into the ledger and the final report the exact steps: recommended branch name `demo/breaking-api-change` (the user creates it), the change (rename `CreateProductRequest.Name` JSON property to `title`, or make `GET /products` require a new parameter), the snapshot regeneration, the expected red `api-contract` with `build-test` green, and then the same change with an exception entry expected green. Do not create the branch.
- [ ] **Step 5: Full verification:** `dotnet test EphemeralEnvs.slnx -c Release`, `dotnet format --verify-no-changes`, `Invoke-Pester tests/deploy`, link check of the touched docs. Report in Ukrainian; the test guide only after the user's review.

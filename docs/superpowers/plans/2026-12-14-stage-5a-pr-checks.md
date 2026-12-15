# Stage 5a, step A: cheap PR checks. Implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A failing script test or a formatting error blocks a merge, and every CI run shows the test coverage in its summary.

**Architecture:** Two scripts in `tools/` (the same locally and in CI) called from `ci.yml`: coverage and format join the required job `build-test`, the Pester tests get a new job `script-tests`.

**Tech Stack:** GitHub Actions, PowerShell 7, Pester 6.2.0, coverlet.collector (already referenced), ReportGenerator 5.6.3 as a local dotnet tool.

**Spec:** `docs/superpowers/specs/2026-12-14-stage-5a-pr-checks-design.md`

## Global Constraints

- **Never commit.** Stop after each task, report in Ukrainian what was added, how it works, how to run and test it.
- Only actions from GitHub or verified creators; this stage adds none. `permissions: contents: read` stays.
- The job name `build-test` stays (the ruleset refers to it).
- No coverage threshold. No new analyzers (step B), no scanners (stage 5b).
- LF line endings.
- Existing test assertions are not changed without the user's confirmation.

## Review Focus

1. The GitHub runner sets `CI` and `GITHUB_*`: script tests that read them must still pass (Task 1, step 5).
2. Results of an earlier run must not be mixed into a new coverage report (Task 2, test).
3. The report tool fails or finds no coverage file: the run must fail, not show an empty summary (Task 2, test).
4. A test file with a syntax error must not count as "0 failed" (Task 1, test).
5. Pester cannot be installed on the runner: the job fails at that step (no `continue-on-error`; read in review).

---

### Task 1: `script-tests.ps1` and the job `script-tests`

**Files:**
- Create: `tools/script-tests.ps1`, `tests/deploy/ScriptTestsRunner.Tests.ps1`
- Modify: `.github/workflows/ci.yml`, `docs/development.md` (CI section), `README.md` if it lists the checks

**Interfaces:**
- Produces: `./tools/script-tests.ps1 [-Path <folder>]`, default `tests/deploy` of the repo; exit code 0 only when at least one test ran and nothing failed.

- [ ] **Step 1: Write the failing tests.** Each runs the script in a child `pwsh -NoProfile -File` on a folder under `TestDrive:` and asserts the exit code:

```powershell
It 'passes when every test passes'            { Invoke-Runner @{ 'a.Tests.ps1' = 'Describe d { It t { 1 | Should -Be 1 } }' } | Should -Be 0 }
It 'fails when a test fails'                  { Invoke-Runner @{ 'a.Tests.ps1' = 'Describe d { It t { 1 | Should -Be 2 } }' } | Should -Not -Be 0 }
It 'fails when a test file does not load'     { Invoke-Runner @{ 'a.Tests.ps1' = 'Describe d { It t { 1 | Should -Be 1 } }'; 'b.Tests.ps1' = 'Describe {{{' } | Should -Not -Be 0 }
It 'fails when there is no test file'         { Invoke-Runner @{} | Should -Not -Be 0 }
```

- [ ] **Step 2: Run them.** `Invoke-Pester tests/deploy/ScriptTestsRunner.Tests.ps1`. Expected: all four FAIL, including the first (the script does not exist yet).
- [ ] **Step 3: Implement `tools/script-tests.ps1`.** `Invoke-Pester` with `Run.PassThru`; `throw` when `FailedCount`, `FailedBlocksCount` or `FailedContainersCount` is above 0, or `TotalCount` is 0. On GitHub (`GITHUB_ACTIONS`) an `::error` annotation, as `tools/workflow-check.ps1` does.
- [ ] **Step 4: Run the tests, then the script.** Expected: 4 passed; `./tools/script-tests.ps1` ends with 0 failed, exit code 0.
- [ ] **Step 5: Run the script on Linux with the runner's variables.** In `mcr.microsoft.com/dotnet/sdk:10.0`, on a clone of a copy of the working tree, with `CI=true`, `GITHUB_ACTIONS=true`, `GITHUB_REPOSITORY`, `GITHUB_STEP_SUMMARY`, `GITHUB_OUTPUT`, `GITHUB_RUN_ID` set and a stub `docker` that exits 1. Expected: 0 failed. A failure here is a finding: debug it, do not skip the test.
- [ ] **Step 6: Add the job.** `script-tests`: `ubuntu-latest`, `timeout-minutes: 15`, `actions/checkout@v7`, a pwsh step `Install-Module Pester -RequiredVersion 6.2.0 -Force -Scope CurrentUser`, a pwsh step `./tools/script-tests.ps1`. Comment: becomes required after the first run.
- [ ] **Step 7: Verify and document.** `./tools/workflow-check.ps1` passes. `docs/development.md`: the job and the local command; remove "Pester script tests" from "Not in CI yet".

### Task 2: coverage and format in `build-test`

**Files:**
- Create: `tools/coverage.ps1`, `tests/deploy/Coverage.Tests.ps1`
- Modify: `dotnet-tools.json`, `.github/workflows/ci.yml`, `docs/development.md`

**Interfaces:**
- Consumes: Task 1's runner picks up the new test file.
- Produces: `./tools/coverage.ps1 [-NoBuild] [-OutputDir <folder>]`, default `artifacts/coverage`; writes `results/`, `report/SummaryGithub.md`, `report/index.html`.

- [ ] **Step 1: Add the tool.** `dotnet tool install dotnet-reportgenerator-globaltool --version 5.6.3` (local manifest).
- [ ] **Step 2: Write the failing tests** in `tests/deploy/Coverage.Tests.ps1`, `dotnet` mocked, `-OutputDir` under `TestDrive:`:

```powershell
It 'fails and writes no summary when the tests fail'          # dotnet test -> exit 1: Should -Throw; the summary file is empty
It 'appends the summary to GITHUB_STEP_SUMMARY'              # the reportgenerator mock writes report/SummaryGithub.md
It 'fails when the report cannot be made'                    # reportgenerator -> exit 1: Should -Throw; no summary
It 'removes the results of an earlier run before the tests'  # an old file under results/ is gone when dotnet test is called
```

- [ ] **Step 3: Run them.** Expected: FAIL, the script does not exist.
- [ ] **Step 4: Implement `tools/coverage.ps1`.** `dotnet test EphemeralEnvs.slnx -c Release [--no-build] --collect:'XPlat Code Coverage' --results-directory <OutputDir>/results`; `dotnet tool restore`; `dotnet reportgenerator` with `-reports:<results>/**/coverage.cobertura.xml`, `-reporttypes:MarkdownSummaryGithub;Html`, `-filefilters:-**/Migrations/*`. Check the exit code after each.
- [ ] **Step 5: Run the tests and a real run.** Expected: 4 passed; `./tools/coverage.ps1` passes all .NET tests and `SummaryGithub.md` lists the app assemblies, no migration classes, no test projects. Report the numbers to the user.
- [ ] **Step 6: Change `build-test`.** `Test` step: `./tools/coverage.ps1 -NoBuild` (pwsh). After it a step `Code is formatted`: `dotnet format EphemeralEnvs.slnx --verify-no-changes`.
- [ ] **Step 7: Check format on Linux** in the SDK container on a clone. Expected: exit code 0. Then `./tools/workflow-check.ps1` passes.
- [ ] **Step 8: Document** in `docs/development.md`: the two commands, where the report is, `dotnet format` to fix; drop "format check" and "coverage" from "Not in CI yet".

### Task 3: PR template, CODEOWNERS, ruleset, acceptance

**Files:**
- Create: `.github/pull_request_template.md`, `.github/CODEOWNERS`
- Modify: `docs/development.md`, `docs/decisions.md`, `docs/STATUS.md`, the spec ("Decisions during implementation")

- [ ] **Step 1: Template** with the headings `What changed`, `Why`, `How it was checked`. No checkboxes for things CI checks.
- [ ] **Step 2: CODEOWNERS:** `* @smarchenko`.
- [ ] **Step 3: Docs.** Ruleset instructions in `docs/development.md` list `script-tests` too; one entry in `docs/decisions.md` (what blocks a merge; no coverage threshold; no third-party actions).
- [ ] **Step 4: Final checks.** `./tools/script-tests.ps1`, `./tools/coverage.ps1`, `dotnet format --verify-no-changes`, `./tools/workflow-check.ps1`, all with exit code 0.
- [ ] **Step 5: Acceptance (the user).** Open the PR: all jobs green, the run summary shows coverage. Add `script-tests` to `protect-master`. In a throwaway branch break one format and one test, open a PR: red and not mergeable; close it.

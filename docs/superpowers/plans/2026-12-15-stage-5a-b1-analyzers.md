# Stage 5a, step B1: analyzers. Implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The build fails on a new violation of the chosen C# rules, a CI job fails on one in PowerShell, and the repository is clean under both.

**Architecture:** Meziantou and Roslynator come as build-time analyzers for every project (`GlobalPackageReference`); severities live in `.editorconfig`; a Pester test pins the list of switched-off rules. PSScriptAnalyzer runs from `tools/script-analysis.ps1` (the same command locally and in a new CI job).

**Tech Stack:** .NET 10 analyzers (Meziantou.Analyzer 3.0.357, Roslynator.Analyzers 5.1.0, built-in CA rules), PowerShell 7, PSScriptAnalyzer 1.25.0, Pester 6.2.0, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-15-stage-5a-b1-analyzers-design.md`

## Global Constraints

- **Never commit.** Stop after each task, report in Ukrainian: what was added, how it works, how to run and test it.
- `TreatWarningsAsErrors` and `MSBuildTreatWarningsAsErrors` stay on. A rule is never switched off to make the build pass, except the closed list of the spec (MA0004, MA0048, MA0002 and MA0006 under `tests/`, CA2100 under `tests/`, Roslynator documentation rules).
- Edits to code do not change behaviour. **No assertion of an existing test is changed**; report every edited test file with the reason.
- Only GitHub-owned and verified actions; `permissions: contents: read`; no `${{ }}` in `run:`.
- XML documentation stays optional (`CS1591` off). Migrations stay `generated_code`.
- LF line endings. English in code, comments and docs.

## Review Focus

1. Severities behave the same on Linux (CI) as on Windows: build on Linux, 0 warnings (Task 2, step 9).
2. Generated code (migrations, `*.g.cs`, source-generator output) is not flagged: part of "0 warnings" in Tasks 1 and 2.
3. An edit that changes meaning: a comparer made explicit must be the one the code had (the default string comparer is ordinal, case-sensitive); the suites guard it (Tasks 1 and 2).
4. A regex with a 1 s timeout throws `RegexMatchTimeoutException` on pathological input; normal input is unchanged (Task 1, test of the edited code if one exists, else read in review).
5. `script-analysis.ps1` must not go green when it analysed nothing or the module is missing (Task 3 tests).
6. PSScriptAnalyzer gives the same result on Linux as on Windows (Task 3, step 9).

---

### Task 1: Meziantou, its configuration and fixes

**Files:**
- Create: `tests/deploy/AnalyzerConfig.Tests.ps1`
- Modify: `Directory.Packages.props`, `.editorconfig`, the C# files the build points at, `docs/development.md` is left to Task 4

**Interfaces:**
- Produces: Pester test `AnalyzerConfig.Tests.ps1` with an allow-list of the form `'<section>::<RuleId>' = '<reason>'`; Task 2 adds its entries to the same list.

- [ ] **Step 1: Write the failing test.** `Describe 'analyzer switches in .editorconfig'`: parse `.editorconfig` into `section::rule` pairs for every line `dotnet_diagnostic.(MA|RCS|CA)\d+.severity = none`; the set must equal the allow-list exactly (both directions, so a missing and an extra entry fail). Allow-list now: `*.cs::MA0004` (no synchronization context in ASP.NET Core), `*.cs::MA0048` (command and handler share a file on purpose), `tests/**.cs::MA0002`, `tests/**.cs::MA0006` (string literals in test data). Section names exactly as written in the file.
- [ ] **Step 2: Run it.** `Invoke-Pester tests/deploy/AnalyzerConfig.Tests.ps1`. Expected: FAIL (the entries are not in `.editorconfig` yet).
- [ ] **Step 3: Add the package.** In `Directory.Packages.props`: `<GlobalPackageReference Include="Meziantou.Analyzer" Version="3.0.357" />` (with a one-line comment). Run `dotnet build EphemeralEnvs.slnx -c Release`. Expected: FAIL with MA warnings as errors (about 250), proving the analyzer is wired.
- [ ] **Step 4: Configure.** `.editorconfig`: a new block `# Analyzers (stage 5a B1)` after "Project overrides" with `dotnet_diagnostic.MA0004.severity = none` and `dotnet_diagnostic.MA0048.severity = none` (each with its reason), and in the existing `[tests/**.cs]` section `MA0002` and `MA0006` = none. Run the Pester test: PASS.
- [ ] **Step 5: Fix what remains** until `dotnet build EphemeralEnvs.slnx -c Release` has 0 warnings and 0 errors: MA0002 (pass `StringComparer.Ordinal`, the semantics the code already had), MA0006 (`string.Equals(a, b, StringComparison.Ordinal)`), MA0009 (a `matchTimeout` of one second), MA0016 (use the collection abstraction the message names), MA0074 (`StringComparison.Ordinal`), MA0163 (as the message says). Do not touch assertions.
- [ ] **Step 6: Run everything.** `dotnet test EphemeralEnvs.slnx -c Release --no-build` and `./tools/script-tests.ps1`. Expected: all pass (previous counts: .NET 331, Pester 379 plus the new tests). Report every edited test file.
- [ ] **Step 7: Prove the wiring.** In a throwaway copy of the repository (scratchpad, not the working tree) add `if (name == other)` on two strings to a file under `src/`: `dotnet build` must fail with MA0006. Note the result in the spec ("Decisions during implementation").

### Task 2: Roslynator, CA2100, CA5394, `TName`

**Files:**
- Modify: `Directory.Packages.props`, `.editorconfig`, `tests/deploy/AnalyzerConfig.Tests.ps1`, `src/EphemeralEnvs.Api/Chaos/ChaosMiddleware.cs`, the C# files the build points at

**Interfaces:**
- Consumes: Task 1's allow-list in `AnalyzerConfig.Tests.ps1` (the user confirms this edit of a test: it only adds entries).

- [ ] **Step 1: Extend the allow-list (RED).** Add the Roslynator documentation rules and `tests/**.cs::CA2100`. The exact RCS ids are those the build reports about XML documentation comments (measured: RCS1139, RCS1140, RCS1141, RCS1142, RCS1181, RCS1247; add any other the build shows, each with the reason "XML documentation is optional"). Run the Pester test. Expected: FAIL.
- [ ] **Step 2: Add Roslynator.** `GlobalPackageReference Roslynator.Analyzers` 5.1.0. In `.editorconfig`: `roslynator_analyzers.enabled_by_default = true` and `dotnet_analyzer_diagnostic.category-roslynator.severity = warning` for `*.cs`. Build. Expected: FAIL with about 167 RCS findings.
- [ ] **Step 3: Switch off the documentation rules** (`none`, one line per id, with the reason) and add `dotnet_diagnostic.CA2100.severity = warning` and `dotnet_diagnostic.CA5394.severity = warning` for `*.cs`, `CA2100` = none in `[tests/**.cs]`. Run the Pester test: PASS.
- [ ] **Step 4: Fix the `TName` rule.** `dotnet_naming_symbols.type_parameters.applicable_kinds = type_parameter`; severity of its naming rule `warning`. If a type parameter in the code violates it, rename it; if that is many, record a ruling and keep `suggestion`.
- [ ] **Step 5: Suppress the one justified hit.** In `ChaosMiddleware.cs` a `[SuppressMessage("Security", "CA5394", Justification = "...")]` on the method that uses `Random` (chaos fault injection, not cryptography).
- [ ] **Step 6: Fix the remaining findings** (about 27 Roslynator ones: read-only auto-properties, unused parameters and the like) until the build has 0 warnings. A finding that is wrong for this code gets a `SuppressMessage` with a justification, not a switch-off.
- [ ] **Step 7: Run everything.** `dotnet test`, `./tools/script-tests.ps1`, `dotnet format --verify-no-changes`. Expected: all pass, exit code 0.
- [ ] **Step 8: Prove the wiring** (throwaway copy): a read-only candidate property (RCS1170), and a SQL string built by concatenation passed to a command (CA2100) in `src/`: the build fails for each. Note the results in the spec.
- [ ] **Step 9: Build on Linux.** In `mcr.microsoft.com/dotnet/sdk:10.0` on a clone with the changed files copied in: `dotnet build EphemeralEnvs.slnx -c Release`. Expected: 0 warnings, 0 errors.

### Task 3: `script-analysis.ps1`, its settings, tests and CI job

**Files:**
- Create: `tools/script-analysis.ps1`, `tools/PSScriptAnalyzerSettings.psd1`, `tests/deploy/ScriptAnalysisRunner.Tests.ps1`
- Modify: `.github/workflows/ci.yml`, the scripts in `deploy/`, `tools/`, `tests/deploy/` that the analyzer flags

**Interfaces:**
- Produces: `./tools/script-analysis.ps1 [-Path <string[]>] [-Settings <string>]`; defaults `deploy`, `tools`, `tests/deploy` and `tools/PSScriptAnalyzerSettings.psd1`. Exit code 0 only when at least one script was analysed and there is no Warning or Error; 1 otherwise.

- [ ] **Step 1: Write the failing tests** like `ScriptTestsRunner.Tests.ps1` (child `pwsh -NoProfile -File`, throwaway folder, exact exit codes 0 and 1): a clean script passes (0); a script with `Invoke-Expression 'x'` fails (1; the fixture is this rule because "positional parameter" depends on the cmdlet; record the ruling in the spec); a folder with no script fails (1).
- [ ] **Step 2: Run them.** Expected: FAIL (script missing).
- [ ] **Step 3: Implement `tools/script-analysis.ps1`.** `Import-Module PSScriptAnalyzer -MinimumVersion 1.25.0 -ErrorAction Stop`; analyse each path with `-Recurse` and the settings; the `tests/deploy` pass also excludes `PSAvoidGlobalVars` and `PSReviewUnusedParameter` (reasons in a comment: Pester shares state through globals and blocks) unless Step 6 shows they can stay; print the findings; on GitHub a `::warning`/`::error file=…,line=…` per finding; `throw` on any Warning or Error and when no script was found.
- [ ] **Step 4: Write `tools/PSScriptAnalyzerSettings.psd1`.** `ExcludeRules` with a reason comment per rule: `PSAvoidUsingWriteHost`, `PSProvideCommentHelp`, `PSUseSingularNouns`, `PSUseShouldProcessForStateChangingFunctions`, `PSUseBOMForUnicodeEncodedFile`. Run the tests: PASS.
- [ ] **Step 5: Run it on the repository.** Expected: findings only of the kinds below.
- [ ] **Step 6: Fix.** Positional parameters (use names), empty catch (handle or comment why with a `Write-Verbose`), unused variable, literal hashtable, output type; review `PSReviewUnusedParameter` one by one (remove, use, or `SuppressMessage` with a justification). The six password parameters (`EphemeralEnvs.Deploy.psm1`, `EphemeralEnvs.Server.psm1`): `[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '<param>', Justification = 'comes from the environment, not a prompt')]`, and the same for `PSAvoidUsingUsernameAndPasswordParams`.
- [ ] **Step 7: Run it again.** Expected: exit code 0. Then `./tools/script-tests.ps1`. Expected: all pass (the edited scripts keep their tests green; no assertion changed).
- [ ] **Step 8: Add the job.** `ci.yml`, job `script-analysis` like `script-tests`: `ubuntu-latest`, 10 minutes, checkout, `Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Force -Scope CurrentUser`, `./tools/script-analysis.ps1`; comment: required after the user adds it to the ruleset. `./tools/workflow-check.ps1` passes.
- [ ] **Step 9: Run it on Linux** in the SDK container (clone + changed files, PSScriptAnalyzer installed): exit code 0.

### Task 4: Docs, decisions and final checks

**Files:**
- Modify: `docs/development.md`, `docs/decisions.md`, `docs/STATUS.md`, the spec ("Decisions during implementation"), `README.md` only if it lists the checks

- [ ] **Step 1: Docs.** `docs/development.md`, "Code quality": the two analyzers and where their switches are (`.editorconfig`), how to suppress one finding (`SuppressMessage` with a justification, never a switch-off), the allow-list test, `./tools/script-analysis.ps1`, the job `script-analysis`, the ruleset step; remove the line about analyzers from "Not yet". `docs/decisions.md`: one entry (what is on, what is off and why, Roslynator formatting not used).
- [ ] **Step 2: Final checks**, each with exit code 0: `dotnet build EphemeralEnvs.slnx -c Release`, `dotnet test EphemeralEnvs.slnx -c Release --no-build`, `dotnet format --verify-no-changes`, `./tools/script-tests.ps1`, `./tools/script-analysis.ps1`, `./tools/workflow-check.ps1`.
- [ ] **Step 3: Acceptance (the user).** Open the PR: all jobs green. Add `script-analysis` to the required checks of `protect-master`. On a throwaway branch add one C# violation (`==` on two strings in `src/`) and one PowerShell violation (`Invoke-Expression 'x'`): the PR is red (`build-test`, `script-analysis`) and cannot be merged; close it.

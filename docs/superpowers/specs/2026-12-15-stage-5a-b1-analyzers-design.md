# Stage 5a, step B1: analyzers for C# and PowerShell

Builds on [5a step A](2026-12-14-stage-5a-pr-checks-design.md). Step B2 (AI review) gets its own spec. Size: medium.

## Overview of changes

| Category | Change | Details |
|---|---|---|
| Contract (API, public interfaces) | No change | |
| Data | No change | |
| Design | Meziantou and Roslynator join the build as analyzers; PSScriptAnalyzer gets a CI job ([alternatives](#alternatives)) | [Design](#design) |
| Security | Rules CA2100 (SQL built from strings) and CA5394 (weak random) on; regex without timeout fixed (MA0009) | [C# rules](#c-rules) |
| Compatibility | Behaviour-preserving edits in code and tests (about 55 places); the .NET and Pester suites stay green | [Fixes](#fixes) |
| Performance | A little longer build | |
| Dependencies | `Meziantou.Analyzer` 3.0.357, `Roslynator.Analyzers` 5.1.0 (NuGet, build-time only); `PSScriptAnalyzer` 1.25.0 (PowerShell Gallery, CI only) | [Design](#design) |
| Tests | 7 scenarios | [Test plan](#test-plan) |

**Assumptions (not asked for):** see [Assumptions](#assumptions). **Open questions:** none.

## Task

Stage 5a's goal (the user, 2026-12-14): automate code review as far as possible. Step A added the gates for tests, format
and coverage. B1 adds analyzers that find what a reviewer would otherwise write in comments: wrong string comparison,
regex without a timeout, unused parameters, positional PowerShell parameters, and so on.

**Success:** the build fails on a new violation of the chosen rules in C#, and a CI job fails on one in PowerShell;
the code of the repository is clean under both.

**Not done here:** AI review (B2); CodeQL and other scanners (stage 5b); Roslynator's formatting package (it would argue
with `dotnet format` and `.editorconfig`); SonarAnalyzer.

## Decisions (the user's, 2026-12-15)

- **Roslynator is added** although it finds little by default (the user's choice: it is often combined with Meziantou).
  Measured on the code: with all rules on it gives 167 findings, 140 of them about XML documentation comments.
- B1 and B2 are separate steps.

## Measurements (on a throwaway copy, 2026-12-15)

Meziantou + Roslynator with default rules: 253 warnings. MA0004 `ConfigureAwait` 141, MA0002 51, MA0006 22, MA0048 21,
RCS1139 6, MA0009 5, MA0016 4, MA0074 2, MA0163 1. Roslynator with every rule as a warning: 167, of which RCS1141 86,
RCS1181 35, RCS1140 9, RCS1139 6, and about 27 others (RCS1170 7, RCS1163 4 and some single ones).
PSScriptAnalyzer: 276 on 51 files; `PSAvoidUsingWriteHost` 133, `PSProvideCommentHelp` 40, `PSUseSingularNouns` 32,
`PSUseShouldProcessForStateChangingFunctions` 21, `PSAvoidUsingPositionalParameters` 15, `PSReviewUnusedParameter` 14,
`PSAvoidGlobalVars` 8, password rules 6, empty catch 2, BOM 2, a few single ones.

## Design

### C# rules

Packages are added once for every project with `GlobalPackageReference` in `Directory.Packages.props`. Severity is set in
`.editorconfig`; `TreatWarningsAsErrors` turns every warning into a build error, as today.

| Rule | Setting | Why |
|---|---|---|
| Meziantou, all default rules | on | Correctness and best practices |
| MA0004 (`ConfigureAwait`) | none | ASP.NET Core has no synchronization context: 141 hits are noise |
| MA0048 (file name = type name) | none | Command and handler share a file on purpose (`CreateProduct.cs`) |
| MA0002, MA0006 in `tests/` | none | String literals in test data; not worth 58 edits of tests (**my call**) |
| Roslynator, whole category | warning | |
| Roslynator documentation rules (RCS1138-RCS1142, RCS1181, RCS1247 and any other about XML docs) | none | XML documentation is not required here (`CS1591` is off) |
| CA2100 | warning, none in `tests/` | SQL built from strings is a security finding |
| CA5394 | warning; the one hit (`Random` in `ChaosMiddleware`) gets a `SuppressMessage` with a justification | The chaos fault injection is not cryptography |
| `TName` naming rule | `applicable_kinds = type_parameter` (it was `namespace`, so it never applied) | A bug in the file inherited from the template |

The list of `none` entries is closed: only these. The same list, with a reason per entry, lives in the Pester test of
scenario 4; disabling one more rule means editing both (and the user confirms a change of that test). Notable changes go to
`docs/decisions.md`; this spec is not updated.

### Fixes

The code is changed until the build has 0 warnings: MA0002/MA0006 (sources and tools), MA0009 (regex with a
`matchTimeout` of 1 s, **my call**), MA0016, MA0074, MA0163, and the Roslynator findings that are not documentation.
The edits do not change behaviour. Tests are edited only where an analyzer still applies to them; an assertion is never
changed.

### PowerShell

| Piece | What it does |
|---|---|
| `tools/script-analysis.ps1` | Runs PSScriptAnalyzer on `deploy/`, `tools/` and `tests/deploy/`; fails (exit 1) on any Warning or Error, with a `::warning`/`::error` annotation per finding on GitHub; fails when no script was found or the module is missing. Same command locally and in CI |
| `tools/PSScriptAnalyzerSettings.psd1` | The rules; every excluded rule has its reason in a comment |
| `ci.yml`, job `script-analysis` | Installs PSScriptAnalyzer 1.25.0, runs the script. Not required until the user adds it to the ruleset |

Excluded rules (reasons in the settings file): `PSAvoidUsingWriteHost` (the scripts are command-line tools and print GitHub
commands), `PSProvideCommentHelp`, `PSUseSingularNouns`, `PSUseShouldProcessForStateChangingFunctions` (the scripts use
`-DryRun`), `PSUseBOMForUnicodeEncodedFile` (PowerShell 7 only). Kept and fixed: positional parameters, empty catch,
unused variable, literal hashtable, output type. The password rules stay on; the six places that take a password as a
string (it comes from the environment, not from a prompt) get a `SuppressMessage` with a justification. `PSAvoidGlobalVars`
and `PSReviewUnusedParameter` are reviewed one by one: fix, or exclude for `tests/` with a reason.

## Alternatives

| Option | For | Against |
|---|---|---|
| **A. Meziantou + Roslynator (selected rules) + CA2100/CA5394 + PSScriptAnalyzer (chosen)** | Correctness and style from two sources; security rules; PowerShell covered | Roslynator adds about 27 style findings of low value |
| B. Meziantou only | Least work | The user wants Roslynator |
| C. Add SonarAnalyzer | More rules | Mostly overlaps with the other two; noisier |
| D. `AnalysisLevel=latest-all` | All built-in rules | 408 CA2007 (the same `ConfigureAwait`), 100 CA2000, 62 CA1515, 38 CA1062: mostly noise |

## Assumptions

- Versions are the latest on 2026-12-15; Dependabot (which sees `Directory.Packages.props`) proposes updates, PSScriptAnalyzer is pinned in the workflow.
- Analyzers apply to `src/`, `tests/` and `tools/` alike, except the relaxations listed.
- Migrations stay `generated_code` (no analyzer runs on them).
- The job `script-analysis` is not required at first; the user adds it after the first run, as with `script-tests`.

## Test plan

| # | Scenario | Level |
|---|---|---|
| 1 | The whole .NET suite and `tests/deploy` stay green; no assertion changed; every edited test file is reported | Existing suites |
| 2 | `dotnet build -c Release` has 0 warnings and 0 errors with the analyzers on | Build |
| 3 | A violation of each family (a Meziantou rule in `src`, a Roslynator rule, CA2100) makes the build fail | Manual, once, on a throwaway copy; result in this spec |
| 4 | The `none` entries for MA/RCS/CA rules in `.editorconfig` are exactly the list in the test (a reason per entry); a rule cannot be switched off quietly | Pester, reads the file |
| 5 | `script-analysis.ps1` passes on a clean file and fails on a file with a positional parameter; fails when no script is found | Pester, child process on a temp folder |
| 6 | `script-analysis.ps1` passes on the repository | Run, and the CI job |
| 7 | A PR with a C# violation and one with a PowerShell violation are red | By the user on GitHub, once |

No business logic changes, so no mutation check.

## Decisions during implementation

- Task 1, wiring check: in a throwaway copy `direction == "n"` in `ProductCursor.cs` makes the build fail with MA0006.
- `tests/deploy/AnalyzerConfig.Tests.ps1` also lists `tests/**.cs::CA1707` (switched off since stage 0, found by the test itself).
- `StartsWithSegments(PathString)` compares ignoring case, so the fixed calls pass `StringComparison.OrdinalIgnoreCase` (the same behaviour). `==` on strings became `string.Equals(..., StringComparison.Ordinal)` (the same behaviour).
- A regex with an explicit timeout triggered MA0023 (unnamed groups); the four regexes with a capture group now use named groups (`name`, `id`, `length`, `token`), and their uses changed with them.
- `docs/api/openapi.json` did not change although two API methods now return `IReadOnlyDictionary`.
- Task 2, wiring check on a throwaway copy: a read-only candidate fails with RCS1170, SQL built by concatenation with CA2100, a type parameter `Foo` with IDE1006 (and CA1715, which already caught it), `Random.Shared` outside the suppression with CA5394.
- Suppressions with a justification instead of switch-offs (the closed list of switched-off rules is not touched): CA5394 on `ChaosMiddleware.InvokeAsync`; RCS1084 on `ProductsController.GetById` (`??` needs a cast that reads worse); RCS1170 on the classes `Product` and `DbToolHistoryEntry` (EF Core sets the properties, the private setters say so; get-only properties would also map, but changing the model is outside this step).
- Roslynator edits: `Results.Problem` named arguments in parameter order, `p?.StartsWith('/') != true`, `entityType?.IsOwned() != false`, explicit enum values (`Seed = 0`, `Backfill = 1`, `Normal = 0`, `Restore = 1`), parentheses in a `when` filter. Tests: method chaining on `UseSetting`/`SetParentId`, `await using` for the three `ApiFactory` instances of `ProductStatsTests`, `nameof(title)`, discards for unused lambda parameters, an unused constant removed, parentheses in one expression. No assertion changed.
- Task 3, ruling: the gate fails on Warning and Error only. Positional parameters (15) and output type (1) are Information in PSScriptAnalyzer 1.25.0, so they are reported by no one; the spec listed them as "kept and fixed", which was wrong about their severity.
- Task 3, `PSReviewUnusedParameter` is switched off for all scripts, not suppressed one by one: all 14 hits are parameters used inside a script block (`Use-DockerEnv -Server:$Server { ... -Force:$Force }`), which the rule cannot see; there is no true hit. The reason is in `tools/PSScriptAnalyzerSettings.psd1`.
- Task 3, `PSAvoidGlobalVars` is excluded only under `tests/` (`Coverage.Tests.ps1` shares state with a Pester mock through a global variable).
- Task 3, the password rules stay on; seven `SuppressMessage` attributes with a justification (six passwords, one `New-BasicAuthUsers`; for the last rule an empty suppression id, as the analyzer rejects the function name). Three functions with an inline parameter list (`Set-EnvDatabase`, `Get-DeployDbPassword`, `Set-EnvComposeVariablesFromState`) got an explicit `param()` block to carry the attribute; nothing else changed.
- Task 3, other fixes: `cleanup.ps1` keeps its case-sensitive `[hashtable]::new([StringComparer]::Ordinal)` with a `SuppressMessage`; two empty `catch` blocks (`compat-check.ps1`, `Server.Tests.ps1`) now write a verbose line; an unused variable in `PreviewWorkflow.Tests.ps1` (`$jobs`, assigned and never read) is removed. The test named "uses the Environment preview in every job" asserts only "at least 3": the dead line looks like an unfinished "in every job" check. The assertion is not changed here; the user decides.
- Task 3: the job `script-tests` also installs PSScriptAnalyzer, because the tests of `tools/script-analysis.ps1` are among the Pester tests. Locally they need the module too.
- Task 4: docs (`development.md` Code quality and CI sections, `decisions.md`); final checks all exit 0: build 0 warnings, 331 .NET tests, `dotnet format`, 386 Pester tests, `script-analysis` 54 scripts, `workflow-check`. No "Not yet" line about analyzers existed in `development.md`, so none was removed.
- The six documentation rules are switched off in `.editorconfig` and in the allow-list test together with `tests/**.cs::CA2100`; the `TName` rule is `type_parameter` with severity `warning`, no existing type parameter violated it.

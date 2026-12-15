# Stage 5a: cheap PR checks

Step A of stage 5a; step B (more analyzers for C# and PowerShell, AI review) gets its own spec. Size: medium.

## Overview of changes

| Category | Change | Details |
|---|---|---|
| Contract (API, public interfaces) | No change | |
| Data | No change | |
| Design | Format and coverage join `build-test`; a new job `script-tests` ([alternatives](#alternatives)) | [Design](#design) |
| Security | `permissions: contents: read` stays; no new actions, no secrets | [Design](#design) |
| Compatibility | A PR with badly formatted code or a failing script test can no longer be merged | [Manual step](#manual-step) |
| Performance | A new job runs in parallel; `build-test` gets longer by the coverage and format steps | |
| Dependencies | `ReportGenerator` (local dotnet tool); Pester 6.2.0 installed in the job | [Design](#design) |
| Tests | 7 scenarios | [Test plan](#test-plan) |

**Assumptions (not asked for):** see [Assumptions](#assumptions). **Open questions:** none.

## Task

The goal of stage 5a (the user, 2026-12-14): automate code review as far as possible, so a person reviews only logic and
design. Today a PR is checked for build warnings, .NET tests, migrations, the API contract and compatibility with the
previous version. Not checked: the Pester tests of the deploy scripts (they guard what gets deleted on the server),
formatting, and how much the tests cover.

**Success:** a failing script test or a formatting error blocks the merge; the coverage of a run is readable in its
summary without downloading anything.

**Not done here:** new analyzers, AI review (step B); security scanners (stage 5b); a coverage threshold; coverage
comments on the PR.

## Design

| Piece | What it does |
|---|---|
| `tools/coverage.ps1` | `dotnet test` with the coverlet collector, then ReportGenerator: a Markdown summary and an HTML report under `artifacts/coverage/`. Appends the summary to `GITHUB_STEP_SUMMARY` when set. Fails when the tests fail. `-NoBuild` as in CI |
| `tools/script-tests.ps1` | All Pester tests of `tests/deploy`; fails on a failed test, a test file that does not load, or no tests found |
| `ci.yml`, `build-test` | The `Test` step calls `tools/coverage.ps1`; after it, a step `dotnet format EphemeralEnvs.slnx --verify-no-changes` |
| `ci.yml`, `script-tests` | New job on `ubuntu-latest`: installs Pester 6.2.0, runs `tools/script-tests.ps1` |
| `dotnet-tools.json` | `dotnet-reportgenerator-globaltool` |
| `.github/pull_request_template.md` | What changed, why, how it was checked |
| `.github/CODEOWNERS` | `* @smarchenko` |

The job name `build-test` stays: the ruleset refers to it. Migrations are excluded from coverage (generated code); test
projects are excluded by coverlet by default.

Both checks run the same locally with the same scripts; `docs/development.md` says how.

### Manual step

After the first run the user adds `script-tests` to the required checks of the ruleset `protect-master`. Until then the
job reports but does not block.

## Alternatives

| Option | For | Against |
|---|---|---|
| **A. Format and coverage in `build-test`, a job for Pester (chosen)** | One .NET build; format is required at once; one check to add to the ruleset | A red `build-test` does not say what failed |
| B. A job per check | Clear names, parallel | Restore and build repeated, three new required checks |
| C. Coverage in Codecov | Coverage of the changed lines, as a PR comment | A third-party service and token; actions are limited to GitHub-owned and verified |

## Assumptions

- No coverage threshold: the numbers are unknown; a limit can come later.
- Pester is pinned to the version used locally (6.2.0).
- The order in `build-test` puts format last, so a formatting error does not hide failing tests.
- `ubuntu-latest` has Docker, which the API contract tests and the mocks of `docker` need.

## Test plan

| # | Scenario | Level |
|---|---|---|
| 1 | `script-tests.ps1` fails when a test fails | Pester, on a temporary test folder |
| 2 | `script-tests.ps1` fails when a test file does not load, and when no test file is found | Pester, on a temporary test folder |
| 3 | `coverage.ps1` fails when `dotnet test` fails, and writes no summary then | Pester, `dotnet` mocked |
| 4 | All script tests pass on Linux with the variables a GitHub runner sets (`CI`, `GITHUB_*`) | Run in a Linux container |
| 5 | The summary of a real run shows coverage per assembly, without migrations | Local run, then the first PR run |
| 6 | `dotnet format --verify-no-changes` passes on Linux on the current code | Run in a Linux container |
| 7 | A PR with a formatting error and a failing script test is red and cannot be merged | By the user on GitHub, once |

No business logic changes, so no mutation check.

## Decisions during implementation

- The tests of `script-tests.ps1` check the exact exit code 1 (a missing script gives another code), those of `coverage.ps1` the message of the exception: a bare "it fails" check passed before the script existed.
- The mock of `dotnet` in `Coverage.Tests.ps1` shares state through `$global:CoverageTest` (a mock body does not see `$script:` of the test); it is removed after each test.
- `dotnet format` runs with `--no-restore` after the build; the SDK of the Linux container gave exit code 0.
- Real coverage on 2026-12-15: lines 79.6%, branches 70.6%, 9 assemblies, no migrations.
- Found on the first PR run: the failure cases of `Coverage.Tests.ps1` printed `::error` on the runner (`GITHUB_ACTIONS=true`), and GitHub showed 2 red annotations on the PR. The tests now clear `GITHUB_ACTIONS` (and restore it); reproduced locally with `GITHUB_ACTIONS=true`: 2 lines before, 0 after. The tests of `script-tests.ps1` run the script in a child process with captured output, so they never leaked.

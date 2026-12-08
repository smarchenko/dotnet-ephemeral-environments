# Stage 4b: API contract safety (design)

Status: draft for approval (2026-12-07). Parent: [overall design](2026-11-11-branch-deployment-design.md) (row 4b).
Counterpart of [stage 4a](2026-12-03-stage-4a-migration-safety-design.md): 4a asks "what does the running version do with
the new schema?", 4b asks "what does a running **client** do with the new API?".

## Intent

The user wants a PR check that compares the OpenAPI document of the PR with the one of the target branch and turns red on a
change that breaks existing clients (a removed endpoint or field, a new required parameter, a changed type), unless the
break is **explicitly allowed**. Why now: in 4a the response of `GET /products` changed from an array to an object, and no
check noticed. The Web and the widget are deployed apart from the API, so for a while an old client calls the new API,
exactly as the old API ran on the new schema.

The habit to build, as in 4a: before changing a contract, ask what a client that is running now (or cached in a browser)
will do with it.

## Goals / non-goals / anti-goals

- Goals: a required PR check `api-contract` that fails on breaking changes found by oasdiff; a deliberate break is allowed
  by an entry in a file, **each entry with a reason**, valid for the PR that adds it only; the check runs locally
  with one command; the check is seen red on a real breaking change before it is trusted; a short document on what the
  check sees and what it does not.
- Non-goals: consumer-driven contract tests (Pact), a generated client, checking the Web's or the widget's real use of the
  API, API versioning (`/v2`), a lived-through exercise of expand/contract for the API (the rule is written in the document,
  not rehearsed), oasdiff's `changelog` output in PR comments, supply-chain pinning by SHA for GitHub Actions (5b).
- Anti-goals: a green run that proves nothing (the check is first seen red); an exception that silently outlives the PR that
  needed it; a document that depends on where it was generated (environment name, open flags), which would make every
  PR look like a change.

## Approaches considered

| | Source of the two documents | Trade-off |
|---|---|---|
| **A. A committed snapshot (picked, generated as in C since 2026-12-08)** | `docs/api/openapi.json` is generated with fixed settings and committed; CI fails when it is stale; CI compares it with the base's copy (`git show <merge base>:...`) | fast (no build of the old version); the contract change is **visible in the PR diff**; determinism solved in one place; the snapshot has to be committed with the change (CI says so) |
| B. Generate from both commits | a worktree of the base, build, run, as `compat-check` | no committed file; slow, and two APIs must run with identical settings |
| C. Generate at build time (`Microsoft.Extensions.ApiDescription.Server`) | document as a build artifact | the flag transformer needs `IFeatureManager`: settings hard to control |

| | Running oasdiff | Trade-off |
|---|---|---|
| **Script with a pinned release binary (picked)** | `tools/api-contract-check.ps1` downloads oasdiff v1.41.0 for the platform, verifies its sha256, runs it | one command locally and in CI, like `squawk-check.ps1`; the supply chain is ours to control |
| GitHub Action `oasdiff-action` | a step in the workflow | shorter; CI only; pinning by SHA is deferred to 5b |
| Docker image by digest | `docker run` | heavier than one binary |

## Design

### The snapshot

- `docs/api/openapi.json`: the document of `GET /openapi/v1.json`, written with stable formatting (indented, property
  order as generated). Text, so a pull request shows the contract change.
- **Fixed inputs**, because the document depends on the environment: `App:EnvironmentName` is a constant in the test
  (the description reads `Environment: <name>`), and **every feature flag is on** (`FeatureManagement:ProductStats=true`
  today; a new flag must be added to the test's list, and the test fails if the code has a `[FeatureGate]` flag the list
  lacks). With the flags on, the snapshot holds every operation that can ever answer, so a PR that only opens a flag is not
  a "new endpoint", and a flagged endpoint is still protected.
- **Written by every build of the API** (`Microsoft.Extensions.ApiDescription.Server`; revised 2026-12-08, was a test
  plus a regenerate script). The tool runs `Program.cs`, which for that run fixes the inputs (`ContractDocument`):
  environment name, every flag on (by reflection), `/chaos` off. The target always runs (a change in `Contracts` can
  change the document without recompiling the API) and normalises line breaks, so Windows and Linux write the same bytes.
- `build-test` fails when the committed file differs from what the build wrote: the check can trust the file.

### The check

`tools/api-contract-check.ps1 -BaseRef <ref>` (and the `api-contract` job in CI):

1. The base's snapshot is `git show <merge base of BaseRef and HEAD>:docs/api/openapi.json`. Without one (the PR that adds
   the snapshot) there is nothing to compare: say so, exit 0. Git failures are not "nothing to check" (as in 4a).
2. The head's snapshot is the file in the checkout (uncommitted counts, so it runs before a commit).
3. Runs `oasdiff breaking <base> <head> --err-ignore <effective exceptions> --fail-on ERR`. Errors fail; warnings are shown
   (GitHub annotations in Actions) and do not fail.
4. Prints, for each failure, what is wrong and the two ways out: make the change compatible (the rule in
   `docs/api-contract.md`), or add an exception.

### The exceptions file

`docs/api/breaking-allowed.txt`, our own format, because oasdiff cannot require a reason:

```
# reason: nobody calls GET /old; the Web stopped using it in <PR>
GET /old API path removed without deprecation
```

- A line is the **full text of one change as oasdiff prints it** (`METHOD /path` and the description); oasdiff matches whole
  lines (verified: a shortened line does not match), so an exception allows that change and nothing else.
- Every entry needs a `# reason:` line right above it with some text; an entry without one, or a malformed file, **fails the
  check** (fail closed).
- **Valid for the PR that adds it only:** the effective exceptions are the entries that are in the head's file and not in
  the base's. After the merge an entry does nothing, and the same break later needs a new entry and a new reason. Nothing
  to clean up, nothing that quietly allows a later break.
- The script turns the effective entries into oasdiff's `--err-ignore` file (a temporary file).

### The pinned binary

- `tools/oasdiff/version.json`: version `1.41.0` (12 days old when picked; the newest, 1.42.0, was 3 days old) and the
  sha256 of the archives for `windows_amd64` and `linux_amd64` (from the release's `checksums.txt`).
- The script downloads the archive from the GitHub release to `.tools/oasdiff/<version>/` (git-ignored) when it is not
  there, verifies the sha256 **before** extracting, and refuses on a mismatch. Platforms other than the two: a clear error.
- Needs only `git`, PowerShell 7 and network on the first run.

### CI

A job `api-contract` in `ci.yml` (the same triggers as the others, `pull_request` only matters; outside a PR it echoes and
passes), `fetch-depth: 0`, runs the script with the PR's base SHA. It becomes a **required** check by the user adding it to
the ruleset after its first green run (a ruleset change is theirs to make). `build-test` already verifies that the snapshot is fresh.

### Seeing it red

Before it is trusted: a demo pull request, **closed unmerged** as #11 was, with a breaking change in the API (the
`GET /products` shape or a renamed request property) and the rebuilt snapshot: `api-contract` red, `build-test` green.
Then the same change with an exception entry: green, and the entry shown as used. The first run of the check is also
done by hand against the commit before the paging change, where the array became an object: it must report exactly that.

### Documentation

`docs/api-contract.md`: how the check works, how the snapshot is written, how to allow a break, **what the check sees
and what it does not**, and the rule for a compatible change (add, do not change; make new things optional; keep the old
field while any client may use it; remove in a later release, the same expand/contract shape as for columns). Updated:
`README.md` (row and link), `docs/development.md` (CI jobs, the snapshot), `docs/environments.md` only if a run
instruction changes, `docs/architecture.md` (tools rows), `docs/decisions.md`, `docs/STATUS.md`.

## What the check does not see (written in the document too)

- A client that reads a field the document does not describe, or an undocumented behaviour (status code of an error,
  a header, ordering).
- What the document leaves out because the generator does: a changed validation rule that is not in the schema.
- The Web's or the widget's real use of the API: the check is about the contract, not about who calls it.
- A break in a **response** that the document cannot express (a value that is now sometimes `null` where the schema
  says nothing).

## Constraints

- .NET 10, existing test stack (xUnit, `ApiFactory`), Pester 5 for the script's logic (not in CI, as before), PowerShell 7.2+.
- One pull request per step; the user commits and creates branches.
- Every check first seen red.

## What is left to the builder (my calls, correct me)

- Snapshot path and name of the exceptions file as above; the formatting of the JSON.
- Unused effective entries (an exception that matches nothing in this PR) are a **warning**, not a failure: an exception
  that became unnecessary after the author fixed the break should not turn the PR red.
- `--fail-on ERR` (errors fail, warnings do not); oasdiff's own severities decide what is an error. Overriding severities
  (`--severity-levels`) is not used.
- A test for each piece that can be wrong: parsing and validation of the exceptions file (a reason is required, only new
  entries count), the checksum refusal, the "no snapshot at the base" path (Pester); the freshness step of
  `build-test`, proven by mutation: change a DTO property without committing the file and it fails.
- The demo PR is prepared by me, opened and closed by the user.

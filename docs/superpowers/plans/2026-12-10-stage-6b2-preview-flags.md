# Stage 6b-2: Flags in the Preview Deploy, and a List of What Runs — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Run workflow form takes `flags`, so one branch can be deployed as several envs with different feature flags; a push keeps each env's flags; the PR comment shows them; a third action `list` prints a table of every env on the server in the run summary.

**Architecture:** Same workflow `preview.yml`, same scripts. Flags travel as outside input through `env:` only, validated by a new `Assert-SafeFlags`. `resolve-targets.ps1` gains a `flags` output (JSON map env -> flags): the input for a button run, the env's own `ee.flags` label for a push. The table is built by a tested PowerShell function, not in YAML.

**Tech Stack:** GitHub Actions, PowerShell 7, Pester 5.5+, actionlint (as in 6b-1).

**Spec:** [`../specs/2026-12-10-stage-6b2-preview-flags-design.md`](../specs/2026-12-10-stage-6b2-preview-flags-design.md) (with the 6b-1 spec).

## Global Constraints

- **Never commit.** After each task: report in Ukrainian, stop, the user reviews and commits. The branch is created by the user.
- Everything the 6b-1 plan lists as constraints still holds (no `${{ }}` in `run:`, secrets per step, `persist-credentials: false`, minimal permissions per job, no secret/IP in the repo or a log). `tests/deploy/PreviewWorkflow.Tests.ps1` keeps guarding them.
- `deploy.ps1 -Flags` already takes a comma separated list (`Name`, `Name=false`, `Api:Name=true`) and refuses unknown names; its parser is not changed. The label `ee.flags` is `Api:Name=true;Web:Name=false`; the list form is the label with `;` replaced by `,`.
- Claude does not run workflows or change GitHub settings; the acceptance run is the user's, step by step.
- Pester stays green after every task: `pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Minimal"`; `pwsh ./tools/workflow-check.ps1` after a workflow change. Do not run Pester with `-CI` in the repo root (it writes `testResults.xml`).
- Docs per CLAUDE.md in the task that changes how to use it; `docs/STATUS.md` after every task.

## Review Focus

- `flags` = `a;b`, `$(x)`, a space, more than 200 characters, or a newline at the end → refused before any ssh (Task 1).
- A push redeploys an env that has no flags → `-Flags` is not passed at all (defaults), not an empty list (Task 2).
- An env name or a flag string containing `|`, backticks or a newline in the list table → the table is not broken (Task 3).
- `list` run: no job with `packages` or `pull-requests` rights, nothing changes on the server (Task 3).

---

### Task 1: Flags in the CI module and in `resolve-targets`

**Files:**
- Modify: `deploy/lib/EphemeralEnvs.Ci.psm1`, `deploy/ci/resolve-targets.ps1`, `deploy/list.ps1`
- Test: `tests/deploy/Ci.Tests.ps1`, `tests/deploy/PreviewWorkflow.Tests.ps1` (the `resolve-targets.ps1` Describe)

**Interfaces:**
- Produces (Ci module, exported): `Assert-SafeFlags([string] $Value)` — empty allowed; else `^[A-Za-z0-9_:,=.-]{1,200}\z`, else throws `Flags '...' are not allowed`. `ConvertTo-FlagsList([string] $Label)` — the label `Api:A=true;Web:B=false` as `Api:A=true,Web:B=false`; `''` for `''`; validated by `Assert-SafeFlags`. `ConvertFrom-EnvListJson([string] $Json)` — the objects of `list.ps1 -Json` as `[pscustomobject]@{ Env; Flags }` (`Flags` already in list form).
- Produces: `list.ps1 -Json` prints `Env, Branch, Commit, DeployedAt, Flags, Url` of the (filtered) envs as one JSON array (`[]` when none), nothing else on stdout.
- Produces: `resolve-targets.ps1 -Flags <string>` and the output `flags=<compact JSON object env -> flags string>` next to `branch=` and `targets=`.
- Consumes: `Get-EnvName`, `Assert-SafeRefName` (existing).

- [ ] **Step 1: Write the failing tests.** In `Ci.Tests.ps1`: `Describe 'Assert-SafeFlags'` accepts `''`, `ProductStats`, `Web:NewBadge`, `Api:ProductStats=false,Web:NewBadge`; rejects `a;b`, `a b`, `$(x)`, `a|b`, a backtick, "ok`n", `'a' * 201`. `Describe 'ConvertTo-FlagsList'`: `'Api:A=true;Web:B=false'` -> `'Api:A=true,Web:B=false'`, `''` -> `''`, `'a;b b'` throws. `Describe 'ConvertFrom-EnvListJson'`: two rows (one with label flags, one with empty) -> `Flags` `'Api:A=true,Web:A=true'` and `''`; `'[]'` -> no objects. In the `resolve-targets.ps1` tests (GITHUB_OUTPUT temp file): `-Branch feature/Add-X -Flags ProductStats` writes `flags={"add-x":"ProductStats"}`; with `-Env demo` and no flags `flags={"demo":""}`; `-Flags 'a;b'` throws and writes nothing.
- [ ] **Step 2: Run to see them fail.** Run: `pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Minimal"`. Expected: the new tests FAIL (functions and parameter missing), the rest pass.
- [ ] **Step 3: Implement** the three functions in the Ci module (export them), the `-Json` switch in `deploy/list.ps1` (`ConvertTo-Json -AsArray -Compress` of the selected columns; mutually exclusive with `-Names`, document it in the help), and in `resolve-targets.ps1` the parameter `[string] $Flags` (validated with `Assert-SafeFlags` before anything else) and the `flags` output. For `-Existing`, call `list.ps1 -Server -Branch $Branch -Json` and build the map from `ConvertFrom-EnvListJson`; otherwise every target gets `$Flags`. Each env name keeps its `^[a-z0-9][a-z0-9-]*\z` check.
- [ ] **Step 4: Run all Pester.** Expected: all pass.

### Task 2: Workflow input `flags`, flags kept on push, flags in the comment

**Files:**
- Modify: `.github/workflows/preview.yml`, `deploy/lib/EphemeralEnvs.Ci.psm1` (`New-PreviewComment`), `deploy/ci/update-comment.ps1`
- Test: `tests/deploy/Ci.Tests.ps1`, `tests/deploy/PreviewWorkflow.Tests.ps1`

**Interfaces:**
- Consumes: Task 1 (`flags` output, `Assert-SafeFlags`).
- Produces: `New-PreviewComment -Flags <string>` (default `''`): the line ``- Flags: `ProductStats` `` or `- Flags: defaults` right after the Branch line; `update-comment.ps1 -Flags <string>`.

- [ ] **Step 1: Write the failing tests.** `Ci.Tests.ps1`: the comment of `-Flags 'Api:A=true,Web:A=true'` contains `Flags:` and the value in a code span; without `-Flags` it contains `Flags: defaults`; the marker line is unchanged. `PreviewWorkflow.Tests.ps1`: the `workflow_dispatch` inputs include `flags`; no `run:` line contains `inputs.flags` (the existing "no `${{` in run" test covers it, keep it green); the deploy step gets the map through an `env:` variable and parses it with `ConvertFrom-Json -AsHashtable` (the list string is passed whole to `-Flags`, `deploy.ps1` splits it); the resolve step gets `FLAGS_INPUT: ${{ inputs.flags }}` in `env:`.
- [ ] **Step 2: Run to see them fail.** Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Input `flags` (string, default `''`, description names the format and says empty = defaults). The "Which envs" step passes `FLAGS_INPUT` and calls `resolve-targets.ps1` with `Flags` (only for the button; a push uses the labels). The Deploy step reads `$env:FLAGS_MAP | ConvertFrom-Json -AsHashtable` (step output `flags`, passed through `env:`) and for each target splats `-Flags $map[$name]` only when the string is not empty (an empty string = defaults, no parameter). The comment step passes each env's flags to `update-comment.ps1 -Flags`. `New-PreviewComment` and `update-comment.ps1` gain `-Flags` (`Assert-SafeFlags` in the script).
- [ ] **Step 4: Run all Pester and `pwsh ./tools/workflow-check.ps1`.** Expected: all pass, `Workflow checks passed.`

### Task 3: Action `list` and the table

**Files:**
- Create: `deploy/ci/summarize-envs.ps1`
- Modify: `deploy/lib/EphemeralEnvs.Ci.psm1` (`New-EnvTable`), `.github/workflows/preview.yml`
- Test: `tests/deploy/Ci.Tests.ps1`, `tests/deploy/PreviewWorkflow.Tests.ps1`

**Interfaces:**
- Consumes: `list.ps1 -Server -Json` (Task 1); its rows (`Env, Branch, Commit, DeployedAt, Flags, Url`) are read with `ConvertFrom-Json`.
- Produces: `New-EnvTable([object[]] $Rows)` — Markdown table with columns `Env | Branch | Flags | Commit | Deployed | Web`, a line `No environments.` when empty; cell values go through `ConvertTo-CodeSpan` and have `|` and newlines neutralised. `summarize-envs.ps1` appends it to `$GITHUB_STEP_SUMMARY` and prints it.

- [ ] **Step 1: Write the failing tests.** `New-EnvTable`: two rows -> header, separator and two lines; a Branch with `|` and a Flags with a backtick keep the table at the same number of columns; no rows -> `No environments.`. Workflow: the `action` input offers `deploy`, `destroy`, `list`; a job `list` exists with `environment: preview`, `if:` on `inputs.action == 'list'`, permissions exactly `contents: read`, a `timeout-minutes`, and its checkout has `persist-credentials: false` (the existing counts tests then expect 3 `environment: preview` and equal checkout/persist counts).
- [ ] **Step 2: Run to see them fail.** Expected: FAIL.
- [ ] **Step 3: Implement** `New-EnvTable`, `summarize-envs.ps1` (reads the rows from `list.ps1 -Server -Json`, builds the table, writes the summary) and the `list` job: checkout (the dispatch ref), the ssh step with the key, `EE_SERVER_ADDRESS`, `EE_SERVER_HOSTKEY`, then `summarize-envs.ps1` with `EE_BASIC_AUTH_PASSWORD` and `EE_DOMAIN`, `EE_BASIC_AUTH_USER` in `env:`.
- [ ] **Step 4: Run all Pester and `pwsh ./tools/workflow-check.ps1`.** Expected: all pass.

### Task 4: Docs and the acceptance run (the user's)

**Files:**
- Modify: `docs/environments.md` (Preview from GitHub: the `flags` input, several envs per branch, flags kept on push, the `list` action), `docs/decisions.md`, `docs/STATUS.md`, `README.md` only if a link changes

- [ ] **Step 1: Write the docs** as above; `decisions.md`: no labels (2026-12-10), flags kept from the `ee.flags` label on push, the table as the read-only view.
- [ ] **Step 2: The user's acceptance** (the workflow file of the branch is used for **Run workflow** with "Use workflow from" set to the branch, so it can run before the merge; Claude guides, the user presses):
  1. Open a PR for the branch. Run workflow: branch = the feature branch, `deploy`, `env=flag-on`, `flags=ProductStats` → one comment with `Flags: ProductStats`, the stats panel is on the page.
  2. Run workflow again with `env=flag-off`, empty flags → a second comment, `Flags: defaults`, no panel.
  3. Push a small commit → both envs redeploy and each keeps its flags (the panel is still on one, absent on the other); the comments are edited, not duplicated.
  4. Run workflow, `list` → the run summary shows both with branch, flags, commit and links.
  5. `flags=a;b` → the run fails at once, before any step that uses the key.
  6. Close the PR → both envs removed, comments say removed; `list` shows none.
  7. Scan a few run logs for the server IP, the password and the key (Claude does it with `gh run view --log`, as in 6b-1).
- [ ] **Step 3: Update `docs/STATUS.md`** (6b-2 done, what is next, the A/B idea stays in the roadmap), then the final report in Ukrainian with a suggested commit message.

# Stage 6b-1: Preview Deploy from GitHub Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The owner presses **Run workflow** (or pushes to a branch that already has an env) and the branch is deployed to the Hetzner server with the repo's own scripts; the PR gets one comment with the links; closing the PR removes the env.

**Architecture:** One workflow `.github/workflows/preview.yml` on a GitHub-hosted runner: checkout, SSH config, `docker login ghcr.io` with `GITHUB_TOKEN`, then `deploy.ps1 -Server` / `destroy.ps1 -Server`, Bruno smoke, PR comment. Logic that can be tested lives in PowerShell (`deploy/lib/EphemeralEnvs.Ci.psm1`, `destroy -Branch`, `list -Branch -Names`); the YAML only wires steps and is guarded by `actionlint` and a Pester test of security invariants.

**Tech Stack:** GitHub Actions, PowerShell 7, Pester 5.5+, `gh` CLI, actionlint, Terraform (one variable), Bruno CLI 4.4.0.

**Spec:** [`../specs/2026-12-09-stage-6b-preview-deploy-design.md`](../specs/2026-12-09-stage-6b-preview-deploy-design.md) (with the 6a spec for the server).

## Global Constraints

- **Never commit.** After each task: report in Ukrainian, stop, the user reviews and commits (replaces commit steps). Branch `feature/preview-deploy`, created by the user.
- No secret, token, password, key or server IP in the repo, in a log or in a test; the domain is `example.test` in tests and `<domain>` in docs.
- Local behaviour is unchanged; no second copy of deploy logic in YAML.
- Claude does not run workflows, set GitHub secrets/variables, edit repository settings or run `terraform apply`. Those are the user's steps, guided one at a time; the user never pastes a secret into the chat.
- Workflow rules (spec "Design"): triggers `workflow_dispatch`, `pull_request: [synchronize, closed]` only, never `pull_request_target`; every `pull_request` job guarded by `github.event.pull_request.head.repo.full_name == github.repository`; `permissions: contents: read, packages: write, pull-requests: write`; `environment: preview`; `concurrency` keyed on the env name, `cancel-in-progress: false`; no `${{ ... }}` inside a `run:` block (values go through `env:`); `actions/checkout` with `persist-credentials: false` and `ref: head.sha` for `pull_request`; secrets in `env:` of the step that needs them; `npm ci --ignore-scripts` before the key file exists; only GitHub-owned and verified actions.
- Branch and env inputs match `^[A-Za-z0-9._/-]+$` and do not start with `-` before any use; the env is in normal form.
- Tool images are pinned `tag@sha256:...`.
- Pester stays green after every task: `pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"`.
- Docs per CLAUDE.md in the task that changes how to run; `docs/STATUS.md` after every task.

## Review Focus

- A branch or env name with `$ ( ) ; | & \` " < > ..`, a leading `-`, or empty → rejected before anything uses it (Tasks 2, 3).
- `destroy -Branch ''`, a branch that is a prefix of another (`feature/a` vs `feature/a-b`), or different case → nothing else is destroyed (Task 1).
- A PR from a fork, or a push to a branch that has no env → no job with secrets runs / green and nothing is created (Task 3).
- The PR comment: no password or Authorization value in it; a stranger's comment containing the marker is never edited; backticks and `-->` in values do not break out (Task 2).
- A failing smoke → run red, env still up, comment says failed (Task 3, Task 5).

---

### Task 1: `destroy -Branch`, `list -Branch -Names`, hash cost, SQL redaction

**Files:**
- Modify: `deploy/lib/EphemeralEnvs.Deploy.psm1` (`Invoke-EnvDestroy`, `Invoke-PlatformSql`, exports), `deploy/lib/EphemeralEnvs.Server.psm1` (`New-BasicAuthUsers`), `deploy/destroy.ps1`, `deploy/list.ps1`
- Test: `tests/deploy/Branch.Tests.ps1` (new), `tests/deploy/Server.Tests.ps1`

**Interfaces:**
- Consumes: `Get-DeployedEnvs` rows (`Env`, `Branch`, `Orphan`).
- Produces:
  - `Get-EnvsOfBranch -Rows <object[]> -Branch <string> -> string[]`: names of rows whose `Branch` equals `-Branch` **exactly and case-sensitively**, skipping `Orphan` rows; throws on empty/whitespace `-Branch`.
  - `Invoke-EnvDestroy -Branch <string> [-Force]` (parameter set beside `-Env`): destroys each env of that branch with the existing single-env path; none found = success message, no error.
  - `destroy.ps1 -Branch <name>` (excludes `-Env`); `list.ps1 -Branch <name> [-Names]`: filters the table; `-Names` prints only env names, one per line, nothing when there are none.
  - `Hide-SqlLiterals([string] $Text) -> string`: every `'...'` literal (with `''` escapes) becomes `'***'`; `Invoke-PlatformSql` uses it on the error it throws.
  - `New-BasicAuthUsers` hashes with bcrypt cost 12.

- [ ] **Step 1: Write the failing tests.** `Branch.Tests.ps1`: `Get-EnvsOfBranch` returns only exact matches (`feature/a` does not match `feature/a-b` nor `Feature/A`), ignores orphans, returns an empty array for no match, throws for `''` and `'  '`; `Invoke-EnvDestroy -Branch x` with mocked `Get-DeployedEnvs` calls the single-env destroy once per match and zero times for none (mock the inner destroy); `destroy.ps1` has `Branch` and rejects `-Env a -Branch b` together (`(Get-Command ...).ParameterSets`); `Hide-SqlLiterals "CREATE ROLE r PASSWORD 'p''w'; x 'y'"` equals `CREATE ROLE r PASSWORD '***'; x '***'`. `Server.Tests.ps1`: the existing real-Docker `New-BasicAuthUsers` test also asserts the result matches `^qa:\$2y\$12\$`.
- [ ] **Step 2: Run** Pester. Expected: FAIL (functions missing, hash cost 5).
- [ ] **Step 3: Implement** the functions above; `htpasswd -niB -C 12`; keep `Invoke-EnvDestroy -Env` behaviour byte-for-byte.
- [ ] **Step 4: Run** Pester. Expected: PASS, all previous tests green. Then locally `./deploy/list.ps1 -Branch <current branch> -Names` (prints the dev env name if deployed) and `./deploy/destroy.ps1 -Branch does-not-exist` (prints that nothing was found).
- [ ] **Step 5: Docs** (`docs/environments.md`: `destroy -Branch`, `list -Branch -Names`), `docs/STATUS.md`. Stop for review.

---

### Task 2: CI helper module (names, SSH config, PR comment)

**Files:**
- Create: `deploy/lib/EphemeralEnvs.Ci.psm1`, `deploy/ci/set-comment.ps1`, `deploy/ci/write-ssh-config.ps1`
- Test: `tests/deploy/Ci.Tests.ps1`

**Interfaces:**
- Produces (module exports):
  - `Assert-SafeRefName -Value <string> -Name <string>`: throws `"<Name> '<value>' is not allowed"` unless the value is 1-200 chars of `[A-Za-z0-9._/-]`, does not start with `-`, contains no `..`.
  - `New-SshConfig -Address <string> -KeyPath <string> -> string`: a `Host ee-server` block (`HostName`, `User deploy`, `IdentityFile`, `IdentitiesOnly yes`, `StrictHostKeyChecking yes`); throws unless `-Address` is an IPv4 address or a hostname.
  - `Get-PreviewMarker -Env <string> -> string` = `<!-- ee-preview:<env> -->`.
  - `New-PreviewComment -Env -Branch -Commit -WebUrl -ApiUrl -Smoke <passed|failed|skipped> -DeployedAt [-RunUrl] -> string`: first line is the marker; values in code spans (backticks and newlines stripped from every value); contains no password.
  - `New-PreviewRemovedComment -Env -Branch -> string` (marker first line, "Preview removed").
  - `Select-PreviewComment -Comments <object[]> -Marker <string> -> object`: the comment whose `user.login` is `github-actions[bot]` and whose body starts with the marker; `$null` if none.
- `deploy/ci/set-comment.ps1 -Env -Pr <int> -Body <string>`: with `gh api` lists the PR's comments, `Select-PreviewComment`, then PATCH it or POST a new one. `deploy/ci/write-ssh-config.ps1`: writes `~/.ssh/config` (from `New-SshConfig`), the key (mode 600) and `known_hosts` from environment variables.

- [ ] **Step 1: Write the failing tests** for each function: `Assert-SafeRefName` rejects `''`, `-rf`, `a;b`, `a b`, `$(x)`, `a..b`, a backtick, a 201-char string, and accepts `feature/Add-X_1.2`; `New-SshConfig` contains the five lines and throws for `1.2.3.4; rm`; comments: marker is line 1, a value `` x`y `` and `--> @someone` come out inside one code span without a backtick or `-->`, `Smoke failed` says failed, no output contains `Authorization` or `Basic `; `Select-PreviewComment` ignores a comment with the marker authored by another user and one by the bot without the marker, and picks the right one among several envs' comments.
- [ ] **Step 2: Run** Pester. Expected: FAIL.
- [ ] **Step 3: Implement** the module and the two scripts (scripts are thin; `set-comment.ps1` uses `gh api` and nothing else outside the module).
- [ ] **Step 4: Run** Pester. Expected: PASS.
- [ ] **Step 5: Docs** (a short "CI helpers" note in `docs/architecture.md` layout), STATUS. Stop for review.

---

### Task 3: The workflow and its guards

**Files:**
- Create: `.github/workflows/preview.yml`, `tools/workflow-check.ps1`
- Modify: `.github/workflows/ci.yml` (job `workflow-checks`, not required), `docs/development.md` ("Workflow checks")
- Test: `tests/deploy/PreviewWorkflow.Tests.ps1`

**Interfaces:**
- Consumes: Task 1 (`destroy.ps1 -Branch`, `list.ps1 -Branch -Names`), Task 2 (`deploy/ci/*`, `Assert-SafeRefName`).
- Produces: `tools/workflow-check.ps1`: runs `actionlint` from an image pinned by digest on `.github/workflows`, exit 1 and an annotation on failure (same shape as `tools/infra-check.ps1`).

**The workflow** (decisions, not the YAML):
- Inputs of `workflow_dispatch`: `action` (choice `deploy`/`destroy`, default `deploy`), `env` (string, empty = from the branch), `force` (boolean, default false).
- Job `deploy` runs for dispatch+`deploy` and for `pull_request: synchronize` (same-repo guard). Steps: checkout (`head.sha` for `pull_request`, otherwise the dispatched ref) → validate branch and env with `Assert-SafeRefName`/`Get-EnvName` → `npm ci --ignore-scripts` in `tests/bruno` (first, so no install-time code runs while the key or secrets exist) → write SSH config/key/known_hosts (`write-ssh-config.ps1`) → for `pull_request`: `list.ps1 -Server -Branch "$BRANCH" -Names`, **empty = end the job green with a notice** → `docker login ghcr.io` (token via stdin) → `./deploy/deploy.ps1 -Server -Env <env> [-Force]` → mask the derived `Authorization` value → Bruno (gets only the QA password) with `--env-var baseUrl=https://<env>-api.$EE_DOMAIN --env-var apiHost=<env>-api.$EE_DOMAIN --reporter-skip-headers X-QA-Token Authorization`, no artifact upload → `set-comment.ps1` (`if: always()`, smoke result from the step outcome) → job summary with the links.
- Job `destroy` runs for dispatch+`destroy` and for `pull_request: closed` (same-repo guard; checks out the **base** ref for `closed`): `destroy.ps1 -Server -Branch <head ref>` for `closed`, `-Env` for dispatch → comment edited to removed (`New-PreviewRemovedComment`) when a PR is found.
- The PR for the button is `gh pr list --head <owner>:<branch>`; for `pull_request` the number is `github.event.pull_request.number`.
- Settings come from the Environment `preview`: `EE_SSH_KEY`, `EE_SERVER_ADDRESS`, `EE_BASIC_AUTH_PASSWORD` (secrets); `EE_SERVER_HOSTKEY`, `EE_DOMAIN`, `EE_BASIC_AUTH_USER` (variables); `EE_REGISTRY=ghcr.io/<owner lowercase>/ee` is computed; `EE_SERVER_HOST=ee-server`.

- [ ] **Step 1: Write the failing tests** `PreviewWorkflow.Tests.ps1` (text checks of `preview.yml`, no YAML parser): the file exists; contains `workflow_dispatch`, `synchronize`, `closed`; does **not** contain `pull_request_target`, `opened` or `labeled`; `permissions` lists exactly `contents: read`, `packages: write`, `pull-requests: write`; `environment: preview`; every job guarded by `head.repo.full_name == github.repository` where it is `pull_request`-driven (the guard string appears at least once per such job); `persist-credentials: false` for every checkout; `--ignore-scripts` present; `cancel-in-progress: false`; **no `${{` inside any `run:` block** (scan block scalars after `run: |` until indentation drops); `uses:` only from `actions/` or `docker/` owners. `workflow-check.ps1` exists and mentions the pinned digest form `@sha256:`.
- [ ] **Step 2: Run** Pester. Expected: FAIL (file missing).
- [ ] **Step 3: Write** `preview.yml`, `tools/workflow-check.ps1` (find the latest stable actionlint image and pin its digest, as `infra-check.ps1` did for its tools), the `workflow-checks` job in `ci.yml`.
- [ ] **Step 4: Run** Pester and `pwsh ./tools/workflow-check.ps1`. Expected: PASS and "Workflow checks passed." Fix what actionlint reports, never by weakening a Pester invariant.
- [ ] **Step 5: Docs** (`docs/development.md`), STATUS. Stop for review.

---

### Task 4: CI key in Terraform and the setup guide

**Files:**
- Modify: `infra/hetzner/variables.tf`, `infra/hetzner/cloud-init.yaml`, `infra/hetzner/main.tf`, `infra/hetzner/terraform.tfvars.example`, `infra/hetzner/tests/infra.tftest.hcl`, `docs/server.md`
- Test: `infra/hetzner/tests/infra.tftest.hcl`

**Interfaces:**
- Produces: variable `ci_ssh_public_keys` (list of strings, default `[]`, each validated as a public key line like `ssh_public_key`); cloud-init `ssh_authorized_keys` of `deploy` gets them after the user's key; `lifecycle { ignore_changes = [user_data] }` on `hcloud_server.main` with a comment (adding a key must not recreate the running server; a rebuild picks it up).

- [ ] **Step 1: Write the failing Terraform tests:** default plan has one authorized key; with two CI keys the rendered cloud-init contains all three lines; a private key (`-----BEGIN`) or empty string in `ci_ssh_public_keys` fails validation; changing only the list does not plan a server replacement (assert the action is not `create`/`delete` where the mock provider allows; otherwise assert `ignore_changes` is present by reading the file).
- [ ] **Step 2: Run** `pwsh ./tools/infra-check.ps1`. Expected: FAIL.
- [ ] **Step 3: Implement** the variable, template and lifecycle.
- [ ] **Step 4: Run** `pwsh ./tools/infra-check.ps1`. Expected: PASS.
- [ ] **Step 5: Write the guide** `docs/server.md` section "10. CI: deploy from GitHub" (beginner level, one step each, no secret ever pasted into a chat): (1) make the CI key pair (`ssh-keygen -t ed25519 -f ~/.ssh/ee_ci -N ""`); (2) add its public half to the running server (`ssh ee-server` then append to `~/.ssh/authorized_keys`) and to `terraform.tfvars` `ci_ssh_public_keys` (no `apply` needed now); (3) the server's host key line: `ssh-keyscan -t ed25519 <address>`, compared with the line in `~/.ssh/known_hosts`; (4) packages `ee/api`, `ee/web`, `ee/migrator`: Package settings > Manage Actions access > add the repository with Write; (5) Environment `preview` and its secrets/variables with `gh secret set <NAME> --env preview < file` / `gh variable set` (values from files or prompts, never typed in the chat); (6) delete the key files from the laptop's scratch locations when done; revoking = delete the line in `authorized_keys` and the secret. Add STATUS. Stop for review.

---

### Task 5: Setup with the user and the acceptance run

**Files:**
- Modify: `docs/environments.md` (CI section), `docs/development.md`, `README.md`, `docs/decisions.md`, `docs/STATUS.md`
- No code: the user performs the steps below with Claude guiding one step at a time.

The workflow reaches the Actions "Run workflow" button only after it exists on the default branch, so this task runs **after Tasks 1-4 are merged**, on a fresh branch (e.g. `feature/preview-demo`, created by the user) with a trivial visible change and an open PR.

- [ ] **Step 1: Setup** by the user following `docs/server.md` section 10 (Task 4), reporting only command output that holds no secret. Check from Claude's side what is checkable read-only: `gh api repos/<repo>/environments/preview`, `gh secret list --env preview`, `gh variable list --env preview` (names only).
- [ ] **Step 2: Deploy by the button:** Actions > preview > Run workflow, branch `feature/preview-demo`, action `deploy`. Expected: green, Bruno 13 passed, the env opens at `https://<env>.preview.<domain>` with the password, the PR has **one** comment with the links.
- [ ] **Step 3: Push** a new commit to the PR branch. Expected: the workflow runs by itself, the same comment is edited (not a second one), the page shows the change.
- [ ] **Step 4: A branch without an env:** push to another branch with an open PR that was never deployed. Expected: green, the log says no env, `list.ps1 -Server` shows nothing new.
- [ ] **Step 5: Failing smoke:** run the deploy with the Bruno collection broken on purpose (the user changes one assertion on the demo branch). Expected: the run is red, the env still opens, the comment says smoke failed. Revert the change.
- [ ] **Step 6: Close the PR.** Expected: env gone (`./deploy/list.ps1 -Server`), comment says removed, the job log contains no password, no key line and no server address (the user opens the logs of every run and searches for them).
- [ ] **Step 7: Docs and stop:** `docs/environments.md` (how QA gets a preview, how to update/remove, the security notes), `README.md` (one line), `docs/decisions.md` (manual trigger first; update-only on push; secrets in the Environment; the accepted risks in the spec), `docs/STATUS.md` (6b-1 done; 6b-2 next: label `preview`, flags from labels; notes: `db-*` from the laptop need a local worktree of a CI-deployed branch; envs per 4 GB unmeasured). Stop for the user's review.

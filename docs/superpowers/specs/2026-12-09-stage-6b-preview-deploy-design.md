# Stage 6b-1: preview deploy from GitHub (manual) - design

Status: draft for approval (2026-12-09). Builds on [stage 6a](2026-12-08-stage-6a-hetzner-server-design.md) (the server, the
platform on it, `-Server` scripts). Label-driven previews and flags from labels are **6b-2**, a later small stage.

## Why

QA tests a feature from its branch. Today the user deploys to the server by hand from the laptop. 6b-1 moves that into
GitHub Actions: someone with write access presses **Run workflow**, picks a branch, and the same scripts deploy it to
`https://<env>.preview.<domain>`; the pull request gets a comment with the link; closing the PR removes the env.

## Goals

1. **Deploy on demand.** Workflow `preview.yml`, trigger `workflow_dispatch`, inputs: action (`deploy` | `destroy`),
   env name (empty = from the branch, as locally), force (take over an env of another branch). The branch is the one
   chosen in "Use workflow from"; any branch can be deployed.
2. **Same scripts.** The workflow only prepares the runner (checkout, SSH, registry login), calls
   `./deploy/deploy.ps1 -Server` / `destroy.ps1 -Server`, then smoke and comment. No deploy logic in YAML.
3. **Smoke after deploy.** The Bruno collection runs on the runner against the public URL with the QA password. If it
   fails, the job fails; the env stays up for diagnosis.
4. **Link in the PR.** One comment per PR, created on the first deploy and **edited** on later ones (a hidden marker
   finds it): Web and API links, branch, commit, time, smoke result. With no open PR for the branch the same text goes
   to the job summary only.
5. **Update on push, only what exists.** A push to a branch of a PR (same repository) runs the workflow, whose first
   step asks the server whether an env with `ee.branch=<branch>` exists. None: the run ends green and does nothing (an
   env is never created without the owner's button). One exists: it is redeployed to the new commit, smoke runs, the
   comment is edited. So: the owner presses the button once, then the env follows the PR.
6. **Cleanup on close.** When a PR closes (merged or not), every env deployed from its head branch is destroyed and the
   comment says "removed".
7. **Only the owner can create or change an env.** Write access is required to run a workflow; the repository has one collaborator. The
   secrets sit in the GitHub Environment `preview`.

## Non-goals

- Creating an env from PR events or labels, flags from labels (`flag:...`): **6b-2**.
- A limit on the number of envs, scheduled pruning of old images and stale envs (stage 7).
- Docker layer cache in CI (each run builds from scratch, a few minutes; add when it hurts).
- Build attestations (provenance, SBOM), pinning actions by hash (stage 5b).
- Deploying production data, a staging env, PRs from forks.

**Anti-goals:** a password, key, token or the server's IP in the repo or in a log; a second copy of the deploy logic;
code of a fork or of a stranger running with the secrets; a permanent process on the server for CI.

## Approaches

| | What | Verdict |
|---|---|---|
| **A** | GitHub-hosted runner runs our scripts; Docker over SSH to the server; build and push on the runner | **Chosen** |
| B | Self-hosted runner on the server | Rejected: persistent process with Docker (root) access on a **public** repo; reads the DNS token and the DB admin password from the platform's containers; builds compete for 4 GB with the envs; one more thing to install by hand |
| C | Build on GitHub, then a separate `ssh ... docker compose up` step | Rejected: a second copy of the deploy logic (migrations, seed, backfill, probes) that drifts from the scripts |

Trigger: manual first (the user's decision, safest: nobody's code reaches the secrets unless the owner presses the
button), labels next (6b-2). Rejected for now: automatic deploy of every PR (a stranger's push would spend the server).

## Design

### Workflow `.github/workflows/preview.yml`

- Triggers: `workflow_dispatch`; `pull_request: types [synchronize]` (update an existing env, see goal 5) and
  `[closed]` (destroy). Every job of the `pull_request` triggers is guarded by
  `github.event.pull_request.head.repo.full_name == github.repository`, so a fork PR does nothing. `opened`,
  `reopened`, labels: no deploy. Never `pull_request_target`.
- Job `environment: preview` (the secrets below), `permissions: contents: read, packages: write, pull-requests: write`,
  nothing else. `concurrency` per branch, no cancel (a deploy is not interrupted halfway; two pushes queue).
- Steps: `actions/checkout` of the chosen branch (depth 1 is enough; the deploy makes a worktree of `HEAD`); SSH setup;
  `docker login ghcr.io` with `GITHUB_TOKEN` (no PAT); `pwsh` runs the script; `npm ci` + `bru run`; comment.
- **Checkout.** `actions/checkout` with `ref: <head.sha>` for `pull_request` (its default is the detached merge ref
  `refs/pull/N/merge`, which breaks the env name and `ee.branch`); the branch name and the env name are passed to the
  scripts explicitly (`-Env`, branch from the event, not from `git branch`). `persist-credentials: false`.
- **No script injection.** Every `github.*` / `inputs.*` value (branch, PR number, env, force) reaches a step only through
  `env:` and is quoted there, never expanded inside `run:`. The branch and env inputs are validated against
  `^[A-Za-z0-9._/-]+$` (env: normal form) before anything uses them; a bad value fails the run.
- **Secrets only where needed.** `env:` per step, not per job. The Bruno CLI is installed with `npm ci --ignore-scripts`
  **before** the SSH key file is written, and gets only the QA password.
- **Concurrency** is keyed on the **env name** (two branches that normalise to the same name must not race on one
  worktree and database).
- `ubuntu-latest` has `pwsh` (script needs 7.2+), Docker, Node.

### Settings and secrets (Environment `preview`)

The scripts already read `EE_*` from environment variables (they win over `.ee/server.env`), so the workflow sets
exactly those; no file is written.

| Name | Kind | Value |
|---|---|---|
| `EE_SSH_KEY` | secret | private key of a **CI-only** key pair (not the user's, not `ee_server`) |
| `EE_SERVER_ADDRESS` | secret | the server's IP (not in the repo; masked in logs) |
| `EE_SERVER_HOSTKEY` | variable | the server's host key line for `known_hosts` (no trust-on-first-use) |
| `EE_BASIC_AUTH_PASSWORD` | secret | the QA password |
| `EE_DOMAIN`, `EE_BASIC_AUTH_USER` | variables | `preview.<domain>`, `qa` |
| `EE_REGISTRY` | derived | `ghcr.io/<repository owner, lowercase>/ee` |

The runner writes an ssh config `Host ee-server` (`HostName` = address, `User deploy`, the CI key, `IdentitiesOnly`),
and `EE_SERVER_HOST=ee-server`. The password and key reach the scripts through the environment, never arguments.

### Script change: `destroy.ps1 -Branch <name>`

Destroys every env whose containers carry `ee.branch` **exactly equal** to `<name>` (server or local). It is what the
close-PR job calls, so cleanup does not depend on what the env was named. `-Env` and `-Branch` are mutually exclusive;
an **empty** value is refused (an empty filter would match every env); no env found is a success. Production envs keep
their `-Force` guard. For the `closed` event the workflow checks out the **base** branch, so the scripts that destroy
are not the PR's own (a PR that breaks them cannot leave its env up).

### Server and registry, once (documented in `docs/server.md`, done by the user)

1. A CI key pair; its public half is added to `authorized_keys` of `deploy` on the server (one `ssh` command), and a
   Terraform variable keeps it in cloud-init so a rebuilt server has it. Changing cloud-init on the running server must
   not recreate it (`ignore_changes` on `user_data`, with a comment) - the plan decides the exact form.
2. Packages `ee/api`, `ee/web`, `ee/migrator` on ghcr.io: **Package settings > Manage Actions access > add this
   repository, role Write**. The packages were created by a personal token, so `GITHUB_TOKEN` cannot push to them yet.
   They stay public (the server pulls anonymously).
3. The Environment `preview` with the secrets and variables above; no required reviewers, no branch restriction (any
   branch must be deployable; protection is that only the owner can push branches and run workflows).

### PR comment

Written with `gh` (preinstalled, `GITHUB_TOKEN`): the PR is the **number from the event** for `pull_request`; for the
button, the open PR of `<owner>:<branch>` (`gh pr list --head owner:branch`, never a bare branch name, so a fork PR with
the same branch name is not matched). The comment carries `<!-- ee-preview:<env> -->` and is created or edited
(`gh api`), so there is one per env; only comments authored by `github-actions[bot]` are edited (a stranger cannot plant
the marker). Values are put in code spans (no `@mentions`, no `-->` from a branch name). On destroy the body becomes
"Preview removed". The text is built by a small PowerShell function with tests (what it says for success,
failed smoke, removal, and that a password never appears in it).

### Hardening done with this stage (small, from the security review)

- **QA password hash:** `htpasswd -niB -C 12` (bcrypt cost 12, not the default 5) in `New-BasicAuthUsers`; the docs ask
  for a random password of 24+ characters (it already says how to make one).
- **Logs:** the derived `Authorization: Basic ...` value that `Get-EnvProbe` builds is masked in the workflow
  (`::add-mask::`); `Invoke-PlatformSql` redacts quoted literals from the error it throws (a failing `CREATE ROLE ...
  PASSWORD '...'` must not print the role password into a public log). Bruno reports keep `--reporter-skip-headers
  Authorization` and are not uploaded as artifacts.

### Checks

- `actionlint` (standard workflow linter) on `.github/workflows`, in `infra-checks` or its own job.
- Pester: `destroy -Branch` selection, the comment text, the ssh config text.
- The Bruno collection is the smoke test; the `Authorization` header is already hidden in reports.

## Security notes

- With `pull_request` (same repository) the workflow file of the **PR's merge commit** runs with the Environment's
  secrets. Who can push a branch to this repository can already run any branch's workflow by the button, so this adds
  no new right while the owner is the only collaborator. It is the first thing to revisit when someone else gets write
  access (then: a required reviewer on the Environment).

- The workflow file of the **chosen branch** runs, so a branch could change it to read the secrets. Only the owner can
  push branches and run workflows (write access is required); keep it that way: no collaborators with write access,
  2FA on (it is).
- A PR from a fork never gets secrets; the close job is guarded; "approve first workflow runs" is already on for all
  outside contributors, and only GitHub-owned and verified actions are allowed.
- The CI key equals root on the server (the `deploy` user is in the `docker` group). It is separate so it can be
  revoked alone (delete its line from `authorized_keys`, delete the secret).
- The server's address and the password are masked in logs by GitHub; the scripts never print them.

## Known risks, accepted for a one-owner PoC (from the security review)

They matter once someone else gets write access or a token leaks; each is an item for stage 5b/7 or a hardening task.

- **Secrets are reachable from any branch's code.** The runner runs the branch's own scripts with the SSH key (root on
  the server). A leaked token that can push a branch therefore gets the key. Mitigation now: 2FA, no broad personal
  tokens (fine-grained, read-only), one collaborator. The Environment cannot be limited to chosen branches because any
  branch must be deployable; a required reviewer on the Environment is the switch to flip later.
- **Env containers share the `ee-platform` network with the platform:** the Traefik API (`--api.insecure`, which shows the
  middleware's password hash), the anonymous telemetry dashboard and Postgres (all roles can try to log in) are
  reachable from a deployed branch. Fine for code you wrote; for foreign code: a separate edge network for Traefik,
  authentication at the entrypoint instead of per-router, `pg_hba` limited to each env's own role.
- **A branch's compose labels** can drop or override `preview-auth@docker` for its own routers. Later: put the auth on the
  `websecure` entrypoint and assert in the deploy script that every router of the project has it.
- Image tags in ghcr are mutable and the build is skipped when `:<sha12>` exists (pull by digest later); no memory limits
  and no cap on the number of envs on the 4 GB server; the CI key could be restricted to `docker system dial-stdio`
  with a forced command; the DNS token covers its whole project (only this zone lives there); two branches can normalise to
  the same env name (`Assert-EnvOwner` stops it unless `force` is set; keep `force` a deliberate input).

## Done when

1. Run workflow on a feature branch, action `deploy`: the env is up at `https://<env>.preview.<domain>`, Bruno is green,
   the PR has one comment with the links.
2. Run it again: the same comment is edited, not duplicated.
3. Close the PR: the env is gone (`list.ps1 -Server`), the comment says it was removed.
4. A deploy whose smoke fails ends red and the env stays.
5. Push to a deployed branch: the env updates and the comment is edited. Push to a branch with no env: green, nothing
   created. A fork PR: nothing runs.
6. No password, key or address appears in any log.
7. Local deploys and the existing CI jobs behave as before.

## Left to the builder

The exact YAML, the runner's ssh config format, the Terraform form of the CI key, how `actionlint` is run (pinned
image or action), the wording of the comment, and the order of the plan's tasks. Notes for later: a server env deployed
from CI has its worktree on the runner, so `db-*` from the laptop need a local worktree of that branch; the number of
concurrent envs on 4 GB is unmeasured.

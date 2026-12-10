# Stage 6b-2: flags in the preview deploy, and a view of what runs

Builds on [6b-1](2026-12-09-stage-6b-preview-deploy-design.md) (manual deploy, update on push, destroy on close).

## Intent

A developer wants to try **one branch with different feature flags**, even as several envs at once (`flag1-on` with
`ProductStats`, `flag1-off` without), from the GitHub button, and to **see what runs on the server** with its flags or
by its name, without `./deploy/list.ps1 -Server` on a laptop.

## Decisions (the user's)

- **No labels** (2026-12-10). Opening the Actions page and pressing the button is no burden, and an env nobody tests
  yet is not worth a server's memory. This replaces the "labels next" of the 6b-1 spec. A label would also let anyone
  with triage rights run code with the secrets.
- **A:** a `flags` input; **a push keeps the flags of every env of the branch**. Rejected: B (a push resets the flags,
  breaking the very case this stage is for); C (one run that deploys several variants: a matrix and a string syntax
  for little gain, can be added over A later).
- The view is read-only: **a third action `list`** in the same workflow, a table in the job summary. No new service,
  no widened access to the server (a web UI over Docker would be root on a page).

## Goals

1. Run workflow, `deploy`, input `flags` (empty = each app's defaults, as local `deploy.ps1` without `-Flags`). Together with
   the existing `env` input, one branch gives several envs, each with its own flags.
2. A push to a PR branch redeploys each existing env **with the flags it has now**, read from its `ee.flags` label.
3. The PR comment of an env shows its flags (or "defaults").
4. Run workflow, action `list`: a table of every env on the server (env, branch, flags, commit, deployed, URL) in the
   summary of the run. Nothing is changed.
5. Everything 6b-1 guarantees stays: no `${{ }}` in `run:`, secrets only where needed, no secret or IP in a log.

## Non-goals

Labels; deploy on open; several variants in one run; a flag editor or any action beyond the button; capping the number of
envs (not measured yet: each env is an Api and a Web container on 4 GB without memory limits, keep a few per branch).

## Design

- **Input `flags`** (string, default empty): the list `deploy.ps1 -Flags` already takes, comma separated
  (`ProductStats`, `Web:NewBadge`, `Api:ProductStats=false`). It is outside input: it goes through `env:`, and a new
  `Assert-SafeFlags` in `EphemeralEnvs.Ci.psm1` accepts `^[A-Za-z0-9_:,=.-]{0,200}\z`. Unknown flag names are already
  refused by `deploy.ps1`.
- **`resolve-targets.ps1`** gets a second output `flags`: a JSON object env name -> flags string. For `dispatch` every
  target gets the input; for `-Existing` (a push) each env gets its own, read from its `ee.flags` label
  (`Api:ProductStats=true;Web:NewBadge=true`, the Flags column of `list.ps1`) and rewritten as the `,` list. The deploy step passes
  `-Flags` only when the string is not empty.
- **Comment:** `New-PreviewComment` gets `-Flags` and prints a `Flags:` line. The marker is unchanged, so old comments
  are edited in place.
- **Action `list`:** a third job (`environment: preview`, `permissions: contents: read`, the ssh step, then
  `list.ps1 -Server` rendered as a Markdown table into `$GITHUB_STEP_SUMMARY`). The table is built by a PowerShell function
  of the Ci module (tested), not in YAML.
- **Docs:** `environments.md` (Preview from GitHub: flags, several envs per branch, the list action),
  `server.md` section 10 unchanged, `decisions.md` (no labels, flags kept on push).

## Risks and notes

- A push keeps flags only for envs the server still labels; an env whose containers are gone is not redeployed (it is
  "no env" for the branch, as in 6b-1).
- Two envs of one branch share the branch's ownership; `force` is only for another branch's env.
- The summary shows branch names and URLs, never the password.

## Done when

1. `deploy` with `env=flag1-on`, `flags=ProductStats` and `deploy` with `env=flag1-off` (empty flags) from one branch:
   two envs, the comment of each shows its flags, the first has the stats panel and the second not.
2. A push to the branch redeploys both **with their own flags** (the panel is still there / still absent).
3. `list` shows both with branch, flags and links; destroying one leaves the other.
4. `preview.yml` tests (permissions, no injection, Environment) still pass; a flags value `a;b` is refused before any ssh.

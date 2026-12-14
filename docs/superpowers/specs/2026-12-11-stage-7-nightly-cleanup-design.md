# Stage 7: nightly cleanup of preview envs

Builds on [6b-1](2026-12-09-stage-6b-preview-deploy-design.md) and [6b-2](2026-12-10-stage-6b2-preview-flags-design.md).
Size: medium.

## Overview of changes

| Category | Change | Details |
|---|---|---|
| Contract (API, public interfaces) | A new workflow `cleanup` with the inputs `dry_run` and `stale_days`; the app's API does not change | [Workflow](#workflow) |
| Data | The job drops databases `ee_*` that have no env; no schema change | [Rules](#rules) |
| Design | A scheduled GitHub Actions workflow that runs our PowerShell over SSH ([alternatives](#alternatives)) | [Design](#design) |
| Security | The same Environment `preview` secrets; a PR from a fork never causes a removal | [Safety](#safety) |
| Compatibility | A successful deploy and a destroy now also delete the env's reminder comment | [Reminder](#reminder) |
| Performance | Frees memory, database space and disk on the 4 GB server; one run a night | [Task](#task) |
| Dependencies | None new | |
| Tests | 20 scenarios | [Test plan](#test-plan) |

**Assumptions (not asked for):** see [Assumptions](#assumptions). **Open questions:** none.

## Task

Preview envs can outlive their use: the `destroy` of a closed pull request can be lost in the queue, a failed first
deploy leaves a database nobody can find by branch, pulled images stay on the disk, and an env on a long-open pull request
is simply forgotten. The server has 4 GB. A job should remove what is certainly unused and **remind** about the rest.

**Success:** after a night, nothing certainly unused is left, and nothing anybody may still use was removed.

**Not done here:** removing an env because it is old; memory limits or a cap on the number of envs; images in ghcr.io;
local envs; anything about the platform containers.

## Decisions (the user's, 2026-12-11)

- **An env is never removed because of its age.** An old env only gets a reminder; a person removes it.
- **Removed without a warning:** an env whose pull request was closed after its last deploy, a database without an env,
  images no env uses.
- **GitHub Actions**, not a timer on the server.

## Design

### Rules

For every env and database on the server, first match wins:

| What | Condition | Action |
|---|---|---|
| anything | its name is `prod` or `production` | nothing, not even a reminder |
| env | an open pull request of its branch | reminder if stale, else nothing |
| env | no open pull request, and one of its branch was closed after the env's last deploy | **destroy** |
| env | anything else (no pull request, closed before the deploy, branch not on GitHub) | reminder if stale, else nothing |
| database without an env | older than 24 hours | **drop** (database and role, as `destroy` does) |
| database without an env | younger, or age unknown | nothing (a first deploy may be running) |
| images on the server | no env uses the tag | **remove** (what `prune-images.ps1 -Server` does) |

- **Stale:** the last deploy (`ee.deployed-at`) is at least `stale_days` (default 7) old.
- Only pull requests **of this repository** count. A fork's branch with the same name is ignored.
- "Closed" includes merged.

### Workflow

`.github/workflows/cleanup.yml`:

- `schedule`: once a night (02:17 UTC, off the full hour, where GitHub delays most).
- `workflow_dispatch` with `dry_run` (boolean, **default true**: pressing the button only shows what would happen) and
  `stale_days` (default 7, so the reminder can be tried without waiting). The schedule runs for real with 7.
- One job: `environment: preview`, permissions `contents: read` and `pull-requests: write`, a timeout, one run at a time.
- The rules of `preview.yml` hold: no `${{ }}` in `run:`, secrets per step, `persist-credentials: false`.

### Script

`deploy/ci/cleanup.ps1` collects (envs and databases from the server, pull requests from GitHub), asks one function of
the CI module for the plan, then carries it out. The function takes data and the current time and returns actions: all
rules above live there and are tested without a server or GitHub. Removal reuses `destroy.ps1 -Server` (with
`-AsBranch`, so an env that another branch took over meanwhile is left alone) and the image prune.

### Reminder

- A comment on the **open** pull request of the branch, separate from the preview comment, one per env:

  ```
  ⏰ Env `flag-on` was last deployed 9 days ago and still takes room on the server.
  Not needed? Actions → preview → Run workflow → destroy, env `flag-on`
  ```

- A new comment notifies once; later nights edit it (the number of days), so there is no nightly noise.
- A successful deploy or a destroy of the env deletes it, so a later stale period notifies again.
- No open pull request: the reminder is only in the run summary.

### Summary

Every run writes to its summary: removed (with the reason), reminders (env, days, pull request or none), images removed,
failures. A dry run says "would remove" / "would remind" and changes nothing, comments included.

When the cleanup destroys an env, its preview comment is edited to "removed", as after a normal destroy.

### Safety

- **A lookup that fails must fail:** if the envs, the databases or the pull requests cannot be read, the run is red and
  **nothing is removed**. (`list` today only prints a note when databases cannot be listed; the cleanup must not
  accept that.)
- One failed removal does not stop the others; the run ends red, and GitHub mails the owner.
- Branch names come from labels on the server: they are checked (`Assert-SafeRefName`) before they reach a URL; an env
  with an unsafe one is only reported.

## Alternatives

| | A. Scheduled workflow (**chosen**) | B. Timer on the server | C. A small always-on controller (GitHub webhooks + periodic reconcile) |
|---|---|---|---|
| Correctness | Good; start may be late | Good; on time | Best: reacts at once and repairs missed events |
| Maintainability | Same scripts and secrets as `preview` | PowerShell and the repo on the server, updated by hand | A new service to write, deploy and watch |
| Performance | One run a night | The same | Memory on the 4 GB server all the time |
| Security | Nothing new | A GitHub token on the server | A public webhook endpoint with rights to destroy |
| Cost of later change | Low | Medium | Low for new rules, high to run |
| Work | Small | Medium | Large |

B would be right if GitHub Actions were not available or the cleanup had to run exactly on time. C would be right with
many servers or envs created and removed all day (it is what Kubernetes operators do).

## Assumptions

My calls, to be checked:

1. Stale after **7 days**.
2. A database without an env is dropped only after **24 hours** (its age is the age of its files in Postgres).
3. The button is a **dry run by default**.
4. `prod` gets no reminders either.
5. GitHub switches schedules off in a public repository after 60 days without activity; this is documented, not solved.

## Test plan

| # | Scenario | Level |
|---|---|---|
| 1 | Open pull request, fresh env: nothing | unit (plan function) |
| 2 | Open pull request, stale env: reminder with that pull request | unit |
| 3 | Pull request closed after the last deploy: destroy | unit |
| 4 | Pull request closed **before** the last deploy (deployed again by button): not destroyed | unit |
| 5 | One closed and one open pull request of the branch: not destroyed | unit |
| 6 | No pull request, or branch not on GitHub: never destroyed; reminder if stale | unit |
| 7 | A closed pull request of a **fork** with the same branch name: not destroyed | unit |
| 8 | `prod` / `production`, env or database: no action at all | unit |
| 9 | Database without env: older than 24 h dropped; younger or unknown age kept | unit |
| 10 | Stale boundary: exactly `stale_days` is stale, a minute less is not | unit |
| 11 | Unsafe branch name from a label: reported, not queried, not destroyed | unit |
| 12 | Reading pull requests or databases fails: red, nothing removed | script, fake `gh` and server |
| 13 | One destroy fails: the others still run, exit code is not 0 | script |
| 14 | Dry run: no destroy, no prune, no comment written; summary says "would" | script |
| 15 | Reminder: created once, edited the next night, not duplicated | script |
| 16 | A deploy and a destroy delete the reminder comment | script |
| 17 | Summary with nothing to do says so | unit |
| 18 | `cleanup.yml`: triggers, permissions, Environment, no `${{ }}` in `run:`, `dry_run` default true | workflow tests |
| 19 | Real server, dry run: the list matches what runs | manual |
| 20 | Real server: `stale_days=0` posts a reminder; closing the PR with its `destroy` run cancelled, then a real cleanup, removes the env | manual |

## Left to the builder

Names of functions and files beyond those above, the exact wording of comments and the summary, how the reminder reuses
`set-comment.ps1`.

## Decisions during implementation

Deviations from the plan:
- A failed `docker ps`, `inspect` or `images` now throws in `Get-EnvContainers` and the image prune: an empty answer would
  have dropped a live env's database as an orphan or pruned every image. `deploy`, `db-*` and `destroy` stop too.
- Pull requests are read with all pages and matched to the branch case-sensitively.
- A removal or reminder that failed is listed only under "Failed", not under "Removed" or "Reminders".
- `destroy.ps1 -IfDeployedAt` (final review): an env deployed again since the cleanup read it is left alone.

Accepted risk:
- A retry of a failed first deploy that runs at the same moment as the cleanup: its database is older than 24 h and has
  no containers yet, so it can be dropped under the deploy. Deploying again repairs it.
- A deploy of an env of a closed pull request that is still running (its containers not yet recreated) at the moment of
  the destroy is not seen by `-IfDeployedAt`; the deploy then fails or brings the env back. Deploying again repairs it.
- A dry run does not list the images of the envs it would destroy (documented in `environments.md`).

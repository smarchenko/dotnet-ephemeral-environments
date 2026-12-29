# AI review of pull requests

> **2026-12-29: the Claude reviewer is switched off** (Actions -> `ai-review` -> Disable workflow, the key revoked). In three PRs with code
> it found 2 real things, all in the first one (#45), and nothing in #47 and #55, where CodeRabbit found 2 and 6. CodeRabbit goes on.
> The workflow file stays, to be switched on again if needed; the table below keeps the Claude column for the record.

An experiment (stage 5a, step B2): two AI reviewers on the same pull requests, to see whether they find anything the build
and the tests do not, and whether both are needed. Design and reasons:
[spec](superpowers/specs/2026-12-16-stage-5a-b2-ai-review-design.md).

## What runs

| | Claude | CodeRabbit |
|---|---|---|
| Where it is set up | `.github/workflows/ai-review.yml`, job `claude-review` | GitHub App + `.coderabbit.yaml` |
| When | By itself: a PR is opened, reopened, marked ready or gets a push. A newer push cancels the older run; one summary comment per PR, updated by later runs | By itself or on `@coderabbitai review`; a review takes about 10 minutes. The free plan includes 1 review an hour |
| Not on | PRs from forks, drafts, Dependabot's PRs (also after your push to one), PRs that change only `docs/**` and `*.md` | Generated files (`openapi.json`, migration designers and snapshot) |
| Reviews by | [review-checklist.md](review-checklist.md), the spec of the branch, the PR title and description, any file of the repo | [review-checklist.md](review-checklist.md), [architecture.md](architecture.md), the repo, the PR description |
| Can do | Read the files of the checkout (nothing outside it) and comment. **No shell at all**: a step prepares the diff for it and another posts its summary | Comment. No approval, no "request changes" |
| Costs | API tokens, a run is stopped at about $0.30 (it can overshoot by a step) | Nothing (public repository) |

**Neither blocks a merge.** Do not add `claude-review` to the required checks of `protect-master`: it does not run on every
PR, and it fails when the key has no credit.

The better the PR description ("Why") and the spec, the better the review: that is all the reviewer knows about the task.
A comment of either tool can be wrong; check the scenario it gives before changing code.

## Set up (once)

1. [Claude Console](https://platform.claude.com/): a spend limit belongs to a **workspace**, a key has none. So: create a
   workspace for this repository ([Workspaces](https://platform.claude.com/settings/workspaces)), set its monthly limit to a
   few dollars ([Spend limits](https://platform.claude.com/spending/spend-limits) -> Workspace limits), and create a
   **separate** API key **scoped to that workspace only**.
2. GitHub, the repository -> Settings -> Secrets and variables -> Actions -> **New repository secret**: name
   `ANTHROPIC_API_KEY`, value the key.
3. Install the [CodeRabbit GitHub App](https://github.com/apps/coderabbitai) with access to **this repository only**.

## Check that it works

A `pull_request` workflow runs from the branch of the pull request, so it already runs on the PR that adds it: red until the
secret exists, a real review after. After the merge:

1. New branch, a small change in `src/` with an obvious problem, for example a query without a limit. Push, open a PR.
2. The check `ai-review / claude-review` runs for a few minutes. Expect a comment on the PR from `github-actions`, and the
   line `Claude review cost: ...` in the summary of the run (Actions tab -> the run).
3. Wait for a walkthrough and comments from `coderabbitai` (about 10 minutes). Nothing started: comment `@coderabbitai review` on the PR.
4. A PR that changes only a `.md` file: no `ai-review` run at all.
5. Close both without merging.

## When it does not work

- **The job fails before the review, at "Install Bun" or with "is not allowed to be used".** The repository allows only
  GitHub-owned and verified actions, and the Claude action uses `oven-sh/setup-bun` inside. Settings -> Actions -> General ->
  Allow ... actions: add `oven-sh/setup-bun@*` to the allowed patterns.
- **The job is red, no comment.** Open the log of the step "Review the pull request". Usual reasons: the secret is missing or
  misspelled, the key has no credit, the run hit `--max-budget-usd` or `--max-turns`.
- **A comment "The review did not finish (...)".** The reason is in the brackets, usually the budget or the turn limit.
- **A summary, but no inline comments.** Either no finding was tied to a line, or a tool call was denied. The public log shows
  only the number of denied calls (`permission_denials_count`). Do not re-run with debug logging: the full log is public.
- **The cost says `unknown`.** Read it in the Anthropic console (Usage).
- **CodeRabbit is silent.** The App is not installed on this repository, or the command was not posted as a PR comment.

## Change or turn off

- Turn Claude off: Actions tab -> `ai-review` -> `...` -> Disable workflow. Revoke the key in the console to be sure.
- Turn CodeRabbit off: GitHub -> Settings -> Applications -> CodeRabbit -> remove the repository.
- Change what is checked: edit [review-checklist.md](review-checklist.md), both tools read it.
- Change the limit or the tools: `claude_args` in the workflow. Never add `Read`, `Grep` or `Glob` to `--allowedTools`: that lets
  the model read any path, including the API key in the process environment. `tests/deploy/AiReviewWorkflow.Tests.ps1` pins them on purpose,
  so a change of a limit is a change of its test.

## The experiment

One row per pull request with code. After 8-10 rows: keep both, keep one or neither, and write it to [decisions.md](decisions.md).

| PR | Claude found | CodeRabbit found | True / false positives | Only one found it | Needed context beyond the diff | Claude cost |
|---|---|---|---|---|---|---|
| [#45](https://github.com/smarchenko/dotnet-ephemeral-environments/pull/45) this feature itself, under 1 min / 10 min | A new summary comment on every push; the spec contradicted itself after a late change | A test scanner was blind to `- run:` steps (the same hole in the preview workflow's test); docs said "every push" without the exceptions | 4 true, 0 false | All four: no overlap | No: everything was in the diff | $0.16 |
| [#47](https://github.com/smarchenko/dotnet-ephemeral-environments/pull/47) stage 5b-1 (CI hardening), 55 s | Nothing: "No findings", with a per-scenario check of the spec's test plan and the known gap (env from the button on a Dependabot branch) | 2 trivial architecture findings: (1) a preview run still in flight when a Dependabot PR closes may outlive the nightly cleanup; (2) Dependabot will propose bumps of the Claude action pin, but nothing exercises the new revision before the merge | 2 true, 0 false; both low: (1) is the gap we already documented, (2) is new | CodeRabbit (both); Claude saw the known gap but not the second | No: everything was in the diff | unknown (the run log has no `total_cost_usd`) |
| [#55](https://github.com/smarchenko/dotnet-ephemeral-environments/pull/55) stage 5b-2 (image checks), 44 s and 49 s for two pushes | Nothing: "No findings" twice; it noted the Trivy database download on every run as an assumption (a rate limit could turn a PR red) | 6 points: the tests' fake docker did not match on Linux (null argument; the review ran on the commit before my fix, and the CI had caught it first); the exceptions check did not see `-  id:` (two spaces) and read the next field as an empty `statement:`; "green" should say "no unexcepted" findings; the scan folder is world-writable for no need; the `ee-scan` tag is not unique per run | 6 true, 0 false; 3 real defects of mine (null argument, two holes in the exceptions check), 1 wording, 2 low-value | CodeRabbit (all six); the null argument was also found by the CI | No: everything was in the diff | $0.30 (two runs, $0.15 each) |

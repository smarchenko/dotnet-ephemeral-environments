# AI review of pull requests

An experiment (stage 5a, step B2): two AI reviewers on the same pull requests, to see whether they find anything the build
and the tests do not, and whether both are needed. Design and reasons:
[spec](superpowers/specs/2026-12-16-stage-5a-b2-ai-review-design.md).

## What runs

| | Claude | CodeRabbit |
|---|---|---|
| Where it is set up | `.github/workflows/ai-review.yml`, job `claude-review` | GitHub App + `.coderabbit.yaml` |
| When | By itself: a PR is opened, reopened, marked ready or gets a push. A newer push cancels the older run | You comment `@coderabbitai review` on the PR (a repository with fewer than 10 stars has no automatic review) |
| Not on | PRs from forks, drafts, Dependabot, PRs that change only `docs/**` and `*.md` | Generated files (`openapi.json`, migration designers and snapshot) |
| Reviews by | [review-checklist.md](review-checklist.md), the spec of the branch, the PR title and description, any file of the repo | [review-checklist.md](review-checklist.md), [architecture.md](architecture.md), the repo, the PR description |
| Can do | Read and comment. No edits, no other commands | Comment. No approval, no "request changes" |
| Costs | API tokens, at most $0.30 a run | Nothing (public repository) |

**Neither blocks a merge.** Do not add `claude-review` to the required checks of `protect-master`: it does not run on every
PR, and it fails when the key has no credit.

The better the PR description ("Why") and the spec, the better the review: that is all the reviewer knows about the task.
A comment of either tool can be wrong; check the scenario it gives before changing code.

## Set up (once)

1. [Anthropic console](https://console.anthropic.com/): create a **separate** API key for this repository and set a monthly
   spend limit of a few dollars.
2. GitHub, the repository -> Settings -> Secrets and variables -> Actions -> **New repository secret**: name
   `ANTHROPIC_API_KEY`, value the key.
3. Install the [CodeRabbit GitHub App](https://github.com/apps/coderabbitai) with access to **this repository only**.

## Check that it works

The workflow must be on `master` first (merge the PR that adds it).

1. New branch, a small change in `src/` with an obvious problem, for example a query without a limit. Push, open a PR.
2. The check `ai-review / claude-review` runs for a few minutes. Expect a comment on the PR from `github-actions`, and the
   line `Claude review cost: ...` in the summary of the run (Actions tab -> the run).
3. Comment `@coderabbitai review` on the PR. Expect a walkthrough and comments from `coderabbitai`.
4. A PR that changes only a `.md` file: no `ai-review` run at all.
5. Close both without merging.

## When it does not work

- **The job is red, no comment.** Open the log of the step "Review the pull request". Usual reasons: the secret is missing or
  misspelled, the key has no credit, the run hit `--max-budget-usd` or `--max-turns`.
- **The job is green, no comment.** A tool the model needed was denied (the list is `--allowedTools` in the workflow), or
  `GITHUB_TOKEN` was not allowed to comment. The log says which.
- **The cost says `unknown`.** Read it in the Anthropic console (Usage).
- **CodeRabbit is silent.** The App is not installed on this repository, or the command was not posted as a PR comment.

## Change or turn off

- Turn Claude off: Actions tab -> `ai-review` -> `...` -> Disable workflow. Revoke the key in the console to be sure.
- Turn CodeRabbit off: GitHub -> Settings -> Applications -> CodeRabbit -> remove the repository.
- Change what is checked: edit [review-checklist.md](review-checklist.md), both tools read it.
- Change the limit or the tools: `claude_args` in the workflow. `tests/deploy/AiReviewWorkflow.Tests.ps1` pins them on purpose,
  so a change of a limit is a change of its test.

## The experiment

One row per pull request with code. After 8-10 rows: keep both, keep one or neither, and write it to [decisions.md](decisions.md).

| PR | Claude found | CodeRabbit found | True / false positives | Only one found it | Needed context beyond the diff | Claude cost |
|---|---|---|---|---|---|---|
| | | | | | | |

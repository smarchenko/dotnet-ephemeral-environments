# Stage 5a, step B2: AI review of pull requests (Claude + CodeRabbit, an experiment)

## Overview of changes

| Category | Change | Details |
|---|---|---|
| Contract | None | |
| Data | None | |
| Design | A workflow `ai-review.yml` (Claude action, read-only, capped) and a `.coderabbit.yaml`; both only comment, neither blocks a merge | [Design](#design) |
| Security | A new secret (`ANTHROPIC_API_KEY`) in a public repo: same-repo PRs only, no Dependabot, read-only tools, a budget cap per run ($0.30) and a spend limit on the key | [Security](#security) |
| Compatibility | None: the new job is not a required check | |
| Performance | One Claude run per push to a PR (about 10 min at most; a newer push cancels the older run) | [Cost](#cost-and-the-experiment) |
| Dependencies | One GitHub Action (pinned by commit SHA), one GitHub App (CodeRabbit) | [Design](#design) |
| Tests | 9 scenarios (workflow pinned by Pester) + the user's acceptance on a real PR | [Test plan](#test-plan) |

**Assumptions (not in the requirements):** see [Assumptions](#assumptions).

## Task

Find out whether an AI review on every PR is worth having next to the analyzers (B1), and whether it needs **both**
tools. Success after 8-10 PRs: a table of what each tool found (true / false positives, only-one-found) and what Claude
cost. Not done on purpose: a blocking AI check, an auto-fix, reviews of fork PRs, CodeRabbit
paid plans, the managed Anthropic "Code Review" product ($15-25 per review).

## Decisions (the user's, 2026-12-16)

- Both tools, side by side: **Claude action with its own API key** (the user's $5 credit, a couple of dollars for the
  experiment; not the Pro subscription token, which would spend the personal limits and tie the secret to the account) and
  **CodeRabbit** (free for a public repository).
- The review checklist moves from the git-excluded `.ai-workflow/` into the repo.
- Security (from earlier): same-repo branches only, minimal permissions, a budget limit, a separate key.

## Design

### Claude: `.github/workflows/ai-review.yml`

- Trigger: `pull_request` types `opened`, `reopened`, `ready_for_review`, `synchronize` (every push; the user pushes
  rarely: 69 commits in the last 30 merged PRs, median 1 per PR, max 10). `paths-ignore: ['docs/**', '**/*.md']`: a change
  of documentation only is not reviewed by the model. `concurrency` per PR with `cancel-in-progress: true`, so quick
  pushes in a row cost one run. No `pull_request_target`, no `issue_comment` trigger.
- Job `if`: the PR is from this repository (`github.event.pull_request.head.repo.full_name == github.repository`, same
  guard as `preview.yml`), is not a draft, and the actor is not `dependabot[bot]` (Dependabot has no access to secrets).
- `permissions`: `contents: read`, `pull-requests: write` (the comment), nothing else. `timeout-minutes: 10`.
  `actions/checkout` with `persist-credentials: false`, full history (`fetch-depth: 0`) so the diff against the base is readable.
- The action `anthropics/claude-code-action`, **pinned by commit SHA** with the version in a comment (it holds the key).
  The key reaches only this step, through `with:` (never `run:`).
- Context, not only the diff: the checkout has the whole repo and the read tools can open any file (callers, tests, docs).
  The prompt also gets the PR title and description (the template's What / Why / How; through `with: prompt`, never `run:`),
  and tells the model to find the spec of the branch in `docs/superpowers/specs/` (by branch name and description), read its
  "Task" and "Test plan", and check the change against them; `docs/STATUS.md` and `docs/architecture.md` for the rest. No work
  item system exists here; the spec is the statement of the task.
- Prompt: review the change (a step before the model writes the diff to `ai-review.diff`) against `docs/review-checklist.md`;
  say "no findings" when there are none; each finding as `[blocking | should fix | note] file:line - description - scenario`;
  no theory. The model posts inline comments; its final message is posted by a step after it as the summary comment, one per
  PR (a later run updates it, found by a marker).
- Limits: `--model claude-sonnet-5-5`, `--max-turns`, `--max-budget-usd 0.3` per run. Tools: `Read`, `Grep`, `Glob` inside the
  checkout only (they are **not** in `--allowedTools`, which would open every path) and the inline-comment tool. **No `Bash` at all**, no `Edit`, no `Write` (why: [Security](#security)).
- The job is **not** a required check: an error, a budget stop or a missing key never blocks a merge.

### The checklist: `docs/review-checklist.md`

An English copy of `.ai-workflow/review-checklist.md` (data, security, "what if", spec compliance), the single source for
the Claude job and the CodeRabbit config. The user's private copy stays where it is; changes go to the repo copy first
(a line in `development.md` says so).

### CodeRabbit: `.coderabbit.yaml` + the GitHub App

- The App is installed on this repository by the user (free for open source). The repo has 0 stars, so CodeRabbit asks
  for the review by command: `@coderabbitai review` on the PR. It is a step of the acceptance, not of the code.
- `.coderabbit.yaml`: the review profile, no request-changes status, instructions that point to `docs/review-checklist.md`
  and to the rules of the repo (the analyzers cover style, so no style comments). The exact keys are checked against the
  schema while implementing.

### Docs

`docs/ai-review.md`: what runs, how to ask for a review, how to read and turn it off, the experiment table (one row per PR:
what Claude found, what CodeRabbit found, true/false, cost, and whether a finding needed context beyond the diff). A short pointer in `development.md` (CI and pull requests);
`decisions.md`, `STATUS.md`.

## Security

- A public repo: a fork PR gets no secrets anyway; the guard also keeps the job from running on one at all.
- The PR text and the code are **untrusted input** to the model (prompt injection), the API key and the token are in the
  environment of the job, and comments are public. So the model has **no shell at all** (even `git diff` or `gh pr comment` could
  read a secret, write a file or post it): only `Read`, `Grep`, `Glob` in the checkout (not `.git/`) and the inline-comment tool.
  The read tools are limited to the checkout by **not** allowing them: the CLI permits reads in the working directory without a
  rule and denies the rest in a headless run, while `Read` in `--allowedTools` permits any path.
  The diff is prepared and the summary is posted by steps outside the model. The key has a spend limit.
- Permissions are least-privilege per job; the key is a repository secret used by one step; the action is pinned by SHA.
  The workflow is pinned by a Pester test, like `preview.yml` ([PreviewWorkflow.Tests.ps1](../../../tests/deploy/PreviewWorkflow.Tests.ps1)).
- The key lives in the Anthropic console with a monthly spend limit (the user sets it); the budget flag is a second fence.

## Cost and the experiment

Per run at most `--max-budget-usd 0.3`; the worst case for 20 runs is $6, and the key with its $5 stops earlier. A PR here is
about 270 changed lines (median); the expected cost is cents, to be measured: the job summary shows the cost when the action reports it, otherwise the Anthropic console usage. After
8-10 PRs: keep both, keep one, or none (a decision in `decisions.md`).

## Alternatives

| Option | Trade-off | Chosen |
|---|---|---|
| Claude by API key + CodeRabbit | Predictable cost, separate secret, free second tool | **Yes** (the user's decision) |
| Claude by the Pro subscription token | No new money, but spends personal limits; the secret is tied to the account | No |
| CodeRabbit only | Free, one tool; no comparison, no own checklist in a prompt | No (the user wants the comparison) |
| Claude's managed Code Review | Simple, $15-25 per review | No |
| Review once per PR (manual re-run) | Cheapest, but the user pushes rarely and would forget the re-run | No (changed 2026-12-16) |

## Assumptions

- The Claude job runs on every push (the user chose this 2026-12-16 over a manual re-run: few pushes per PR, and a manual step
  would be forgotten). Other triggers (a comment, a label) are not built; labels were rejected earlier for the same reason as for previews.
- The checklist is in English in the repo (the rest of the repo's docs are); `.ai-workflow` keeps the Ukrainian original.
- The action works with the plain `GITHUB_TOKEN` (no Claude GitHub App needed) and accepts the budget flag through
  `claude_args`; **both are checked first in a short spike** (task 1). If not, the design changes and the user decides.
- A change to a workflow file by the PR is not reviewed by the model before it runs (GitHub runs the PR's own workflow
  file): acceptable for a one-collaborator repo, like for previews.

## Test plan

Level: Pester (`tests/deploy/AiReviewWorkflow.Tests.ps1`, parses the YAML), plus the user's acceptance.

| # | Scenario | Level |
|---|---|---|
| 1 | The workflow triggers on `pull_request` only, with the types `opened`, `reopened`, `ready_for_review`, `synchronize`; no `pull_request_target`, no `issue_comment`; docs-only changes are ignored (`paths-ignore`) | Pester |
| 2 | The job guard has the same-repo check, the draft check and the Dependabot exclusion | Pester |
| 3 | Permissions are exactly `contents: read` and `pull-requests: write`; `timeout-minutes` is set; `concurrency` cancels an older run of the same PR | Pester |
| 4 | The action is pinned by a 40-character commit SHA | Pester |
| 5 | `--max-budget-usd` and `--max-turns` are in the arguments; the allowed tools contain no `Edit`, `Write`, open `Bash` | Pester |
| 6 | The key is used in a `with:` of one step only, never in `run:` or `env:` of the job | Pester |
| 7 | The prompt names `docs/review-checklist.md` (the file exists), `docs/superpowers/specs/`, and carries the PR title and body | Pester |
| 8 | `.coderabbit.yaml` parses and points to the checklist | Pester |
| 9 | `actionlint` passes (`tools/workflow-check.ps1`) | existing gate |
| A | Acceptance: with the key and the App set up, a same-repo PR gets a Claude comment and (after `@coderabbitai review`) a CodeRabbit one; cost is visible | the user |

## Decisions during implementation

- Task 1 (spike, read from `anthropics/claude-code-action` v1.0.298, 2026-12-12; the tag points at commit
  `bbf0250c9672175517039bce8e01e0ec1dfc7b23`; not run, no key yet):
  - Inputs: `anthropic_api_key`, `github_token`, `prompt`, `claude_args`; outputs `conclusion`, `execution_file`.
  - `GITHUB_TOKEN` instead of the Claude GitHub App: **yes**. The FAQ says that without the App you pass `github_token` and
    do not need `id-token: write`; the usage table warns it is meant for a custom app, and comments then come from the
    `github-actions` bot instead of `claude[bot]`. So the job needs no `id-token` and no App install. Whether comments and
    inline comments work with `pull-requests: write` alone is only provable on a real run: part of the acceptance.
  - Budget: `--max-budget-usd <amount>` is a flag of the Claude CLI (`claude --help`), and `claude_args` is passed to the CLI
    as is; `--max-turns` and `--allowedTools` are used the same way in the action's docs.
  - Ruling: add `--permission-mode default`. The action's default for a prompt run is `auto`, where a call no rule covers can
    run after a safety review, and its docs say `--allowedTools` is a strict list only in `default` mode (a call no rule covers
    is denied, since nobody can approve it). Cost if wrong: a tool the review needs is denied and the review is poorer.
    Test 5 also checks this flag.
  - The action itself skips pull requests from forks (`allow_fork_prs` defaults to `false`): a second fence next to the job `if`.
  - Task 3, ruling: `.coderabbit.yaml` is checked by 3 Pester text tests (not "parses": PowerShell 7 has no YAML parser) and, once,
    against the published JSON schema (`schema.v2.json`; 0 errors, and a bogus key gives an error, so the check is real; done with
    a throwaway Python `jsonschema`, not a repo tool). The spec's `request_changes_workflow: false` is a deprecated alias: the
    test pins `reviews.auto_approvals.enabled: false` (no request-changes, no auto-approval) and `fail_commit_status: false`.
    The checklist and `docs/architecture.md` are `knowledge_base.code_guidelines`; generated files (openapi.json, migration
    designers and snapshot) are excluded from review.
  - Task 4: docs in `docs/ai-review.md`; `README.md` does not list the PR checks, so it is unchanged. The acceptance is done after
    the merge to master.
  - Final review (2026-12-16), replaces the tool list of the Design section and the `gh pr view/diff` ruling: the allowed `git` and
    `gh` commands could read the key (`gh pr comment --body-file /proc/self/environ`) and write files (`git log --output=`). Now:
    no `Bash`; a step writes `ai-review.diff`; a step posts the model's final message as the summary; `--model claude-sonnet-5-5`
    is pinned so that the cap is enough for a review. Tests compare the trigger, the job guard, `claude_args` and the action's
    inputs exactly. Not provable before a real run: that the bundled CLI takes this model id and these rules.
  - Found by the Claude review on PR #45: with `Read,Grep,Glob` in `--allowedTools` a `Grep` of `/proc` was not covered by the
    deny rule. Probed with the CLI and a canary file outside the working directory: with the three tools allowed both Read and
    Grep read it; without them both are denied, reads inside still work, and `Read(./.git/**)` also denies Grep of `.git`. So
    the fix is to drop them from the list, not to add deny rules.
  - Found by the Claude review on PR #45: `github.actor` is who triggered the run, so a push or a re-run by the owner would
    start the job on a Dependabot PR. The guard also checks the author: `github.event.pull_request.user.login`.
  - Cost: the `execution_file` output is the run's JSON; a step will read `total_cost_usd` from it into the job summary. The
    field name is confirmed on the first real run; if it is absent the summary says so and the cost is read from the console.

# Stage 5a, step B2: AI review of pull requests. Implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every same-repo pull request gets a capped, read-only Claude review (and, on command, a CodeRabbit review) that only comments, with the review checklist in the repo and the workflow's safety pinned by tests.

**Architecture:** `.github/workflows/ai-review.yml` runs `anthropics/claude-code-action` (pinned by SHA) with read-only tools and a budget cap, on `pull_request`; `docs/review-checklist.md` is the single checklist; `.coderabbit.yaml` configures the CodeRabbit App; a Pester file pins the workflow's security by text checks (like `PreviewWorkflow.Tests.ps1`).

**Tech Stack:** GitHub Actions, `anthropics/claude-code-action`, CodeRabbit (GitHub App), Pester 6.2.0, actionlint (`tools/workflow-check.ps1`).

**Spec:** `docs/superpowers/specs/2026-12-16-stage-5a-b2-ai-review-design.md`

## Global Constraints

- **Never commit.** Stop after each task, report in Ukrainian: what was added, how it works, how to run and test it.
- Never print or store a secret. The key (`ANTHROPIC_API_KEY`) is added by the user on GitHub; nothing in the repo contains it.
- The job is **not** a required check and never blocks a merge. Read-only tools only: no `Edit`, `Write`, open `Bash`.
- `permissions` exactly `contents: read` and `pull-requests: write`; `timeout-minutes: 10`; `--max-budget-usd 0.3`.
- Only GitHub-owned and verified actions; the Claude action pinned by a 40-character commit SHA; no `${{ }}` inside `run:`.
- No assertion of an existing test is changed; report every edited existing test file.
- LF line endings. English in code, comments and docs.

## Review Focus

1. A fork PR or a Dependabot PR must not start the job or reach the key (Task 2 tests: guard, no `pull_request_target`).
2. The key must not appear in `run:`, `env:` of the job, or the prompt (Task 2 test).
3. Prompt injection from the PR text: the tools cannot write or run a shell (Task 2 test on the tool list).
4. A docs-only change must not trigger the job, a code change must (Task 2: `paths-ignore` is exactly docs and markdown).
5. A missing key or a budget stop must not turn the PR red-and-required: the job is not in the ruleset (Task 4 guide says not to add it).
6. The checklist the job reads exists and is the repo copy, not the git-excluded one (Task 2 test).

---

### Task 1: Spike: what the action accepts

**Files:**
- Modify: `docs/superpowers/specs/2026-12-16-stage-5a-b2-ai-review-design.md` ("Decisions during implementation")

**Interfaces:**
- Produces: the commit SHA and version of the action to pin; the exact input names (`anthropic_api_key`, `github_token`, `prompt`, `claude_args`); whether the budget flag and `--allowedTools` go through `claude_args`; whether the plain `GITHUB_TOKEN` works without the Claude GitHub App; where the cost can be read. Tasks 2 and 4 use these.

- [ ] **Step 1: Read the action's `action.yml` and docs** at its latest release tag (`gh api repos/anthropics/claude-code-action/releases/latest`, `gh api repos/anthropics/claude-code-action/contents/action.yml?ref=<tag>`, its `docs/` and `README`). Resolve the tag to a full commit SHA (`gh api repos/anthropics/claude-code-action/git/ref/tags/<tag>`, dereference an annotated tag).
- [ ] **Step 2: Answer in the spec**, one line each, under "Decisions during implementation": the pinned SHA and tag; the input names; does `--max-budget-usd` exist in the bundled CLI and pass through `claude_args`; does the `github_token` input remove the need for the Claude GitHub App; what the action outputs about cost. If an answer breaks the design (no `GITHUB_TOKEN` mode, no budget flag), **stop and ask the user**.

Expected: the spec lists the five answers; nothing else changes.

### Task 2: Checklist, workflow and its tests

**Files:**
- Create: `docs/review-checklist.md`, `.github/workflows/ai-review.yml`, `tests/deploy/AiReviewWorkflow.Tests.ps1`

**Interfaces:**
- Consumes: Task 1's SHA and input names.
- Produces: the workflow job name `claude-review`; the checklist path `docs/review-checklist.md` (Task 3 and Task 4 refer to it).

- [ ] **Step 1: Write the tests first** (`tests/deploy/AiReviewWorkflow.Tests.ps1`, text checks on the workflow file, helper like `PreviewWorkflow.Tests.ps1`), one `It` each, scenarios 1-7 of the spec's test plan: (1) `pull_request` only with types `opened`, `reopened`, `ready_for_review`, `synchronize`, `paths-ignore` exactly `docs/**` and `**/*.md`, no `pull_request_target`, no `issue_comment`; (2) the job `if` contains `github.event.pull_request.head.repo.full_name == github.repository`, `draft == false` and `github.actor != 'dependabot[bot]'`; (3) `permissions` of the job are exactly `contents: read` and `pull-requests: write`, `timeout-minutes: 10`, and `concurrency` with `cancel-in-progress: true` keyed by the PR; (4) the action is `anthropics/claude-code-action@` followed by 40 hex characters; (5) `--max-budget-usd 0.3` and `--max-turns` are present and the allowed tools contain none of `Edit`, `Write`, `MultiEdit`, `Bash(*)`, a bare `Bash`; (6) `secrets.ANTHROPIC_API_KEY` appears once, in a `with:` input, and not in any `run:` line or `env:` block; (7) the prompt names `docs/review-checklist.md` (the file exists in the repo and is not empty) and `docs/superpowers/specs/`, and contains `github.event.pull_request.title` and `github.event.pull_request.body` (only inside the `with:` prompt, never in a `run:` line).
- [ ] **Step 2: Run them to see them fail**

Run: `pwsh -NoProfile -c "Invoke-Pester tests/deploy/AiReviewWorkflow.Tests.ps1 -Output Detailed"`
Expected: all fail (no workflow yet).

- [ ] **Step 3: Create `docs/review-checklist.md`**: an English version of `.ai-workflow/review-checklist.md` (sections: Data, Security, What if, Spec compliance; finding format `[blocking | should fix | note] file:line - description - scenario`; "check only what the change touches, no theoretical threats, every finding with a concrete scenario, say so if there are none"). Drop the reference to `.ai-workflow/what-if.md` and inline the relevant questions (data volume, dependency unavailable, unstable connection).
- [ ] **Step 4: Create `.github/workflows/ai-review.yml`** per the spec's "Claude" section and Task 1's answers: job `claude-review` on `ubuntu-latest`; checkout with `fetch-depth: 0` and `persist-credentials: false`; the action step with the key in `with:`, the prompt (review the diff `origin/${{ github.base_ref }}...HEAD` against `docs/review-checklist.md`; give the PR title and body as untrusted context; find the spec of the branch in `docs/superpowers/specs/` and check the change against its Task and Test plan, read `docs/STATUS.md` and `docs/architecture.md` when needed; one summary comment plus inline comments, "no findings" when none) and `claude_args` with the budget, turns and read-only tool list. A comment at the top says it never blocks and how to turn it off. If the base branch name is needed in the prompt, pass it through `env:` or the action's context, never interpolated into `run:`.
- [ ] **Step 5: Run the tests and the workflow lint**

Run: `pwsh -NoProfile -c "Invoke-Pester tests/deploy/AiReviewWorkflow.Tests.ps1 -Output Detailed"; ./tools/workflow-check.ps1`
Expected: 7 passed (+ any helper `It`); `Workflow checks passed.`

- [ ] **Step 6: Run the whole Pester suite**: `./tools/script-tests.ps1`. Expected: all pass, exit 0. Mutation check: add `Edit` to the tool list in a throwaway copy of the file and see test 5 fail; remove the SHA and see test 4 fail.

### Task 3: CodeRabbit config

**Files:**
- Create: `.coderabbit.yaml`
- Modify: `tests/deploy/AiReviewWorkflow.Tests.ps1` (one more `It`)

**Interfaces:**
- Consumes: `docs/review-checklist.md` from Task 2.

- [ ] **Step 1: Write the test first** (scenario 8): `.coderabbit.yaml` exists, mentions `docs/review-checklist.md`, does not turn on request-changes (`request_changes_workflow: false`). Text checks, because PowerShell 7 has no YAML parser and a module for one file is not worth it (a ruling in the spec: the spec said "parses"; actionlint-grade validation is the CodeRabbit schema, below). Run it: it fails.
- [ ] **Step 2: Create `.coderabbit.yaml`.** Check the keys against the published schema (`https://coderabbit.ai/integrations/schema.v2.json`, fetch it with `gh api` or `curl`) before writing: a `language`, a calm `profile`, `request_changes_workflow: false`, `reviews.path_instructions` or `knowledge_base` pointing at `docs/review-checklist.md`, an instruction not to comment on formatting or style (the analyzers cover it). Validate the file against the schema with any available tool; if none is available say so in the report.
- [ ] **Step 3: Run** `pwsh -NoProfile -c "Invoke-Pester tests/deploy/AiReviewWorkflow.Tests.ps1"` and `./tools/script-tests.ps1`. Expected: pass.

### Task 4: Docs, final checks, acceptance guide

**Files:**
- Create: `docs/ai-review.md`
- Modify: `docs/development.md` (CI section: a pointer), `docs/decisions.md` (one entry), `docs/STATUS.md`, `README.md` only if it lists the checks, the spec ("Decisions during implementation")

- [ ] **Step 1: `docs/ai-review.md`:** what runs and when (Claude on every push to a same-repo PR, docs-only ignored, newer push cancels; CodeRabbit on `@coderabbitai review`), what it can and cannot do (read-only, comments only, not a required check), how to turn it off (disable the workflow in the Actions tab / uninstall the App), the checklist and where its copies live, the budget (`--max-budget-usd 0.3`, the spend limit on the key), the experiment table (columns: PR, Claude found, CodeRabbit found, true/false positive, only one found, needed context beyond the diff, cost), and the rule "do not add the job to the ruleset". Pointer from `development.md`; `decisions.md` entry (what, why both, why API key and not the subscription token, the trigger); `STATUS.md` ("implemented, awaiting acceptance").
- [ ] **Step 2: Final checks**, each with exit code 0: `./tools/script-tests.ps1`, `./tools/script-analysis.ps1`, `./tools/workflow-check.ps1`; `dotnet build`/`dotnet test` are unaffected (no C# change): run `git status` and confirm that only the files above changed.
- [ ] **Step 3: Acceptance guide for the user** (in the report, not a repo file): (a) in the Anthropic console create a separate key with a monthly spend limit of a couple of dollars; (b) repository Settings -> Secrets and variables -> Actions -> New secret `ANTHROPIC_API_KEY`; (c) install the CodeRabbit GitHub App on this repository (free for public); (d) open a throwaway PR with a small code change: the job `claude-review` runs and comments; comment `@coderabbitai review` and wait for its review; (e) a PR that changes only a `.md` file: the job does not run; (f) record both in the experiment table; (g) do not add `claude-review` to the ruleset.

Expected: the user can follow the guide without reading the spec.

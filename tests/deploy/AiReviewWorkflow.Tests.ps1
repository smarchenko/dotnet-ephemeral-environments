#Requires -Modules Pester
# Safety invariants of .github/workflows/ai-review.yml (text checks; actionlint checks the syntax) and of the files
# it reads: the AI review of a pull request must stay read-only, capped, same-repo and non-blocking.
# Spec: docs/superpowers/specs/2026-12-16-stage-5a-b2-ai-review-design.md. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy/AiReviewWorkflow.Tests.ps1 -Output Detailed"

BeforeAll {
    $script:root = Resolve-Path "$PSScriptRoot/../.."
    $script:path = Join-Path $script:root '.github/workflows/ai-review.yml'
    $script:text = if (Test-Path $script:path) { (Get-Content -Raw $script:path) -replace "`r`n", "`n" } else { '' }
    $script:lines = $script:text -split "`n"

    # The shell code of a workflow: the value of every `run:` (a block scalar or a one-liner).
    function script:Get-RunLines([string[]] $Lines) {
        $inRun = $false; $indent = 0
        foreach ($line in $Lines) {
            if ($inRun) {
                if ($line.Trim() -eq '') { continue }
                if (($line.Length - $line.TrimStart().Length) -gt $indent) { $line; continue }
                $inRun = $false
            }
            if ($line -match '^(?<i>\s*)(?<dash>- )?run:\s*(?<rest>.*)$') {
                # Kept before the next -match, which replaces $Matches.
                $rest = $Matches.rest
                $indent = $Matches.i.Length + $(if ($Matches.dash) { 2 } else { 0 })
                if ($rest -match '^[|>][-+]?\s*$') { $inRun = $true } else { $rest }
            }
        }
    }

    # The lines of a block scalar (`key: |`), without the key line.
    function script:Get-Block([string] $Key) {
        $inBlock = $false; $indent = 0
        foreach ($line in $script:lines) {
            if ($inBlock) {
                if ($line.Trim() -eq '') { continue }
                if (($line.Length - $line.TrimStart().Length) -gt $indent) { $line; continue }
                break
            }
            if ($line -match "^(?<i>\s*)$([regex]::Escape($Key)):\s*[|>][-+]?\s*$") { $inBlock = $true; $indent = $Matches.i.Length }
        }
    }
}

Describe 'ai-review.yml' {
    It 'exists' { $script:path | Should -Exist }

    It 'has exactly this trigger: pull_request on open, reopen, ready and every push, without docs-only changes' {
        $on = [regex]::Match($script:text, '(?ms)^on:\n.*?(?=^permissions:)').Value
        $code = @($on -split "`n" | Where-Object { $_.Trim() -and $_ -notmatch '^\s*#' }) -join "`n"
        $code | Should -BeExactly (@(
                'on:'
                '  pull_request:'
                '    types: [opened, reopened, ready_for_review, synchronize]'
                '    paths-ignore:'
                "      - 'docs/**'"
                "      - '**/*.md'") -join "`n")
    }

    It 'has one job, and it starts only for a same-repository, non-draft pull request that Dependabot did not open' {
        $jobs = [regex]::Match($script:text, '(?ms)^jobs:\n.*').Value
        @([regex]::Matches($jobs, '(?m)^  [\w-]+:\s*$')).Count | Should -Be 1
        $if = [regex]::Match($script:text, '(?ms)^    if: >-\n(.*?)^    runs-on:').Groups[1].Value
        $if | Should -BeExactly (@(
                '      github.event.pull_request.head.repo.full_name == github.repository &&'
                '      github.event.pull_request.draft == false &&'
                "      github.event.pull_request.user.login != 'dependabot[bot]' &&"
                "      github.actor != 'dependabot[bot]'", '') -join "`n")
    }

    It 'gives the job exactly contents: read and pull-requests: write, bounds it in time and cancels an older run of the same PR' {
        function Get-Permissions([string] $pattern) {
            $block = [regex]::Match($script:text, $pattern).Groups[1].Value
            @($block -split "`n" | Where-Object { $_ -match '^\s+([a-z-]+):\s*(\S+)' } | ForEach-Object { "$($Matches[1]): $($Matches[2])" } | Sort-Object)
        }
        Get-Permissions '(?m)^permissions:[ ]*\n((?:[ ]+\S[^\n]*\n)+)' | Should -Be @('contents: read')
        Get-Permissions '(?ms)^  claude-review:.*?^    permissions:[ ]*\n((?:[ ]{6}\S[^\n]*\n)+)' | Should -Be @('contents: read', 'pull-requests: write')
        $script:text | Should -Match '(?m)^    timeout-minutes: 10\s*$'
        $script:text | Should -Match '(?ms)^concurrency:\s*\n  group: [^\n]*github\.event\.pull_request\.number[^\n]*\n  cancel-in-progress: true'
    }

    It 'checks out the whole history without persisting the token' {
        $script:text | Should -Match 'uses: actions/checkout@'
        $script:text | Should -Match 'fetch-depth: 0'
        $script:text | Should -Match 'persist-credentials: false'
    }

    It 'pins the Claude action by the commit SHA' {
        $script:text | Should -Match '(?m)^\s+uses: anthropics/claude-code-action@[0-9a-f]{40}\s+#\s*v\d+\.\d+\.\d+\s*$'
    }

    It 'runs the model with exactly these arguments: a cap, no shell, no writes, one tool that posts' {
        # The whole block is pinned: a second --allowedTools, another permission mode or one more tool must fail here.
        # No Bash on purpose: with any git or gh command the model could read the key and put it into a public comment.
        # No Read, Grep or Glob in --allowedTools on purpose: in the list they read ANY path (/proc/self/environ has the key).
        # Without them the CLI still lets them read the checkout and denies everything outside it.
        $args_ = @(Get-Block 'claude_args' | ForEach-Object { $_.Trim() }) -join "`n"
        $args_ | Should -BeExactly (@(
                '--model claude-sonnet-5-5'
                '--max-turns 20'
                '--max-budget-usd 0.3'
                '--permission-mode default'
                '--allowedTools "mcp__github_inline_comment__create_inline_comment"'
                '--disallowedTools "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch,Read(./.git/**),Read(//proc/**)"') -join "`n")
    }

    It 'gives the action these four inputs and no others' {
        $step = [regex]::Match($script:text, '(?ms)uses: anthropics/claude-code-action@.*?(?=^      - |^      # )').Value
        @([regex]::Matches($step, '(?m)^          ([a-z_]+):') | ForEach-Object { $_.Groups[1].Value }) |
            Should -Be @('anthropic_api_key', 'github_token', 'prompt', 'claude_args')
    }

    It 'prepares the diff before the model runs and posts the summary after it, both outside the model' {
        $diff = $script:text.IndexOf('name: Diff of the pull request')
        $model = $script:text.IndexOf('uses: anthropics/claude-code-action@')
        $post = $script:text.IndexOf('name: Post the summary')
        $diff | Should -BeGreaterThan -1
        $model | Should -BeGreaterThan $diff
        $post | Should -BeGreaterThan $model
        $script:text | Should -Match 'gh pr comment'
    }

    It 'uses the API key in one with: input and nowhere else' {
        ([regex]::Matches($script:text, 'secrets\.ANTHROPIC_API_KEY')).Count | Should -Be 1
        $script:text | Should -Match '(?m)^\s+anthropic_api_key: \$\{\{ secrets\.ANTHROPIC_API_KEY \}\}\s*$'
        $inEnv = $script:lines | Where-Object { $_ -match 'secrets\.' -and $_ -match '^\s*[A-Z_]+:' -and $_ -notmatch '^\s+(anthropic_api_key|github_token):' }
        $inEnv | Should -BeNullOrEmpty
    }

    It 'keeps every ${{ }} out of run: lines' {
        $script:text | Should -Not -BeNullOrEmpty
        @(Get-RunLines $script:lines) | Where-Object { $_ -match '\$\{\{' } | Should -BeNullOrEmpty
    }

    It 'sees the code of a step that starts with "- run:", on one line and as a block' {
        Get-RunLines @('    steps:', '      - run: echo "${{ github.event.pull_request.title }}"') | Should -Be 'echo "${{ github.event.pull_request.title }}"'
        Get-RunLines @('      - run: |', '          echo "${{ github.head_ref }}"', '      - uses: x') | Should -Be '          echo "${{ github.head_ref }}"'
    }

    It 'keeps one summary comment per pull request: it updates its own comment, found by a marker' {
        $post = [regex]::Match($script:text, '(?ms)name: Post the summary.*?(?=^      # )').Value
        $post | Should -Match '<!-- ai-review:summary -->'
        $post | Should -Match '--method PATCH'
        $post | Should -Not -Match '--edit-last'
    }

    It 'gives the model the checklist, the specs, and the title and body of the pull request as untrusted context' {
        $prompt = (Get-Block 'prompt') -join "`n"
        $prompt | Should -Match 'docs/review-checklist\.md'
        $prompt | Should -Match 'docs/superpowers/specs/'
        $prompt | Should -Match 'github\.event\.pull_request\.title'
        $prompt | Should -Match 'github\.event\.pull_request\.body'
        $prompt | Should -Match '(?i)untrusted'
        $prompt | Should -Match 'github\.head_ref'
        $prompt | Should -Match 'ai-review\.diff'
    }

    It 'reads a checklist that exists in the repository' {
        $checklist = Join-Path $script:root 'docs/review-checklist.md'
        $checklist | Should -Exist
        (Get-Content -Raw $checklist).Length | Should -BeGreaterThan 500
    }
}

Describe '.coderabbit.yaml' {
    BeforeAll {
        $script:crPath = Join-Path $script:root '.coderabbit.yaml'
        $script:cr = if (Test-Path $script:crPath) { (Get-Content -Raw $script:crPath) -replace "`r`n", "`n" } else { '' }
    }

    It 'exists and points the review at the checklist of the repository' {
        $script:crPath | Should -Exist
        $script:cr | Should -Match 'docs/review-checklist\.md'
    }

    It 'never requests changes or approves on its own, and does not turn its status into a failure' {
        $script:cr | Should -Match '(?m)^  auto_approvals:\s*\n    enabled: false\s*$'
        $script:cr | Should -Not -Match 'request_changes_workflow:\s*true'
        $script:cr | Should -Match '(?m)^  fail_commit_status: false\s*$'
    }

    It 'leaves style and formatting to the build' {
        $script:cr | Should -Match '(?is)(style|formatting).*analyzers'
    }
}

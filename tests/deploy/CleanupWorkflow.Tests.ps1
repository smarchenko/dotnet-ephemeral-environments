# Invariants of .github/workflows/cleanup.yml (text checks; actionlint checks the syntax), and its cleanup step run with a
# fake script. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    $script:path = Join-Path (Resolve-Path "$PSScriptRoot/../..") '.github/workflows/cleanup.yml'
    $script:lines = if (Test-Path $script:path) { @(Get-Content $script:path) } else { @() }
    $script:text = $script:lines -join "`n"

    # The `run:` blocks of the workflow, each as one string.
    function script:Get-RunBlocks {
        for ($i = 0; $i -lt $script:lines.Count; $i++) {
            if ($script:lines[$i] -notmatch '^(?<i>\s*)(?<dash>- )?run:\s*(?<rest>.*)$') { continue }
            $indent = $Matches.i.Length + $(if ($Matches.dash) { 2 } else { 0 })
            if ($Matches.rest -notmatch '^[|>][-+]?\s*$') { $Matches.rest; continue }
            $block = while (++$i -lt $script:lines.Count) {
                $line = $script:lines[$i]
                if ($line.Trim() -and ($line.Length - $line.TrimStart().Length) -le $indent) { $i--; break }
                $line.Trim()
            }
            $block -join "`n"
        }
    }

    # The keys of a mapping: the lines at the given indentation below the header line, until the indentation drops.
    function script:Get-Keys([string] $Header, [int] $Indent) {
        $inside = $false
        foreach ($line in $script:lines) {
            if ($line -eq $Header) { $inside = $true; continue }
            if (-not $inside -or -not $line.Trim() -or $line.TrimStart().StartsWith('#')) { continue }
            $spaces = $line.Length - $line.TrimStart().Length
            if ($spaces -lt $Indent) { break }
            if ($spaces -eq $Indent) { $line.Trim() }
        }
    }
}

Describe 'cleanup.yml' {
    It 'exists' { $script:path | Should -Exist }

    It 'runs every night and on the button, and on nothing else' {
        @(Get-Keys 'on:' 2) | Should -Be @('schedule:', 'workflow_dispatch:')
        $script:text | Should -Match "(?m)^    - cron: '17 2 \* \* \*'$"
    }

    It 'is a dry run by default on the button, stale after 7 days' {
        $script:text | Should -Match '(?ms)^      dry_run:.*?type: boolean\s+default: true'
        $script:text | Should -Match "(?ms)^      stale_days:.*?default: '7'"
    }

    It 'can read the repository, and its job can also write comments, nothing else' {
        @(Get-Keys 'permissions:' 2) | Should -Be @('contents: read')
        @(Get-Keys '    permissions:' 6) | Should -Be @('contents: read', 'pull-requests: write')
    }

    It 'uses the Environment preview, one run at a time, never cancelled halfway, bounded in time' {
        $script:text | Should -Match '(?m)^    environment: preview$'
        $script:text | Should -Match '(?m)^concurrency:\n  group: cleanup\n  cancel-in-progress: false$'
        $script:text | Should -Match '(?m)^    timeout-minutes: \d+$'
    }

    It 'checks out without persisting the token and uses only GitHub-owned actions' {
        $script:text | Should -Match 'persist-credentials: false'
        $uses = @([regex]::Matches($script:text, '(?m)^\s*-?\s*uses:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value })
        $uses.Count | Should -BeGreaterThan 0
        $uses | Where-Object { $_ -notmatch '^actions/' } | Should -BeNullOrEmpty
    }

    It 'has no ${{ }} inside any run block: values reach the shell only through env:' {
        $blocks = @(Get-RunBlocks)
        $blocks.Count | Should -BeGreaterThan 0
        $blocks | Where-Object { $_ -match '\$\{\{' } | Should -BeNullOrEmpty
    }

    It 'hands the secrets only to the steps that need them, and takes the inputs through env:' {
        $script:text | Should -Match '(?m)^          EE_SSH_KEY: \$\{\{ secrets\.EE_SSH_KEY \}\}$'
        $script:text | Should -Match '(?m)^          EE_BASIC_AUTH_PASSWORD: \$\{\{ secrets\.EE_BASIC_AUTH_PASSWORD \}\}$'
        $script:text | Should -Match '(?m)^          GH_TOKEN: \$\{\{ github\.token \}\}$'
        $script:text | Should -Match "STALE_DAYS: \`$\{\{ inputs\.stale_days \|\| '7' \}\}"
        $script:text | Should -Match "DRY_RUN: \`$\{\{ github\.event_name == 'workflow_dispatch' && inputs\.dry_run && 'true' \|\| 'false' \}\}"
    }
}

Describe 'the cleanup step' {
    BeforeAll {
        $work = Join-Path $TestDrive 'step'
        $null = New-Item -ItemType Directory -Force "$work/deploy/ci"
        Set-Content "$work/deploy/ci/cleanup.ps1" 'param([int] $StaleDays = -1, [switch] $DryRun) "stale=$StaleDays dry=$DryRun"'
        $block = @(Get-RunBlocks | Where-Object { $_ -match 'cleanup\.ps1' })[0]
        Set-Content "$work/step.ps1" $block
        function script:Invoke-Step([string] $StaleDays, [string] $DryRun) {
            $env:STALE_DAYS = $StaleDays
            $env:DRY_RUN = $DryRun
            Push-Location (Join-Path $TestDrive 'step')
            try { & pwsh -NoProfile -File ./step.ps1 }
            finally { Pop-Location; Remove-Item env:STALE_DAYS, env:DRY_RUN }
        }
    }
    It 'removes for real at night' { Invoke-Step '7' 'false' | Should -Be 'stale=7 dry=False' }
    It 'only looks on a dry run, with the days given' { Invoke-Step '0' 'true' | Should -Be 'stale=0 dry=True' }
}

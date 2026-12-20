#Requires -Modules Pester
# Every workflow of the repository: an action of another repository is pinned by its commit SHA (a tag can be moved to
# other code), and a checkout does not leave the token on disk. The files are found, not listed: a new workflow is
# covered without editing this test. Spec: docs/superpowers/specs/2026-12-17-stage-5b-1-security-scans-design.md

BeforeDiscovery {
    $script:Workflows = @(Get-ChildItem -Path "$PSScriptRoot/../../.github/workflows" -File |
            Where-Object Extension -In '.yml', '.yaml' | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
}

BeforeAll {
    # The values of `uses:` that are neither local nor `owner/repo[/path]@<commit> # vX.Y.Z`.
    function script:Get-UnpinnedUses([string[]] $Lines) {
        foreach ($line in $Lines) {
            if ($line -notmatch '^\s*(- )?uses:\s*(?<value>.+?)\s*$') { continue }
            # Kept before the next -match, which replaces $Matches.
            $value = $Matches.value
            if ($value.StartsWith('./')) { continue }
            if ($value -cnotmatch '^[\w.-]+/[\w./-]+@[0-9a-f]{40}\s+#\s*v\d+\.\d+\.\d+$') { $value }
        }
    }

    # The `actions/checkout` steps without `persist-credentials: false` in that same step.
    function script:Get-CheckoutsKeepingToken([string[]] $Lines) {
        $steps = @(); $current = $null; $indent = -1
        foreach ($line in $Lines) {
            if ($line.Trim() -eq '') { continue }
            $lineIndent = $line.Length - $line.TrimStart().Length
            if ($line -match '^\s*steps:\s*$') { if ($null -ne $current) { $steps += $current }; $current = $null; $indent = -1; continue }
            if ($line -match '^\s*- ' -and ($indent -lt 0 -or $lineIndent -eq $indent)) {
                if ($null -ne $current) { $steps += $current }
                $current = $line; $indent = $lineIndent
            }
            elseif ($null -ne $current -and $lineIndent -gt $indent) { $current += "`n$line" }
            elseif ($null -ne $current) { $steps += $current; $current = $null; $indent = -1 }
        }
        if ($null -ne $current) { $steps += $current }
        $steps | Where-Object { $_ -match 'uses:\s*actions/checkout@' -and $_ -notmatch '(?m)^\s+persist-credentials:\s*false\s*$' }
    }

    $script:Sha = '0123456789abcdef0123456789abcdef01234567'
}

Describe 'the check for pinned actions' {
    It 'reports a tag on a step that starts with uses:' {
        Get-UnpinnedUses @('      - uses: a/b@v1') | Should -Be 'a/b@v1'
    }
    It 'reports a tag on a named step' {
        Get-UnpinnedUses @('      - name: x', '        uses: a/b@v1') | Should -Be 'a/b@v1'
    }
    It 'reports a commit without the version comment' {
        Get-UnpinnedUses @("      - uses: a/b@$script:Sha") | Should -Be "a/b@$script:Sha"
    }
    It 'accepts a commit with the version, and a local action' {
        Get-UnpinnedUses @("      - uses: a/b@$script:Sha # v1.2.3", '      - uses: ./.github/actions/x') | Should -BeNullOrEmpty
    }
}

Describe 'the check for checkouts that keep the token' {
    It 'reports only the checkout that lacks the setting' {
        $found = @(Get-CheckoutsKeepingToken @(
                '    steps:'
                '      - uses: actions/checkout@x'
                '        with:'
                '          persist-credentials: false'
                '      - uses: actions/checkout@y'))
        $found.Count | Should -Be 1
        $found[0] | Should -Match 'checkout@y'
    }
    It 'is not satisfied by the setting of the next step' {
        $found = @(Get-CheckoutsKeepingToken @(
                '    steps:'
                '      - uses: actions/checkout@x'
                '      - name: something else'
                '        with:'
                '          persist-credentials: false'))
        $found.Count | Should -Be 1
    }
    It 'sees a checkout in a named step' {
        @(Get-CheckoutsKeepingToken @('    steps:', '      - name: Check out', '        uses: actions/checkout@x')).Count | Should -Be 1
    }
}

Describe 'the workflows of the repository' {
    It 'are found' {
        @(Get-ChildItem -Path "$PSScriptRoot/../../.github/workflows" -File -Filter '*.yml').Count | Should -BeGreaterOrEqual 4
    }

    It '<Name> pins every action by its commit' -ForEach $script:Workflows {
        Get-UnpinnedUses (Get-Content -LiteralPath $Path) | Should -BeNullOrEmpty
    }

    It '<Name> leaves no token on disk after a checkout' -ForEach $script:Workflows {
        Get-CheckoutsKeepingToken (Get-Content -LiteralPath $Path) | Should -BeNullOrEmpty
    }
}

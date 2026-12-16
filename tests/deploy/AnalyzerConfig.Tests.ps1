#Requires -Modules Pester
# The analyzers (Meziantou, Roslynator, CA rules) break the build on a violation. A rule switched off in .editorconfig
# hides its findings for good, so the list of switched-off rules is closed: this test pins it. To switch one more rule
# off, add it here with the reason in the same change (spec 2026-12-15, "C# rules"); the user confirms an edit of this list.

BeforeAll {
    $script:AllowedOff = @{
        '*.cs::MA0004'         = 'ASP.NET Core has no synchronization context: ConfigureAwait is noise'
        '*.cs::MA0048'         = 'a command and its handler share a file on purpose (CreateProduct.cs)'
        'tests/**.cs::MA0002'  = 'string literals in test data'
        'tests/**.cs::MA0006'  = 'string literals in test data'
        '*.cs::RCS1139' = 'XML documentation is optional here (CS1591 is off)'
        '*.cs::RCS1140' = 'XML documentation is optional here (CS1591 is off)'
        '*.cs::RCS1141' = 'XML documentation is optional here (CS1591 is off)'
        '*.cs::RCS1142' = 'XML documentation is optional here (CS1591 is off)'
        '*.cs::RCS1181' = 'XML documentation is optional here (CS1591 is off)'
        '*.cs::RCS1247' = 'XML documentation is optional here (CS1591 is off)'
        'tests/**.cs::CA2100' = 'the test fixture builds SQL for its own throwaway database'
        'tests/**.cs::CA1707'  = 'test names follow Method_Scenario_ExpectedResult, so underscores are allowed (since stage 0)'
    }

    function Get-SwitchedOffRules([string] $Path) {
        $section = ''
        foreach ($line in Get-Content -LiteralPath $Path) {
            if ($line -match '^\s*\[(?<name>.+)\]\s*$') { $section = $Matches['name']; continue }
            if ($line -match '^\s*dotnet_diagnostic\.(?<rule>(MA|RCS|CA)\d+)\.severity\s*=\s*none\b') {
                "$section::$($Matches['rule'])"
            }
        }
    }

    $script:Found = @(Get-SwitchedOffRules (Join-Path $PSScriptRoot '../../.editorconfig'))
}

Describe 'analyzer switches in .editorconfig' {
    It 'switches off no rule that is not in the list of this test' {
        $extra = $script:Found | Where-Object { -not $script:AllowedOff.ContainsKey($_) }
        $extra | Should -BeNullOrEmpty -Because 'a rule is not switched off quietly: add it to the list with a reason'
    }

    It 'keeps every rule of the list switched off (the list is not stale)' {
        $missing = $script:AllowedOff.Keys | Where-Object { $_ -notin $script:Found }
        $missing | Should -BeNullOrEmpty -Because 'remove an entry from the list when its rule is switched on again'
    }

    It 'gives every entry of the list a reason' {
        $script:AllowedOff.GetEnumerator() | Where-Object { [string]::IsNullOrWhiteSpace($_.Value) } | Should -BeNullOrEmpty
    }
}

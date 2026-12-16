#Requires -Modules Pester
# tools/script-analysis.ps1 is the PowerShell gate of a pull request: it must never say "green" when it analysed nothing,
# and it must fail on a finding. Each case runs it in a child process on a throwaway folder and reads the exit code:
# 0 = green, 1 = the script threw (a missing script gives another code, so it cannot pass a "fails" case).
# Needs the PSScriptAnalyzer module (Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Scope CurrentUser).

BeforeAll {
    $script:Runner = Join-Path $PSScriptRoot '../../tools/script-analysis.ps1'

    function Invoke-Runner([hashtable] $Files) {
        $dir = Join-Path $TestDrive "run-$([Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir | Out-Null
        foreach ($name in $Files.Keys) { Set-Content -LiteralPath (Join-Path $dir $name) -Value $Files[$name] }
        $null = & pwsh -NoProfile -File $script:Runner -Path $dir 2>&1
        return $LASTEXITCODE
    }
}

Describe 'script-analysis.ps1' {
    It 'passes when the scripts have no finding' {
        Invoke-Runner @{ 'clean.ps1' = "Write-Output 'ok'" } | Should -Be 0
    }

    It 'fails when a script has a finding' {
        Invoke-Runner @{ 'bad.ps1' = "Invoke-Expression 'Get-Date'" } | Should -Be 1
    }

    It 'fails when another script is clean but one has a finding' {
        Invoke-Runner @{ 'clean.ps1' = "Write-Output 'ok'"; 'bad.psm1' = "Invoke-Expression 'Get-Date'" } | Should -Be 1
    }

    It 'fails when a script has a syntax error' {
        Invoke-Runner @{ 'broken.ps1' = 'function f { if ($x { 1 }' } | Should -Be 1
    }

    It 'fails when there is no script to analyse' {
        Invoke-Runner @{} | Should -Be 1
    }
}

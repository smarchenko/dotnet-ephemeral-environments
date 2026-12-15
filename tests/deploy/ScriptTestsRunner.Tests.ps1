#Requires -Modules Pester
# tools/script-tests.ps1 is the gate that stops a merge on a failing script test: it must never say "green"
# when nothing was checked. Each case runs it in a child process on a throwaway folder and reads the exit code:
# 0 = green, 1 = the script threw (a missing script gives another code, so it cannot pass a "fails" case).

BeforeAll {
    $script:Runner = Join-Path $PSScriptRoot '../../tools/script-tests.ps1'

    function Invoke-Runner([hashtable] $Files) {
        $dir = Join-Path $TestDrive "run-$([Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir | Out-Null
        foreach ($name in $Files.Keys) { Set-Content -LiteralPath (Join-Path $dir $name) -Value $Files[$name] }
        $null = & pwsh -NoProfile -File $script:Runner -Path $dir 2>&1
        return $LASTEXITCODE
    }
}

Describe 'script-tests.ps1' {
    It 'passes when every test passes' {
        Invoke-Runner @{ 'a.Tests.ps1' = 'Describe d { It t { 1 | Should -Be 1 } }' } | Should -Be 10
    }

    It 'fails when a test fails' {
        Invoke-Runner @{ 'a.Tests.ps1' = 'Describe d { It t { 1 | Should -Be 2 } }' } | Should -Be 1
    }

    It 'fails when a test file does not load, even if the other files pass' {
        Invoke-Runner @{
            'a.Tests.ps1' = 'Describe d { It t { 1 | Should -Be 1 } }'
            'b.Tests.ps1' = 'Describe {{{'
        } | Should -Be 1
    }

    It 'fails when there is no test file' {
        Invoke-Runner @{} | Should -Be 1
    }
}

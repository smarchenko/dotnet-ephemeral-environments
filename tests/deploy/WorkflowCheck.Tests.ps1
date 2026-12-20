#Requires -Modules Pester
# tools/workflow-check.ps1 runs actionlint and zizmor, and fails when either does. Docker is replaced by a function in a
# child pwsh, so no container starts.

BeforeAll {
    $script:file = (Resolve-Path (Join-Path $PSScriptRoot '../../tools/workflow-check.ps1')).Path

    function script:Invoke-Check([int] $Actionlint, [int] $Zizmor) {
        $calls = Join-Path $TestDrive "calls-$([Guid]::NewGuid().ToString('N')).txt"
        $wrapper = @"
function docker {
    `$zizmor = (`$args -join ' ') -match 'zizmor'
    Add-Content -LiteralPath '$calls' -Value `$(if (`$zizmor) { 'zizmor' } else { 'actionlint' })
    `$global:LASTEXITCODE = if (`$zizmor) { $Zizmor } else { $Actionlint }
}
& '$script:file'
exit `$LASTEXITCODE
"@
        $path = Join-Path $TestDrive 'wrapper.ps1'
        Set-Content -LiteralPath $path -Value $wrapper
        $null = & pwsh -NoProfile -File $path 2>&1
        [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Calls    = if (Test-Path -LiteralPath $calls) { (Get-Content -LiteralPath $calls) -join ',' } else { '' }
        }
    }
}

Describe 'tools/workflow-check.ps1' {
    It 'pins the zizmor image by digest' {
        Get-Content -Raw $script:file | Should -Match 'zizmor:v?[0-9.]+@sha256:[0-9a-f]{64}'
    }
    It 'passes when both tools are clean' {
        $run = Invoke-Check -Actionlint 0 -Zizmor 0
        $run.Calls | Should -Be 'actionlint,zizmor'
        $run.ExitCode | Should -Be 0
    }
    It 'fails when only zizmor finds something' {
        $run = Invoke-Check -Actionlint 0 -Zizmor 14
        $run.Calls | Should -Be 'actionlint,zizmor'
        $run.ExitCode | Should -Be 1
    }
    It 'fails when only actionlint fails, and zizmor still runs' {
        $run = Invoke-Check -Actionlint 1 -Zizmor 0
        $run.Calls | Should -Be 'actionlint,zizmor'
        $run.ExitCode | Should -Be 1
    }
    It 'fails when docker could not run zizmor' {
        $run = Invoke-Check -Actionlint 0 -Zizmor 125
        $run.Calls | Should -Be 'actionlint,zizmor'
        $run.ExitCode | Should -Be 1
    }
}

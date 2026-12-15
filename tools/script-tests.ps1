#Requires -Version 7.2
<#
.SYNOPSIS
    Runs the Pester tests of the deploy scripts (tests/deploy).
.DESCRIPTION
    Fails (exit code 1, and on GitHub an error annotation) when a test fails, when a test file does not load, and
    when no test ran at all: "nothing checked" is never green. The CI job `script-tests` runs this same script.
.PARAMETER Path
    The folder with the *.Tests.ps1 files. Default: tests/deploy of the repository.
.EXAMPLE
    ./tools/script-tests.ps1
#>
[CmdletBinding()]
param(
    [string] $Path = (Join-Path $PSScriptRoot '../tests/deploy')
)

$ErrorActionPreference = 'Stop'
$inActions = $env:GITHUB_ACTIONS -eq 'true'

function Stop-Checks([string] $Message) {
    if ($inActions) { Write-Host "::error title=Script tests::$Message" }
    throw $Message
}

Import-Module Pester -MinimumVersion 5.5 -ErrorAction Stop

$config = New-PesterConfiguration
$config.Run.Path = $Path
$config.Run.PassThru = $true
$config.Output.Verbosity = 'Normal'

try {
    $result = Invoke-Pester -Configuration $config
}
catch {
    Stop-Checks "Pester could not run the tests in '$Path': $($_.Exception.Message)"
}

if ($null -eq $result -or $result.TotalCount -eq 0) { Stop-Checks "No test ran in '$Path'." }
if ($result.FailedContainersCount -gt 0) { Stop-Checks "$($result.FailedContainersCount) test file(s) did not load." }
if ($result.FailedBlocksCount -gt 0) { Stop-Checks "$($result.FailedBlocksCount) test block(s) failed outside a test." }
if ($result.FailedCount -gt 0) { Stop-Checks "$($result.FailedCount) test(s) failed." }

Write-Host "Script tests passed: $($result.PassedCount), skipped: $($result.SkippedCount)."

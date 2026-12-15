#Requires -Version 7.2
<#
.SYNOPSIS
    Runs the .NET tests with code coverage and makes a coverage report (ReportGenerator).
.DESCRIPTION
    `dotnet test` with the coverlet collector, then a Markdown summary and an HTML report under <OutputDir>/report.
    On GitHub the summary is appended to the job summary. Exit code 1 (a throw) when the tests fail or the report
    cannot be made: a red test run never becomes green here. Migrations are left out of the numbers (generated code).
    There is no coverage threshold. The CI job `build-test` runs this same script after the build.
.PARAMETER NoBuild
    Do not build before testing (CI builds in an earlier step).
.PARAMETER OutputDir
    Where the results and the report go. Default: artifacts/coverage of the repository (git-ignored).
.EXAMPLE
    ./tools/coverage.ps1
    Start-Process artifacts/coverage/report/index.html
#>
[CmdletBinding()]
param(
    [switch] $NoBuild,
    [string] $OutputDir = (Join-Path $PSScriptRoot '../artifacts/coverage')
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$inActions = $env:GITHUB_ACTIONS -eq 'true'
$repoRoot = Join-Path $PSScriptRoot '..'

function Stop-Coverage([string] $Message) {
    if ($inActions) { Write-Host "::error title=Coverage::$Message" }
    throw $Message
}

$results = Join-Path $OutputDir 'results'
$report = Join-Path $OutputDir 'report'

# Old results would be merged into the new report.
Remove-Item -LiteralPath $results, $report -Recurse -Force -ErrorAction Ignore

$testArgs = @('test', (Join-Path $repoRoot 'EphemeralEnvs.slnx'), '-c', 'Release', '--collect:XPlat Code Coverage', '--results-directory', $results)
if ($NoBuild) { $testArgs += '--no-build' }
& dotnet @testArgs
if ($LASTEXITCODE -ne 0) { Stop-Coverage "dotnet test failed (exit code $LASTEXITCODE)." }

Push-Location $repoRoot
try {
    & dotnet tool restore
    if ($LASTEXITCODE -ne 0) { Stop-Coverage "dotnet tool restore failed (exit code $LASTEXITCODE)." }
}
finally { Pop-Location }

& dotnet reportgenerator "-reports:$results/**/coverage.cobertura.xml" "-targetdir:$report" '-reporttypes:MarkdownSummaryGithub;Html' '-filefilters:-**/Migrations/*'
if ($LASTEXITCODE -ne 0) { Stop-Coverage "ReportGenerator failed (exit code $LASTEXITCODE)." }

$summary = Join-Path $report 'SummaryGithub.md'
if (-not (Test-Path -LiteralPath $summary)) { Stop-Coverage 'ReportGenerator wrote no summary.' }
if ($env:GITHUB_STEP_SUMMARY) { Get-Content -LiteralPath $summary -Raw | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY }
Write-Host "Coverage report: $report"

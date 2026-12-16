#Requires -Version 7.2
<#
.SYNOPSIS
    Analyses the PowerShell scripts of the repository with PSScriptAnalyzer.
.DESCRIPTION
    Fails (exit code 1, and on GitHub an annotation per finding) on any Warning or Error, when no script was found, and
    when the PSScriptAnalyzer module is missing: "nothing checked" is never green. The rules are in
    tools/PSScriptAnalyzerSettings.psd1. The CI job `script-analysis` runs this same script.
    Needs the module: Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0 -Scope CurrentUser
.PARAMETER Path
    Folders (or files) to analyse. Default: deploy, tools and tests/deploy of the repository.
.PARAMETER Settings
    The settings file with the list of excluded rules. Default: tools/PSScriptAnalyzerSettings.psd1.
.EXAMPLE
    ./tools/script-analysis.ps1
#>
[CmdletBinding()]
param(
    [string[]] $Path = @('deploy', 'tools', 'tests/deploy' | ForEach-Object { Join-Path $PSScriptRoot "../$_" }),
    [string] $Settings = (Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1')
)

$ErrorActionPreference = 'Stop'
$inActions = $env:GITHUB_ACTIONS -eq 'true'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$testsRoot = Join-Path $repoRoot 'tests'

function Stop-Analysis([string] $Message) {
    if ($inActions) { Write-Host "::error title=Script analysis::$Message" }
    throw $Message
}

Import-Module PSScriptAnalyzer -MinimumVersion 1.25.0 -ErrorAction Stop

$excluded = @((Import-PowerShellDataFile -LiteralPath $Settings).ExcludeRules)
# Pester mocks do not see the test's $script: scope, so Coverage.Tests.ps1 shares state through a global variable.
$testOnlyExcluded = @('PSAvoidGlobalVars')

$findings = [System.Collections.Generic.List[object]]::new()
$analysed = 0
foreach ($item in $Path) {
    $resolved = (Resolve-Path -LiteralPath $item -ErrorAction Stop).Path
    $files = @(Get-ChildItem -LiteralPath $resolved -Recurse -File -Include '*.ps1', '*.psm1')
    $analysed += $files.Count
    if ($files.Count -eq 0) { continue }
    $rules = if ($resolved.StartsWith($testsRoot, [StringComparison]::OrdinalIgnoreCase)) { $excluded + $testOnlyExcluded } else { $excluded }
    foreach ($file in $files) {
        foreach ($finding in Invoke-ScriptAnalyzer -Path $file.FullName -ExcludeRule $rules -Severity ParseError, Warning, Error) {
            $findings.Add($finding)
        }
    }
}

if ($analysed -eq 0) { Stop-Analysis "No PowerShell script found in: $($Path -join ', ')." }

foreach ($finding in $findings) {
    $relative = [IO.Path]::GetRelativePath($repoRoot, $finding.ScriptPath) -replace '\\', '/'
    Write-Host "$($finding.RuleName) ${relative}:$($finding.Line) $($finding.Message)"
    if ($inActions) {
        $level = if ($finding.Severity -eq 'Error') { 'error' } else { 'warning' }
        Write-Host "::$level file=$relative,line=$($finding.Line),title=$($finding.RuleName)::$($finding.Message)"
    }
}

if ($findings.Count -gt 0) { Stop-Analysis "$($findings.Count) finding(s) in $analysed script(s)." }
Write-Host "Script analysis passed: $analysed script(s), no finding."

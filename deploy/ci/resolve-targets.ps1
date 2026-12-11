#Requires -Version 7.2
<#
.SYNOPSIS
    Which envs a preview workflow run acts on; writes `branch=`, `targets=` (space separated) and `flags=` (a JSON object
    env name -> its -Flags list) to GITHUB_OUTPUT.
.DESCRIPTION
    Checks the branch and the env input first (they come from outside). Default: one env, -Env or named after the
    branch (as deploy.ps1 does). -Existing: the envs the server already has for that branch (./deploy/list.ps1 -Server
    -Branch ... -Json), possibly none: a push to a branch nobody deployed creates nothing, and each env keeps the flags it
    has (its label ee.flags). Otherwise every target gets -Flags (empty = the defaults of the apps).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [AllowEmptyString()] [string] $Branch,
    [AllowEmptyString()] [string] $Env = '',
    [switch] $Existing,
    [AllowEmptyString()] [string] $Flags = ''
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Ci.psm1" -Force
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Deploy.psm1" -Force

Assert-SafeRefName -Value $Branch -Name 'branch'
Assert-SafeFlags $Flags
if ($Env) {
    Assert-SafeRefName -Value $Env -Name 'env'
    $targets = @(Get-EnvName -Env $Env)
}
elseif ($Existing) {
    # Not $existing: variables ignore case, so that is the [switch] $Existing and cannot hold the rows.
    $deployed = @(ConvertFrom-EnvListJson ((& "$PSScriptRoot/../list.ps1" -Server -Branch $Branch -Json) -join ''))
    $targets = @($deployed | ForEach-Object { $_.Env })
    foreach ($name in $targets) {
        if ($name -notmatch '^[a-z0-9][a-z0-9-]*\z') { throw "The server reported an env name that is not in normal form: '$name'." }
    }
}
else {
    $targets = @(Get-EnvName -Branch $Branch)
}

$flagsOf = [ordered]@{}
foreach ($name in $targets) {
    $flagsOf[$name] = if ($Existing) { @($deployed | Where-Object Env -eq $name)[0].Flags } else { $Flags }
}

Write-Host "Branch '$Branch': $(if ($targets.Count) { 'env ' + ($targets -join ', ') } else { 'no env' })"
if ($env:GITHUB_OUTPUT) {
    Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value @("branch=$Branch", "targets=$($targets -join ' ')", "flags=$(ConvertTo-Json $flagsOf -Compress)")
}

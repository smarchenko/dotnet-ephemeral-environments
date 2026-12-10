#Requires -Version 7.2
<#
.SYNOPSIS
    The envs on the server as a table in the summary of a run (the `list` action of the preview workflow).
.DESCRIPTION
    Reads `./deploy/list.ps1 -Server -Json` and appends the table to GITHUB_STEP_SUMMARY (and prints it). Changes nothing
    on the server. Reads the server settings from the environment (EE_SERVER_HOST, EE_DOMAIN, EE_REGISTRY, EE_BASIC_AUTH_*).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Ci.psm1" -Force

$json = (& "$PSScriptRoot/../list.ps1" -Server -Json) -join ''
$rows = @($json | ConvertFrom-Json)
$table = "### Environments on the server`n`n$(New-EnvTable $rows)`n"

if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $table }
Write-Host $table

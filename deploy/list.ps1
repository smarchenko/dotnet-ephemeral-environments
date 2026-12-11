#Requires -Version 7.2
<#
.SYNOPSIS
    Lists the deployed ephemeral environments.
.DESCRIPTION
    One row per env, read from its containers' labels: branch, commit (+dirty = uncommitted changes were deployed),
    deploy time (UTC), running/total api and web replicas, flag overrides (-Flags; empty = defaults), Web URL. Databases ee_* without an env are listed as
    "(database only)": remove them with ./deploy/destroy.ps1 -Env <env>.
    -Branch <name> shows only the envs deployed from that branch (exact name); with -Names only their names, one per line
    and nothing when there are none (for scripts). -Json: the same envs as one JSON array (`[]` when none).
.EXAMPLE
    ./deploy/list.ps1
#>
[CmdletBinding()]
param(
    # Only the envs deployed from this branch.
    [string] $Branch,

    # Print only the env names (one per line), no table.
    [switch] $Names,

    # Print the envs as one JSON array (Env, Branch, Commit, DeployedAt, Flags, Url), no table (for scripts).
    [switch] $Json,

    # Act on the Hetzner server instead of the local engine (settings: .ee/server.env, docs/server.md).
    [switch] $Server
)

$ErrorActionPreference = 'Stop'
if ($Names -and $Json) { throw 'Use -Names or -Json, not both.' }
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force

# Read here: inside the block below $PSBoundParameters is not this script's.
$filterByBranch = $PSBoundParameters.ContainsKey('Branch')

Use-DockerEnv -Server:$Server {
    $envs = @(Get-DeployedEnvs)
    if ($filterByBranch) {
        $wanted = @(Get-EnvsOfBranch -Rows $envs -Branch $Branch)
        $envs = @($envs | Where-Object { $_.Env -in $wanted -and -not $_.Orphan })
    }
    if ($Names) {
        $envs | ForEach-Object { $_.Env }
        return
    }
    if ($Json) {
        # -InputObject, not a pipe: an empty pipe prints nothing at all instead of [].
        $rows = @($envs | Where-Object { -not $_.Orphan } | Select-Object Env, Branch, Commit, DeployedAt, Flags, Url)
        ConvertTo-Json -InputObject $rows -Compress
        return
    }
    if ($envs.Count -eq 0) {
        Write-Host 'No environments. Deploy one: ./deploy/deploy.ps1'
        return
    }
    # Explicit width: when the output is redirected, the default width would cut the URLs.
    $envs | Format-Table Env, Branch, Commit, DeployedAt, Api, Web, Flags, Url -AutoSize | Out-String -Width 400 | Write-Host
}

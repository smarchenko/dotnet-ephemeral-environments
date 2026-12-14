#Requires -Version 7.2
<#
.SYNOPSIS
    Removes an ephemeral environment completely.
.DESCRIPTION
    Containers, network and volumes of ee-<env> -> database and role ee_<env> -> worktree .ee/worktrees/<env> ->
    images ee/*:wt-<env>. Every step tolerates "already gone", so a half-deployed env can be destroyed and running it
    twice is fine. Images ee/*:<sha12> stay (other envs may use the same commit): remove unused ones with ./deploy/prune-images.ps1.
    -Branch <name> removes every env deployed from that branch (exact name; none = nothing to do): what closing a pull
    request runs.
.EXAMPLE
    ./deploy/destroy.ps1 -Env demo-x
.EXAMPLE
    ./deploy/destroy.ps1 -Branch feature/x
#>
[CmdletBinding(DefaultParameterSetName = 'Env')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Env')]
    [string] $Env,

    # Every env deployed from this branch (instead of -Env).
    [Parameter(Mandatory, ParameterSetName = 'Branch')]
    [AllowEmptyString()]
    [string] $Branch,

    # With -Env, for CI: the branch that asks. An env deployed from another branch is destroyed only with -Force.
    [Parameter(ParameterSetName = 'Env')]
    [string] $AsBranch,

    # With -Env, for the nightly cleanup: the deploy time it decided about. An env deployed since then stays.
    [Parameter(ParameterSetName = 'Env')]
    [string] $IfDeployedAt,

    # Required for a production env (prod, production).
    [switch] $Force,

    # Act on the Hetzner server instead of the local engine (settings: .ee/server.env, docs/server.md).
    [switch] $Server
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force

$destroyArgs = if ($PSCmdlet.ParameterSetName -eq 'Branch') { @{ Branch = $Branch } } else { @{ Env = $Env; AsBranch = $AsBranch; IfDeployedAt = $IfDeployedAt } }
Use-DockerEnv -Server:$Server { Invoke-EnvDestroy @destroyArgs -Force:$Force }

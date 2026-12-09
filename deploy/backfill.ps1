<#
.SYNOPSIS
    Runs the pending backfills of a deployed env on their own, with progress.
.DESCRIPTION
    A backfill fills a new column of old rows (stage 4a). deploy.ps1 runs the pending ones at its end, which is fine for
    small tables; for a big one deploy with -SkipBackfill and run this next to ./deploy/load.ps1 to see what it does to
    the traffic. Prints the rows done of the total and the speed after every batch. Safe to stop (Ctrl+C) and to run
    again: it starts over and skips what is done.
    -BatchSize     rows per batch (default: the tool's, 5000)
    -BatchDelayMs  pause after every batch, to leave room for the traffic (default 0)
    -Name          only this backfill (default: all pending, in name order)
.EXAMPLE
    ./deploy/backfill.ps1 -Env prod
.EXAMPLE
    ./deploy/backfill.ps1 -Env prod -BatchSize 1000 -BatchDelayMs 200
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $Env,

    [string] $Name,

    [int] $BatchSize = 0,

    [int] $BatchDelayMs = 0,

    # Act on the Hetzner server instead of the local engine (settings: .ee/server.env, docs/server.md).
    [switch] $Server
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force

Use-DockerEnv -Server:$Server { Invoke-EnvBackfillRun -Env $Env -Name $Name -BatchSize $BatchSize -BatchDelayMs $BatchDelayMs }

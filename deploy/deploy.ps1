#Requires -Version 7.2
<#
.SYNOPSIS
    Deploys code as an ephemeral environment: http://<env>.localhost:8080.
.DESCRIPTION
    (no switch)    the current branch as it is on disk, uncommitted changes included. Nothing uncommitted ->
                   images ee/{api,web,migrator}:<sha12> (built once per commit, reused); otherwise ee/*:wt-<env>,
                   always rebuilt, and the env is labelled <sha>+dirty.
    -Committed     the current branch's HEAD commit only, checked out into .ee/worktrees/<env> (what CI deploys).
    -Branch <b>    another branch's commit (local, else <remote>/<b>; no fetch), in .ee/worktrees/<env>;
                   your checkout is not touched.
    Env name: -Env, else the branch name normalized (feature/Add-X -> feature-add-x). One env = one branch:
    deploying another branch onto a taken name is refused unless -Force.
    Steps: images -> platform (Traefik + Postgres) -> database ee_<env> -> migrate -> seed (database password: the running
    api's, a new one only when nothing runs) -> api + web -> wait for /health/ready and / through Traefik. A failing migrate/seed leaves the running version up.
    A production env (prod, production) is never seeded.
    -SkipBackfill       do not run the pending backfills at the end (./deploy/backfill.ps1 runs them later, with a
                   batch size and a pause between batches of your choice).
    -PauseAfterMigrate  stop after migrate (and seed) and wait for Enter: the previous version is then serving on
                   the new schema, which is what a rolling update does in real production.
    -Flags         feature flag overrides for this env (default: each app's appsettings.json). Name = on, Name=false
                   = off; Api:Name / Web:Name = only that app, else every app that declares it. Checked against the
                   deployed code before building; shown in list.ps1 (label ee.flags), kept by db-reset/db-update,
                   dropped by a re-deploy without -Flags.
    -Server        deploy to the Hetzner server instead (settings: .ee/server.env, see docs/server.md): https://<env>.preview.<domain>.
                   Always the committed code (as CI will). The images are built here (linux/amd64) and pushed to the
                   registry (EE_REGISTRY; `docker login ghcr.io` first; the packages must be public), the server pulls them.
                   The platform must already run there: ./deploy/platform.ps1 up -Server.
    See docs/environments.md.
.EXAMPLE
    ./deploy/deploy.ps1
.EXAMPLE
    ./deploy/deploy.ps1 -Server -Env demo
.EXAMPLE
    ./deploy/deploy.ps1 -Committed
.EXAMPLE
    ./deploy/deploy.ps1 -Branch feature-y
.EXAMPLE
    ./deploy/deploy.ps1 -WebReplicas 2 -NoSharedKeys    # the antiforgery experiment
.EXAMPLE
    ./deploy/deploy.ps1 -Env demo -Flags ProductStats,NewBadge    # both apps get ProductStats, the Web NewBadge
.EXAMPLE
    ./deploy/deploy.ps1 -Env demo -Flags Web:ProductStats         # Web on, API off: the panel says "not available"
#>
[CmdletBinding(DefaultParameterSetName = 'Current')]
param(
    # Only the committed code of the current branch (ignore local changes).
    [Parameter(ParameterSetName = 'Current')]
    [switch] $Committed,

    # Another branch (its committed code).
    [Parameter(Mandatory, ParameterSetName = 'Branch')]
    [string] $Branch,

    # Env name in normal form (lowercase, [a-z0-9-]); default: from the branch.
    [string] $Env,

    # Take over an env that runs another branch.
    [switch] $Force,

    # Build the images even if ee/*:<sha12> exist.
    [switch] $Rebuild,

    [ValidateRange(1, 10)] [int] $ApiReplicas = 1,
    [ValidateRange(1, 10)] [int] $WebReplicas = 1,

    # Do not share the Data Protection keys between web replicas (shows the antiforgery problem).
    [switch] $NoSharedKeys,

    # Feature flag overrides: Name, Name=true|false, Api:Name, Web:Name=false (see the description).
    [string[]] $Flags,

    [switch] $PauseAfterMigrate,

    [switch] $SkipBackfill,

    # Deploy to the Hetzner server (committed code only).
    [switch] $Server
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force

$deployArgs = @{} + $PSBoundParameters
$deployArgs.Remove('Server')
Use-DockerEnv -Server:$Server { Invoke-EnvDeploy @deployArgs }

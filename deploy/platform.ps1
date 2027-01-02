#Requires -Version 7.2
<#
.SYNOPSIS
    Starts or stops the platform shared by all ephemeral environments: Traefik, one PostgreSQL, the telemetry UI (Aspire Dashboard locally, Grafana on the server).
.DESCRIPTION
    up   - starts Traefik, Postgres and the dashboard if they are not running and waits until healthy (never recreates a running one).
    down - stops them; envs stay deployed but are unreachable until the next `up`.
           -RemoveData also drops the Postgres volume = the databases of ALL envs.
    -Server  the platform on the Hetzner server (settings: .ee/server.env, see deploy/server.env.example and
             docs/server.md): HTTPS with a wildcard certificate, a password for every env, dashboards only through an
             SSH tunnel. `up -Server` is the only command that creates it; `-Recreate` applies a changed setting or compose file
             (certificates and databases stay; Traefik is back in seconds).
    Ports: EE_PROXY_PORT (8080), EE_DASHBOARD_PORT (8090), EE_PLATFORM_DB_PORT (5442), EE_OTEL_DASHBOARD_PORT (18888),
    EE_OTLP_PORT (4317). On the server the telemetry UI is Grafana (docs/grafana.md), on EE_GRAFANA_PORT (13000) instead of the Aspire port.
    Postgres superuser password: EE_PG_ADMIN_PASSWORD (local default: postgres).
.EXAMPLE
    ./deploy/platform.ps1 up
.EXAMPLE
    ./deploy/platform.ps1 down -RemoveData
.EXAMPLE
    ./deploy/platform.ps1 up -Server
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('up', 'down')]
    [string] $Action,

    [switch] $RemoveData,

    # The platform on the server instead of the local one.
    [switch] $Server,

    # Recreate the running containers, to apply a changed setting or compose file.
    [switch] $Recreate
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force

Use-DockerEnv -Server:$Server -Platform {
    if ($Action -eq 'up') {
        Start-Platform -Provision -Recreate:$Recreate

        if ($Server) {
            $domain = $env:EE_DOMAIN
            $sshHost = $env:EE_SERVER_HOST
            Write-Host ''
            Write-Host "Platform is up on ${sshHost}:" -ForegroundColor Green
            Write-Host "  Envs       https://<env>.$domain   https://<env>-api.$domain   (user $env:EE_BASIC_AUTH_USER, the password from the settings)"
            Write-Host "  Certificate  the first one takes 1-3 minutes: ssh $sshHost docker logs ee-platform-traefik-1"
            $grafana = if ($env:EE_GRAFANA_PORT) { $env:EE_GRAFANA_PORT } else { '13000' }
            Write-Host '  Dashboards, only through an SSH tunnel (run it, leave it open, open the addresses on this machine):'
            Write-Host "    ssh -N -L 28090:127.0.0.1:8090 -L 23000:127.0.0.1:$grafana -L 25442:127.0.0.1:5442 $sshHost"
            Write-Host '    Traefik http://localhost:28090/dashboard/   Grafana http://localhost:23000   Postgres localhost:25442'
            return
        }

        $proxy = if ($env:EE_PROXY_PORT) { $env:EE_PROXY_PORT } else { '8080' }
        $dashboard = if ($env:EE_DASHBOARD_PORT) { $env:EE_DASHBOARD_PORT } else { '8090' }
        $db = if ($env:EE_PLATFORM_DB_PORT) { $env:EE_PLATFORM_DB_PORT } else { '5442' }
        $telemetry = if ($env:EE_OTEL_DASHBOARD_PORT) { $env:EE_OTEL_DASHBOARD_PORT } else { '18888' }
        $otlp = if ($env:EE_OTLP_PORT) { $env:EE_OTLP_PORT } else { '4317' }
        Write-Host ''
        Write-Host 'Platform is up:' -ForegroundColor Green
        Write-Host "  Envs       http://<env>.localhost:$proxy   http://<env>-api.localhost:$proxy"
        Write-Host "  Dashboard  http://localhost:$dashboard/dashboard/"
        Write-Host "  Postgres   localhost:$db (superuser postgres; per env: ./deploy/db-connect.ps1 -Env <env>)"
        Write-Host "  Telemetry  http://localhost:$telemetry   (OTLP from the IDE: http://localhost:$otlp)"
        return
    }

    $downArgs = @('down')
    if ($RemoveData) { $downArgs += '--volumes' }
    Invoke-Native 'Stop platform' { Invoke-PlatformCompose @downArgs }
    Write-Host ($(if ($RemoveData) { 'Platform removed, ALL env databases dropped.' } else { 'Platform stopped, databases kept.' })) -ForegroundColor Green
}

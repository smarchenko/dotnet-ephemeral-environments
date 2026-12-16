# Server mode of the deploy scripts (-Server): the settings of the Hetzner server, and which Docker engine a step runs on.
# Imported by EphemeralEnvs.Deploy.psm1. How it is used: docs/server.md and docs/environments.md.

$ErrorActionPreference = 'Stop'

# htpasswd of the Apache image makes the bcrypt hash Traefik wants (user:hash). Not a secret; pinned by digest.
$script:HtpasswdImage = 'httpd:2.4-alpine@sha256:1552368e778f980c8efecc72dbe224ce3bdb6d79fa15c622bfd1f19ee0912cbc'

$script:DeploySettings = @('EE_SERVER_HOST', 'EE_DOMAIN', 'EE_REGISTRY', 'EE_BASIC_AUTH_USER', 'EE_BASIC_AUTH_PASSWORD')
$script:PlatformSettings = @('EE_PG_ADMIN_PASSWORD', 'EE_DNS_TOKEN', 'EE_ACME_EMAIL')

function Read-ServerSettings {
    <#
    .SYNOPSIS
        Reads a KEY=VALUE file (deploy/server.env.example). Lines starting with # and blank lines are skipped; the value
        is everything after the first '=', as written, so a password may contain $, # or spaces.
    #>
    [OutputType([hashtable])]
    param([Parameter(Mandatory)] [string] $Path)

    $settings = @{}
    foreach ($line in Get-Content -LiteralPath $Path -Encoding utf8) {
        if ($line -match '^\s*(#|$)') { continue }
        $name, $value = $line -split '=', 2
        if ($null -eq $value) { throw "${Path}: '$line' is not KEY=VALUE." }
        $settings[$name.Trim()] = $value.TrimEnd("`r")
    }
    $settings
}

function Resolve-ServerSettings {
    <#
    .SYNOPSIS
        The settings of a server run: a non-empty environment variable wins over the file. Throws once, naming every
        missing setting. -Platform needs three more (the platform's secrets) and adds the certificate authority settings.
    #>
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [hashtable] $File,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [hashtable] $Environment,
        [switch] $Platform
    )

    $names = @($script:DeploySettings) + $(if ($Platform) { $script:PlatformSettings })
    $resolved = @{}
    $missing = @()
    foreach ($name in $names + 'EE_ACME_STAGING') {
        $value = if ($Environment[$name]) { $Environment[$name] } else { $File[$name] }
        if ($value) { $resolved[$name] = "$value" } elseif ($name -ne 'EE_ACME_STAGING') { $missing += $name }
    }
    if ($missing) {
        throw "Missing server settings: $($missing -join ', '). Put them in .ee/server.env (see deploy/server.env.example) or set them as environment variables."
    }

    if ($Platform) {
        $staging = "$($resolved['EE_ACME_STAGING'])" -eq 'true'
        # Staging certificates are not trusted by browsers, so they live in a file of their own: switching to production
        # then asks for new ones instead of reusing the untrusted ones.
        $resolved['EE_ACME_CA'] = if ($staging) { 'https://acme-staging-v02.api.letsencrypt.org/directory' } else { 'https://acme-v02.api.letsencrypt.org/directory' }
        $resolved['EE_ACME_FILE'] = if ($staging) { 'acme-staging.json' } else { 'acme-production.json' }
    }
    $resolved
}

function Test-ServerTarget {
    <# .SYNOPSIS $true while a script runs with -Server (set by Use-DockerEnv). #>
    [OutputType([bool])]
    param()
    $env:EE_TARGET -eq 'server'
}

function Test-DockerContext([string] $Name) {
    docker context inspect $Name *> $null
    $LASTEXITCODE -eq 0
}

function Invoke-LocalEngine {
    <#
    .SYNOPSIS
        Runs a block against the local Docker engine although a server is the target: DOCKER_HOST is removed, and
        DOCKER_CONTEXT is desktop-linux where that context exists (a CI runner has none). Builds and pushes use this:
        the server only pulls. Puts both variables back afterwards.
    #>
    param([Parameter(Mandatory, Position = 0)] [scriptblock] $ScriptBlock)

    $savedHost = $env:DOCKER_HOST
    $savedContext = $env:DOCKER_CONTEXT
    try {
        Remove-Item env:DOCKER_HOST -ErrorAction SilentlyContinue
        if (Test-DockerContext 'desktop-linux') { $env:DOCKER_CONTEXT = 'desktop-linux' } else { Remove-Item env:DOCKER_CONTEXT -ErrorAction SilentlyContinue }
        & $ScriptBlock
    }
    finally {
        [Environment]::SetEnvironmentVariable('DOCKER_HOST', $savedHost)
        [Environment]::SetEnvironmentVariable('DOCKER_CONTEXT', $savedContext)
    }
}

function New-BasicAuthUsers {
    <#
    .SYNOPSIS
        'user:<bcrypt hash>' for Traefik's basicAuth, made by htpasswd in a container of the current engine. The
        password reaches the container as an environment variable, never as an argument, and is not stored anywhere.
    #>
    [OutputType([string])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'Password', Justification = 'a generated per-env secret that comes from the environment or the saved state, never typed; a SecureString would only be turned back into text for docker and psql')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingUsernameAndPasswordParams', '', Justification = 'a generated per-env secret that comes from the environment or the saved state, never typed; a SecureString would only be turned back into text for docker and psql')]
    param(
        [Parameter(Mandatory)] [string] $User,
        [Parameter(Mandatory)] [string] $Password
    )

    $env:EE_HT_USER = $User
    $env:EE_HT_PASSWORD = $Password
    try {
        $output = docker run --rm --env EE_HT_USER --env EE_HT_PASSWORD $script:HtpasswdImage `
            sh -c 'printf %s "$EE_HT_PASSWORD" | htpasswd -niB -C 12 "$EE_HT_USER"' 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        Remove-Item env:EE_HT_USER, env:EE_HT_PASSWORD -ErrorAction SilentlyContinue
    }
    $line = "$($output | Where-Object { "$_".Trim() } | Select-Object -Last 1)".Trim()
    if ($code -ne 0 -or $line -notmatch '^[^:]+:\$2[aby]\$') { throw "htpasswd failed (exit code $code): $($output -join ' ')" }
    $line
}

function Get-ImageRef {
    <# .SYNOPSIS Image name of an env: ee/<image>:<tag> locally, <EE_REGISTRY>/<image>:<tag> on a server. #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Image,
        [Parameter(Mandatory)] [string] $Tag
    )
    if (Test-ServerTarget) { "$env:EE_REGISTRY/${Image}:$Tag" } else { "ee/${Image}:$Tag" }
}

function Get-EnvUrls {
    <#
    .SYNOPSIS
        Addresses of an env: @{ Web; Api; BrowserApi }. BrowserApi is what the Web page's script calls: on a server the
        Web's own host under /_api (so the browser sends the password it already typed), locally the API host.
    #>
    param([Parameter(Mandatory)] [string] $EnvName)

    $domain = if ($env:EE_DOMAIN) { $env:EE_DOMAIN } else { 'localhost' }
    if (Test-ServerTarget) {
        return @{ Web = "https://$EnvName.$domain"; Api = "https://$EnvName-api.$domain"; BrowserApi = "https://$EnvName.$domain/_api" }
    }
    $port = if ($env:EE_PROXY_PORT) { $env:EE_PROXY_PORT } else { '8080' }
    $api = "http://$EnvName-api.${domain}:$port"
    @{ Web = "http://$EnvName.${domain}:$port"; Api = $api; BrowserApi = $api }
}

function Get-EnvProbe {
    <#
    .SYNOPSIS
        Arguments for Wait-HttpOk (splat it) that wait for a service of an env the way a browser would reach it: locally
        the Traefik port with a Host header, on a server the public https URL with the Basic header (the first
        certificate request can take minutes; the certificate is not checked only while Let's Encrypt staging is on).
    #>
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)] [string] $EnvName,
        [Parameter(Mandatory)] [ValidateSet('api', 'web')] [string] $Service
    )

    $domain = if ($env:EE_DOMAIN) { $env:EE_DOMAIN } else { 'localhost' }
    $hostName = if ($Service -eq 'api') { "$EnvName-api.$domain" } else { "$EnvName.$domain" }
    $path = if ($Service -eq 'api') { '/health/ready' } else { '/' }
    if (Test-ServerTarget) {
        $login = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$($env:EE_BASIC_AUTH_USER):$($env:EE_BASIC_AUTH_PASSWORD)"))
        return @{
            Url = "https://$hostName$path"; HostName = $hostName; Headers = @{ Authorization = "Basic $login" }
            TimeoutSeconds = 180; SkipCertificateCheck = ($env:EE_ACME_STAGING -eq 'true')
        }
    }
    $port = if ($env:EE_PROXY_PORT) { $env:EE_PROXY_PORT } else { '8080' }
    @{ Url = "http://localhost:$port$path"; HostName = $hostName; Headers = @{}; TimeoutSeconds = 60; SkipCertificateCheck = $false }
}

Export-ModuleMember -Function Read-ServerSettings, Resolve-ServerSettings, Test-ServerTarget, Test-DockerContext,
Invoke-LocalEngine, New-BasicAuthUsers, Get-ImageRef, Get-EnvUrls, Get-EnvProbe

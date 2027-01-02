#Requires -Version 7.2

# Shared helpers of the multi-env scripts in deploy/ (deploy, destroy, list, platform, db-*).
# Import: Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force
# Keep this file ASCII-only: Windows PowerShell reads BOM-less files as cp1252.

$ErrorActionPreference = 'Stop'

# Server mode (-Server): settings, URLs, which engine a step runs on.
Import-Module "$PSScriptRoot/EphemeralEnvs.Server.psm1" -Force -Global

$script:MaxEnvNameLength = 30
$script:ShortHashLength = 4
# Branch type prefixes dropped from env names: they are shared by most branches and only make URLs longer.
$script:BranchTypePrefixes = @('feature', 'bugfix', 'hotfix', 'fix', 'story', 'chore')
$script:ReservedEnvNames = @('platform')
$script:PlatformProject = 'ee-platform'

# ---------------------------------------------------------------------------------------------------------------
# Names (pure)
# ---------------------------------------------------------------------------------------------------------------

# Drops a leading branch type prefix (feature/, bugfix/, ...). Lowercase; every run outside [a-z0-9] -> '-';
# trim '-'. Longer than 30 -> cut to 25 chars at a word boundary (a single long word is cut hard) + '-' + first
# 4 hex of SHA-1 of the full sanitized name, so different long branches stay apart.
function ConvertTo-NormalEnvName([string] $Value) {
    $prefixes = $script:BranchTypePrefixes -join '|'
    $withoutType = $Value -replace "(?i)^($prefixes)/", ''
    $sanitized = ($withoutType.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if ($sanitized.Length -le $script:MaxEnvNameLength) { return $sanitized }

    $hash = [System.Security.Cryptography.SHA1]::HashData([System.Text.Encoding]::UTF8.GetBytes($sanitized))
    $suffix = [Convert]::ToHexString($hash).Substring(0, $script:ShortHashLength).ToLowerInvariant()
    $headLength = $script:MaxEnvNameLength - $script:ShortHashLength - 1
    $head = $sanitized.Substring(0, $headLength)
    $wordCut = $sanitized[$headLength] -ne '-' -and $head.Contains('-')
    if ($wordCut) { $head = $head.Substring(0, $head.LastIndexOf('-')) }
    "$($head.TrimEnd('-'))-$suffix"
}

function Get-EnvName {
    <#
    .SYNOPSIS
        The environment name: normalized from -Branch, or an explicit -Env that must already be in normal form.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Branch')]
    [OutputType([string])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Branch')] [string] $Branch,
        [Parameter(Mandatory, ParameterSetName = 'Env')] [string] $Env
    )

    $given = if ($PSCmdlet.ParameterSetName -eq 'Env') { $Env } else { $Branch }
    $name = ConvertTo-NormalEnvName $given

    if (-not $name) { throw "Env name from '$given' is empty; pass -Env <name>." }
    if ($name -in $script:ReservedEnvNames) { throw "Env name '$name' is reserved; pass another -Env <name>." }
    # Env x publishes its API at x-api.<domain>; an env named x-api would publish its Web at the same host.
    if ($name.EndsWith('-api')) {
        $base = $name.Substring(0, $name.Length - 4)
        throw "Env name '$name' ends with '-api': its Web host would be the API host of env '$base'. Pass another -Env <name>."
    }
    if ($PSCmdlet.ParameterSetName -eq 'Env' -and $name -cne $Env) {
        throw "Env name '$Env' is not valid; use '$name'."
    }
    $name
}

function ConvertTo-DbName {
    <# .SYNOPSIS Database and role name of an env: ee_<env> with '-' -> '_'. #>
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $EnvName)
    'ee_' + ($EnvName -replace '-', '_')
}

function New-DbPassword {
    <# .SYNOPSIS A random password: 32 lowercase hex chars (128 bits). #>
    [OutputType([string])]
    param()
    [Convert]::ToHexString([System.Security.Cryptography.RandomNumberGenerator]::GetBytes(16)).ToLowerInvariant()
}

# ---------------------------------------------------------------------------------------------------------------
# Feature flags (-Flags). Overrides: [ordered]@{ Api = [ordered]@{ <Name> = <bool> }; Web = ... }. They reach the
# apps as FeatureManagement__<Name> in .ee/envs/<env>/{api,web}.flags.env and are recorded in label ee.flags.
# ---------------------------------------------------------------------------------------------------------------

$script:FlagServices = @('Api', 'Web')

function New-FlagOverrides {
    $overrides = [ordered]@{}
    foreach ($service in $script:FlagServices) { $overrides[$service] = [ordered]@{} }
    $overrides
}

function Get-CodeFileText {
    <#
    .SYNOPSIS
        Text of a file of the deployed code, $null when it does not exist: from a checkout (-CodeRoot) or straight
        from a commit (-Commit, git show), so a worktree deploy can check the code before the worktree moves.
    #>
    [CmdletBinding(DefaultParameterSetName = 'CodeRoot')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'CodeRoot')] [string] $CodeRoot,
        [Parameter(Mandatory, ParameterSetName = 'Commit')] [string] $Commit,
        [Parameter(Mandatory)] [string] $Path
    )
    if ($PSCmdlet.ParameterSetName -eq 'Commit') {
        $lines = git -C (Get-RepoRoot) show "${Commit}:$Path" 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return ($lines -join "`n")
    }
    $file = Join-Path $CodeRoot $Path
    if (Test-Path $file) { Get-Content -Raw $file } else { $null }
}

function Get-DeclaredFlags {
    <#
    .SYNOPSIS
        The flags each app declares: keys of the FeatureManagement section of src/EphemeralEnvs.<App>/appsettings.json
        in the deployed code (a checkout, -CodeRoot, or a commit, -Commit). A missing file or section declares none.
    #>
    [CmdletBinding(DefaultParameterSetName = 'CodeRoot')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'CodeRoot')] [string] $CodeRoot,
        [Parameter(Mandatory, ParameterSetName = 'Commit')] [string] $Commit
    )
    $declared = @{}
    foreach ($service in $script:FlagServices) {
        $text = Get-CodeFileText @PSBoundParameters -Path "src/EphemeralEnvs.$service/appsettings.json"
        $section = if ($text) { ($text | ConvertFrom-Json -AsHashtable)['FeatureManagement'] }
        $declared[$service] = [string[]] @(if ($section) { $section.Keys })
    }
    $declared
}

function ConvertTo-FlagOverrides {
    <#
    .SYNOPSIS
        Parses -Flags: 'Name' (= true), 'Name=true|false', optionally prefixed 'Api:' or 'Web:'. Without a prefix the
        flag goes to every service that declares it. Names and prefixes are case-insensitive; the declared casing is
        written. Items may also be comma-separated inside one string. Throws on anything it cannot place.
    #>
    param(
        [AllowEmptyCollection()] [string[]] $Flags = @(),
        [Parameter(Mandatory)] [hashtable] $Declared
    )

    $overrides = New-FlagOverrides
    $items = @($Flags | ForEach-Object { "$_" -split ',' } | ForEach-Object Trim | Where-Object { $_ })
    foreach ($item in $items) {
        if ($item -notmatch '^(?:(?<prefix>[^:=]+):)?(?<name>[^:=]+)(?:=(?<value>.*))?$') {
            throw "Flag '$item' is not valid; use Name, Name=true|false, Api:Name or Web:Name=false."
        }
        $name = $Matches.name.Trim()
        $value = $true
        if ($Matches.ContainsKey('value')) {
            $text = $Matches.value.Trim()
            if ($text -notin 'true', 'false') { throw "Flag '$item': the value must be true or false." }
            $value = $text -eq 'true'
        }

        if ($Matches.ContainsKey('prefix')) {
            $service = $script:FlagServices | Where-Object { $_ -eq $Matches.prefix.Trim() }
            if (-not $service) { throw "Flag '$item': unknown prefix '$($Matches.prefix)'; use Api: or Web:." }
            if (-not ($Declared[$service] -contains $name)) {
                throw "Flag '$item': $service does not declare '$name'. Declared by ${service}: $(@($Declared[$service]) -join ', ')."
            }
            $targets = @($service)
        }
        else {
            $targets = @($script:FlagServices | Where-Object { $Declared[$_] -contains $name })
            if ($targets.Count -eq 0) {
                $list = ($script:FlagServices | ForEach-Object { "${_}: $(@($Declared[$_]) -join ', ')" }) -join '; '
                throw "Unknown flag '$item'. Declared: $list."
            }
        }

        foreach ($service in $targets) {
            # -contains is case-insensitive; keep the casing the app declares.
            $declaredName = @($Declared[$service] | Where-Object { $_ -eq $name })[0]
            if ($overrides[$service].Contains($declaredName)) { throw "Flag '$declaredName' is set twice for $service ('$item')." }
            $overrides[$service][$declaredName] = $value
        }
    }
    $overrides
}

function ConvertTo-FlagsLabel {
    <# .SYNOPSIS Label ee.flags: 'Api:Name=true;Web:Name=false', sorted by service, then name; '' when none. #>
    [OutputType([string])]
    param([Parameter(Mandatory)] [System.Collections.IDictionary] $Overrides)

    $parts = foreach ($service in $script:FlagServices) {
        foreach ($name in @($Overrides[$service].Keys | Sort-Object -Culture '')) {
            "${service}:$name=$("$($Overrides[$service][$name])".ToLowerInvariant())"
        }
    }
    @($parts) -join ';'
}

function ConvertFrom-FlagsLabel {
    <# .SYNOPSIS Overrides from label ee.flags (the inverse of ConvertTo-FlagsLabel); ''/$null -> none. #>
    param([AllowEmptyString()] [AllowNull()] [string] $Label)

    $overrides = New-FlagOverrides
    foreach ($part in @("$Label" -split ';' | Where-Object { $_ })) {
        if ($part -notmatch '^(?<service>[^:]+):(?<name>[^=]+)=(?<value>true|false)$' -or $Matches.service -notin $script:FlagServices) {
            throw "Label ee.flags part '$part' is not valid (expected Api:Name=true|false)."
        }
        $overrides[$Matches.service][$Matches.name] = $Matches.value -eq 'true'
    }
    $overrides
}

function Get-FlagsEnvFileContent {
    <# .SYNOPSIS env_file lines FeatureManagement__<Name>=true|false of one service, sorted; '' when none. #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Overrides,
        [Parameter(Mandatory)] [ValidateSet('Api', 'Web')] [string] $Service
    )
    $flags = $Overrides[$Service]
    @($flags.Keys | Sort-Object -Culture '' | ForEach-Object { "FeatureManagement__$_=$("$($flags[$_])".ToLowerInvariant())" }) -join "`n"
}

# ---------------------------------------------------------------------------------------------------------------
# Repo, git
# ---------------------------------------------------------------------------------------------------------------

function Get-RepoRoot {
    [OutputType([string])]
    param()
    (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
}

# Full SHA of a ref, or $null if it does not exist.
function Get-RefCommit([string] $Ref) {
    $sha = git -C (Get-RepoRoot) rev-parse --verify --quiet "$Ref^{commit}" 2>$null
    if ($LASTEXITCODE -eq 0 -and $sha) { $sha.Trim() } else { $null }
}

function Resolve-Commit {
    <#
    .SYNOPSIS
        Resolves a branch to a commit: the local branch, else <remote>/<name> over all remotes (no fetch).
        -Branch <remote>/<name> picks the remote explicitly. BranchName is the name without the remote.
    #>
    param([Parameter(Mandatory)] [string] $Branch)

    $result = {
        param([string] $Sha, [string] $Name)
        [pscustomobject]@{ Sha = $Sha; Sha12 = $Sha.Substring(0, 12); BranchName = $Name }
    }

    $local = Get-RefCommit "refs/heads/$Branch"
    if ($local) { return & $result $local $Branch }

    $remotes = @(git -C (Get-RepoRoot) remote)

    # Explicit <remote>/<name>.
    foreach ($remote in $remotes) {
        if ($Branch.StartsWith("$remote/", [StringComparison]::Ordinal)) {
            $sha = Get-RefCommit "refs/remotes/$Branch"
            if ($sha) { return & $result $sha $Branch.Substring($remote.Length + 1) }
        }
    }

    # <name> on any remote.
    $found = @(foreach ($remote in $remotes) {
            $sha = Get-RefCommit "refs/remotes/$remote/$Branch"
            if ($sha) { [pscustomobject]@{ Remote = $remote; Sha = $sha } }
        })
    $commits = @($found.Sha | Sort-Object -Unique)

    if ($commits.Count -eq 0) {
        throw "Branch '$Branch' not found locally or on any remote ($($remotes -join ', ')). Run 'git fetch' if it was pushed recently."
    }
    if ($commits.Count -gt 1) {
        $refs = ($found | ForEach-Object { "$($_.Remote)/$Branch" }) -join ', '
        throw "Branch '$Branch' points to different commits on several remotes ($refs); pass -Branch <remote>/$Branch."
    }
    & $result $commits[0] $Branch
}

# ---------------------------------------------------------------------------------------------------------------
# Docker
# ---------------------------------------------------------------------------------------------------------------

function Invoke-Native {
    <# .SYNOPSIS Runs a native command block and throws on a non-zero exit code. #>
    param(
        [Parameter(Mandatory)] [string] $Title,
        [Parameter(Mandatory)] [scriptblock] $ScriptBlock
    )
    Write-Host "==> $Title" -ForegroundColor Cyan
    $global:LASTEXITCODE = 0
    & $ScriptBlock
    if ($LASTEXITCODE -ne 0) { throw "'$Title' failed (exit code $LASTEXITCODE)." }
}

function Use-DockerEnv {
    <#
    .SYNOPSIS
        Runs a block from the repo root against a Linux Docker engine: DOCKER_CONTEXT=desktop-linux unless
        DOCKER_HOST is set (a remote engine). Fails early if Docker is not running or is not a Linux engine.
        Restores the caller's DOCKER_HOST, DOCKER_CONTEXT, EE_* variables (Set-EnvComposeVariables) and location afterwards.
        -Server: the block runs against the Hetzner server (DOCKER_HOST=ssh://<EE_SERVER_HOST>) with the settings of
        .ee/server.env (or the same names as environment variables, which win) as EE_* variables. Missing settings fail
        before any Docker call. -Platform (with -Server) also needs the platform's secrets and makes the
        basicAuth line for Traefik.
    #>
    param(
        [Parameter(Mandatory, Position = 0)] [scriptblock] $ScriptBlock,
        [switch] $Server,
        [switch] $Platform,
        [string] $SettingsPath
    )

    $saved = @{ DOCKER_CONTEXT = $env:DOCKER_CONTEXT; DOCKER_HOST = $env:DOCKER_HOST }
    Get-ChildItem env: | Where-Object Name -like 'EE_*' | ForEach-Object { $saved[$_.Name] = $_.Value }

    $settings = $null
    if ($Server) {
        if (-not $SettingsPath) { $SettingsPath = Join-Path (Get-RepoRoot) '.ee/server.env' }
        $file = if (Test-Path -LiteralPath $SettingsPath) { Read-ServerSettings -Path $SettingsPath } else { @{} }
        $environment = @{}
        Get-ChildItem env: | ForEach-Object { $environment[$_.Name] = $_.Value }
        $settings = Resolve-ServerSettings -File $file -Environment $environment -Platform:$Platform
    }

    Push-Location (Get-RepoRoot)
    try {
        if ($Server) {
            foreach ($name in $settings.Keys) { [Environment]::SetEnvironmentVariable($name, $settings[$name]) }
            $env:EE_TARGET = 'server'
            # The server's Traefik listens on 80/443 itself.
            $env:EE_PROXY_PORT = '80'
            $env:DOCKER_HOST = "ssh://$($settings['EE_SERVER_HOST'])"
            Remove-Item env:DOCKER_CONTEXT -ErrorAction SilentlyContinue
        }
        elseif (-not $env:DOCKER_HOST) { $env:DOCKER_CONTEXT = 'desktop-linux' }

        $osType = docker info --format '{{.OSType}}' 2>$null
        if ($LASTEXITCODE -ne 0) {
            throw $(if ($Server) { "Docker on the server is not reachable (ssh://$($settings['EE_SERVER_HOST'])). Check: ssh $($settings['EE_SERVER_HOST']) docker version" }
                else { 'Docker is not reachable. Start Docker Desktop (or check DOCKER_HOST) and try again.' })
        }
        if ("$osType".Trim() -ne 'linux') {
            throw "Docker engine is '$osType', expected 'linux'. Switch Docker Desktop to Linux containers."
        }
        if ($Server -and $Platform) {
            $env:EE_BASIC_AUTH_USERS = New-BasicAuthUsers -User $settings['EE_BASIC_AUTH_USER'] -Password $settings['EE_BASIC_AUTH_PASSWORD']
        }
        & $ScriptBlock
    }
    finally {
        Pop-Location
        Get-ChildItem env: | Where-Object { $_.Name -like 'EE_*' -and -not $saved.ContainsKey($_.Name) } |
            ForEach-Object { Remove-Item "env:$($_.Name)" }
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    }
}

function Invoke-PlatformCompose {
    <#
    .SYNOPSIS
        docker compose of the platform (project ee-platform, deploy/platform/compose.yml).
    .DESCRIPTION
        On a server the dashboard files of Grafana reach the container as compose `configs` whose source is a variable
        (`environment:`), and this gives compose their content for the call only. A `file:` source would be a bind mount of a path
        of this machine, which does not exist on the server's engine (DOCKER_HOST over SSH).
        Compose does not see the content behind such a source, so a changed file would not recreate `otel`: a hash of the files
        goes in as EE_GRAFANA_CONFIG_HASH, a label of `otel` (compose.server.yml), and a change of it recreates that service.
    #>
    $root = Get-RepoRoot
    $files = @('-f', (Join-Path $root 'deploy/platform/compose.yml'))
    $sources = [ordered]@{}
    if (Test-ServerTarget) {
        $files += '-f', (Join-Path $root 'deploy/platform/compose.server.yml')
        $sources['EE_GRAFANA_PROVIDER'] = Join-Path $root 'deploy/platform/grafana/ee-dashboards.yaml'
        $sources['EE_GRAFANA_OVERVIEW'] = Join-Path $root 'deploy/platform/grafana/dashboards/ee-overview.json'
    }
    $variables = [ordered]@{}
    foreach ($name in $sources.Keys) { $variables[$name] = Get-Content -Raw -Encoding utf8 -LiteralPath $sources[$name] }
    if ($variables.Count -gt 0) {
        # The variable name goes in too, so moving a text from one file to the other changes the hash.
        $joined = ($variables.Keys | ForEach-Object { "$_`n$($variables[$_])" }) -join "`n--`n"
        $variables['EE_GRAFANA_CONFIG_HASH'] = [Convert]::ToHexString(
            [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($joined))).ToLowerInvariant()
    }
    $saved = @{}
    try {
        foreach ($name in $variables.Keys) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name)
            [Environment]::SetEnvironmentVariable($name, $variables[$name])
        }
        docker compose -p $script:PlatformProject @files @args
    }
    finally {
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    }
}

function Start-Platform {
    <#
    .SYNOPSIS
        Starts Traefik, shared Postgres and the dashboard if they are not running and waits until healthy.
        Never recreates a running container (--no-recreate), so env databases and routes stay up; -Recreate does, to
        apply a changed setting or compose file (env containers keep running, Traefik is back in seconds).
        On a server only ./deploy/platform.ps1 up -Server creates the platform (-Provision); every other command
        just checks that it runs, so deploys need none of the platform's secrets.
    #>
    param(
        [switch] $Recreate,
        [switch] $Provision
    )
    if ((Test-ServerTarget) -and -not $Provision) {
        $running = docker ps -q --filter "label=com.docker.compose.project=$script:PlatformProject" `
            --filter 'label=com.docker.compose.service=traefik' --filter status=running
        if (-not $running) { throw 'The platform is not running on the server. Start it: ./deploy/platform.ps1 up -Server' }
        return
    }
    $upArgs = @('up', '--detach', '--wait')
    if (-not $Recreate) { $upArgs += '--no-recreate' }
    Invoke-Native 'Start platform (Traefik, Postgres, dashboard)' { Invoke-PlatformCompose @upArgs }
}

function Get-PlatformPostgresContainer {
    [OutputType([string])]
    param()
    $id = docker ps -q --filter "label=com.docker.compose.project=$script:PlatformProject" `
        --filter 'label=com.docker.compose.service=postgres'
    if (-not $id) { throw 'Platform Postgres is not running. Start it: ./deploy/platform.ps1 up' }
    @($id)[0]
}

function Invoke-PlatformSql {
    <#
    .SYNOPSIS
        Runs SQL (stdin) with psql as superuser in the platform Postgres container. Stops on the first error.
        Output is unaligned and tuples-only, so a query result can be compared as text.
    #>
    param(
        [Parameter(Mandatory)] [string] $Sql,
        [string] $Database = 'postgres'
    )
    $container = Get-PlatformPostgresContainer
    $output = $Sql | docker exec -i $container psql -U postgres -X -q -A -t -v ON_ERROR_STOP=1 -d $Database 2>&1
    if ($LASTEXITCODE -ne 0) { throw "SQL on '$Database' failed (exit code $LASTEXITCODE): $(Hide-SqlLiterals ($output -join "`n"))" }
    $output
}

function Hide-SqlLiterals([string] $Text) {
    # psql echoes the failing statement (a CREATE ROLE ... PASSWORD '...' must not reach a log): '...' becomes '***'.
    [regex]::Replace($Text, "'(?:[^']|'')*'", "'***'")
}

function Get-EnvContainers {
    <#
    .SYNOPSIS
        Containers of compose project ee-<env> (also stopped ones): Name, Service, State, Health, Image,
        Labels (incl. ee.env, ee.branch, ee.commit, ee.deployed-at) and Env (hashtable of environment variables).
    #>
    param([Parameter(Mandatory)] [string] $EnvName)

    $ids = @(docker ps -a -q --filter "label=com.docker.compose.project=ee-$EnvName")
    # Unreadable is not "no containers": the env would drop out of the list and its database would look abandoned.
    if ($LASTEXITCODE -ne 0) { throw "docker ps failed (exit code $LASTEXITCODE): cannot read the containers of env '$EnvName'." }
    if ($ids.Count -eq 0) { return @() }

    $json = docker inspect @ids
    if ($LASTEXITCODE -ne 0) { throw "docker inspect failed (exit code $LASTEXITCODE): cannot read the containers of env '$EnvName'." }
    $inspected = $json | ConvertFrom-Json -AsHashtable
    foreach ($c in $inspected) {
        $vars = @{}
        foreach ($pair in $c.Config.Env) {
            $name, $value = $pair -split '=', 2
            $vars[$name] = $value
        }
        # ConvertFrom-Json turns ISO date strings (ee.deployed-at) into DateTime; keep labels as written.
        foreach ($key in @($c.Config.Labels.Keys)) {
            if ($c.Config.Labels[$key] -is [DateTime]) {
                $c.Config.Labels[$key] = $c.Config.Labels[$key].ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            }
        }
        [pscustomobject]@{
            Name    = $c.Name.TrimStart('/')
            Service = $c.Config.Labels['com.docker.compose.service']
            State   = $c.State.Status
            Health  = if ($c.State.Health) { $c.State.Health.Status } else { $null }
            Image   = $c.Config.Image
            Labels  = $c.Config.Labels
            Env     = $vars
        }
    }
}

function Get-RunningApiPassword {
    <#
    .SYNOPSIS
        The database password the env's running api uses (from its ConnectionStrings__Default), or $null.
        Lets a re-deploy keep that password.
    #>
    param([Parameter(Mandatory)] [string] $EnvName)

    $api = Get-EnvContainers -EnvName $EnvName |
        Where-Object { $_.Service -eq 'api' -and $_.State -eq 'running' } |
        Select-Object -First 1
    if (-not $api) { return $null }

    $connectionString = $api.Env['ConnectionStrings__Default']
    if ($connectionString -match '(?i)(?:^|;)\s*Password\s*=\s*([^;]*)') { $Matches[1] } else { $null }
}

# ---------------------------------------------------------------------------------------------------------------
# Environment
# ---------------------------------------------------------------------------------------------------------------

$script:EnvImages = [ordered]@{
    api      = 'src/EphemeralEnvs.Api/Dockerfile'
    web      = 'src/EphemeralEnvs.Web/Dockerfile'
    migrator = 'src/EphemeralEnvs.DbTool/Dockerfile'
}

function Get-WorktreePath {
    <# .SYNOPSIS Git worktree of a -Branch env: <repo>/.ee/worktrees/<env>. #>
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $EnvName)
    Join-Path (Get-RepoRoot) ".ee/worktrees/$EnvName"
}

function Get-EnvComposeArgs {
    <#
    .SYNOPSIS
        docker compose arguments of an env: project ee-<env> + its compose file; on a server also the override
        compose.server.yml next to it (registry images, https, the password).
    #>
    param(
        [Parameter(Mandatory)] [string] $EnvName,
        [Parameter(Mandatory)] [string] $ComposeFile
    )
    $composeArgs = @('-p', "ee-$EnvName", '-f', $ComposeFile)
    if (Test-ServerTarget) { $composeArgs += @('-f', (Join-Path (Split-Path -Parent $ComposeFile) 'compose.server.yml')) }
    $composeArgs
}

function Get-EnvFilesPath {
    <# .SYNOPSIS Generated files of an env (flag env files): <repo>/.ee/envs/<env>. #>
    [OutputType([string])]
    param([Parameter(Mandatory)] [string] $EnvName)
    Join-Path (Get-RepoRoot) ".ee/envs/$EnvName"
}

function Write-EnvFlagFiles {
    <#
    .SYNOPSIS
        Writes .ee/envs/<env>/api.flags.env and web.flags.env (FeatureManagement__<Name>=true|false; empty when no
        overrides) and returns @{ Api = <path>; Web = <path> }. Rewritten on every deploy/db-*, from -Flags or ee.flags.
    #>
    param(
        [Parameter(Mandatory)] [string] $EnvName,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Overrides
    )
    $dir = Get-EnvFilesPath -EnvName $EnvName
    New-Item -ItemType Directory -Force $dir | Out-Null
    $paths = @{}
    foreach ($service in $script:FlagServices) {
        $path = Join-Path $dir "$($service.ToLowerInvariant()).flags.env"
        $content = Get-FlagsEnvFileContent -Overrides $Overrides -Service $service
        [IO.File]::WriteAllText($path, $(if ($content) { "$content`n" } else { '' }))
        $paths[$service] = $path
    }
    $paths
}

function Set-EnvComposeVariables {
    <#
    .SYNOPSIS
        Sets the EE_* process variables deploy/env/compose.yml reads (restored by Use-DockerEnv).
        EE_DOMAIN (localhost) and EE_PROXY_PORT (8080) keep a value the caller already set.
        -FlagsLabel (ee.flags) also (re)writes the env's flag files, so the label and the apps always agree.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'Password', Justification = 'a generated per-env secret that comes from the environment or the saved state, never typed; a SecureString would only be turned back into text for docker and psql')]
    param(
        [Parameter(Mandatory)] [string] $EnvName,
        [Parameter(Mandatory)] [string] $Tag,
        [Parameter(Mandatory)] [string] $Password,
        [Parameter(Mandatory)] [string] $Branch,
        [Parameter(Mandatory)] [string] $Commit,
        [Parameter(Mandatory)] [ValidateSet('local', 'worktree')] [string] $Source,
        [AllowEmptyString()] [string] $KeysPath = '/keys',
        # Keep the original deploy time (db-update/db-reset do not deploy new code). Default: now.
        [string] $DeployedAt,
        # Flag overrides as label ee.flags ('' = the appsettings.json defaults).
        [AllowEmptyString()] [AllowNull()] [string] $FlagsLabel = ''
    )
    $env:EE_ENV = $EnvName
    $env:EE_DB = ConvertTo-DbName -EnvName $EnvName
    $env:EE_TAG = $Tag
    if (-not $env:EE_DOMAIN) { $env:EE_DOMAIN = 'localhost' }
    if (-not $env:EE_PROXY_PORT) { $env:EE_PROXY_PORT = '8080' }
    $env:EE_DB_PASSWORD = $Password
    $env:EE_BRANCH = $Branch
    $env:EE_COMMIT = $Commit
    $env:EE_SOURCE = $Source
    $env:EE_DEPLOYED_AT = if ($DeployedAt) { $DeployedAt } else { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }
    # An empty string removes the variable; compose then reads ${EE_DP_KEYS_PATH:-} as empty.
    $env:EE_DP_KEYS_PATH = $KeysPath
    $flagFiles = Write-EnvFlagFiles -EnvName $EnvName -Overrides (ConvertFrom-FlagsLabel -Label $FlagsLabel)
    $env:EE_FLAGS = "$FlagsLabel"
    $env:EE_API_FLAGS_FILE = $flagFiles.Api
    $env:EE_WEB_FLAGS_FILE = $flagFiles.Web
}

# The developer's env: it follows whatever is checked out, so it has no owner branch (see Assert-EnvOwner).
$script:CheckoutEnvName = 'dev'

function Assert-EnvOwner {
    <#
    .SYNOPSIS
        An env belongs to the branch that deployed it: another branch needs -Force to take it over. Env 'dev' is
        the exception, it follows the checkout (any branch, a detached HEAD).
    #>
    param(
        [Parameter(Mandatory)] [string] $EnvName,
        [AllowNull()] [AllowEmptyString()] [string] $Owner,
        [Parameter(Mandatory)] [string] $Branch,
        [switch] $Force
    )
    if ($EnvName -eq $script:CheckoutEnvName -or -not $Owner -or $Owner -eq $Branch) { return }
    if (-not $Force) {
        throw "Env '$EnvName' was deployed from branch '$Owner' (you are deploying '$Branch'). Use -Force to replace it."
    }
    Write-Host "Env '$EnvName' was deployed from branch '$Owner'; replacing it with '$Branch' (-Force)." -ForegroundColor Yellow
}

# Who deploys an env: the branch of its containers (label ee.branch). $null when nothing is deployed.
function Get-EnvOwner([object[]] $Containers) {
    $Containers | Where-Object { $_.Labels -and $_.Labels['ee.branch'] } |
        Select-Object -First 1 | ForEach-Object { $_.Labels['ee.branch'] }
}

# Checks out a commit into .ee/worktrees/<env> (created on first use, moved on re-deploy); returns its path.
# git's own output goes to the host, so the function returns only the path.
function Update-EnvWorktree([string] $EnvName, [string] $Sha) {
    $root = Get-RepoRoot
    $path = Get-WorktreePath -EnvName $EnvName
    git -C $root worktree prune
    if (Test-Path (Join-Path $path '.git')) {
        Invoke-Native "Check out $($Sha.Substring(0, 12)) in .ee/worktrees/$EnvName" {
            git -C $path checkout --detach --force --quiet $Sha
        } | Out-Host
    }
    else {
        Invoke-Native "Create worktree .ee/worktrees/$EnvName at $($Sha.Substring(0, 12))" {
            git -C $root worktree add --detach --force $path $Sha
        } | Out-Host
    }
    $path
}

function Test-DockerImage([string] $Name) {
    docker image inspect $Name *> $null
    $found = $LASTEXITCODE -eq 0
    # "Not found" is an answer, not a failure: a leftover 1 would end a CI step (it exits with $LASTEXITCODE).
    $global:LASTEXITCODE = 0
    $found
}

function Test-RegistryImage([string] $Ref) {
    <# .SYNOPSIS $true when the registry has this image (docker manifest inspect), asked from the local engine. #>
    Invoke-LocalEngine { docker manifest inspect $Ref *> $null; $LASTEXITCODE -eq 0 }
}

function Invoke-EnvImagePull {
    <# .SYNOPSIS The server pulls the images of the env from the registry; a failure says what usually causes it. #>
    param([Parameter(Mandatory)] [string[]] $ComposeArgs)
    try { Invoke-Native 'Pull the images on the server' { docker compose @ComposeArgs --profile tools pull } }
    catch {
        throw "$($_.Exception.Message) The server pulls anonymously, so the packages (api, web, migrator) on ghcr.io must be public: GitHub > your profile > Packages > the package > Package settings > Change visibility."
    }
}

# Waits until GET <url> returns 200. Locally through Traefik with a Host header (PowerShell does not resolve
# *.localhost); on a server the URL is public (Get-EnvProbe gives the arguments).
function Wait-HttpOk(
    [string] $Url, [string] $HostName, [int] $TimeoutSeconds = 60,
    [hashtable] $Headers = @{}, [switch] $SkipCertificateCheck
) {
    $shown = if (([Uri] $Url).Scheme -eq 'https') { $Url } else { "http://$HostName$(([Uri] $Url).PathAndQuery)" }
    Write-Host "==> Wait for $shown (up to $TimeoutSeconds s)" -ForegroundColor Cyan
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $status = $null
    $allHeaders = $Headers.Clone()
    $allHeaders['Host'] = $HostName
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $status = (Invoke-WebRequest -Uri $Url -Headers $allHeaders -SkipHttpErrorCheck -SkipCertificateCheck:$SkipCertificateCheck -TimeoutSec 5).StatusCode
            if ($status -eq 200) { return }
        }
        catch { $status = $_.Exception.Message }
        Start-Sleep -Seconds 2
    }
    throw "$shown did not answer 200 within $TimeoutSeconds s (last: $status)."
}

function Test-DbRole([string] $Db) {
    "$(Invoke-PlatformSql -Sql "SELECT 1 FROM pg_roles WHERE rolname = '$Db';")".Trim() -eq '1'
}

# Role + database ee_<env>, idempotent. -Password: create the role with it or change it; empty: keep the password.
# CONNECT is revoked from PUBLIC, so another env's role cannot open this database (owner and superuser still can).
function Set-EnvDatabase {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'Password', Justification = 'a generated per-env secret that comes from the environment or the saved state, never typed; a SecureString would only be turned back into text for docker and psql')]
    param([string] $Db, [string] $Password)

    Write-Host "==> Database $Db (role, database, connect only for its own role)" -ForegroundColor Cyan
    $lines = @()
    if ($Password) {
        $lines += ('DO $do$ BEGIN IF EXISTS (SELECT FROM pg_roles WHERE rolname = ''{0}'') ' +
            'THEN ALTER ROLE "{0}" PASSWORD ''{1}''; ELSE CREATE ROLE "{0}" LOGIN PASSWORD ''{1}''; END IF; END $do$;') -f $Db, $Password
    }
    $lines += 'SELECT ''CREATE DATABASE "{0}" OWNER "{0}"'' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = ''{0}'')\gexec' -f $Db
    $lines += 'REVOKE CONNECT ON DATABASE "{0}" FROM PUBLIC;' -f $Db
    Invoke-PlatformSql -Sql ($lines -join "`n") | Out-Null
}

function Test-ProductionEnv {
    <#
    .SYNOPSIS
        Whether the env is production: never seeded, never reset, destroyed only with -Force. The same names the
        seed tool refuses (SeedGuard in EphemeralEnvs.DbTool).
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)] [string] $EnvName)
    $EnvName -in 'prod', 'production'
}

# What runs in production is a commit, not whatever lay on a disk: -Force or -Committed (a clean worktree) for a production env.
function Assert-ProductionDeployIsClean([string] $EnvName, [bool] $Dirty, [switch] $Force) {
    if (-not $Dirty -or -not (Test-ProductionEnv -EnvName $EnvName)) { return }
    if (-not $Force) {
        throw "Env '$EnvName' is production and the checkout has uncommitted changes. Commit them, or deploy what is committed: -Committed. (-Force deploys them anyway.)"
    }
    Write-Host "Env '$EnvName' is production: deploying uncommitted changes (-Force)." -ForegroundColor Yellow
}

# The demo data step of deploy, db-update and db-reset: a production env's data is its own.
function Invoke-EnvSeed([string] $EnvName, [string[]] $ComposeArgs, [switch] $Restore) {
    if (Test-ProductionEnv -EnvName $EnvName) {
        Write-Host "==> Production env '$EnvName': no seed data" -ForegroundColor Cyan
        return
    }
    if ($Restore) {
        Invoke-Native 'Seed demo data (restore deleted)' {
            docker compose @ComposeArgs run --rm seed dotnet EphemeralEnvs.DbTool.dll seed --restore
        }
    }
    else {
        Invoke-Native 'Seed demo data' { docker compose @ComposeArgs run --rm seed }
    }
}

# Whether a compose file defines the service: a commit from before a service existed deploys with its own file.
function Test-ComposeHasService([AllowEmptyString()] [string] $ComposeText, [string] $Service) {
    $ComposeText -match "(?m)^  $([regex]::Escape($Service)):\s*$"
}

# Pending backfills (DbTool `backfill`), after the apps are rolled out: a backfill fills what the release before
# could not, and must not start while a version that does not write the new column is still serving.
function Invoke-EnvBackfill([string] $ComposeFile, [string[]] $ComposeArgs) {
    if (-not (Test-ComposeHasService -ComposeText (Get-Content -Raw $ComposeFile) -Service 'backfill')) {
        Write-Host '==> This code has no backfill service: no backfills' -ForegroundColor Cyan
        return
    }
    Invoke-Native 'Run pending backfills' { docker compose @ComposeArgs run --rm backfill }
}

# How long the calls of load.ps1 take: the average, the 95th percentile (nearest rank) and the maximum.
function Get-LatencySummary([AllowEmptyCollection()] [double[]] $Milliseconds) {
    $sorted = @($Milliseconds | Sort-Object)
    if ($sorted.Count -eq 0) { return [pscustomobject]@{ Count = 0; AverageMs = 0.0; P95Ms = 0.0; MaxMs = 0.0 } }
    $rank = [Math]::Max(1, [int][Math]::Ceiling(0.95 * $sorted.Count))
    [pscustomobject]@{
        Count = $sorted.Count; AverageMs = ($sorted | Measure-Object -Average).Average; P95Ms = $sorted[$rank - 1]; MaxMs = $sorted[-1]
    }
}

function Format-LatencySummary($Summary) {
    if ($Summary.Count -eq 0) { return 'no calls' }
    '{0} calls, avg {1} ms, p95 {2} ms, max {3} ms' -f $Summary.Count, [Math]::Round($Summary.AverageMs), [Math]::Round($Summary.P95Ms), [Math]::Round($Summary.MaxMs)
}

# One line of the DbTool's JSON log as a person wants it: its own messages and every warning or error; the rest (the
# database commands EF logs) is hidden. Text that is not JSON (a crash) is shown as it is.
function Format-BackfillLogLine([string] $Line) {
    if (-not $Line.StartsWith('{')) { return $Line }
    try { $entry = $Line | ConvertFrom-Json } catch { return $Line }
    if ($entry.Category -like 'EphemeralEnvs.DbTool*' -or $entry.LogLevel -in 'Warning', 'Error', 'Critical') { $entry.Message }
}

# Runs the pending backfills of a deployed env on their own (deploy -SkipBackfill left them): the deploy does not wait
# for them, and batch size and pause between batches can be chosen to fit the traffic. 0 = the tool's default.
function Invoke-EnvBackfillRun {
    param(
        [Parameter(Mandatory)] [string] $Env,
        [string] $Name,
        [ValidateRange(0, 1000000)] [int] $BatchSize = 0,
        [ValidateRange(0, 60000)] [int] $BatchDelayMs = 0
    )
    $envName = Get-EnvName -Env $Env
    $state = Get-EnvState -EnvName $envName
    Assert-EnvImages $state
    Start-Platform

    if (-not (Test-ComposeHasService -ComposeText (Get-Content -Raw $state.ComposeFile) -Service 'backfill')) {
        throw "The code of env '$envName' has no backfill service. Deploy it again from a commit that has one."
    }
    $composeArgs = Get-EnvComposeArgs -EnvName $envName -ComposeFile $state.ComposeFile
    Set-EnvComposeVariablesFromState $state -Password $state.Password

    $overrides = @()
    if ($BatchSize -gt 0) { $overrides += '-e', "Backfill__BatchSize=$BatchSize" }
    if ($BatchDelayMs -gt 0) { $overrides += '-e', "Backfill__BatchDelayMs=$BatchDelayMs" }
    $command = if ($Name) { @('dotnet', 'EphemeralEnvs.DbTool.dll', 'backfill', $Name) } else { @() }

    Invoke-Native "Run backfills of '$envName'$(if ($Name) { " ($Name)" })" {
        docker compose @composeArgs run --rm @overrides backfill @command 2>&1 |
            ForEach-Object { $line = Format-BackfillLogLine -Line "$_"; if ($line) { Write-Host "$(Get-Date -Format 'HH:mm:ss')  $line" } }
    }
}

# -PauseAfterMigrate: holds the window a rolling update has in real production, old code on the new schema.
function Wait-OldVersionOnNewSchema([string] $EnvName, [bool] $OldVersionRunning) {
    if (-not $OldVersionRunning) {
        Write-Host "==> -PauseAfterMigrate: env '$EnvName' has no running version, nothing to observe" -ForegroundColor Yellow
        return
    }
    Write-Host ''
    Write-Host "==> Paused. The migrations are applied; the PREVIOUS version of '$EnvName' is still serving." -ForegroundColor Yellow
    Write-Host '    Watch the load script and the telemetry dashboard. Enter = roll out the new version.' -ForegroundColor Yellow
    Write-Host '    (Ctrl+C leaves it like this: new schema, previous version.)' -ForegroundColor Yellow
    Read-Host '    Press Enter to continue' | Out-Null
}

# A re-deploy keeps the password the running api uses: changing it while the previous containers still serve takes
# their valid password away (28P01) until they are replaced. A new one only when nothing is running.
function Get-DeployDbPassword {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'RunningPassword', Justification = 'a generated per-env secret that comes from the environment or the saved state, never typed; a SecureString would only be turned back into text for docker and psql')]
    param([AllowEmptyString()] [AllowNull()] [string] $RunningPassword)

    if ($RunningPassword) { $RunningPassword } else { New-DbPassword }
}

function Invoke-EnvDeploy {
    <#
    .SYNOPSIS
        Deploys code as env <env>; see deploy/deploy.ps1. Run inside Use-DockerEnv.
        Default: the current branch from the local checkout (uncommitted changes included). -Committed: its HEAD
        commit only (worktree, like CI). -Branch: another branch's commit (worktree).
    #>
    [CmdletBinding(DefaultParameterSetName = 'Current')]
    param(
        [Parameter(ParameterSetName = 'Current')] [switch] $Committed,
        [Parameter(Mandatory, ParameterSetName = 'Branch')] [string] $Branch,
        [string] $Env,
        [switch] $Force,
        [switch] $Rebuild,
        [ValidateRange(1, 10)] [int] $ApiReplicas = 1,
        [ValidateRange(1, 10)] [int] $WebReplicas = 1,
        [switch] $NoSharedKeys,
        # Feature flag overrides (ConvertTo-FlagOverrides); none = the appsettings.json defaults.
        [string[]] $Flags = @(),
        # Wait for Enter after the migrations, while the previous version still serves (Wait-OldVersionOnNewSchema).
        [switch] $PauseAfterMigrate,
        # Leave the backfills to ./deploy/backfill.ps1: for a table where they take long enough to matter.
        [switch] $SkipBackfill
    )
    $root = Get-RepoRoot

    # 1. Which commit and branch, under which name, and is the env free for it.
    if ($PSCmdlet.ParameterSetName -eq 'Branch') {
        $commit = Resolve-Commit -Branch $Branch
        $branchName = $commit.BranchName
        $sha = $commit.Sha
    }
    else {
        $branchName = "$(git -C $root branch --show-current)".Trim()
        if (-not $branchName) {
            if (-not $Env) { throw 'HEAD is detached; pass -Env <name> (or -Branch <name>).' }
            $branchName = '(detached)'
        }
        $sha = "$(git -C $root rev-parse HEAD)".Trim()
    }
    $envName = if ($Env) { Get-EnvName -Env $Env } else { Get-EnvName -Branch $branchName }
    $db = ConvertTo-DbName -EnvName $envName

    Assert-EnvOwner -EnvName $envName -Owner (Get-EnvOwner @(Get-EnvContainers -EnvName $envName)) -Branch $branchName -Force:$Force

    # 2. Code: the local checkout as it is, or a worktree at the commit. A worktree deploy checks the commit itself
    #    (git show) first, so a bad commit or a typo in -Flags fails before the env's worktree moves.
    $dirty = $false
    $server = Test-ServerTarget
    # A server gets committed code only: what CI deploys, built from a worktree of the commit.
    $local = $PSCmdlet.ParameterSetName -eq 'Current' -and -not $Committed -and -not $server
    $code = if ($local) { @{ CodeRoot = $root } } else { @{ Commit = $sha } }
    $composeText = Get-CodeFileText @code -Path 'deploy/env/compose.yml'
    if (-not $composeText) {
        throw "'$branchName' at $($sha.Substring(0, 12)) has no deploy/env/compose.yml (older than stage 2), so it cannot be deployed as an env."
    }

    if ($server -and -not (Get-CodeFileText @code -Path 'deploy/env/compose.server.yml')) {
        throw "'$branchName' at $($sha.Substring(0, 12)) is older than stage 6a (no deploy/env/compose.server.yml), so it cannot be deployed to the server. Merge main into the branch."
    }
    if ($server -and $PSCmdlet.ParameterSetName -eq 'Current' -and -not $Committed -and (git -C $root status --porcelain)) {
        Write-Host 'Uncommitted changes are NOT deployed to the server: only the committed code (HEAD).' -ForegroundColor Yellow
    }

    # Flags are checked against what this code declares before anything is built: a typo fails in seconds.
    $flagsLabel = ConvertTo-FlagsLabel -Overrides (ConvertTo-FlagOverrides -Flags $Flags -Declared (Get-DeclaredFlags @code))
    if ($flagsLabel -and -not $composeText.Contains('EE_API_FLAGS_FILE', [StringComparison]::Ordinal)) {
        Write-Host "This commit's deploy/env/compose.yml does not read flags (no EE_API_FLAGS_FILE); -Flags ignored." -ForegroundColor Yellow
        $flagsLabel = ''
    }

    if ($local) {
        $source = 'local'
        $codeRoot = $root
        $dirty = [bool] (git -C $root status --porcelain)
        Assert-ProductionDeployIsClean -EnvName $envName -Dirty $dirty -Force:$Force
    }
    else {
        $source = 'worktree'
        $codeRoot = Update-EnvWorktree -EnvName $envName -Sha $sha
    }
    $tag = if ($dirty) { "wt-$envName" } else { $sha.Substring(0, 12) }
    $commitLabel = if ($dirty) { "$sha+dirty" } else { $sha }
    $composeFile = Join-Path $codeRoot 'deploy/env/compose.yml'

    # 3. Images: built once per commit; uncommitted changes are always rebuilt (the layer cache keeps it fast).
    #    On a server they are built here (the local engine, for linux/amd64) and pushed to the registry, which the
    #    server pulls from; a tag the registry already has is not built again.
    $have = if ($server) { { param($image) Test-RegistryImage (Get-ImageRef -Image $image -Tag $tag) } } else { { param($image) Test-DockerImage (Get-ImageRef -Image $image -Tag $tag) } }
    $missing = @($script:EnvImages.Keys | Where-Object { -not (& $have $_) })
    if (-not $dirty -and -not $Rebuild -and $missing.Count -eq 0) {
        Write-Host "==> Images $(Get-ImageRef -Image '{api,web,migrator}' -Tag $tag) exist, skipping build" -ForegroundColor Cyan
    }
    elseif ($server) {
        # No provenance/SBOM attestations: ghcr answered 403 on the attestation manifest of a new package, and the server
        # does not use them (supply-chain work is stage 5b).
        Invoke-LocalEngine {
            foreach ($image in $script:EnvImages.Keys) {
                $dockerfile = Join-Path $codeRoot $script:EnvImages[$image]
                $ref = Get-ImageRef -Image $image -Tag $tag
                Invoke-Native "Build $ref" { docker build --platform linux/amd64 --provenance=false --sbom=false -f $dockerfile -t $ref $codeRoot }
                Invoke-Native "Push $ref" { docker push $ref }
            }
        }
    }
    else {
        foreach ($image in $script:EnvImages.Keys) {
            $dockerfile = Join-Path $codeRoot $script:EnvImages[$image]
            Invoke-Native "Build ee/${image}:$tag" { docker build -f $dockerfile -t "ee/${image}:$tag" $codeRoot }
        }
    }

    # 4. Platform (Traefik + shared Postgres), started only if it is not running.
    Start-Platform

    # 5. Role + database. The role is (re)set to the password: a no-op normally, and it repairs a role whose password
    # drifted (an interrupted deploy or a failed db-reset), which would otherwise fail every later migrate.
    $current = Get-RunningApiPassword -EnvName $envName
    if (-not (Test-DbRole -Db $db)) { $current = $null }
    $password = Get-DeployDbPassword -RunningPassword $current
    $composeArgs = Get-EnvComposeArgs -EnvName $envName -ComposeFile $composeFile
    $keysPath = if ($NoSharedKeys) { '' } else { '/keys' }
    $variables = @{
        EnvName = $envName; Tag = $tag; Branch = $branchName; Commit = $commitLabel; Source = $source; KeysPath = $keysPath
        FlagsLabel = $flagsLabel
    }
    Set-EnvComposeVariables @variables -Password $password
    # On a server the images come over the network: a package that is not public fails here, before the database changes.
    if ($server) { Invoke-EnvImagePull -ComposeArgs $composeArgs }
    Set-EnvDatabase -Db $db -Password $password

    # 6. Migrations + demo data, before the apps change: a failure leaves the running version serving.
    Invoke-Native 'Apply migrations (efbundle)' { docker compose @composeArgs run --rm migrate }
    Invoke-EnvSeed -EnvName $envName -ComposeArgs $composeArgs
    if ($PauseAfterMigrate) { Wait-OldVersionOnNewSchema -EnvName $envName -OldVersionRunning ([bool] $current) }

    # 7. The apps (containers are recreated: new code, new deployed-at label). Variables are set again for the label.
    Set-EnvComposeVariables @variables -Password $password
    Invoke-Native "Start api x$ApiReplicas + web x$WebReplicas" {
        docker compose @composeArgs up --detach --wait --remove-orphans --scale "api=$ApiReplicas" --scale "web=$WebReplicas" api web
    }

    # 8. Through Traefik, as a browser would.
    foreach ($service in 'api', 'web') {
        $probe = Get-EnvProbe -EnvName $envName -Service $service
        Wait-HttpOk @probe
    }

    # 9. Backfills, only now that the apps of this release are the ones serving.
    if ($SkipBackfill) {
        Write-Host "==> -SkipBackfill: pending backfills stay for ./deploy/backfill.ps1 -Env $envName" -ForegroundColor Yellow
    }
    else {
        Invoke-EnvBackfill -ComposeFile $composeFile -ComposeArgs $composeArgs
    }

    # 10. Where it is.
    $dashboard = if ($env:EE_DASHBOARD_PORT) { $env:EE_DASHBOARD_PORT } else { '8090' }
    $telemetry = if ($env:EE_OTEL_DASHBOARD_PORT) { $env:EE_OTEL_DASHBOARD_PORT } else { '18888' }
    $urls = Get-EnvUrls -EnvName $envName
    Write-Host ''
    Write-Host "Env '$envName' is up:" -ForegroundColor Green
    Write-Host "  Web        $($urls.Web)$(if ($server) { "   (user $env:EE_BASIC_AUTH_USER, the password from .ee/server.env)" })"
    Write-Host "  API        $($urls.Api)   (Swagger: /swagger)"
    Write-Host "  Branch     $branchName   (code: $(if ($source -eq 'local') { 'local checkout' } else { ".ee/worktrees/$envName" }))"
    Write-Host "  Commit     $commitLabel   (images $(Get-ImageRef -Image '*' -Tag $tag))"
    Write-Host "  Replicas   api x$ApiReplicas, web x$WebReplicas$(if ($NoSharedKeys) { ', Data Protection keys NOT shared' })"
    Write-Host "  Flags      $(if ($flagsLabel) { $flagsLabel } else { 'defaults (appsettings.json)' })"
    Write-Host "  Database   $db   (./deploy/db-connect.ps1 -Env $envName)"
    if ($server) {
        Write-Host "  Dashboards only through an SSH tunnel: ./deploy/platform.ps1 up -Server prints the command"
    }
    else {
        Write-Host "  Dashboard  http://localhost:$dashboard/dashboard/"
        Write-Host "  Telemetry  http://localhost:$telemetry"
    }
    if ($dirty) {
        Write-Host ''
        Write-Host 'Includes uncommitted changes. To deploy only what is committed (as CI will): -Committed' -ForegroundColor Yellow
    }
}

# ---------------------------------------------------------------------------------------------------------------
# After deploy: list, db-update, db-reset, db-connect, destroy. The running env is the state: everything is read
# back from its containers' labels and environment (no state files; .ee/envs/<env>/ only holds files generated
# from those labels).
# ---------------------------------------------------------------------------------------------------------------

function Get-ConnectionPassword([object] $Container) {
    $connectionString = if ($Container) { $Container.Env['ConnectionStrings__Default'] }
    if ($connectionString -match '(?i)(?:^|;)\s*Password\s*=\s*([^;]*)') { $Matches[1] } else { $null }
}

function Get-EnvState {
    <#
    .SYNOPSIS
        What is deployed as env <env>, from its api/web containers: tag, branch, commit, code source, deploy time,
        replica counts, Data Protection keys mode, database password, compose file. Throws if nothing is deployed.
    #>
    param([Parameter(Mandatory)] [string] $EnvName)

    $containers = @(Get-EnvContainers -EnvName $EnvName | Where-Object { $_.Service -in 'api', 'web' })
    if ($containers.Count -eq 0) { throw "Env '$EnvName' is not deployed. Deploy it first: ./deploy/deploy.ps1" }
    $api = @($containers | Where-Object Service -eq 'api')
    $web = @($containers | Where-Object Service -eq 'web')
    if ($api.Count -eq 0) { throw "Env '$EnvName' has no api container. Deploy it again: ./deploy/deploy.ps1" }
    $labels = $api[0].Labels

    # Envs deployed before the ee.source label existed: a worktree means the code came from there.
    $worktree = Get-WorktreePath -EnvName $EnvName
    $source = $labels['ee.source']
    if (-not $source) { $source = if (Test-Path (Join-Path $worktree '.git')) { 'worktree' } else { 'local' } }
    $composeRoot = if ($source -eq 'worktree') { $worktree } else { Get-RepoRoot }
    $composeFile = Join-Path $composeRoot 'deploy/env/compose.yml'
    if (-not (Test-Path $composeFile)) {
        throw "Env '$EnvName' was deployed from $composeRoot, but its deploy/env/compose.yml is gone. Deploy it again."
    }

    [pscustomobject]@{
        EnvName     = $EnvName
        Db          = ConvertTo-DbName -EnvName $EnvName
        Tag         = ($api[0].Image -split ':')[-1]
        Branch      = $labels['ee.branch']
        Commit      = $labels['ee.commit']
        Source      = $source
        DeployedAt  = $labels['ee.deployed-at']
        ApiReplicas = [Math]::Max(1, @($api | Where-Object State -eq 'running').Count)
        WebReplicas = [Math]::Max(1, @($web | Where-Object State -eq 'running').Count)
        KeysPath    = if ($web.Count -gt 0) { "$($web[0].Env['DataProtection__KeysPath'])" } else { '/keys' }
        Password    = Get-ConnectionPassword $api[0]
        ComposeFile = $composeFile
        # Flag overrides as deployed (label ee.flags; '' = defaults, also for envs deployed before FF1).
        Flags       = "$($labels['ee.flags'])"
    }
}

function Assert-EnvImages([object] $State) {
    # On a server compose pulls what is missing (from the registry), so there is nothing local to check.
    if (Test-ServerTarget) { return }
    foreach ($image in $script:EnvImages.Keys) {
        if (-not (Test-DockerImage "ee/${image}:$($State.Tag)")) {
            throw "Image ee/${image}:$($State.Tag) of env '$($State.EnvName)' is gone (docker image prune?). Deploy it again."
        }
    }
}

# Sets the compose variables so that compose sees the env exactly as deployed (same tag, labels, keys mode, flags:
# the flag files are regenerated from ee.flags, so recreated containers keep the deployed flags).
function Set-EnvComposeVariablesFromState {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'Password', Justification = 'a generated per-env secret that comes from the environment or the saved state, never typed; a SecureString would only be turned back into text for docker and psql')]
    param([object] $State, [string] $Password)

    $variables = @{
        EnvName = $State.EnvName; Tag = $State.Tag; Branch = $State.Branch; Commit = $State.Commit
        Source = $State.Source; KeysPath = $State.KeysPath; DeployedAt = $State.DeployedAt; Password = $Password
        FlagsLabel = $State.Flags
    }
    Set-EnvComposeVariables @variables
}

function Get-DeployedEnvs {
    <#
    .SYNOPSIS
        One row per deployed env (from container labels), plus databases ee_* that have no env (Orphan = $true).
        -SkipDatabases: the envs only.
    #>
    param([switch] $SkipDatabases)
    $listed = @(docker ps -a --filter label=ee.env --format '{{.Label "ee.env"}}')
    # An engine that cannot answer is not "no envs": CI would read it as nothing to remove and stay green.
    if ($LASTEXITCODE -ne 0) { throw "docker ps failed (exit code $LASTEXITCODE): cannot tell which envs are deployed." }
    $names = @($listed | Sort-Object -Unique)

    $rows = @(foreach ($name in $names) {
            $containers = @(Get-EnvContainers -EnvName $name | Where-Object { $_.Service -in 'api', 'web' })
            if ($containers.Count -eq 0) { continue }
            $labels = $containers[0].Labels
            $replicas = foreach ($service in 'api', 'web') {
                $all = @($containers | Where-Object Service -eq $service)
                "$(@($all | Where-Object State -eq 'running').Count)/$($all.Count)"
            }
            $commit = "$($labels['ee.commit'])"
            [pscustomobject]@{
                Env        = $name
                Branch     = $labels['ee.branch']
                Commit     = $commit.Substring(0, [Math]::Min(12, $commit.Length)) + $(if ($commit.EndsWith('+dirty')) { '+dirty' })
                DeployedAt = $labels['ee.deployed-at']
                Api        = $replicas[0]
                Web        = $replicas[1]
                Flags      = "$($labels['ee.flags'])"
                Url        = (Get-EnvUrls -EnvName $name).Web
                Orphan     = $false
            }
        })
    if ($SkipDatabases) { return $rows }

    $databases = @()
    try { $databases = @(Invoke-PlatformSql -Sql "SELECT datname FROM pg_database WHERE datname LIKE 'ee\_%' ORDER BY 1;") }
    catch { Write-Host "Databases not listed: $($_.Exception.Message)" -ForegroundColor Yellow }
    $known = @($rows | ForEach-Object { ConvertTo-DbName -EnvName $_.Env })
    $orphans = @(foreach ($db in $databases | Where-Object { $_ -and $_ -notin $known }) {
            [pscustomobject]@{
                Env = ($db -replace '^ee_', '' -replace '_', '-'); Branch = '(database only)'; Commit = ''; DeployedAt = ''; Api = ''; Web = ''; Flags = ''; Url = ''; Orphan = $true
            }
        })
    $rows + $orphans
}

function ConvertFrom-DatabaseAgeLines {
    <#
    .SYNOPSIS
        From lines ee_<name>|<age in seconds>, the databases no env of -EnvNames maps to: Env, AgeHours (whole hours,
        $null = unknown). Other lines are skipped.
    #>
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $Lines,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $EnvNames
    )
    $known = @($EnvNames | ForEach-Object { ConvertTo-DbName -EnvName $_ })
    foreach ($line in $Lines) {
        if ($line -notmatch '^(?<db>ee_[^|]+)\|(?<age>.*)$') { continue }
        $db = $Matches.db
        $age = $Matches.age.Trim()
        if ($db -in $known) { continue }
        [pscustomobject]@{
            Env      = $db -replace '^ee_', '' -replace '_', '-'
            AgeHours = if ($age -match '^\d+$') { [int] [Math]::Floor([long] $age / 3600) } else { $null }
        }
    }
}

function Get-ServerInventory {
    <#
    .SYNOPSIS
        What the nightly cleanup decides about: Envs (rows of Get-DeployedEnvs) and Databases without an env, with their
        age. Run inside Use-DockerEnv. Unlike list, it throws when the databases cannot be listed.
    #>
    param()
    $envs = @(Get-DeployedEnvs -SkipDatabases)
    # A database has no creation time in Postgres; its PG_VERSION file does.
    $lines = @(Invoke-PlatformSql -Sql "SELECT datname, EXTRACT(EPOCH FROM now() - (pg_stat_file('base/' || oid || '/PG_VERSION')).modification)::bigint FROM pg_database WHERE datname LIKE 'ee\_%' ORDER BY 1;")
    [pscustomobject]@{
        Envs      = $envs
        Databases = @(ConvertFrom-DatabaseAgeLines -Lines $lines -EnvNames @($envs | ForEach-Object Env))
    }
}

function Invoke-EnvDbUpdate {
    <#
    .SYNOPSIS
        New migrations + new seed sets (or seed --restore) on an env's database, with the deployed migrator image
        and the current password. The apps keep running; the password is not rotated.
    #>
    param(
        [Parameter(Mandatory)] [string] $Env,
        [switch] $Restore
    )
    $envName = Get-EnvName -Env $Env
    if ($Restore -and (Test-ProductionEnv -EnvName $envName)) {
        throw "Env '$envName' is production: it has no seed data to restore."
    }
    $state = Get-EnvState -EnvName $envName
    Assert-EnvImages $state
    Start-Platform

    $composeArgs = Get-EnvComposeArgs -EnvName $envName -ComposeFile $state.ComposeFile
    Set-EnvComposeVariablesFromState $state -Password $state.Password
    Invoke-Native 'Apply migrations (efbundle)' { docker compose @composeArgs run --rm migrate }
    Invoke-EnvSeed -EnvName $envName -ComposeArgs $composeArgs -Restore:$Restore
    Invoke-EnvBackfill -ComposeFile $state.ComposeFile -ComposeArgs $composeArgs
    Write-Host ''
    Write-Host "Database $($state.Db) of env '$envName' is up to date." -ForegroundColor Green
}

function Invoke-EnvDbReset {
    <#
    .SYNOPSIS
        Puts an env's database back to the just-deployed state: drop, create (new password), all migrations, all
        seed sets, then recreate api/web with the deployed images, replica counts and keys mode.
    #>
    param([Parameter(Mandatory)] [string] $Env)
    $envName = Get-EnvName -Env $Env
    if (Test-ProductionEnv -EnvName $envName) {
        throw "Env '$envName' is production: its database is not recreated. Repair it forward (a new migration, a script)."
    }
    $state = Get-EnvState -EnvName $envName
    Assert-EnvImages $state
    Start-Platform

    $newPassword = New-DbPassword
    Write-Host "==> Drop database $($state.Db)" -ForegroundColor Cyan
    Invoke-PlatformSql -Sql "DROP DATABASE IF EXISTS `"$($state.Db)`" WITH (FORCE);" | Out-Null
    Set-EnvDatabase -Db $state.Db -Password $newPassword

    $composeArgs = Get-EnvComposeArgs -EnvName $envName -ComposeFile $state.ComposeFile
    Set-EnvComposeVariablesFromState $state -Password $newPassword
    Invoke-Native 'Apply migrations (efbundle)' { docker compose @composeArgs run --rm migrate }
    Invoke-EnvSeed -EnvName $envName -ComposeArgs $composeArgs
    Invoke-Native "Recreate api x$($state.ApiReplicas) + web x$($state.WebReplicas) with the new password" {
        docker compose @composeArgs up --detach --wait --force-recreate --remove-orphans `
            --scale "api=$($state.ApiReplicas)" --scale "web=$($state.WebReplicas)" api web
    }
    $probe = Get-EnvProbe -EnvName $envName -Service api
    Wait-HttpOk @probe
    Invoke-EnvBackfill -ComposeFile $state.ComposeFile -ComposeArgs $composeArgs
    Write-Host ''
    Write-Host "Database $($state.Db) of env '$envName' reset: schema from all migrations, demo data from all seed sets." -ForegroundColor Green
}

function Invoke-EnvDbConnect {
    <#
    .SYNOPSIS
        Prints how to connect to an env's database (as the env role, valid until the next deploy; and as the
        superuser); -Psql opens psql on it inside the platform Postgres container (no port, no password).
    #>
    param(
        [Parameter(Mandatory)] [string] $Env,
        [switch] $Psql
    )
    $envName = Get-EnvName -Env $Env
    $db = ConvertTo-DbName -EnvName $envName
    $container = Get-PlatformPostgresContainer
    if ("$(Invoke-PlatformSql -Sql "SELECT 1 FROM pg_database WHERE datname = '$db';")".Trim() -ne '1') {
        throw "Database $db does not exist. Deploy the env first: ./deploy/deploy.ps1"
    }
    if ($Psql) {
        Write-Host "psql on $db as postgres (\q to quit)" -ForegroundColor Cyan
        docker exec -it $container psql -U postgres -d $db
        return
    }

    $password = Get-RunningApiPassword -EnvName $envName
    if (Test-ServerTarget) {
        # The server's Postgres listens on its own 127.0.0.1 only: an SSH tunnel brings it to a local port.
        $tunnelPort = 25442
        Write-Host "Database $db on the server, through an SSH tunnel (run it, leave it open, connect to localhost:$tunnelPort):" -ForegroundColor Green
        Write-Host "    ssh -N -L ${tunnelPort}:127.0.0.1:5442 $env:EE_SERVER_HOST"
        if ($password) {
            Write-Host '  As the env role (valid until the next deploy or db-reset):'
            Write-Host "    Host=localhost;Port=$tunnelPort;Database=$db;Username=$db;Password=$password"
        }
        else {
            Write-Host '  The env api is not running, so its role password is unknown; use the superuser.' -ForegroundColor Yellow
        }
        Write-Host '  As the superuser: Username=postgres, the password is EE_PG_ADMIN_PASSWORD in .ee/server.env'
        Write-Host "  Without a tunnel or password: ./deploy/db-connect.ps1 -Env $envName -Psql -Server"
        return
    }
    $port = if ($env:EE_PLATFORM_DB_PORT) { $env:EE_PLATFORM_DB_PORT } else { '5442' }
    $admin = if ($env:EE_PG_ADMIN_PASSWORD) { $env:EE_PG_ADMIN_PASSWORD } else { 'postgres' }
    Write-Host "Database $db on localhost:$port" -ForegroundColor Green
    if ($password) {
        Write-Host '  As the env role (valid until the next deploy or db-reset):'
        Write-Host "    Host=localhost;Port=$port;Database=$db;Username=$db;Password=$password"
    }
    else {
        Write-Host '  The env api is not running, so its role password is unknown; use the superuser.' -ForegroundColor Yellow
    }
    Write-Host '  As the superuser (local only):'
    Write-Host "    Host=localhost;Port=$port;Database=$db;Username=postgres;Password=$admin"
    Write-Host "  Without a port or password: ./deploy/db-connect.ps1 -Env $envName -Psql"
}

function Get-EnvsOfBranch {
    <#
    .SYNOPSIS
        Names of the envs deployed from exactly this branch (case-sensitive, orphan databases skipped). An empty branch
        is refused: an empty filter would select every env.
    #>
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Rows,
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Branch
    )
    if ([string]::IsNullOrWhiteSpace($Branch)) { throw 'The branch is empty: refusing to select every env.' }
    @($Rows | Where-Object { -not $_.Orphan -and $_.Branch -ceq $Branch } | ForEach-Object { $_.Env })
}

function Invoke-EnvDestroy {
    <#
    .SYNOPSIS
        -Env: removes one env (see Invoke-SingleEnvDestroy). -Branch: removes every env deployed from that branch (exact
        name, read from the ee.branch label); none is a success. This is what closing a pull request calls.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Env')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Env')] [string] $Env,
        [Parameter(Mandatory, ParameterSetName = 'Branch')] [AllowEmptyString()] [string] $Branch,
        # With -Env: the branch that asks (CI). An env of another branch needs -Force, as it does for deploy.
        [Parameter(ParameterSetName = 'Env')] [string] $AsBranch,
        # With -Env: the deploy time (label ee.deployed-at) the caller decided about; an env deployed since then stays.
        [Parameter(ParameterSetName = 'Env')] [string] $IfDeployedAt,
        [switch] $Force
    )
    if ($PSCmdlet.ParameterSetName -eq 'Env') {
        if ($IfDeployedAt) {
            $times = @(Get-EnvContainers -EnvName (Get-EnvName -Env $Env) | ForEach-Object { $_.Labels['ee.deployed-at'] } | Where-Object { $_ })
            if (@($times | Where-Object { $_ -ne $IfDeployedAt }).Count) {
                throw "Env '$Env' was deployed again since $IfDeployedAt; it is left alone."
            }
        }
        if ($AsBranch) {
            $owner = Get-EnvOwner @(Get-EnvContainers -EnvName (Get-EnvName -Env $Env))
            if ($owner -and $owner -ne $AsBranch -and -not $Force) {
                throw "Env '$Env' was deployed from branch '$owner' (you are destroying it from '$AsBranch'). Use -Force to remove it."
            }
        }
        Invoke-SingleEnvDestroy -Env $Env -Force:$Force
        return
    }

    $names = @(Get-EnvsOfBranch -Rows @(Get-DeployedEnvs) -Branch $Branch)
    if ($names.Count -eq 0) {
        Write-Host "No env was deployed from branch '$Branch': nothing to remove." -ForegroundColor Green
        return
    }
    foreach ($name in $names) { Invoke-SingleEnvDestroy -Env $name -Force:$Force }
}

function Invoke-SingleEnvDestroy {
    <#
    .SYNOPSIS
        Removes everything of an env: containers, network, volumes, database, role, worktree, .ee/envs/<env>,
        wt-<env> images.
        Every step tolerates "already gone", so a half-deployed env can be destroyed too.
    #>
    param(
        [Parameter(Mandatory)] [string] $Env,
        # Required for a production env: its data cannot be made again.
        [switch] $Force
    )
    $envName = Get-EnvName -Env $Env
    if (-not $Force -and (Test-ProductionEnv -EnvName $envName)) {
        throw "Env '$envName' is production and its data would be lost. If you mean it: add -Force."
    }
    $db = ConvertTo-DbName -EnvName $envName
    $root = Get-RepoRoot

    # The project name is enough: compose finds containers, networks and volumes by their project label.
    Invoke-Native "Remove containers, network and volumes of ee-$envName" {
        docker compose -p "ee-$envName" down --volumes --remove-orphans
    }

    Start-Platform
    Write-Host "==> Drop database and role $db" -ForegroundColor Cyan
    Invoke-PlatformSql -Sql "DROP DATABASE IF EXISTS `"$db`" WITH (FORCE);`nDROP ROLE IF EXISTS `"$db`";" | Out-Null

    $worktree = Get-WorktreePath -EnvName $envName
    Write-Host "==> Remove worktree .ee/worktrees/$envName" -ForegroundColor Cyan
    if (Test-Path (Join-Path $worktree '.git')) { git -C $root worktree remove --force $worktree }
    git -C $root worktree prune
    if (Test-Path $worktree) { Remove-Item -Recurse -Force $worktree }

    $files = Get-EnvFilesPath -EnvName $envName
    Write-Host "==> Remove generated files .ee/envs/$envName" -ForegroundColor Cyan
    if (Test-Path $files) { Remove-Item -Recurse -Force $files }

    Write-Host "==> Remove images ee/*:wt-$envName" -ForegroundColor Cyan
    foreach ($image in $script:EnvImages.Keys) {
        if (Test-DockerImage "ee/${image}:wt-$envName") { docker image rm "ee/${image}:wt-$envName" | Out-Null }
    }

    Write-Host ''
    Write-Host "Env '$envName' destroyed." -ForegroundColor Green
    Write-Host "Images ee/*:<sha12> stay (shared by envs on the same commit). Remove unused ones: ./deploy/prune-images.ps1"
}

function Select-UnusedEnvImages {
    <#
    .SYNOPSIS
        From image references (repo:tag), the ee/* ones whose tag no deployed env uses. The tag, not a running
        container, decides: the migrator of a deployed env has no container (migrate/seed run with --rm) but
        db-update and db-reset need it. Untagged images (<none>) are skipped.
        -Prefix: the repository prefix of the env images: ee locally, the registry path (EE_REGISTRY) on a server.
    #>
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $Images,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $UsedTags,
        [string] $Prefix = 'ee'
    )

    $pattern = '^' + [regex]::Escape($Prefix) + '/[^/:]+:(?<tag>.+)$'
    foreach ($image in $Images) {
        if ($image -notmatch $pattern) { continue }
        $tag = $Matches.tag
        if ($tag -eq '<none>' -or $tag -in $UsedTags) { continue }
        $image
    }
}

function Invoke-EnvImagePrune {
    <#
    .SYNOPSIS
        Removes ee/* images whose tag no deployed env (any container labelled ee.env) uses. On a server: the images the
    server pulled from the registry (the registry itself keeps them).
        -DryRun removes nothing. -PassThru returns the removed (dry run: removable) image references.
    #>
    param(
        [switch] $DryRun,
        [switch] $PassThru
    )
    $prefix = if (Test-ServerTarget) { $env:EE_REGISTRY } else { 'ee' }
    $pattern = '^' + [regex]::Escape($prefix) + '/[^/:]+:(?<tag>.+)$'
    $used = @(docker ps -a --filter 'label=ee.env' --format '{{.Image}}')
    # Unreadable is not "no env uses an image": every image would be unused.
    if ($LASTEXITCODE -ne 0) { throw "docker ps failed (exit code $LASTEXITCODE): cannot tell which images are in use." }
    $usedTags = @($used | Where-Object { $_ -match $pattern } | ForEach-Object { $Matches.tag } | Sort-Object -Unique)
    $images = @(docker images "$prefix/*" --format '{{.Repository}}:{{.Tag}}')
    if ($LASTEXITCODE -ne 0) { throw "docker images failed (exit code $LASTEXITCODE): cannot list the images." }
    $unused = @(Select-UnusedEnvImages -Images $images -UsedTags $usedTags -Prefix $prefix)

    Write-Host "Tags in use by deployed envs: $(if ($usedTags) { $usedTags -join ', ' } else { '(none)' })"
    if ($unused.Count -eq 0) {
        Write-Host 'No unused ee/* images.' -ForegroundColor Green
        return
    }
    if ($DryRun) {
        Write-Host "Would remove $($unused.Count) image(s): $($unused -join ', ')"
    }
    else {
        foreach ($image in $unused) {
            Invoke-Native "Remove image $image" { docker image rm $image } | Out-Null
        }
        Write-Host "Removed $($unused.Count) image(s). Docker frees the space of layers no other image shares." -ForegroundColor Green
    }
    if ($PassThru) { $unused }
}

Export-ModuleMember -Function Get-EnvName, ConvertTo-DbName, New-DbPassword, Get-RepoRoot, Resolve-Commit,
Invoke-Native, Use-DockerEnv, Invoke-PlatformCompose, Start-Platform, Invoke-PlatformSql, Get-EnvContainers,
Get-RunningApiPassword, Get-WorktreePath, Get-EnvComposeArgs, Set-EnvComposeVariables, Invoke-EnvDeploy,
Get-EnvState, Get-DeployedEnvs, Invoke-EnvDbUpdate, Invoke-EnvDbReset, Invoke-EnvDbConnect, Invoke-EnvDestroy, Get-EnvsOfBranch,
Select-UnusedEnvImages, Invoke-EnvImagePrune, Get-DeclaredFlags, ConvertTo-FlagOverrides, ConvertTo-FlagsLabel,
ConvertFrom-FlagsLabel, Get-FlagsEnvFileContent, Write-EnvFlagFiles, Assert-EnvOwner, Test-ProductionEnv, Test-ComposeHasService, Assert-ProductionDeployIsClean, Get-LatencySummary,
Format-LatencySummary, Format-BackfillLogLine, Invoke-EnvBackfillRun, ConvertFrom-DatabaseAgeLines, Get-ServerInventory

# Tests of the server mode of the deploy scripts (-Server): settings, the engine per step, the platform override.
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"; the htpasswd tests need Docker, others do not.

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Server.psm1" -Force
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force

    $script:root = Resolve-Path "$PSScriptRoot/../.."
    # The tests must not depend on the shell that runs them.
    $script:savedEnv = @{}
    Get-ChildItem env: | Where-Object { $_.Name -like 'EE_*' -or $_.Name -in 'DOCKER_HOST', 'DOCKER_CONTEXT' } |
        ForEach-Object { $script:savedEnv[$_.Name] = $_.Value; Remove-Item "env:$($_.Name)" }

    $script:file = @{
        EE_SERVER_HOST = 'ee-server'; EE_DOMAIN = 'preview.example.test'; EE_REGISTRY = 'ghcr.io/someone/ee'
        EE_BASIC_AUTH_USER = 'qa'; EE_BASIC_AUTH_PASSWORD = 'secret'
    }
    $script:platformFile = $script:file + @{ EE_PG_ADMIN_PASSWORD = 'pg'; EE_DNS_TOKEN = 'token'; EE_ACME_EMAIL = 'me@example.test' }

    # The command lines of Traefik in a compose file: "- --flag" entries of its `command:` list.
    function script:Get-TraefikFlags([string] $Path) {
        $inCommand = $false
        foreach ($line in Get-Content -LiteralPath $Path) {
            if ($line -match '^    command:\s*$') { $inCommand = $true; continue }
            if ($inCommand -and $line -match '^\s+- (--\S+)') { $Matches[1]; continue }
            if ($inCommand -and $line -match '^\s*#') { continue }
            if ($inCommand) { $inCommand = $false }
        }
    }
}

AfterAll {
    Get-ChildItem env: | Where-Object { $_.Name -like 'EE_*' -or $_.Name -in 'DOCKER_HOST', 'DOCKER_CONTEXT' } |
        ForEach-Object { Remove-Item "env:$($_.Name)" }
    foreach ($name in $script:savedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $script:savedEnv[$name]) }
}

Describe 'Read-ServerSettings' {
    It 'reads a password with $, #, = and a space literally' {
        $path = Join-Path $TestDrive 'server.env'
        Set-Content -LiteralPath $path -Value @('# a comment', 'EE_BASIC_AUTH_PASSWORD=p$a#s=s w', '', 'EE_DOMAIN=preview.example.test')
        $settings = Read-ServerSettings -Path $path
        $settings.EE_BASIC_AUTH_PASSWORD | Should -BeExactly 'p$a#s=s w'
        $settings.EE_DOMAIN | Should -BeExactly 'preview.example.test'
        $settings.Keys | Should -Not -Contain '# a comment'
    }
}

Describe 'Resolve-ServerSettings' {
    It 'names every missing setting at once' {
        { Resolve-ServerSettings -File @{} -Environment @{} } | Should -Throw -ExpectedMessage '*EE_SERVER_HOST*EE_DOMAIN*EE_REGISTRY*EE_BASIC_AUTH_USER*EE_BASIC_AUTH_PASSWORD*'
    }

    It 'asks the platform for three more' {
        { Resolve-ServerSettings -File $script:file -Environment @{} -Platform } |
            Should -Throw -ExpectedMessage '*EE_PG_ADMIN_PASSWORD*EE_DNS_TOKEN*EE_ACME_EMAIL*'
        (Resolve-ServerSettings -File $script:platformFile -Environment @{} -Platform).EE_DNS_TOKEN | Should -Be 'token'
    }

    It 'prefers a non-empty environment value to the file, an empty one does not count' {
        $resolved = Resolve-ServerSettings -File $script:file -Environment @{ EE_DOMAIN = 'other.example.test'; EE_REGISTRY = '' }
        $resolved.EE_DOMAIN | Should -Be 'other.example.test'
        $resolved.EE_REGISTRY | Should -Be 'ghcr.io/someone/ee'
    }

    It 'uses the Let''s Encrypt staging server and its own certificate file for the platform when asked' {
        $staging = Resolve-ServerSettings -File ($script:platformFile + @{ EE_ACME_STAGING = 'true' }) -Environment @{} -Platform
        $staging.EE_ACME_CA | Should -BeLike '*acme-staging-v02*'
        $staging.EE_ACME_FILE | Should -Be 'acme-staging.json'
        $production = Resolve-ServerSettings -File $script:platformFile -Environment @{} -Platform
        $production.EE_ACME_CA | Should -Be 'https://acme-v02.api.letsencrypt.org/directory'
        $production.EE_ACME_FILE | Should -Be 'acme-production.json'
    }
}

Describe 'Use-DockerEnv -Server' {
    It 'fails on missing settings before any docker call' {
        Mock docker { } -ModuleName EphemeralEnvs.Deploy
        { Use-DockerEnv -Server -SettingsPath (Join-Path $TestDrive 'none.env') { 'ran' } } |
            Should -Throw -ExpectedMessage '*EE_SERVER_HOST*'
        Should -Invoke docker -Times 0 -Exactly -ModuleName EphemeralEnvs.Deploy
    }

    It 'leaves the caller''s DOCKER_HOST and EE_* variables as they were' {
        $env:DOCKER_HOST = 'ssh://elsewhere'
        try {
            Mock docker { $global:LASTEXITCODE = 0; 'linux' } -ModuleName EphemeralEnvs.Deploy
            $path = Join-Path $TestDrive 'ok.env'
            Set-Content -LiteralPath $path -Value ($script:file.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
            $inside = Use-DockerEnv -Server -SettingsPath $path { "$env:DOCKER_HOST|$env:EE_TARGET|$env:EE_DOMAIN|$env:EE_PROXY_PORT" }
            $inside | Should -Be 'ssh://ee-server|server|preview.example.test|80'
            $env:DOCKER_HOST | Should -Be 'ssh://elsewhere'
            $env:EE_TARGET | Should -BeNullOrEmpty
            $env:EE_DOMAIN | Should -BeNullOrEmpty
        }
        finally { Remove-Item env:DOCKER_HOST -ErrorAction SilentlyContinue }
    }
}

Describe 'Invoke-LocalEngine' {
    It 'runs against the local engine and puts the remote one back' {
        Mock Test-DockerContext { $true } -ModuleName EphemeralEnvs.Server
        $env:DOCKER_HOST = 'ssh://ee-server'
        try {
            $inside = Invoke-LocalEngine { "$env:DOCKER_HOST|$env:DOCKER_CONTEXT" }
            $inside | Should -Be '|desktop-linux'
            $env:DOCKER_HOST | Should -Be 'ssh://ee-server'
        }
        finally { Remove-Item env:DOCKER_HOST -ErrorAction SilentlyContinue }
    }

    It 'sets no context when there is no desktop-linux (a CI runner)' {
        Mock Test-DockerContext { $false } -ModuleName EphemeralEnvs.Server
        (Invoke-LocalEngine { "$env:DOCKER_CONTEXT" }) | Should -BeNullOrEmpty
    }
}

Describe 'deploy/platform/compose.server.yml' {
    BeforeAll {
        $script:serverCompose = Join-Path $script:root 'deploy/platform/compose.server.yml'
    }

    It 'repeats every Traefik flag of the base file (compose replaces a command list, so a missing one would be lost)' {
        $base = @(Get-TraefikFlags (Join-Path $script:root 'deploy/platform/compose.yml'))
        $server = @(Get-TraefikFlags $script:serverCompose)
        $base.Count | Should -BeGreaterThan 3
        foreach ($flag in $base) { $server | Should -Contain $flag }
    }

    It 'has a router of its own, so Traefik makes no default router that would expose its API, and it serves nothing' {
        Get-Content -Raw $script:serverCompose | Should -Match 'routers\.platform\.service=noop@internal'
    }

    It 'asks for the wildcard certificate on the router that always exists (entrypoint-level settings were not applied)' {
        $text = Get-Content -Raw $script:serverCompose
        $text | Should -Match 'routers\.platform\.tls\.certresolver=le'
        $text | Should -Match 'routers\.platform\.tls\.domains\[0\]\.main=\*\.\$\{EE_DOMAIN'
    }

    It 'takes the passwords from the settings and has no default for them' {
        $text = Get-Content -Raw $script:serverCompose
        $text | Should -Match 'POSTGRES_PASSWORD: \$\{EE_PG_ADMIN_PASSWORD:\?'
        $text | Should -Match 'basicauth\.users=\$\{EE_BASIC_AUTH_USERS:\?'
        $text | Should -Match 'HETZNER_API_TOKEN: \$\{EE_DNS_TOKEN:\?'
    }
}

Describe 'New-BasicAuthUsers' {
    # Needs Docker; skipped (not failed) where there is none.
    It 'makes a bcrypt line that htpasswd accepts for a password with $, # and a space' {
        $engine = $null
        if (Get-Command docker -ErrorAction SilentlyContinue) {
            try { $engine = Invoke-LocalEngine { docker info --format '{{.OSType}}' 2>$null } } catch { Write-Verbose "No answer from the local engine: $_" }
        }
        if ("$engine".Trim() -ne 'linux') { Set-ItResult -Skipped -Because 'no Linux Docker engine'; return }

        $password = 'p$a#s=s w'
        $line = Invoke-LocalEngine { New-BasicAuthUsers -User 'qa' -Password $password }
        $line | Should -Match '^qa:\$2[aby]\$'
        # bcrypt cost 12 (htpasswd's default is 5, too cheap against guessing).
        $line | Should -Match '^qa:\$2[aby]\$12\$'
        $line | Should -Not -Match '\s'

        # The hash really belongs to that password (the same image checks it).
        $env:EE_T_LINE = $line
        $env:EE_T_PASSWORD = $password
        try {
            $verdict = Invoke-LocalEngine {
                docker run --rm --env EE_T_LINE --env EE_T_PASSWORD httpd:2.4-alpine `
                    sh -c 'echo "$EE_T_LINE" > /t; printf %s "$EE_T_PASSWORD" | htpasswd -iv /t qa' 2>&1
            }
        }
        finally { Remove-Item env:EE_T_LINE, env:EE_T_PASSWORD -ErrorAction SilentlyContinue }
        "$verdict" | Should -BeLike '*correct*'
    }
}

Describe 'Env addresses and images per target' {
    BeforeEach {
        foreach ($n in 'EE_TARGET', 'EE_DOMAIN', 'EE_PROXY_PORT', 'EE_REGISTRY', 'EE_BASIC_AUTH_USER', 'EE_BASIC_AUTH_PASSWORD', 'EE_ACME_STAGING') { Remove-Item "env:$n" -ErrorAction SilentlyContinue }
    }
    BeforeAll {
        function script:Use-ServerTarget([string] $Staging = '') {
            $env:EE_TARGET = 'server'; $env:EE_DOMAIN = 'preview.example.test'; $env:EE_PROXY_PORT = '80'
            $env:EE_REGISTRY = 'ghcr.io/someone/ee'; $env:EE_BASIC_AUTH_USER = 'qa'; $env:EE_BASIC_AUTH_PASSWORD = 'p$a#s=s w'
            if ($Staging) { $env:EE_ACME_STAGING = $Staging }
        }
        function script:Use-LocalTarget { $env:EE_DOMAIN = 'localhost'; $env:EE_PROXY_PORT = '8080' }
    }

    It 'Get-ImageRef: ee/image:tag locally, registry/image:tag on a server' {
        Use-LocalTarget
        Get-ImageRef -Image api -Tag abc123 | Should -Be 'ee/api:abc123'
        Use-ServerTarget
        Get-ImageRef -Image migrator -Tag abc123 | Should -Be 'ghcr.io/someone/ee/migrator:abc123'
    }

    It 'Get-EnvUrls: https on the server, the browser reaches the API under /_api of the Web' {
        Use-ServerTarget
        $urls = Get-EnvUrls -EnvName x
        $urls.Web | Should -Be 'https://x.preview.example.test'
        $urls.Api | Should -Be 'https://x-api.preview.example.test'
        $urls.BrowserApi | Should -Be 'https://x.preview.example.test/_api'
    }

    It 'Get-EnvUrls: plain http on localhost and the proxy port, the browser calls the API host directly' {
        Use-LocalTarget
        $urls = Get-EnvUrls -EnvName x
        $urls.Web | Should -Be 'http://x.localhost:8080'
        $urls.Api | Should -Be 'http://x-api.localhost:8080'
        $urls.BrowserApi | Should -Be 'http://x-api.localhost:8080'
    }

    It 'Get-EnvProbe: local = the proxy port with a Host header, as before' {
        Use-LocalTarget
        $probe = Get-EnvProbe -EnvName x -Service api
        $probe.Url | Should -Be 'http://localhost:8080/health/ready'
        $probe.HostName | Should -Be 'x-api.localhost'
        $probe.Headers.Count | Should -Be 0
        $probe.TimeoutSeconds | Should -Be 60
        $probe.SkipCertificateCheck | Should -BeFalse
        (Get-EnvProbe -EnvName x -Service web).Url | Should -Be 'http://localhost:8080/'
    }

    It 'Get-EnvProbe: server = the public URL with the Basic header and time for the first certificate' {
        Use-ServerTarget
        $probe = Get-EnvProbe -EnvName x -Service api
        $probe.Url | Should -Be 'https://x-api.preview.example.test/health/ready'
        $probe.HostName | Should -Be 'x-api.preview.example.test'
        $probe.Headers.Authorization | Should -Be ('Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('qa:p$a#s=s w')))
        $probe.TimeoutSeconds | Should -Be 180
        $probe.SkipCertificateCheck | Should -BeFalse
        (Get-EnvProbe -EnvName x -Service web).Url | Should -Be 'https://x.preview.example.test/'
    }

    It 'Get-EnvProbe: the certificate is not checked only while Let''s Encrypt staging is on' {
        Use-ServerTarget -Staging 'true'
        (Get-EnvProbe -EnvName x -Service web).SkipCertificateCheck | Should -BeTrue
        Use-ServerTarget -Staging 'false'
        (Get-EnvProbe -EnvName x -Service web).SkipCertificateCheck | Should -BeFalse
    }

    It 'Get-EnvComposeArgs adds the server override next to the compose file, only on a server' {
        $file = Join-Path $TestDrive 'env/compose.yml'
        Use-LocalTarget
        Get-EnvComposeArgs -EnvName x -ComposeFile $file | Should -Be @('-p', 'ee-x', '-f', $file)
        Use-ServerTarget
        Get-EnvComposeArgs -EnvName x -ComposeFile $file |
            Should -Be @('-p', 'ee-x', '-f', $file, '-f', (Join-Path $TestDrive 'env/compose.server.yml'))
    }
}

Describe 'Invoke-EnvDeploy on a server' {
    BeforeAll {
        $module = 'EphemeralEnvs.Deploy'
        Mock -ModuleName $module Get-EnvContainers { @() }
        Mock -ModuleName $module Assert-EnvOwner { }
        Mock -ModuleName $module Get-DeclaredFlags { @() }
        Mock -ModuleName $module Update-EnvWorktree { 'C:/nowhere' }
        Mock -ModuleName $module Start-Platform { }
        Mock -ModuleName $module Invoke-Native { }
        Mock -ModuleName $module Write-Host { }
    }
    BeforeEach { $env:EE_TARGET = 'server'; $env:EE_DOMAIN = 'preview.example.test'; $env:EE_REGISTRY = 'ghcr.io/someone/ee' }
    AfterEach { Remove-Item env:EE_TARGET, env:EE_DOMAIN, env:EE_REGISTRY -ErrorAction SilentlyContinue }

    It 'refuses code older than stage 6a (no deploy/env/compose.server.yml) before building anything' {
        Mock -ModuleName $module Get-CodeFileText { if ($Path -eq 'deploy/env/compose.yml') { 'services: {}' } else { $null } }
        { Invoke-EnvDeploy -Committed -Env demo } | Should -Throw '*older than stage 6a*'
        Should -Invoke -ModuleName $module Invoke-Native -Times 0 -ParameterFilter { $Title -like 'Build*' }
    }

    It 'a failed pull tells that the packages must be public' {
        Mock -ModuleName $module Invoke-Native { throw "'Pull images' failed (exit code 18)." } -ParameterFilter { $Title -like 'Pull*' }
        { InModuleScope $module { Invoke-EnvImagePull -ComposeArgs @('-p', 'ee-x') } } | Should -Throw '*public*'
    }
}

Describe 'Every deploy script can target the server' {
    It '<_> has a -Server switch' -ForEach 'deploy', 'destroy', 'list', 'db-update', 'db-reset', 'db-connect', 'backfill', 'prune-images', 'platform' {
        (Get-Command (Join-Path $script:root "deploy/$_.ps1")).Parameters.Keys | Should -Contain 'Server'
    }
}

Describe 'Test-DockerImage' {
    # GitHub's pwsh step ends with `exit $LASTEXITCODE`: a probe for a missing image must not fail the whole step.
    It 'leaves LASTEXITCODE at 0 when the image does not exist' {
        Mock docker { $global:LASTEXITCODE = 1 } -ModuleName EphemeralEnvs.Deploy
        $global:LASTEXITCODE = 0
        InModuleScope EphemeralEnvs.Deploy { Test-DockerImage 'ee/api:wt-nothing' } | Should -BeFalse
        $global:LASTEXITCODE | Should -Be 0
    }

    It 'says true for an existing image' {
        Mock docker { $global:LASTEXITCODE = 0 } -ModuleName EphemeralEnvs.Deploy
        InModuleScope EphemeralEnvs.Deploy { Test-DockerImage 'ee/api:wt-there' } | Should -BeTrue
    }
}

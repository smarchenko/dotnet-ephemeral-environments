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
            try { $engine = Invoke-LocalEngine { docker info --format '{{.OSType}}' 2>$null } } catch { }
        }
        if ("$engine".Trim() -ne 'linux') { Set-ItResult -Skipped -Because 'no Linux Docker engine'; return }

        $password = 'p$a#s=s w'
        $line = Invoke-LocalEngine { New-BasicAuthUsers -User 'qa' -Password $password }
        $line | Should -Match '^qa:\$2[aby]\$'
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

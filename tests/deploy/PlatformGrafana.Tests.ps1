#Requires -Modules Pester
# On the server the platform's `otel` service is Grafana's otel-lgtm; locally it stays the Aspire Dashboard. The merged
# compose files are rendered with `docker compose config` (no engine needed), so an override that merges instead of
# replacing is seen. Spec: docs/superpowers/specs/2026-12-29-stage-o2-grafana-design.md

BeforeAll {
    $script:root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:base = Join-Path $script:root 'deploy/platform/compose.yml'
    $script:server = Join-Path $script:root 'deploy/platform/compose.server.yml'

    $docker = Get-Command docker -ErrorAction SilentlyContinue
    $script:hasCompose = $false
    if ($docker) { $null = & docker compose version 2>$null; $script:hasCompose = $LASTEXITCODE -eq 0 }

    # The merged config of the base file (and the server override) as an object. The settings the override demands
    # (`${EE_X:?}`) get dummy values for the call only.
    function script:Get-PlatformConfig([switch] $Server) {
        $settings = @{
            EE_DOMAIN = 'x.test'; EE_ACME_EMAIL = 'a@x.test'; EE_ACME_CA = 'https://x.test'; EE_ACME_FILE = 'a.json'
            EE_DNS_TOKEN = 't'; EE_PG_ADMIN_PASSWORD = 'p'; EE_BASIC_AUTH_USERS = 'qa:hash'
            EE_GRAFANA_PROVIDER = 'providers: []'; EE_GRAFANA_OVERVIEW = '{}'
        }
        $saved = @{}
        foreach ($name in $settings.Keys) { $saved[$name] = [Environment]::GetEnvironmentVariable($name); [Environment]::SetEnvironmentVariable($name, $settings[$name]) }
        try {
            $files = @('-f', $script:base) + $(if ($Server) { @('-f', $script:server) })
            $json = & docker compose @files config --format json 2>&1
            if ($LASTEXITCODE -ne 0) { throw "docker compose config failed: $json" }
            ($json -join "`n") | ConvertFrom-Json
        }
        finally {
            foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
    }
}

Describe 'deploy/platform/compose.server.yml: otel is Grafana otel-lgtm' {
    It 'sets otel to grafana/otel-lgtm pinned by tag and digest' {
        Get-Content -Raw $script:server | Should -Match '(?m)^\s+image:\s*grafana/otel-lgtm:v?\d+\.\d+\.\d+@sha256:[0-9a-f]{64}\s*$'
    }
    It 'keeps the data in the volume ee-platform-lgtm at /data, limits the memory to 1536m and restarts' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $config = Get-PlatformConfig -Server
        $otel = $config.services.otel
        $data = @($otel.volumes | Where-Object { $_.target -eq '/data' })
        $data.Count | Should -Be 1
        # `source` is the key in the top-level `volumes`; the name that Docker sees is its `name`.
        $config.volumes.($data[0].source).name | Should -Be 'ee-platform-lgtm'
        [long]$otel.mem_limit | Should -Be 1610612736
        $otel.restart | Should -Be 'unless-stopped'
    }
    It 'has no Aspire variable and no port 18888 in the merged service' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $otel = (Get-PlatformConfig -Server).services.otel
        @($otel.environment.PSObject.Properties.Name | Where-Object { $_ -like 'ASPIRE_*' }) | Should -BeNullOrEmpty
        @($otel.ports | Where-Object { $_.target -eq 18888 -or $_.published -eq '18888' }) | Should -BeNullOrEmpty
    }
    It 'publishes only to 127.0.0.1, and Grafana (3000) and OTLP (4317) are among the ports' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $ports = @((Get-PlatformConfig -Server).services.otel.ports)
        $ports.Count | Should -BeGreaterThan 0
        foreach ($port in $ports) { $port.host_ip | Should -Be '127.0.0.1' }
        $ports.target | Should -Contain 3000
        $ports.target | Should -Contain 4317
    }
    It 'has no bind mount (the platform runs on the server''s engine, where a path of this repository does not exist)' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $volumes = @((Get-PlatformConfig -Server).services.otel.volumes)
        foreach ($volume in $volumes) { $volume.type | Should -Be 'volume' }
    }
}

Describe 'deploy/platform/compose.server.yml: nothing of this machine is mounted into otel' {
    # A compose config with a `file:` source is a BIND mount of that path (verified with Compose 2.30.3), and on the server's engine
    # (DOCKER_HOST over SSH) the path of this repository does not exist. A config with an `environment:` source is copied into the
    # container, so it arrives. Docker Desktop shares the Windows drives, so a local run would not show the difference.
    It 'no config of otel has a file source; each takes its content from a variable' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $config = Get-PlatformConfig -Server
        $entries = @($config.services.otel.configs)
        $entries.Count | Should -BeGreaterThan 0
        foreach ($entry in $entries) {
            $source = $config.configs.($entry.source)
            $source.file | Should -BeNullOrEmpty -Because "config $($entry.source) would be a bind mount"
            $source.environment | Should -Match '^EE_GRAFANA_' -Because "config $($entry.source)"
        }
    }
}

Describe 'Invoke-PlatformCompose gives the dashboard files to compose' {
    BeforeAll {
        Import-Module (Join-Path $script:root 'deploy/lib/EphemeralEnvs.Deploy.psm1') -Force
        $script:seen = @()
    }
    BeforeEach {
        $script:seen = @()
        Remove-Item env:EE_GRAFANA_PROVIDER, env:EE_GRAFANA_OVERVIEW -ErrorAction SilentlyContinue
        Mock -ModuleName EphemeralEnvs.Deploy docker {
            $script:seen += [pscustomobject]@{ Provider = $env:EE_GRAFANA_PROVIDER; Overview = $env:EE_GRAFANA_OVERVIEW }
        }
    }
    It 'on a server the variables hold the content of the two files while compose runs' {
        Mock -ModuleName EphemeralEnvs.Deploy Test-ServerTarget { $true }
        Invoke-PlatformCompose up
        $script:seen.Count | Should -Be 1
        $script:seen[0].Provider | Should -Be (Get-Content -Raw -Encoding utf8 (Join-Path $script:root 'deploy/platform/grafana/ee-dashboards.yaml'))
        $script:seen[0].Overview | Should -Be (Get-Content -Raw -Encoding utf8 (Join-Path $script:root 'deploy/platform/grafana/dashboards/ee-overview.json'))
        $script:seen[0].Overview | Should -Match '\$env' -Because 'the dashboard variable must reach compose as it is'
    }
    It 'afterwards the variables are gone again, so they do not leak into the shell' {
        Mock -ModuleName EphemeralEnvs.Deploy Test-ServerTarget { $true }
        Invoke-PlatformCompose up
        $env:EE_GRAFANA_PROVIDER | Should -BeNullOrEmpty
        $env:EE_GRAFANA_OVERVIEW | Should -BeNullOrEmpty
    }
    It 'locally it sets nothing' {
        Mock -ModuleName EphemeralEnvs.Deploy Test-ServerTarget { $false }
        Invoke-PlatformCompose up
        $script:seen[0].Provider | Should -BeNullOrEmpty
        $script:seen[0].Overview | Should -BeNullOrEmpty
    }
}

Describe 'a changed dashboard file recreates otel (compose does not see the content behind an environment: source)' {
    # Compose hashes the service definition, not the content of a config whose source is a variable: after an edit of
    # ee-overview.json only, `up -Recreate` would keep the container and Grafana would go on serving the old file (verified with
    # Compose 2.30.3 on a probe service). A label that holds a hash of the files changes the definition, and so recreates only otel.
    BeforeAll {
        Import-Module (Join-Path $script:root 'deploy/lib/EphemeralEnvs.Deploy.psm1') -Force
        $script:fakeRoot = Join-Path ([IO.Path]::GetTempPath()) "ee-grafana-$([guid]::NewGuid().ToString('N'))"
        $script:hashes = @()
    }
    BeforeEach {
        foreach ($file in 'deploy/platform/grafana/ee-dashboards.yaml', 'deploy/platform/grafana/dashboards/ee-overview.json') {
            $target = Join-Path $script:fakeRoot $file
            New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
            Copy-Item (Join-Path $script:root $file) $target -Force
        }
        $script:hashes = @()
        Remove-Item env:EE_GRAFANA_CONFIG_HASH -ErrorAction SilentlyContinue
        Mock -ModuleName EphemeralEnvs.Deploy Test-ServerTarget { $true }
        Mock -ModuleName EphemeralEnvs.Deploy Get-RepoRoot { $script:fakeRoot }
        Mock -ModuleName EphemeralEnvs.Deploy docker { $script:hashes += $env:EE_GRAFANA_CONFIG_HASH }
    }
    AfterAll { Remove-Item -Recurse -Force $script:fakeRoot -ErrorAction SilentlyContinue }

    It 'compose gets a hash of the files, the same while they do not change' {
        Invoke-PlatformCompose up
        Invoke-PlatformCompose up
        $script:hashes.Count | Should -Be 2
        $script:hashes[0] | Should -Match '^[0-9a-f]{64}$'
        $script:hashes[1] | Should -Be $script:hashes[0]
    }
    It 'the hash changes when the dashboard changes, and when the provider changes' {
        Invoke-PlatformCompose up
        Add-Content (Join-Path $script:fakeRoot 'deploy/platform/grafana/dashboards/ee-overview.json') ' '
        Invoke-PlatformCompose up
        Add-Content (Join-Path $script:fakeRoot 'deploy/platform/grafana/ee-dashboards.yaml') '# changed'
        Invoke-PlatformCompose up
        ($script:hashes | Select-Object -Unique).Count | Should -Be 3
    }
    It 'afterwards the hash variable is gone again' {
        Invoke-PlatformCompose up
        $env:EE_GRAFANA_CONFIG_HASH | Should -BeNullOrEmpty
    }
    It 'the hash is a label of otel, and only of otel' {
        $text = Get-Content -Raw (Join-Path $script:root 'deploy/platform/compose.server.yml')
        $text | Should -Match '(?s)otel:.*?labels:.*?ee\.grafana\.config-hash:\s*\$\{EE_GRAFANA_CONFIG_HASH'
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $env:EE_GRAFANA_CONFIG_HASH = 'abc'
        try { $config = Get-PlatformConfig -Server } finally { Remove-Item env:EE_GRAFANA_CONFIG_HASH }
        $config.services.otel.labels.'ee.grafana.config-hash' | Should -Be 'abc'
        $config.services.traefik.labels.PSObject.Properties.Name | Should -Not -Contain 'ee.grafana.config-hash'
        $config.services.postgres.labels.PSObject.Properties.Name | Should -Not -Contain 'ee.grafana.config-hash'
    }
}

Describe 'deploy/platform/compose.yml: locally nothing changes' {
    It 'still has the Aspire Dashboard with its ports and variables' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $otel = (Get-PlatformConfig).services.otel
        $otel.image | Should -Match 'aspire-dashboard'
        $otel.ports.target | Should -Contain 18888
        $otel.ports.target | Should -Contain 4317
        $otel.environment.PSObject.Properties.Name | Should -Contain 'ASPIRE_DASHBOARD_UNSECURED_ALLOW_ANONYMOUS'
    }
}

Describe 'deploy/platform.ps1 prints the way to Grafana' {
    BeforeAll {
        $script:platformScript = Get-Content -Raw (Join-Path $script:root 'deploy/platform.ps1')
        # The part that runs for `up -Server`: from `if ($Server) {` to its `return`.
        $script:serverPart = [regex]::Match($script:platformScript, '(?s)if \(\$Server\) \{.*?\breturn\b').Value
    }
    It 'for -Server the SSH tunnel has the Grafana forward and its address, and not the Aspire one' {
        $script:serverPart | Should -Not -BeNullOrEmpty
        # The forward follows EE_GRAFANA_PORT (the port compose publishes), 13000 when it is not set.
        $script:serverPart | Should -Match 'EE_GRAFANA_PORT'
        $script:serverPart | Should -Match '13000'
        $script:serverPart | Should -Match '-L 23000:127\.0\.0\.1:\$grafana'
        $script:serverPart | Should -Match 'http://localhost:23000'
        $script:serverPart | Should -Not -Match '28888|18888'
    }
    It 'locally it still prints the Aspire address' {
        $script:platformScript | Should -Match 'Telemetry\s+http://localhost:\$telemetry'
    }
    It 'the help names the Grafana port setting' {
        $script:platformScript | Should -Match 'EE_GRAFANA_PORT'
    }
}

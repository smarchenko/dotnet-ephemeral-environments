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
        $script:serverPart | Should -Match '-L 23000:127\.0\.0\.1:13000'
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

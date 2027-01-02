#Requires -Modules Pester
# The dashboard of stage O2 is a file of the repository: it must parse, filter by the variable `env`, and reach the
# container of the server's otel-lgtm. It is delivered with compose `configs` (compose copies the file into the container),
# not with a bind mount (a `file:` config IS one): the platform runs on the server's engine, where a path of this repository does not exist.
# Spec: docs/superpowers/specs/2026-12-29-stage-o2-grafana-design.md

BeforeAll {
    $script:root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:grafana = Join-Path $script:root 'deploy/platform/grafana'
    $script:provider = Join-Path $script:grafana 'ee-dashboards.yaml'
    $script:dashboards = Join-Path $script:grafana 'dashboards'

    $docker = Get-Command docker -ErrorAction SilentlyContinue
    $script:hasCompose = $false
    if ($docker) { $null = & docker compose version 2>$null; $script:hasCompose = $LASTEXITCODE -eq 0 }

    # The merged config of the platform files for the server, as an object (dummy values for the settings it demands).
    function script:Get-ServerConfig {
        $settings = @{
            EE_DOMAIN = 'x.test'; EE_ACME_EMAIL = 'a@x.test'; EE_ACME_CA = 'https://x.test'; EE_ACME_FILE = 'a.json'
            EE_DNS_TOKEN = 't'; EE_PG_ADMIN_PASSWORD = 'p'; EE_BASIC_AUTH_USERS = 'qa:hash'
            EE_GRAFANA_PROVIDER = 'providers: []'; EE_GRAFANA_OVERVIEW = '{}'
        }
        $saved = @{}
        foreach ($name in $settings.Keys) { $saved[$name] = [Environment]::GetEnvironmentVariable($name); [Environment]::SetEnvironmentVariable($name, $settings[$name]) }
        try {
            $json = & docker compose -f (Join-Path $script:root 'deploy/platform/compose.yml') -f (Join-Path $script:root 'deploy/platform/compose.server.yml') config --format json 2>&1
            if ($LASTEXITCODE -ne 0) { throw "docker compose config failed: $json" }
            ($json -join "`n") | ConvertFrom-Json
        }
        finally {
            foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
    }

    # Every panel with a query, also inside collapsed rows.
    function script:Get-QueryPanels($Panels) {
        foreach ($panel in @($Panels)) {
            if ($panel.panels) { Get-QueryPanels $panel.panels }
            elseif ($panel.targets) { $panel }
        }
    }
}

Describe 'deploy/platform/grafana dashboards' {
    It 'has at least one dashboard file' {
        @(Get-ChildItem -Path $script:dashboards -Filter *.json -ErrorAction SilentlyContinue).Count | Should -BeGreaterThan 0
    }

    It 'every dashboard file parses and has a unique uid, a title and a template variable env' {
        $uids = @()
        foreach ($file in Get-ChildItem -Path $script:dashboards -Filter *.json -ErrorAction SilentlyContinue) {
            $dashboard = Get-Content -Raw $file.FullName | ConvertFrom-Json
            $dashboard.uid | Should -Not -BeNullOrEmpty -Because $file.Name
            $dashboard.title | Should -Not -BeNullOrEmpty -Because $file.Name
            @($dashboard.templating.list.name) | Should -Contain 'env' -Because $file.Name
            $uids += $dashboard.uid
        }
        $uids.Count | Should -BeGreaterThan 0
        @($uids | Select-Object -Unique).Count | Should -Be $uids.Count
    }

    It 'the Loki selector of ee-overview stays valid while the variable env is empty (Loki rejects a selector whose every matcher can match nothing)' {
        $dashboard = Get-Content -Raw (Join-Path $script:dashboards 'ee-overview.json') | ConvertFrom-Json
        $loki = @(Get-QueryPanels $dashboard.panels | Where-Object { $_.datasource.type -eq 'loki' })
        $loki.Count | Should -BeGreaterThan 0
        foreach ($panel in $loki) {
            foreach ($target in $panel.targets) { $target.expr | Should -Match 'service_name=~"\.\+"' -Because "panel '$($panel.title)'" }
        }
    }

    It 'every query of ee-overview uses the variable env' {
        $path = Join-Path $script:dashboards 'ee-overview.json'
        Test-Path $path | Should -BeTrue
        $dashboard = Get-Content -Raw $path | ConvertFrom-Json
        $panels = @(Get-QueryPanels $dashboard.panels)
        $panels.Count | Should -BeGreaterThan 0
        foreach ($panel in $panels) {
            foreach ($target in $panel.targets) {
                ($target | ConvertTo-Json -Depth 10) | Should -Match '\$(env\b|\{env\})' -Because "panel '$($panel.title)'"
            }
        }
    }
}

Describe 'the dashboard reaches the container of the server' {
    It 'the provider file points at the folder that the configs put the dashboard in' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        Test-Path $script:provider | Should -BeTrue
        $path = [regex]::Match((Get-Content -Raw $script:provider), '(?m)^\s*path:\s*(\S+)\s*$').Groups[1].Value
        $path | Should -Not -BeNullOrEmpty
        $targets = @((Get-ServerConfig).services.otel.configs.target)
        $targets | Should -Contain "$path/ee-overview.json"
    }

    It 'the provider file is read where Grafana looks for provider files' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        @((Get-ServerConfig).services.otel.configs.target) |
            Should -Contain '/otel-lgtm/grafana/conf/provisioning/dashboards/ee-dashboards.yaml'
    }

    It 'both files are configs of the service whose content comes from variables (copied into the container), not from a file path (a bind mount)' {
        if (-not $script:hasCompose) { Set-ItResult -Skipped -Because 'no docker compose'; return }
        $config = Get-ServerConfig
        $entries = @($config.services.otel.configs)
        # At least the provider and the overview: the way to add a dashboard (docs/grafana.md) adds more.
        $entries.Count | Should -BeGreaterOrEqual 2
        $entries.target | Should -Contain '/otel-lgtm/grafana/conf/provisioning/dashboards/ee-dashboards.yaml'
        $entries.target | Should -Contain '/var/lib/ee-dashboards/ee-overview.json'
        foreach ($entry in $entries) {
            $config.configs.($entry.source).environment | Should -Match '^EE_GRAFANA_'
            $config.configs.($entry.source).file | Should -BeNullOrEmpty
        }
    }
}

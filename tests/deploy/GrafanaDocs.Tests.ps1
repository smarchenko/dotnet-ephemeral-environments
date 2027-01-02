#Requires -Modules Pester
# The docs of stage O2: what Grafana on the server is, how to open it, what to try; and that the other docs agree.
# Spec: docs/superpowers/specs/2026-12-29-stage-o2-grafana-design.md

BeforeAll {
    $script:root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    function script:Read-Doc([string] $Name) { Get-Content -Raw (Join-Path $script:root $Name) }
}

Describe 'docs/grafana.md' {
    BeforeAll { $script:text = Read-Doc 'docs/grafana.md' }
    It 'says how to open it, what to try and what is not set up' {
        $script:text | Should -Match '(?mi)^#+ .*open'
        $script:text | Should -Match '(?mi)^#+ .*try'
        $script:text | Should -Match '(?mi)^#+ .*not set up'
    }
    It 'gives the address through the tunnel and tells how to turn a dashboard of the UI into a file of the repository' {
        $script:text | Should -Match 'http://localhost:23000'
        $script:text | Should -Match 'deploy/platform/grafana/dashboards'
    }
}

Describe 'the other docs agree with Grafana on the server' {
    It 'server.md has the Grafana forward and address, and no Aspire address of the server' {
        $text = Read-Doc 'docs/server.md'
        $text | Should -Match '-L 23000:127\.0\.0\.1:13000'
        $text | Should -Match 'http://localhost:23000'
        $text | Should -Not -Match '28888'
    }
    It 'environments.md no longer says that stored telemetry comes in O2, and says that on the server it is Grafana' {
        $text = Read-Doc 'docs/environments.md'
        $text | Should -Not -Match 'Stored telemetry comes with Grafana in O2'
        $text | Should -Match 'grafana\.md'
    }
    It 'environments.md no longer promises a Collector for the name otel' {
        (Read-Doc 'docs/environments.md') | Should -Not -Match 'a Collector may take over the name later'
    }
}

#Requires -Modules Pester
# The docs say how to run the image checks and how to add an exception. Spec: docs/superpowers/specs/2026-12-21-stage-5b-2-image-scans-design.md

BeforeAll {
    $script:dev = Get-Content -Raw (Join-Path $PSScriptRoot '../../docs/development.md')
}

Describe 'docs/development.md' {
    It 'mentions <_>' -ForEach 'tools/image-check.ps1', 'image-checks', '.trivyignore.yaml', 'expired_at', 'hadolint ignore' {
        $script:dev | Should -Match ([regex]::Escape($_))
    }
    It 'has a section Image checks' {
        $script:dev | Should -Match '(?m)^### Image checks\s*$'
    }
    It 'says that green means no unexcepted fixable findings' {
        $script:dev | Should -Match 'unexcepted fixable HIGH or CRITICAL'
    }
    It 'no longer says that no check builds the Dockerfiles' {
        $script:dev | Should -Not -Match 'no check builds the Dockerfiles'
    }
}

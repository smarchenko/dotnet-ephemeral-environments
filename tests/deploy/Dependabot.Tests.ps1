#Requires -Modules Pester
# Dependabot's version updates, and the preview jobs that must not run on its pull requests (they get no secrets).
# Spec: docs/superpowers/specs/2026-12-17-stage-5b-1-security-scans-design.md

BeforeAll {
    $root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $config = Join-Path $root '.github/dependabot.yml'
    $script:entries = @()
    if (Test-Path -LiteralPath $config) {
        $text = (Get-Content -Raw -LiteralPath $config) -replace "`r", ''
        $script:entries = @($text -split '(?m)^  - package-ecosystem: ' | Select-Object -Skip 1)
    }
    function script:Get-Entry([string] $Ecosystem) {
        $script:entries | Where-Object { ($_ -split "`n")[0].Trim() -eq $Ecosystem }
    }

    $preview = (Get-Content -Raw -LiteralPath (Join-Path $root '.github/workflows/preview.yml')) -replace "`r", ''
    function script:Get-JobCondition([string] $Job) {
        if ($preview -match "(?m)^  ${Job}:\n    if: >-\n(?<if>(?:      .*\n)+)") { $Matches.if }
    }
}

Describe '.github/dependabot.yml' {
    It 'watches exactly four ecosystems' {
        @($script:entries | ForEach-Object { ($_ -split "`n")[0].Trim() } | Sort-Object) -join ',' |
            Should -Be 'docker,github-actions,npm,nuget'
    }
    It '<Ecosystem> looks in <Directory>' -ForEach @(
        @{ Ecosystem = 'github-actions'; Directory = 'directory: /' }
        @{ Ecosystem = 'nuget'; Directory = 'directory: /' }
        @{ Ecosystem = 'npm'; Directory = 'directory: /tests/bruno' }
        @{ Ecosystem = 'docker'; Directory = "directories:`n      - /src/EphemeralEnvs.Api`n      - /src/EphemeralEnvs.DbTool`n      - /src/EphemeralEnvs.Web" }
    ) {
        Get-Entry $Ecosystem | Should -Match ('(?m)^    ' + [regex]::Escape($Directory) + '$')
    }
    It '<_> is weekly, groups minor and patch, and waits 7 days after a release' -ForEach 'github-actions', 'nuget', 'npm', 'docker' {
        $entry = Get-Entry $_
        $entry | Should -Match '(?m)^      interval: weekly$'
        $entry | Should -Match '(?m)^        update-types: \[minor, patch\]$'
        $entry | Should -Match '(?m)^    cooldown:\n      default-days: 7$'
    }
    # No check builds the Dockerfiles: a new .NET major would pass the CI and break every preview deploy after the merge.
    It 'does not propose a new major of the base images' {
        Get-Entry 'docker' | Should -Match ('(?m)^    ignore:\n      - dependency-name: "\*"\n        update-types: \["version-update:semver-major"\]$')
    }
    # Microsoft.* 11 builds only with .NET 11 (OpenAPI tool, logging generator): a major pull request is red until the whole move to a new .NET.
    It 'does not propose a new major of the NuGet packages' {
        Get-Entry 'nuget' | Should -Match ('(?m)^    ignore:\n      - dependency-name: "\*"\n        update-types: \["version-update:semver-major"\]$')
    }
}

Describe 'preview.yml on a pull request of Dependabot' {
    It 'does not deploy, and the button works as before' {
        Get-JobCondition 'deploy' | Should -BeExactly (@(
                "      (github.event_name == 'workflow_dispatch' && inputs.action == 'deploy') ||"
                "      (github.event_name == 'pull_request' && github.event.action == 'synchronize' &&"
                "       github.event.pull_request.user.login != 'dependabot[bot]' &&"
                "       github.event.pull_request.head.repo.full_name == github.repository)"
                '') -join "`n")
    }
    It 'does not destroy, and the button works as before' {
        Get-JobCondition 'destroy' | Should -BeExactly (@(
                "      (github.event_name == 'workflow_dispatch' && inputs.action == 'destroy') ||"
                "      (github.event_name == 'pull_request' && github.event.action == 'closed' &&"
                "       github.event.pull_request.user.login != 'dependabot[bot]' &&"
                "       github.event.pull_request.head.repo.full_name == github.repository)"
                '') -join "`n")
    }
}

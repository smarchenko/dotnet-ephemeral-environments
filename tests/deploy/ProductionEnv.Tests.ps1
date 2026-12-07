# Unit tests of how the deploy scripts treat a production env. No Docker: everything that would touch Docker, the
# database or the env's files is mocked, so a lost guard fails the test instead of destroying a real env.
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force
}

Describe 'Test-ProductionEnv' {
    It 'is true for <Name>' -ForEach @(@{ Name = 'prod' }, @{ Name = 'production' }, @{ Name = 'PROD' }) {
        Test-ProductionEnv -EnvName $Name | Should -BeTrue
    }

    It 'is false for <Name>' -ForEach @(@{ Name = 'dev' }, @{ Name = 'prod-2' }, @{ Name = 'preprod' }) {
        Test-ProductionEnv -EnvName $Name | Should -BeFalse
    }
}

Describe 'commands that destroy data refuse a production env' {
    BeforeAll {
        $module = 'EphemeralEnvs.Deploy'
        Mock -ModuleName $module Invoke-Native {}
        Mock -ModuleName $module Invoke-PlatformSql {}
        Mock -ModuleName $module Start-Platform {}
        Mock -ModuleName $module Get-EnvState { throw 'the guard let the command through' }
        Mock -ModuleName $module Test-DockerImage { $false }
        Mock -ModuleName $module Get-WorktreePath { Join-Path $TestDrive 'worktree' }
        Mock -ModuleName $module Get-EnvFilesPath { Join-Path $TestDrive 'files' }
    }

    It 'db-reset: <Env>' -ForEach @(@{ Env = 'prod' }, @{ Env = 'production' }) {
        { Invoke-EnvDbReset -Env $Env } | Should -Throw '*production*'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql -Times 0
    }

    # Env names are lowercase: another casing never reaches a command.
    It 'db-reset: PROD is not a name' {
        { Invoke-EnvDbReset -Env PROD } | Should -Throw "*use 'prod'*"
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql -Times 0
    }

    It 'db-update -Restore' {
        { Invoke-EnvDbUpdate -Env prod -Restore } | Should -Throw '*production*'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-Native -Times 0
    }

    It 'destroy without -Force' {
        { Invoke-EnvDestroy -Env prod 6>$null } | Should -Throw '*-Force*'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-Native -Times 0
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql -Times 0
    }

    It 'destroy -Force goes on' {
        { Invoke-EnvDestroy -Env prod -Force 6>$null } | Should -Not -Throw
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql -Times 1
    }

    It 'destroy of another env needs no -Force' {
        { Invoke-EnvDestroy -Env demo 6>$null } | Should -Not -Throw
    }
}

Describe 'seed step' {
    BeforeAll {
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-Native {}
    }

    It 'is skipped for a production env' {
        InModuleScope EphemeralEnvs.Deploy { Invoke-EnvSeed -EnvName prod -ComposeArgs @() 6>$null }
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-Native -Times 0
    }

    It 'runs for another env' {
        InModuleScope EphemeralEnvs.Deploy { Invoke-EnvSeed -EnvName dev -ComposeArgs @() 6>$null }
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-Native -Times 1
    }
}

Describe 'pause after migrate' {
    BeforeAll {
        Mock -ModuleName EphemeralEnvs.Deploy Read-Host { '' }
    }

    It 'waits while the previous version is running' {
        InModuleScope EphemeralEnvs.Deploy { Wait-OldVersionOnNewSchema -EnvName prod -OldVersionRunning $true 6>$null }
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Read-Host -Times 1
    }

    It 'does not wait on a first deploy: there is nothing to observe' {
        InModuleScope EphemeralEnvs.Deploy { Wait-OldVersionOnNewSchema -EnvName prod -OldVersionRunning $false 6>$null }
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Read-Host -Times 0
    }
}

# What runs in production is a commit, not whatever lay on a disk: uncommitted changes are refused before anything is built.
Describe 'Assert-ProductionDeployIsClean' {
    It 'refuses uncommitted changes in a production env' {
        { Assert-ProductionDeployIsClean -EnvName prod -Dirty $true } | Should -Throw '*-Committed*'
    }

    It 'lets -Force through' {
        { Assert-ProductionDeployIsClean -EnvName prod -Dirty $true -Force 6>$null } | Should -Not -Throw
    }

    It 'allows a clean checkout in a production env' {
        { Assert-ProductionDeployIsClean -EnvName prod -Dirty $false } | Should -Not -Throw
    }

    It 'does not mind uncommitted changes in another env' {
        { Assert-ProductionDeployIsClean -EnvName dev -Dirty $true } | Should -Not -Throw
    }
}

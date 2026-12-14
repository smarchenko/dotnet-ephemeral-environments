# Tests of what the nightly cleanup reads from a server (envs, databases without an env and their age) and of the image
# prune it can run as a dry run. A lookup that fails must fail: an empty answer would read as "nobody uses this".
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force
}

Describe 'ConvertFrom-DatabaseAgeLines' {
    It 'skips the database of an env that exists' {
        @(ConvertFrom-DatabaseAgeLines -Lines 'ee_a_b|90000' -EnvNames 'a-b').Count | Should -Be 0
    }
    It 'returns a database without an env with its age in whole hours' {
        $rows = @(ConvertFrom-DatabaseAgeLines -Lines 'ee_a_b|90000' -EnvNames @())
        $rows.Count | Should -Be 1
        $rows[0].Env | Should -Be 'a-b'
        $rows[0].AgeHours | Should -Be 25
    }
    It 'does not round the age up: a minute short of 24 h is 23' {
        (ConvertFrom-DatabaseAgeLines -Lines 'ee_x|86340' -EnvNames @()).AgeHours | Should -Be 23
    }
    It 'leaves the age unknown when it is empty or not a number' -ForEach @('ee_x|', 'ee_x|soon') {
        $row = ConvertFrom-DatabaseAgeLines -Lines $_ -EnvNames @()
        $row.Env | Should -Be 'x'
        $row.AgeHours | Should -BeNullOrEmpty
    }
    It 'skips blank lines and lines that are not a database' {
        @(ConvertFrom-DatabaseAgeLines -Lines '', 'WARNING: something' -EnvNames @()).Count | Should -Be 0
    }
}

Describe 'Get-ServerInventory' {
    BeforeEach {
        Mock -ModuleName EphemeralEnvs.Deploy Get-DeployedEnvs { [pscustomobject]@{ Env = 'a'; Branch = 'feature/a' } }
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql { 'ee_a|500', 'ee_lost|90000' }
    }
    It 'returns the envs and the databases without an env' {
        $inventory = Get-ServerInventory
        $inventory.Envs.Env | Should -Be 'a'
        $inventory.Databases.Env | Should -Be 'lost'
        $inventory.Databases.AgeHours | Should -Be 25
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Get-DeployedEnvs -ParameterFilter { $SkipDatabases }
    }
    It 'fails when the databases cannot be listed' {
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql { throw 'SQL failed' }
        { Get-ServerInventory } | Should -Throw '*SQL failed*'
    }
}

Describe 'Get-DeployedEnvs -SkipDatabases' {
    It 'does not ask the database server' {
        Mock -ModuleName EphemeralEnvs.Deploy docker { $global:LASTEXITCODE = 0 }
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql { 'ee_lost' }
        @(Get-DeployedEnvs -SkipDatabases).Count | Should -Be 0
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-PlatformSql -Times 0
    }
}

Describe 'Get-EnvContainers' {
    # An env whose containers cannot be read would drop out of the list, and its database would look like an orphan.
    It 'fails when docker <Command> fails' -ForEach @(@{ Command = 'ps' }, @{ Command = 'inspect' }) {
        $env:FAKE_DOCKER_FAILS = $Command
        try {
            Mock -ModuleName EphemeralEnvs.Deploy docker {
                $global:LASTEXITCODE = if ($args[0] -eq $env:FAKE_DOCKER_FAILS) { 1 } else { 0 }
                if ($args[0] -eq 'ps' -and $global:LASTEXITCODE -eq 0) { 'abc' }
            }
            { Get-EnvContainers -EnvName 'a' } | Should -Throw "*docker $Command*"
        }
        finally { Remove-Item env:FAKE_DOCKER_FAILS }
    }
}

Describe 'Invoke-EnvImagePrune' {
    BeforeEach {
        Mock -ModuleName EphemeralEnvs.Deploy Write-Host { }
        Mock -ModuleName EphemeralEnvs.Deploy docker {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'ps') { 'ee/api:bbbbbbbbbbbb' }
            if ($args[0] -eq 'images') { 'ee/api:aaaaaaaaaaaa'; 'ee/api:bbbbbbbbbbbb' }
        }
    }
    It 'with -DryRun returns the unused images and removes none' {
        Invoke-EnvImagePrune -DryRun -PassThru | Should -Be 'ee/api:aaaaaaaaaaaa'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy docker -Times 0 -ParameterFilter { $args[0] -eq 'image' }
    }
    It 'without -DryRun removes them and returns what it removed' {
        Invoke-EnvImagePrune -PassThru | Should -Be 'ee/api:aaaaaaaaaaaa'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy docker -Times 1 -ParameterFilter { $args[0] -eq 'image' -and $args[1] -eq 'rm' }
    }
    It 'returns nothing without -PassThru' {
        Invoke-EnvImagePrune | Should -BeNullOrEmpty
    }
    It 'removes nothing when docker <Command> fails' -ForEach @(@{ Command = 'ps' }, @{ Command = 'images' }) {
        $env:FAKE_DOCKER_FAILS = $Command
        try {
            Mock -ModuleName EphemeralEnvs.Deploy docker {
                $global:LASTEXITCODE = if ($args[0] -eq $env:FAKE_DOCKER_FAILS) { 1 } else { 0 }
                if ($args[0] -eq 'images' -and $global:LASTEXITCODE -eq 0) { 'ee/migrator:aaaaaaaaaaaa' }
            }
            { Invoke-EnvImagePrune } | Should -Throw "*docker $Command*"
            Should -Invoke -ModuleName EphemeralEnvs.Deploy docker -Times 0 -ParameterFilter { $args[0] -eq 'image' }
        }
        finally { Remove-Item env:FAKE_DOCKER_FAILS }
    }
}

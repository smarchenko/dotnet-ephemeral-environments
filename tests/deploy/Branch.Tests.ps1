# Tests of the selection of envs by branch (destroy -Branch, list -Branch -Names) and of the SQL error redaction.
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force
    $script:root = Resolve-Path "$PSScriptRoot/../.."
    $script:rows = @(
        [pscustomobject]@{ Env = 'a'; Branch = 'feature/a'; Orphan = $false }
        [pscustomobject]@{ Env = 'a2'; Branch = 'feature/a'; Orphan = $false }
        [pscustomobject]@{ Env = 'ab'; Branch = 'feature/a-b'; Orphan = $false }
        [pscustomobject]@{ Env = 'upper'; Branch = 'Feature/A'; Orphan = $false }
        [pscustomobject]@{ Env = 'lost'; Branch = '(database only)'; Orphan = $true }
    )
}

Describe 'Get-EnvsOfBranch' {
    It 'returns the envs of exactly that branch' {
        Get-EnvsOfBranch -Rows $script:rows -Branch 'feature/a' | Should -Be @('a', 'a2')
    }
    It 'does not match a longer branch name, another case or an orphan database' {
        @(Get-EnvsOfBranch -Rows $script:rows -Branch 'feature/a-b') | Should -Be @('ab')
        @(Get-EnvsOfBranch -Rows $script:rows -Branch '(database only)').Count | Should -Be 0
    }
    It 'returns nothing for an unknown branch' {
        @(Get-EnvsOfBranch -Rows $script:rows -Branch 'nope').Count | Should -Be 0
    }
    It 'refuses an empty branch: an empty filter would match every env' -ForEach @('', '  ') {
        { Get-EnvsOfBranch -Rows $script:rows -Branch $_ } | Should -Throw '*empty*'
    }
}

Describe 'Invoke-EnvDestroy -Branch' {
    BeforeEach {
        Mock -ModuleName EphemeralEnvs.Deploy Get-DeployedEnvs { $script:rows }
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy { }
        Mock -ModuleName EphemeralEnvs.Deploy Write-Host { }
    }
    It 'destroys each env of the branch, and only those' {
        Invoke-EnvDestroy -Branch 'feature/a'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 2
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 1 -ParameterFilter { $Env -eq 'a2' }
    }
    It 'is a success when the branch has no env' {
        { Invoke-EnvDestroy -Branch 'nope' } | Should -Not -Throw
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 0
    }
}

Describe 'Get-DeployedEnvs' {
    It 'fails when the engine cannot answer: "no envs" must not be read from a broken docker ps' {
        Mock -ModuleName EphemeralEnvs.Deploy docker { $global:LASTEXITCODE = 1 }
        { Get-DeployedEnvs } | Should -Throw '*docker ps*'
    }
}

Describe 'Invoke-EnvDestroy -Env -AsBranch' {
    BeforeEach {
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy { }
        Mock -ModuleName EphemeralEnvs.Deploy Write-Host { }
        Mock -ModuleName EphemeralEnvs.Deploy Get-EnvContainers {
            @([pscustomobject]@{ Service = 'api'; Labels = @{ 'ee.branch' = 'feature/foo' } })
        }
    }
    It 'refuses an env that belongs to another branch' {
        { Invoke-EnvDestroy -Env 'foo' -AsBranch 'bugfix/foo' } | Should -Throw "*feature/foo*-Force*"
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 0
    }
    It 'destroys it with -Force, or when the branch is the owner' {
        Invoke-EnvDestroy -Env 'foo' -AsBranch 'bugfix/foo' -Force
        Invoke-EnvDestroy -Env 'foo' -AsBranch 'feature/foo'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 2
    }
    It 'does not check anything without -AsBranch (the local use)' {
        Invoke-EnvDestroy -Env 'foo'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 1
    }
    It 'destroys an env with no containers left (half-deployed): nobody owns it' {
        Mock -ModuleName EphemeralEnvs.Deploy Get-EnvContainers { @() }
        { Invoke-EnvDestroy -Env 'foo' -AsBranch 'bugfix/foo' } | Should -Not -Throw
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 1
    }
}

Describe 'Invoke-EnvDestroy -Env -IfDeployedAt' {
    # The nightly cleanup decides from what it read earlier: an env deployed again since then must stay.
    BeforeEach {
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy { }
        Mock -ModuleName EphemeralEnvs.Deploy Write-Host { }
        Mock -ModuleName EphemeralEnvs.Deploy Get-EnvContainers {
            @('api', 'web' | ForEach-Object {
                    [pscustomobject]@{ Service = $_; Labels = @{ 'ee.branch' = 'feature/foo'; 'ee.deployed-at' = '2026-12-13T10:00:00Z' } }
                })
        }
    }
    It 'refuses an env deployed again since the time given' {
        { Invoke-EnvDestroy -Env 'foo' -AsBranch 'feature/foo' -IfDeployedAt '2026-12-01T10:00:00Z' } |
            Should -Throw '*deployed again*'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 0
    }
    It 'destroys it when nothing was deployed since' {
        Invoke-EnvDestroy -Env 'foo' -AsBranch 'feature/foo' -IfDeployedAt '2026-12-13T10:00:00Z'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 1
    }
    It 'destroys an env whose containers are gone' {
        Mock -ModuleName EphemeralEnvs.Deploy Get-EnvContainers { @() }
        Invoke-EnvDestroy -Env 'foo' -IfDeployedAt '2026-12-01T10:00:00Z'
        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-SingleEnvDestroy -Times 1
    }
}

Describe 'scripts' {
    It 'destroy.ps1 takes -Env or -Branch, not both' {
        $sets = (Get-Command (Join-Path $script:root 'deploy/destroy.ps1')).ParameterSets
        $sets.Name | Should -Contain 'Branch'
        $branchSet = $sets | Where-Object Name -eq 'Branch'
        $branchSet.Parameters.Name | Should -Not -Contain 'Env'
    }
    It 'list.ps1 has -Branch and -Names' {
        $p = (Get-Command (Join-Path $script:root 'deploy/list.ps1')).Parameters.Keys
        $p | Should -Contain 'Branch'
        $p | Should -Contain 'Names'
    }
}

Describe 'Hide-SqlLiterals' {
    It 'replaces quoted literals, also ones with doubled quotes' {
        InModuleScope EphemeralEnvs.Deploy {
            Hide-SqlLiterals "CREATE ROLE r PASSWORD 'p''w'; x 'y'" | Should -Be "CREATE ROLE r PASSWORD '***'; x '***'"
        }
    }
    It 'leaves text without literals alone' {
        InModuleScope EphemeralEnvs.Deploy { Hide-SqlLiterals 'ERROR: relation "t" does not exist' | Should -Be 'ERROR: relation "t" does not exist' }
    }
}

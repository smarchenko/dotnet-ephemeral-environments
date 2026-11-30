# Unit tests of the owner check of ./deploy/deploy.ps1. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force
}

Describe 'Assert-EnvOwner' {
    It 'stops another branch from taking over an env' {
        { Assert-EnvOwner -EnvName feat -Owner master -Branch feat } |
            Should -Throw "Env 'feat' was deployed from branch 'master' (you are deploying 'feat'). Use -Force to replace it."
    }

    It 'lets -Force take an env over' {
        { Assert-EnvOwner -EnvName feat -Owner master -Branch feat -Force 6>$null } | Should -Not -Throw
    }

    It 'allows a free env and the same branch (<Owner>)' -ForEach @(
        @{ Owner = $null }
        @{ Owner = 'feat' }
    ) {
        { Assert-EnvOwner -EnvName feat -Owner $Owner -Branch feat } | Should -Not -Throw
    }

    It 'lets env dev follow any checkout (<Branch>)' -ForEach @(
        @{ Branch = 'feature-x' }
        @{ Branch = '(detached)' }
    ) {
        { Assert-EnvOwner -EnvName dev -Owner master -Branch $Branch } | Should -Not -Throw
    }
}

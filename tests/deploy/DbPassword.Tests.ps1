# Which database password a deploy uses. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force
}

Describe 'Get-DeployDbPassword' {
    # Changing it while the previous containers still run takes their valid password away (28P01) until they are replaced.
    It 'keeps the password of a running env' {
        InModuleScope EphemeralEnvs.Deploy { Get-DeployDbPassword -RunningPassword 'in-use' } | Should -Be 'in-use'
    }

    It 'makes a new one when nothing is running (<Current>)' -ForEach @(@{ Current = $null }, @{ Current = '' }) {
        $password = InModuleScope EphemeralEnvs.Deploy -Parameters @{ Current = $Current } {
            param($Current) Get-DeployDbPassword -RunningPassword $Current
        }
        $password | Should -Match '^[0-9a-f]{32}$'
    }
}

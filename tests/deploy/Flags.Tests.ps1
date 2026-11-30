# Unit tests of the -Flags parsing of ./deploy/deploy.ps1. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force
    $script:declared = @{ Api = @('ProductStats'); Web = @('ProductStats', 'NewBadge') }

    function script:Overrides([string[]] $Flags) { ConvertTo-FlagOverrides -Flags $Flags -Declared $script:declared }
}

Describe 'ConvertTo-FlagOverrides' {
    It 'turns a bare name on in every service that declares it' {
        $o = Overrides 'ProductStats'
        $o.Api.ProductStats | Should -BeTrue
        $o.Web.ProductStats | Should -BeTrue
    }

    It 'sets a flag declared by one service only there' {
        $o = Overrides 'NewBadge'
        $o.Api.Count | Should -Be 0
        $o.Web.NewBadge | Should -BeTrue
    }

    It 'takes an explicit value, case-insensitive' {
        $o = Overrides 'ProductStats=false'
        $o.Api.ProductStats | Should -BeFalse
        $o.Web.ProductStats | Should -BeFalse
        (Overrides 'ProductStats=TRUE').Api.ProductStats | Should -BeTrue
    }

    It 'limits a prefixed flag to that service' {
        $o = Overrides 'Web:ProductStats'
        $o.Api.Count | Should -Be 0
        $o.Web.ProductStats | Should -BeTrue
    }

    It 'matches prefix and name in any case and writes the declared casing' {
        $o = Overrides 'api:productstats'
        @($o.Api.Keys) | Should -BeExactly @('ProductStats')
        $o.Web.Count | Should -Be 0
    }

    It 'accepts a comma-separated string as several flags' {
        $o = Overrides 'ProductStats,NewBadge'
        @($o.Web.Keys | Sort-Object) | Should -Be @('NewBadge', 'ProductStats')
    }

    It 'rejects <Flags> with <Message>' -ForEach @(
        @{ Flags = @('Nope'); Message = "*Unknown flag 'Nope'*Declared*" }
        @{ Flags = @('Api:NewBadge'); Message = '*Api*NewBadge*' }
        @{ Flags = @('Db:ProductStats'); Message = '*prefix*' }
        @{ Flags = @('ProductStats=yes'); Message = '*true or false*' }
        @{ Flags = @('ProductStats', 'Web:ProductStats=false'); Message = '*twice*' }
    ) {
        { Overrides $Flags } | Should -Throw -ExpectedMessage $Message
    }

    It 'gives no overrides for no flags' {
        $o = Overrides @()
        $o.Api.Count | Should -Be 0
        $o.Web.Count | Should -Be 0
    }
}

Describe 'Flags label' {
    It 'is service-prefixed and sorted by service, then name' {
        ConvertTo-FlagsLabel -Overrides (Overrides 'NewBadge', 'ProductStats') |
            Should -BeExactly 'Api:ProductStats=true;Web:NewBadge=true;Web:ProductStats=true'
    }

    It 'is empty without overrides' {
        ConvertTo-FlagsLabel -Overrides (Overrides @()) | Should -BeExactly ''
    }

    It 'reads back into the same overrides' {
        $label = 'Api:ProductStats=false;Web:NewBadge=true;Web:ProductStats=true'
        $o = ConvertFrom-FlagsLabel -Label $label
        $o.Api.ProductStats | Should -BeOfType [bool]
        $o.Api.ProductStats | Should -BeFalse
        $o.Web.NewBadge | Should -BeTrue
        ConvertTo-FlagsLabel -Overrides $o | Should -BeExactly $label
    }

    It 'reads an empty or missing label as no overrides' {
        foreach ($label in '', $null) {
            $o = ConvertFrom-FlagsLabel -Label $label
            $o.Api.Count + $o.Web.Count | Should -Be 0
        }
    }
}

Describe 'Get-FlagsEnvFileContent' {
    It 'writes one FeatureManagement__<Name> line per flag of the service' {
        $lines = (Get-FlagsEnvFileContent -Overrides (Overrides 'NewBadge', 'ProductStats') -Service Web) -split "`n"
        $lines | Should -Contain 'FeatureManagement__NewBadge=true'
        $lines | Should -Contain 'FeatureManagement__ProductStats=true'
        $lines.Count | Should -Be 2
    }

    It 'is empty without overrides' {
        Get-FlagsEnvFileContent -Overrides (Overrides @()) -Service Api | Should -BeExactly ''
    }
}

Describe 'Get-DeclaredFlags' {
    It 'reads the FeatureManagement keys of each app; none when the section is missing' {
        $root = Join-Path $TestDrive 'code'
        New-Item -ItemType Directory "$root/src/EphemeralEnvs.Api", "$root/src/EphemeralEnvs.Web" | Out-Null
        '{ "Logging": {} }' | Set-Content "$root/src/EphemeralEnvs.Api/appsettings.json"
        '{ "FeatureManagement": { "ProductStats": false, "NewBadge": false } }' | Set-Content "$root/src/EphemeralEnvs.Web/appsettings.json"

        $declared = Get-DeclaredFlags -CodeRoot $root

        @($declared.Api).Count | Should -Be 0
        @($declared.Web) | Should -Be @('ProductStats', 'NewBadge')
    }
}

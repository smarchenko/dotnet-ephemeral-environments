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

    It 'matches a bare name in any case and writes the declared casing in every declaring service' {
        $o = Overrides 'productstats'
        @($o.Api.Keys) | Should -BeExactly @('ProductStats')
        @($o.Web.Keys) | Should -BeExactly @('ProductStats')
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

Describe 'Flags of a commit (worktree deploys)' {
    BeforeAll {
        # A small repo with one commit: Api declares ProductStats, Web declares ProductStats and NewBadge.
        $script:repo = Join-Path $TestDrive 'repo'
        New-Item -ItemType Directory "$repo/src/EphemeralEnvs.Api", "$repo/src/EphemeralEnvs.Web", "$repo/deploy/env" | Out-Null
        '{ "FeatureManagement": { "ProductStats": false } }' | Set-Content "$repo/src/EphemeralEnvs.Api/appsettings.json"
        '{ "FeatureManagement": { "ProductStats": false, "NewBadge": false } }' | Set-Content "$repo/src/EphemeralEnvs.Web/appsettings.json"
        'env_file: ${EE_API_FLAGS_FILE:-no-flags.env}' | Set-Content "$repo/deploy/env/compose.yml"
        git -C $repo init --quiet
        git -C $repo -c user.name=t -c user.email=t@t add .
        git -C $repo -c user.name=t -c user.email=t@t commit --quiet -m one
        $script:sha = "$(git -C $repo rev-parse HEAD)".Trim()
        Mock Get-RepoRoot -ModuleName EphemeralEnvs.Deploy { $script:repo }
    }

    It 'reads the declared flags from the commit, not from a checkout' {
        $declared = Get-DeclaredFlags -Commit $script:sha

        @($declared.Api) | Should -Be @('ProductStats')
        @($declared.Web) | Should -Be @('ProductStats', 'NewBadge')
    }

    It 'stops a -Branch deploy with an unknown flag before the env worktree moves' {
        Mock Resolve-Commit -ModuleName EphemeralEnvs.Deploy {
            [pscustomobject]@{ Sha = $script:sha; Sha12 = $script:sha.Substring(0, 12); BranchName = 'feat' }
        }
        Mock Get-EnvContainers -ModuleName EphemeralEnvs.Deploy { @() }
        Mock Update-EnvWorktree -ModuleName EphemeralEnvs.Deploy { $script:repo }

        { Invoke-EnvDeploy -Branch feat -Flags ProdcutStats } | Should -Throw "*Unknown flag 'ProdcutStats'*"
        Should -Invoke Update-EnvWorktree -ModuleName EphemeralEnvs.Deploy -Times 0 -Exactly
    }
}

Describe 'Set-EnvComposeVariables -FlagsLabel (label -> flag files)' {
    BeforeAll {
        $script:root = Join-Path $TestDrive 'root'
        New-Item -ItemType Directory $script:root | Out-Null
        Mock Get-RepoRoot -ModuleName EphemeralEnvs.Deploy { $script:root }
        $script:names = 'EE_ENV', 'EE_DB', 'EE_TAG', 'EE_DOMAIN', 'EE_PROXY_PORT', 'EE_DB_PASSWORD', 'EE_BRANCH', 'EE_COMMIT',
            'EE_SOURCE', 'EE_DEPLOYED_AT', 'EE_DP_KEYS_PATH', 'EE_FLAGS', 'EE_API_FLAGS_FILE', 'EE_WEB_FLAGS_FILE'
        $script:saved = @{}
        foreach ($n in $script:names) { $script:saved[$n] = [Environment]::GetEnvironmentVariable($n) }

        function script:SetVars([string] $Label) {
            Set-EnvComposeVariables -EnvName 'ff' -Tag 't' -Password 'p' -Branch 'b' -Commit 'c' -Source 'local' -FlagsLabel $Label
        }
    }

    AfterAll {
        foreach ($n in $script:names) { [Environment]::SetEnvironmentVariable($n, $script:saved[$n]) }
    }

    It 'writes each service its own flags and points compose at the files' {
        SetVars 'Api:ProductStats=true;Web:NewBadge=true;Web:ProductStats=false'

        $env:EE_FLAGS | Should -BeExactly 'Api:ProductStats=true;Web:NewBadge=true;Web:ProductStats=false'
        $env:EE_API_FLAGS_FILE | Should -Be (Join-Path $script:root '.ee/envs/ff/api.flags.env')
        Get-Content $env:EE_API_FLAGS_FILE | Should -BeExactly @('FeatureManagement__ProductStats=true')
        Get-Content $env:EE_WEB_FLAGS_FILE | Sort-Object |
            Should -BeExactly @('FeatureManagement__NewBadge=true', 'FeatureManagement__ProductStats=false')
    }

    It 'empties both files and unsets EE_FLAGS for an empty label (re-deploy without -Flags)' {
        SetVars 'Api:ProductStats=true;Web:NewBadge=true'
        SetVars ''

        $env:EE_FLAGS | Should -BeNullOrEmpty
        (Get-Content -Raw $env:EE_API_FLAGS_FILE) | Should -BeNullOrEmpty
        (Get-Content -Raw $env:EE_WEB_FLAGS_FILE) | Should -BeNullOrEmpty
    }
}

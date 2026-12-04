# Unit tests of the pure parts of tools/compat-check.ps1. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../tools/lib/EphemeralEnvs.Compat.psm1" -Force
    $script:folder = 'src/EphemeralEnvs.Data/Migrations'
}

# By the [Migration("id")] attribute, not by file name: a migration may sit anywhere in the Data project.
Describe 'Get-MigrationIds' {
    It 'reads the ids from git grep lines, with or without a commit prefix' {
        Get-MigrationIds -GrepLines @(
            "abc:$folder/20260101000000_First.Designer.cs:    [Migration(`"20260101000000_First`")]",
            "$folder/Products/Odd.cs:[MigrationAttribute(`"20260202000000_Second`"), DbContext(typeof(X))]"
        ) | Should -Be @('20260101000000_First', '20260202000000_Second')
    }

    It 'is empty without lines' {
        @(Get-MigrationIds -GrepLines @()).Count | Should -Be 0
    }
}

Describe 'Test-HasNewMigration' {
    It 'is true when the checkout has an id the base does not' {
        Test-HasNewMigration -BaseIds 'a' -HeadIds 'a', 'b' | Should -BeTrue
    }

    It 'is false when the ids are the same' {
        Test-HasNewMigration -BaseIds 'a', 'b' -HeadIds 'b', 'a' | Should -BeFalse
    }

    It 'is false without migrations' {
        Test-HasNewMigration -BaseIds @() -HeadIds @() | Should -BeFalse
    }
}

# The check migrates the database and writes to it: it must never be pointed at an env's database by mistake.
Describe 'Assert-CompatDatabase' {
    It 'accepts a database made for the check: <Name>' -ForEach @(@{ Name = 'ee_compat' }, @{ Name = 'Compat_pr12' }) {
        { Assert-CompatDatabase -ConnectionString "Host=x;Database=$Name;Username=u" } | Should -Not -Throw
    }

    It 'refuses <ConnectionString>' -ForEach @(
        @{ ConnectionString = 'Host=localhost;Database=ee_prod;Username=postgres' }
        @{ ConnectionString = 'Host=localhost;Database=ee_dev' }
        @{ ConnectionString = 'Host=compat.example.com;Database=ee_prod' }
        @{ ConnectionString = 'Host=localhost;Username=postgres' }
        @{ ConnectionString = 'Host=localhost;Database=ee_compat;Database=ee_prod' }
    ) {
        { Assert-CompatDatabase -ConnectionString $ConnectionString } | Should -Throw '*compat*'
    }
}

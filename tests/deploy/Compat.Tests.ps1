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

# squawk-check.ps1 lints the SQL EF makes for the new migrations only: from the last one before them to the last new one.
Describe 'Get-MigrationRange' {
    It 'is empty when nothing is new' {
        Get-MigrationRange -BaseIds '2026_a', '2026_b' -HeadIds '2026_a', '2026_b' | Should -BeNullOrEmpty
    }

    It 'goes from the last base migration to the last new one' {
        $range = Get-MigrationRange -BaseIds '20260101_a', '20260201_b' -HeadIds '20260101_a', '20260201_b', '20260301_c', '20260401_d'

        $range.From | Should -Be '20260201_b'
        $range.To | Should -Be '20260401_d'
    }

    It 'starts from 0 when the base has no migration' {
        (Get-MigrationRange -BaseIds @() -HeadIds '20260101_a').From | Should -Be '0'
    }

    # A branch cut earlier than a merged migration: the new one sorts before it. The range starts before the new one.
    It 'starts before the first new migration, not after a later base one' {
        $range = Get-MigrationRange -BaseIds '20260101_a', '20260501_late' -HeadIds '20260101_a', '20260501_late', '20260301_new'

        $range.From | Should -Be '20260101_a'
        $range.To | Should -Be '20260301_new'
    }
}

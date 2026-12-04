# Pure helpers of tools/compat-check.ps1 (tests: tests/deploy/Compat.Tests.ps1).

# The migration ids in `git grep` lines of [Migration("id")]. By attribute, not by file name: a migration may sit in any
# folder or file of the Data project (the same rule as the migration-safety tool).
function Get-MigrationIds {
    [OutputType([string[]])]
    param([AllowEmptyCollection()] [AllowNull()] [string[]] $GrepLines)

    @($GrepLines | ForEach-Object {
            if ($_ -match 'Migration(?:Attribute)?\("(\d{14}_\w+)"') { $Matches[1] }
        })
}

# Whether the checkout has a migration the base does not.
function Test-HasNewMigration {
    [OutputType([bool])]
    param(
        [AllowEmptyCollection()] [AllowNull()] [string[]] $BaseIds,
        [AllowEmptyCollection()] [AllowNull()] [string[]] $HeadIds
    )

    [bool] @($HeadIds | Where-Object { $_ -and $_ -cnotin $BaseIds }).Count
}

# The check migrates the database and writes to it, so it only takes one that is named for it.
function Assert-CompatDatabase {
    param([Parameter(Mandatory)] [string] $ConnectionString)

    # Exactly one Database (or its alias DB): with two, the one that wins is not the one a reader sees first.
    $names = @($ConnectionString -split ';' |
            Where-Object { $_ -match '^\s*(database|db)\s*=' } |
            ForEach-Object { ($_ -split '=', 2)[1].Trim() })
    if ($names.Count -ne 1 -or $names[0] -notmatch 'compat') {
        throw "The connection string must name one throwaway database whose name contains 'compat' (e.g. Database=ee_compat): the check migrates it and writes into it."
    }
}

Export-ModuleMember -Function Get-MigrationIds, Test-HasNewMigration, Assert-CompatDatabase

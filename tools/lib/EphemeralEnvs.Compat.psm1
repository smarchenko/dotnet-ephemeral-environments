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

# The migration ids at a commit, or in the working tree (-Options '--untracked'): git grep exits 1 when nothing matches, so
# only a higher exit code is a failure (it must not read as "no migrations").
function Get-GitMigrationIds([string[]] $Options, [string] $Commit) {
    $at = @($Commit | Where-Object { $_ })
    $lines = @(git grep -h -E @Options -e 'Migration(Attribute)?\(' @at -- src/EphemeralEnvs.Data)
    if ($LASTEXITCODE -gt 1) { throw "git grep failed (exit code $LASTEXITCODE)." }
    Get-MigrationIds -GrepLines $lines
}

# The range of migrations to look at for the new ones: from the last migration before them (0 = from the start) to the last
# new one. $null when nothing is new. Ids start with a sortable timestamp.
function Get-MigrationRange {
    param(
        [AllowEmptyCollection()] [AllowNull()] [string[]] $BaseIds,
        [AllowEmptyCollection()] [AllowNull()] [string[]] $HeadIds
    )
    $new = @($HeadIds | Where-Object { $_ -and $_ -cnotin $BaseIds } | Sort-Object -CaseSensitive)
    if ($new.Count -eq 0) { return $null }
    $before = @($BaseIds | Where-Object { $_ -and $_ -clt $new[0] } | Sort-Object -CaseSensitive)
    [pscustomobject]@{ From = $(if ($before.Count) { $before[-1] } else { '0' }); To = $new[-1] }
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

Export-ModuleMember -Function Get-MigrationIds, Get-GitMigrationIds, Get-MigrationRange, Test-HasNewMigration, Assert-CompatDatabase

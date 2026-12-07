<#
.SYNOPSIS
    Squawk (a PostgreSQL migration linter) on the SQL of this branch's NEW migrations. Warnings only: never fails the build.
.DESCRIPTION
    The SQL is what EF generates for the migrations the branch adds (from the last one before them to the last new one):
    the same statements the deploy runs. Squawk reports what it sees in them: locks that block reads or writes, a missing
    lock_timeout, an index that is not created concurrently, and so on. This complements the migration-safety check, which
    asks a different question (does the RUNNING VERSION survive?); here the question is what the migration does to the
    database while it runs. See docs/migrations.md.
    No new migration = nothing to lint, exit 0. Run from the repository; uncommitted and untracked migrations count.
    Never fails the build in GitHub Actions: it is advice. Squawk's own exit code (1 = it found something) is not passed
    on, and when the step itself cannot run (npm, dotnet ef) that becomes a warning, not a red required check. Run by hand
    it still stops with the error.
.EXAMPLE
    ./tools/squawk-check.ps1 -BaseRef master
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $BaseRef,

    # Where the generated SQL is written (default: a temporary file, removed afterwards).
    [string] $SqlFile
)

$ErrorActionPreference = 'Stop'
$inActions = $env:GITHUB_ACTIONS -eq 'true'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Compat.psm1" -Force

$startedIn = Get-Location
$root = "$(git rev-parse --show-toplevel)".Trim()
Set-Location $root
$temporary = -not $SqlFile
if ($temporary) { $SqlFile = Join-Path ([IO.Path]::GetTempPath()) "squawk-$([Guid]::NewGuid().ToString('N').Substring(0, 8)).sql" }

try {
  try {
    $base = "$(git merge-base $BaseRef HEAD)".Trim()
    if (-not $base) { throw "No merge base of '$BaseRef' and HEAD." }
    $range = Get-MigrationRange -BaseIds (Get-GitMigrationIds -Commit $base) -HeadIds (Get-GitMigrationIds -Options '--untracked')
    if (-not $range) {
        Write-Host "No new migrations compared with ${BaseRef}: nothing to lint." -ForegroundColor Green
        return
    }

    Write-Host "==> SQL of the new migrations ($($range.From) -> $($range.To))" -ForegroundColor Cyan
    dotnet tool restore | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "dotnet tool restore failed (exit code $LASTEXITCODE)." }
    # A fresh checkout needs the packages restored first: `dotnet ef` does not.
    dotnet restore src/EphemeralEnvs.Data | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "dotnet restore failed (exit code $LASTEXITCODE)." }
    dotnet ef migrations script $range.From $range.To --project src/EphemeralEnvs.Data -o $SqlFile | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Generating the SQL failed (exit code $LASTEXITCODE)." }

    if ($inActions) { Write-Host '::group::The SQL that is linted (the numbers are the ones in the warnings)' }
    $number = 0
    Get-Content $SqlFile | ForEach-Object { $number++; Write-Host ('{0,3}  {1}' -f $number, $_) }
    if ($inActions) { Write-Host '::endgroup::' }

    Write-Host '==> Squawk' -ForegroundColor Cyan
    npm ci --prefix tools/squawk --no-audit --no-fund | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "npm ci of tools/squawk failed (exit code $LASTEXITCODE)." }
    Push-Location tools/squawk
    try {
        # --no-install: never fetch some other package called "squawk". Exit code 1 = it found something, 0 = clean.
        $report = @(npx --no-install squawk --reporter gcc $SqlFile 2>&1 | ForEach-Object { "$_" })
        if ($LASTEXITCODE -gt 1) { throw "Squawk failed (exit code $LASTEXITCODE): $($report -join "`n")" }
    }
    finally { Pop-Location }

    $found = 0
    foreach ($line in $report) {
        if ($line -match '^.+:(?<line>\d+):\d+: (?<level>warning|error): (?<rule>[\w-]+) (?<text>.*)$') {
            $found++
            # Squawk's gcc report counts lines from 0.
            $sqlLine = [int] $Matches.line + 1
            if ($inActions) { Write-Host "::warning title=Squawk $($Matches.rule)::$($Matches.text) (line $sqlLine of the SQL in the log)" }
            else { Write-Host "  line ${sqlLine}: $($Matches.rule): $($Matches.text)" -ForegroundColor Yellow }
        }
    }
    if ($found -eq 0) { Write-Host 'Squawk found nothing.' -ForegroundColor Green }
    else { Write-Host "Squawk: $found warning(s). They do not fail the build; read them and decide (docs/migrations.md)." -ForegroundColor Yellow }
}
  catch {
    if (-not $inActions) { throw }
    # Advice must not block a merge: say that it did not run, and why.
    Write-Host "::warning title=Squawk did not run::$($_.Exception.Message)"
  }
}
finally {
    if ($temporary) { Remove-Item -LiteralPath $SqlFile -Force -ErrorAction SilentlyContinue }
    Set-Location $startedIn
}

# Squawk exits 1 when it finds something; the step runs under `exit $LASTEXITCODE`: it would turn the warnings red.
$global:LASTEXITCODE = 0

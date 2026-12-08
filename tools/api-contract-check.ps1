<#
.SYNOPSIS
    Fails when the API contract of this branch breaks clients of the target branch, unless the break is allowed.
.DESCRIPTION
    Compares docs/api/openapi.json (written by every build of the API) with the copy at the merge base of -BaseRef and
    HEAD, using oasdiff in Docker. The question is what a client that is running now will do with the new API.
    A break made on purpose is allowed by an entry in docs/api/breaking-allowed.txt that this branch adds; the format is
    in the header of that file, what the check sees in docs/api-contract.md. Uncommitted changes count, so it can run before a commit (build the API first).
    Exit code 0 = passes (or the base has no snapshot yet), 1 = breaking changes that are not allowed. A check that could
    not run (git, Docker, an unreadable file) stops with an error, never with 0.
.EXAMPLE
    ./tools/api-contract-check.ps1 -BaseRef master
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $BaseRef,

    # The repository to check (default: the one of the current folder). The tests point it at throwaway repositories.
    [string] $RepositoryRoot
)

$ErrorActionPreference = 'Stop'
# Exit codes of git and Docker are checked here, one by one.
$PSNativeCommandUseErrorActionPreference = $false
$inActions = $env:GITHUB_ACTIONS -eq 'true'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.ApiContract.psm1" -Force

$snapshot = 'docs/api/openapi.json'
$allowed = 'docs/api/breaking-allowed.txt'

function Invoke-Git([string[]] $Arguments) {
    $output = git -C $root @Arguments
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed (exit code $LASTEXITCODE)." }
    return $output
}

# The lines of a file at the base commit, $null when the commit does not have it. Any other git failure throws.
function Get-BaseFile([string] $Path) {
    if (-not (Invoke-Git 'ls-tree', '--name-only', $base, '--', $Path)) { return $null }
    return , @(Invoke-Git 'show', "${base}:$Path")
}

# Runs the comparison; the changes come back as objects. Anything but an expected exit code with a JSON answer is a
# failure to compare, never "no changes".
function Compare-Contract([string[]] $Options, [int[]] $ExpectedExitCodes) {
    $result = Invoke-Oasdiff -Folder $work -Arguments (@('breaking', 'base.json', 'head.json', '--format', 'json') + $Options)
    if ($result.ExitCode -notin $ExpectedExitCodes -or -not $result.Output.TrimStart().StartsWith('[')) {
        throw "oasdiff failed (exit code $($result.ExitCode)): $($result.Errors) $($result.Output)"
    }
    $changes = @($result.Output | ConvertFrom-Json)
    return [pscustomobject]@{ ExitCode = $result.ExitCode; Changes = $changes }
}

function Write-Annotation([string] $Level, [string] $Message) {
    $escaped = $Message.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
    Write-Host "::$Level title=API contract::$escaped"
}

$encoding = [Console]::OutputEncoding
$work = $null
$failed = $false
try {
    # git prints the files as UTF-8.
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8

    $root = if ($RepositoryRoot) { (Resolve-Path -LiteralPath $RepositoryRoot).ProviderPath } else { "$(git rev-parse --show-toplevel)".Trim() }
    $base = "$(git -C $root merge-base $BaseRef HEAD)".Trim()
    if ($LASTEXITCODE -ne 0 -or -not $base) { throw "No merge base of '$BaseRef' and HEAD." }

    # Read before anything can end the run: a file we do not understand must not wait for the next pull request.
    $headAllowed = Join-Path $root $allowed
    $headLines = if (Test-Path -LiteralPath $headAllowed) { @(Get-Content -LiteralPath $headAllowed -Encoding utf8) } else { @() }
    $exceptions = @(Get-EffectiveExceptions -BaseLines (Get-BaseFile $allowed) -HeadLines $headLines)

    $baseSnapshot = Get-BaseFile $snapshot
    if ($null -eq $baseSnapshot) {
        Write-Host "No API snapshot at ${BaseRef}: nothing to compare." -ForegroundColor Green
        return
    }
    $headSnapshot = Join-Path $root $snapshot
    if (-not (Test-Path -LiteralPath $headSnapshot)) {
        throw "$snapshot is missing, but $BaseRef has it: build the API and commit the file."
    }

    # Not Directory.CreateTempSubdirectory: on Linux it is 0700 and the container's user could not read it.
    $work = (New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) "api-contract-$([Guid]::NewGuid().ToString('N'))")).FullName
    Set-Content -LiteralPath "$work/base.json" -Value $baseSnapshot -Encoding utf8
    Copy-Item -LiteralPath $headSnapshot -Destination "$work/head.json"

    # First everything, to know which entries match something; then the verdict with the entries applied.
    $all = Compare-Contract -Options @() -ExpectedExitCodes 0
    $options = @('--fail-on', 'ERR')
    if ($exceptions) {
        Set-Content -LiteralPath "$work/ignore.txt" -Value $exceptions.Change -Encoding utf8
        $options += '--err-ignore', 'ignore.txt'
    }
    $verdict = Compare-Contract -Options $options -ExpectedExitCodes 0, 1

    $errors = @($all.Changes | Where-Object level -EQ 3)
    $unused = @(Get-UnusedExceptions -Entries $exceptions -Changes $errors)
    foreach ($entry in $exceptions | Where-Object { $_ -notin $unused }) {
        Write-Host "Allowed: $($entry.Change)`n    reason: $($entry.Reason)" -ForegroundColor Yellow
    }
    foreach ($entry in $unused) {
        $message = "$allowed line $($entry.Line) allows nothing (no such change): $($entry.Change)"
        if ($inActions) { Write-Annotation 'warning' $message } else { Write-Host $message -ForegroundColor Yellow }
    }
    foreach ($change in $verdict.Changes | Where-Object level -EQ 2) {
        $message = Format-BreakingChange -Change $change
        if ($inActions) { Write-Annotation 'warning' $message } else { Write-Host "Warning: $message" -ForegroundColor Yellow }
    }

    if ($verdict.ExitCode -eq 0) {
        $summary = if ($unused.Count -lt $exceptions.Count) { 'Only allowed breaking changes' } else { 'No breaking changes' }
        Write-Host "$summary of the API compared with $BaseRef." -ForegroundColor Green
        return
    }

    $failed = $true
    $breaks = @($verdict.Changes | Where-Object level -EQ 3 | ForEach-Object { Format-BreakingChange -Change $_ } | Select-Object -Unique)
    Write-Host "Breaking changes of the API compared with ${BaseRef}:" -ForegroundColor Red
    foreach ($line in $breaks) {
        Write-Host "    $line"
        if ($inActions) { Write-Annotation 'error' $line }
    }
    Write-Host @"

A client that is running now (or cached in a browser) can fail on this (docs/api-contract.md). Either:
  1. make the change compatible: add instead of changing, keep the old field while a client may use it; or
  2. if the break is intended, add each line above to $allowed, with "# reason: <why>" right above it.
"@
}
catch {
    # On the pull request page a thrown error shows only as "exit code 1": say why there too.
    if ($inActions) { Write-Annotation 'error' $_.Exception.Message }
    throw
}
finally {
    [Console]::OutputEncoding = $encoding
    if ($work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($failed) { exit 1 }
exit 0

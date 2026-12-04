<#
.SYNOPSIS
    Does the PREVIOUS version survive this branch's migrations? (PR check old-version-compat)
.DESCRIPTION
    base = the merge base of -BaseRef and HEAD, checked out into a temporary worktree:
      1. the database is dropped, then base migrations + base demo data create it
      2. this checkout's migrations on top of them
      3. the base API runs against the result, and the base Bruno collection checks it
    No new migration = nothing to check, exit 0. Run from the repository (its current checkout is what is tested).
    It sees only what the base Bruno collection exercises, and only the API: not the Web, DbTool or unused queries.
.EXAMPLE
    ./tools/compat-check.ps1 -BaseRef master -ConnectionString 'Host=localhost;Port=5442;Database=ee_compat;Username=postgres;Password=postgres'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $BaseRef,

    # A throwaway database whose name contains 'compat': it is DROPPED and created again.
    [Parameter(Mandatory)] [string] $ConnectionString,

    [ValidateRange(1024, 65535)] [int] $Port = 5136
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Compat.psm1" -Force
Assert-CompatDatabase -ConnectionString $ConnectionString

function Invoke-Step([string] $Title, [scriptblock] $Command) {
    Write-Host "==> $Title" -ForegroundColor Cyan
    $global:LASTEXITCODE = 0
    & $Command
    if ($LASTEXITCODE -ne 0) { throw "'$Title' failed (exit code $LASTEXITCODE)." }
}

# Applies the migrations of the checkout in the current directory to EE_DB. A fresh checkout (the base worktree, CI)
# needs the tool and the packages restored first: `dotnet ef` does neither.
function Update-Database {
    dotnet tool restore | Out-Null
    if ($LASTEXITCODE -ne 0) { return }
    dotnet restore src/EphemeralEnvs.Data | Out-Null
    if ($LASTEXITCODE -ne 0) { return }
    dotnet ef database update --project src/EphemeralEnvs.Data
}

$startedIn = Get-Location
$root = "$(git rev-parse --show-toplevel)".Trim()
Set-Location $root
$base = "$(git merge-base $BaseRef HEAD)".Trim()
if (-not $base) { throw "No merge base of '$BaseRef' and HEAD." }

# git grep exits 1 when nothing matches; any other failure must not read as "no migrations".
# Options go before the pattern, the commit after it.
function Get-GrepLines([string[]] $Options, [string] $Commit) {
    $at = @($Commit | Where-Object { $_ })
    $lines = @(git grep -h -E @Options -e 'Migration(Attribute)?\(' @at -- src/EphemeralEnvs.Data)
    if ($LASTEXITCODE -gt 1) { throw "git grep failed (exit code $LASTEXITCODE)." }
    $lines
}

# --untracked: a migration that is not committed yet counts, so the check works before the commit.
$baseIds = Get-MigrationIds -GrepLines (Get-GrepLines -Commit $base)
$headIds = Get-MigrationIds -GrepLines (Get-GrepLines -Options '--untracked')
if (-not $headIds) { throw 'No migration found in this checkout: the check cannot tell what is new.' }
if (-not (Test-HasNewMigration -BaseIds $baseIds -HeadIds $headIds)) {
    Write-Host "No new migrations compared with ${BaseRef}: nothing to check." -ForegroundColor Green
    Set-Location $startedIn
    exit 0
}

$baseDir = Join-Path ([IO.Path]::GetTempPath()) "ee-compat-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
$log = "$baseDir.api.log"
$url = "http://localhost:$Port"
$api = $null
$failed = $true

# The check sets these for its child processes; the caller's session gets them back.
$environment = @{}
foreach ($name in 'EE_DB', 'ConnectionStrings__Default', 'App__EnvironmentName', 'ASPNETCORE_URLS',
    'FeatureManagement__ProductStats', 'QA_TOKEN') {
    $environment[$name] = [Environment]::GetEnvironmentVariable($name)
}

try {
    $client = [Net.Sockets.TcpClient]::new()
    try { $client.Connect('localhost', $Port); throw "Port $Port is in use (an API running from the IDE?). Stop it or pass -Port." }
    catch [Net.Sockets.SocketException] { }
    finally { $client.Dispose() }

    Invoke-Step "Check out the previous version ($($base.Substring(0, 12)))" { git worktree add --detach $baseDir $base | Out-Null }

    $env:EE_DB = $ConnectionString
    Push-Location $baseDir
    try {
        Invoke-Step 'Previous version: a fresh database with its migrations' {
            # Leftovers of an earlier run would be tested instead of this branch.
            dotnet tool restore | Out-Null
            dotnet restore src/EphemeralEnvs.Data | Out-Null
            dotnet ef database drop --force --project src/EphemeralEnvs.Data
            if ($LASTEXITCODE -ne 0) { return }
            Update-Database
        }
        $env:ConnectionStrings__Default = $ConnectionString
        $env:App__EnvironmentName = 'compat'
        Invoke-Step 'Previous version: demo data' { dotnet run --project src/EphemeralEnvs.DbTool -c Release -- seed }
    }
    finally { Pop-Location }

    Invoke-Step "This branch's migrations on top" { Update-Database }

    Invoke-Step 'Build the previous API' { dotnet build (Join-Path $baseDir 'src/EphemeralEnvs.Api') -c Release | Out-Host }

    $env:ASPNETCORE_URLS = $url
    # Flags on: more of the code runs.
    $env:FeatureManagement__ProductStats = 'true'
    $binaries = Join-Path $baseDir 'src/EphemeralEnvs.Api/bin/Release/net10.0'
    Write-Host '==> Start the previous API on the new schema' -ForegroundColor Cyan
    $api = Start-Process dotnet -ArgumentList 'EphemeralEnvs.Api.dll' -WorkingDirectory $binaries -PassThru `
        -RedirectStandardOutput $log -RedirectStandardError "$log.err"

    $deadline = [DateTime]::UtcNow.AddSeconds(60)
    $ready = $false
    while (-not $ready -and [DateTime]::UtcNow -lt $deadline) {
        if ($api.HasExited) { throw "The previous API exited (code $($api.ExitCode))." }
        try { $ready = (Invoke-WebRequest "$url/health/ready" -TimeoutSec 3 -SkipHttpErrorCheck).StatusCode -eq 200 }
        catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not $ready) { throw 'The previous API did not become ready in 60 s.' }

    $bruno = Join-Path $baseDir 'tests/bruno'
    if (-not (Test-Path (Join-Path $bruno 'package.json'))) { throw 'The previous version has no Bruno collection (tests/bruno).' }
    Push-Location $bruno
    try {
        Invoke-Step 'Install the previous Bruno CLI' { npm ci --no-audit --no-fund | Out-Null }
        Invoke-Step 'Previous Bruno collection' {
            $env:QA_TOKEN = 'compat'
            # --no-install: never let npx fetch some other package called "bru" from the registry.
            npx --no-install bru run --env ide --env-var "baseUrl=$url" --env-var "apiHost=localhost:$Port" --reporter-skip-headers X-QA-Token
        }
    }
    finally { Pop-Location }

    $failed = $false
    Write-Host 'The previous version works on the new schema (as far as its Bruno collection looks).' -ForegroundColor Green
}
catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    if ($api -and -not $api.HasExited) {
        $api.Kill($true)
        $api.WaitForExit(10000) | Out-Null
    }
    if ($failed -and (Test-Path $log)) {
        Write-Host '--- errors in the log of the previous API:' -ForegroundColor Yellow
        Select-String -Path $log -Pattern '"LogLevel":"Error"' | Select-Object -First 3 | ForEach-Object {
            $line = $_.Line
            Write-Host ($line.Substring(0, [Math]::Min(600, $line.Length)))
        }
        # The JSON log escapes a quote inside a message (\u0022 or \"): undo that, or the message is cut at the first one.
        (Get-Content $log -Raw).Replace('\u0022', "'").Replace('\"', "'") | Select-String -Pattern '\d{5}: [^"\\]+' -AllMatches |
            ForEach-Object { $_.Matches.Value } |
            Sort-Object -Unique | Select-Object -First 5 | ForEach-Object { Write-Host "database error $_" -ForegroundColor Yellow }
    }
    foreach ($name in $environment.Keys) { [Environment]::SetEnvironmentVariable($name, $environment[$name]) }
    Set-Location $root
    if (Test-Path $baseDir) {
        git worktree remove --force $baseDir
        if (Test-Path $baseDir) { Write-Host "Could not remove $baseDir (still locked?)." -ForegroundColor Yellow }
    }
    git worktree prune
    Remove-Item -LiteralPath $log, "$log.err" -Force -ErrorAction SilentlyContinue
    Set-Location $startedIn
}

if ($failed) { exit 1 }

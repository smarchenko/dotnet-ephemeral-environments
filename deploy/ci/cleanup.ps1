#Requires -Version 7.2
<#
.SYNOPSIS
    The nightly cleanup of the server (.github/workflows/cleanup.yml): removes what is certainly unused and reminds about
    stale envs. What to do is decided by Get-CleanupPlan (deploy/lib/EphemeralEnvs.Cleanup.psm1).
.DESCRIPTION
    Reads everything first (envs and databases of the server, pull requests of GitHub): a lookup that fails stops the run
    before anything is changed. Then destroys and drops through ./deploy/destroy.ps1, edits and adds comments, removes
    unused images and writes the job summary. One failed step does not stop the others; the run ends with exit code 1.
    Reads GITHUB_REPOSITORY, GITHUB_STEP_SUMMARY, GH_TOKEN and the server settings (EE_SERVER_HOST, EE_DOMAIN,
    EE_REGISTRY, EE_BASIC_AUTH_*) from the environment.
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseLiteralInitializerForHashtable', '', Justification = 'a case-sensitive hashtable on purpose: branch names differ by case in git')]
param(
    [ValidateRange(0, 365)] [int] $StaleDays = 7,
    # Change nothing; the summary says what would happen.
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Cleanup.psm1" -Force
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Ci.psm1" -Force
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Deploy.psm1" -Force

if ($env:GITHUB_REPOSITORY -notmatch '^(?<owner>[A-Za-z0-9._-]+)/[A-Za-z0-9._-]+$') { throw 'GITHUB_REPOSITORY is not owner/name.' }
$owner = $Matches.owner
$repo = $env:GITHUB_REPOSITORY

# 1. Read everything before the first change.
$inventory = Use-DockerEnv -Server { Get-ServerInventory }
$envs = @($inventory.Envs)

# Branch names differ by case in git, so the keys do too.
$pulls = [hashtable]::new([StringComparer]::Ordinal)
foreach ($row in $envs) {
    $branch = "$($row.Branch)"
    if ($pulls.ContainsKey($branch)) { continue }
    # A name from a server label goes into a URL: an unsafe one is not looked up (the plan only reports its env).
    try { Assert-SafeRefName -Value $branch -Name 'branch' } catch { continue }
    $found = @(gh api "repos/$repo/pulls?head=${owner}:$branch&state=all&per_page=100" --paginate | ConvertFrom-Json)
    if ($LASTEXITCODE -ne 0) { throw "Could not list the pull requests of branch '$branch'." }
    $pulls[$branch] = @($found | Where-Object { $_.head.ref -ceq $branch } | ForEach-Object {
            [pscustomobject]@{ Number = $_.number; State = $_.state; ClosedAt = $_.closed_at; Repo = $_.head.repo.full_name }
        })
}

$plan = @(Get-CleanupPlan -Envs $envs -Databases @($inventory.Databases) -PullRequests $pulls -Repository $repo `
        -Now ([DateTime]::UtcNow) -StaleDays $StaleDays)

# 2. Carry it out, one action at a time.
$failures = [System.Collections.Generic.List[string]]::new()
$failed = [System.Collections.Generic.List[object]]::new()

if (-not $DryRun) {
    foreach ($action in $plan | Where-Object Action -In 'destroy', 'drop') {
        try {
            # -AsBranch, -IfDeployedAt: an env taken over or deployed again since the inventory is left alone.
            $arguments = @{ Server = $true; Env = $action.Env }
            if ($action.Action -eq 'destroy') {
                $arguments.AsBranch = $action.Branch
                $arguments.IfDeployedAt = "$(@($envs | Where-Object Env -ceq $action.Env)[0].DeployedAt)"
            }
            & "$PSScriptRoot/../destroy.ps1" @arguments | Out-Host
        }
        catch {
            $failures.Add("Env '$($action.Env)' not removed: $($_.Exception.Message)")
            $failed.Add($action)
            continue
        }
        if ($action.Action -ne 'destroy') { continue }
        try { & "$PSScriptRoot/update-comment.ps1" -Env $action.Env -Branch $action.Branch -Removed -Pr $action.Pr -NoSummary }
        catch { $failures.Add("Env '$($action.Env)' removed, its comment not edited: $($_.Exception.Message)") }
    }

    foreach ($action in $plan | Where-Object { $_.Action -eq 'remind' -and $_.Pr -gt 0 }) {
        try {
            & "$PSScriptRoot/set-comment.ps1" -Env $action.Env -Pr $action.Pr -Marker (Get-ReminderMarker -Env $action.Env) `
                -Body (New-ReminderComment -Env $action.Env -Days $action.Days)
        }
        catch {
            $failures.Add("Env '$($action.Env)': reminder not written: $($_.Exception.Message)")
            $failed.Add($action)
        }
    }
}

# After the removals, so their images are unused now.
$images = @()
try { $images = @(Use-DockerEnv -Server { Invoke-EnvImagePrune -DryRun:$DryRun -PassThru }) }
catch { $failures.Add("Unused images not removed: $($_.Exception.Message)") }

# 3. What happened.
$done = @($plan | Where-Object { $_ -notin $failed })
$summary = New-CleanupSummary -Plan $done -Images $images -Failures $failures.ToArray() -DryRun:$DryRun
if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $summary }
Write-Host $summary

exit $(if ($failures.Count) { 1 } else { 0 })

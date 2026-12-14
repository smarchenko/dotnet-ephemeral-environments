#Requires -Version 7.2
<#
.SYNOPSIS
    The preview comment of a pull request and the job summary, after a deploy or a destroy (the preview workflow).
.DESCRIPTION
    -Removed: edits an existing comment of the env to "Preview removed" (never creates one). Otherwise writes the links,
    commit and smoke result. The pull request is -Pr, else the open one of <owner>:<branch>; none = only the job summary.
    With a pull request it also deletes the reminder comment of the env (the nightly cleanup).
    Reads GITHUB_REPOSITORY, GITHUB_STEP_SUMMARY, GITHUB_RUN_ID, GITHUB_SERVER_URL and EE_DOMAIN from the environment.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Env,
    [Parameter(Mandatory)] [string] $Branch,
    [ValidateSet('passed', 'failed', 'skipped')] [string] $Smoke = 'skipped',
    [switch] $Removed,
    [int] $Pr = 0,
    # The -Flags list the env runs with (empty = defaults), shown in the comment.
    [AllowEmptyString()] [string] $Flags = '',
    # The caller writes its own job summary (the cleanup).
    [switch] $NoSummary
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Ci.psm1" -Force

Assert-SafeRefName -Value $Env -Name 'env'
Assert-SafeRefName -Value $Branch -Name 'branch'
Assert-SafeFlags $Flags
if ($env:GITHUB_REPOSITORY -notmatch '^(?<owner>[A-Za-z0-9._-]+)/[A-Za-z0-9._-]+$') { throw 'GITHUB_REPOSITORY is not owner/name.' }
$owner = $Matches.owner
$repo = $env:GITHUB_REPOSITORY

if ($Pr -le 0) {
    # `gh pr list --head` takes no owner; the REST filter does, so a fork PR with the same branch name is not matched.
    $found = gh api "repos/$repo/pulls?head=${owner}:$Branch&state=open" --jq '.[0].number // empty'
    if ($LASTEXITCODE -ne 0) { throw 'Could not look for the pull request.' }
    if ("$found".Trim() -match '^\d+$') { $Pr = [int] "$found".Trim() }
}

if ($Removed) {
    $body = New-PreviewRemovedComment -Env $Env -Branch $Branch
}
else {
    if ($env:EE_DOMAIN -notmatch '^[A-Za-z0-9.-]+$') { throw 'EE_DOMAIN is not set.' }
    $run = "$($env:GITHUB_SERVER_URL)/$repo/actions/runs/$($env:GITHUB_RUN_ID)"
    $web = "https://$Env.$($env:EE_DOMAIN)"
    $api = "https://$Env-api.$($env:EE_DOMAIN)"
    $body = New-PreviewComment -Env $Env -Branch $Branch -Commit "$(git rev-parse --short=12 HEAD)".Trim() `
        -DeployedAt ([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')) -WebUrl $web -ApiUrl $api -Smoke $Smoke -RunUrl $run -Flags $Flags
}

if ($env:GITHUB_STEP_SUMMARY -and -not $NoSummary) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value ($body + "`n") }
if ($Pr -gt 0) {
    & "$PSScriptRoot/set-comment.ps1" -Env $Env -Pr $Pr -Body $body -OnlyIfExists:$Removed
    # Deployed again or gone: a later stale period must notify again.
    & "$PSScriptRoot/remove-reminder.ps1" -Env $Env -Pr $Pr
}
else {
    Write-Host 'No open pull request for this branch: the links are in the job summary only.'
}

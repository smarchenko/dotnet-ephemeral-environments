#Requires -Version 7.2
<#
.SYNOPSIS
    Deletes the reminder comment of an env on a pull request (the cleanup wrote it); nothing when there is none.
.DESCRIPTION
    Called after a deploy and a destroy, so that a later stale period notifies again. Only a comment of
    github-actions[bot] that starts with the reminder marker of the env counts. Uses `gh`; GITHUB_REPOSITORY names the
    repository.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Env,
    [Parameter(Mandatory)] [ValidateRange(1, 1000000)] [int] $Pr
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Ci.psm1" -Force
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Cleanup.psm1" -Force

if ($env:GITHUB_REPOSITORY -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') { throw 'GITHUB_REPOSITORY is not set to owner/name.' }
$repo = $env:GITHUB_REPOSITORY

$comments = @(gh api "repos/$repo/issues/$Pr/comments" --paginate | ConvertFrom-Json)
if ($LASTEXITCODE -ne 0) { throw 'Could not list the comments.' }
$existing = Select-PreviewComment -Comments $comments -Marker (Get-ReminderMarker -Env $Env)
if (-not $existing) { return }
gh api -X DELETE "repos/$repo/issues/comments/$($existing.id)" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'gh failed to delete the reminder comment.' }
Write-Host "Deleted the reminder comment of $Env on PR #$Pr."

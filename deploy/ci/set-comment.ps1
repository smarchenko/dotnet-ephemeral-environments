#Requires -Version 7.2
<#
.SYNOPSIS
    Creates or edits the preview comment of a pull request (the preview workflow).
.DESCRIPTION
    Finds the comment of this env (written by github-actions[bot], starting with its marker) and edits it, else adds
    one. Uses `gh` with GITHUB_TOKEN; GITHUB_REPOSITORY names the repository. The body goes through stdin.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Env,
    [Parameter(Mandatory)] [ValidateRange(1, 1000000)] [int] $Pr,
    [Parameter(Mandatory)] [string] $Body,
    # Edit only: when the env has no comment yet, do nothing (a removal must not create one).
    [switch] $OnlyIfExists
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Ci.psm1" -Force

if ($env:GITHUB_REPOSITORY -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') { throw 'GITHUB_REPOSITORY is not set to owner/name.' }
$repo = $env:GITHUB_REPOSITORY
$marker = Get-PreviewMarker -Env $Env
if (-not $Body.StartsWith($marker, [StringComparison]::Ordinal)) { throw 'The body does not start with the marker of this env.' }

$comments = @(gh api "repos/$repo/issues/$Pr/comments" --paginate | ConvertFrom-Json)
if ($LASTEXITCODE -ne 0) { throw 'Could not list the comments.' }
$existing = Select-PreviewComment -Comments $comments -Marker $marker
$payload = @{ body = $Body } | ConvertTo-Json -Compress
if (-not $existing -and $OnlyIfExists) {
    Write-Host "No preview comment of $Env on PR #${Pr}: nothing to edit."
    return
}
if ($existing) {
    $payload | gh api -X PATCH "repos/$repo/issues/comments/$($existing.id)" --input - | Out-Null
    Write-Host "Edited the preview comment of $Env on PR #$Pr."
}
else {
    $payload | gh api -X POST "repos/$repo/issues/$Pr/comments" --input - | Out-Null
    Write-Host "Added the preview comment of $Env to PR #$Pr."
}
if ($LASTEXITCODE -ne 0) { throw 'gh failed to write the comment.' }

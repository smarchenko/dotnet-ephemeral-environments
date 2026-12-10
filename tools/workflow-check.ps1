#Requires -Version 7.2
<#
.SYNOPSIS
    Lints the GitHub Actions workflows (.github/workflows) with actionlint: syntax, expressions, shell steps.
.DESCRIPTION
    actionlint runs from a Docker image pinned by digest, on a copy of the workflows (nothing else of the repo goes
    into the container). Exit code 1, and on GitHub an error annotation, when it finds a problem. The CI job
    `workflow-checks` runs this same script.
.EXAMPLE
    ./tools/workflow-check.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$inActions = $env:GITHUB_ACTIONS -eq 'true'

# Latest stable of December 2026, by digest. To update: pull the new tag, read its digest with
# `docker image inspect <image> --format '{{index .RepoDigests 0}}'`, change it here, run the script.
$actionlintImage = 'rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667'

$source = Join-Path (git rev-parse --show-toplevel) '.github/workflows'
$context = if ($IsWindows -and -not $env:DOCKER_HOST) { @('--context', 'desktop-linux') } else { @() }
$user = if ($IsWindows) { @() } else { @('--user', "$(id -u):$(id -g)") }

$work = Join-Path ([IO.Path]::GetTempPath()) "workflow-check-$([Guid]::NewGuid().ToString('N'))"
try {
    # actionlint looks for the root of a git repository: an empty .git folder is enough.
    New-Item -ItemType Directory -Path "$work/.github", "$work/.git" | Out-Null
    Copy-Item -LiteralPath $source -Destination "$work/.github/workflows" -Recurse
    if ($IsLinux) { chmod -R a+rX $work }
    Write-Host '==> actionlint' -ForegroundColor Cyan
    docker @context run --rm @user --mount "type=bind,source=$work,target=/repo,readonly" --workdir /repo $actionlintImage -color
    if ($LASTEXITCODE -ne 0) {
        if ($inActions) { Write-Host '::error title=Workflows::actionlint found problems (see the log of this job)' }
        Write-Host 'FAILED: actionlint' -ForegroundColor Red
        exit 1
    }
    Write-Host 'Workflow checks passed.' -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

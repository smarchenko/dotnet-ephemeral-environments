#Requires -Version 7.2
<#
.SYNOPSIS
    Checks the Dockerfiles of src/ and the images they build: hadolint on the Dockerfiles, a build of the three images
    (api, web, migrator, as deploy builds them) and a Trivy scan of each for fixable HIGH and CRITICAL vulnerabilities.
.DESCRIPTION
    Both tools run from Docker images pinned by digest. Every step always runs, so one failure does not hide another:
    exit code 1, and on GitHub an error annotation per failed step, when a Dockerfile breaks a hadolint rule of
    warning level or above (.hadolint.yaml), an image does not build, or Trivy finds a vulnerability that has a fix and
    is not an exception of .trivyignore.yaml (each with a statement and an expiry date). Trivy reads the image from a
    tar made by `docker save`: the Docker socket is not given to its container. Needs Docker and network (Trivy's
    vulnerability database, downloaded once per run). The CI job `image-checks` runs this same script.
.EXAMPLE
    ./tools/image-check.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$inActions = $env:GITHUB_ACTIONS -eq 'true'

# Latest stable versions of December 2026, by digest. Trivy: the image of infra-check.ps1 (keep the two the same).
# To update: pull the new tag, read its digest with `docker image inspect <image> --format '{{index .RepoDigests 0}}'`,
# change it here, run the script.
$hadolintImage = 'hadolint/hadolint:v2.17.0@sha256:fcfb13bca1f605f3eb57d6afe57feb3451d1d4cbdfee1d3bdeeb3e7275b0f569'
$trivyImage = 'aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36'

# The images and Dockerfiles that deploy builds (EnvImages in deploy/lib/EphemeralEnvs.Deploy.psm1).
$images = [ordered]@{
    api      = 'src/EphemeralEnvs.Api/Dockerfile'
    web      = 'src/EphemeralEnvs.Web/Dockerfile'
    migrator = 'src/EphemeralEnvs.DbTool/Dockerfile'
}

$root = (git rev-parse --show-toplevel)
# @(...) so that an empty list is an empty array, not $null: splatting $null hands docker an empty argument.
$context = @(if ($IsWindows -and -not $env:DOCKER_HOST) { '--context', 'desktop-linux' })
$user = @(if (-not $IsWindows) { '--user', "$(id -u):$(id -g)", '--env', 'HOME=/tmp' })
$failed = @()

$work = Join-Path ([IO.Path]::GetTempPath()) "image-check-$([Guid]::NewGuid().ToString('N'))"
try {
    New-Item -ItemType Directory -Path "$work/cache" | Out-Null
    if ($IsLinux) { chmod -R a+rwX $work }
    $ignoreFile = Join-Path $root '.trivyignore.yaml'
    if (Test-Path -LiteralPath $ignoreFile) { Copy-Item -LiteralPath $ignoreFile -Destination "$work/.trivyignore.yaml" }

    Write-Host '==> hadolint' -ForegroundColor Cyan
    docker @context run --rm @user --mount "type=bind,source=$root,target=/repo,readonly" --workdir /repo $hadolintImage hadolint @($images.Values)
    if ($LASTEXITCODE -ne 0) { $failed += 'hadolint' }

    $built = @()
    foreach ($name in $images.Keys) {
        Write-Host "==> build $name" -ForegroundColor Cyan
        docker @context build --pull -f (Join-Path $root $images[$name]) -t "ee-scan/${name}:ci" $root
        if ($LASTEXITCODE -ne 0) { $failed += "build $name"; continue }
        $built += $name
    }

    foreach ($name in $built) {
        Write-Host "==> trivy $name" -ForegroundColor Cyan
        docker @context save -o "$work/$name.tar" "ee-scan/${name}:ci"
        if ($LASTEXITCODE -ne 0) { $failed += "trivy $name"; continue }
        $ignore = if (Test-Path -LiteralPath "$work/.trivyignore.yaml") { @('--ignorefile', '/scan/.trivyignore.yaml') } else { @() }
        docker @context run --rm @user `
            --mount "type=bind,source=$work,target=/scan,readonly" --mount "type=bind,source=$work/cache,target=/cache" `
            $trivyImage image --input "/scan/$name.tar" --cache-dir /cache --scanners vuln --severity 'HIGH,CRITICAL' `
            --ignore-unfixed --exit-code 1 @ignore
        if ($LASTEXITCODE -ne 0) { $failed += "trivy $name" }
    }

    foreach ($step in $failed) {
        if ($inActions) { Write-Host "::error title=Images::$step failed (see the log of this job)" }
        Write-Host "FAILED: $step" -ForegroundColor Red
    }
    if ($failed) { exit 1 }
    Write-Host 'Image checks passed.' -ForegroundColor Green
}
finally {
    foreach ($name in $images.Keys) { $null = docker @context rmi -f "ee-scan/${name}:ci" 2>&1 }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

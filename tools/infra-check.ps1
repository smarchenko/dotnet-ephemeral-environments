#Requires -Version 7.2
<#
.SYNOPSIS
    Checks the Terraform in infra/hetzner without any cloud account: format, validity, its tests, tflint and a
    Trivy scan for misconfigurations.
.DESCRIPTION
    Every tool runs from a Docker image pinned by digest (below), on a throwaway copy of infra/hetzner: your
    .terraform folder, state and terraform.tfvars (tokens) are never read or touched. Stops at the first failing check:
    exit code 1, and on GitHub an error annotation names the check. Needs Docker and network (provider download,
    Trivy's rule bundle). The CI job `infra-checks` runs this same script.
.EXAMPLE
    ./tools/infra-check.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
# Exit codes of the tools are checked here.
$PSNativeCommandUseErrorActionPreference = $false
$inActions = $env:GITHUB_ACTIONS -eq 'true'

# Latest stable versions of December 2026, by digest. Trivy: 0.77.0 is after the supply chain incident of its
# ecosystem in March 2026 (GHSA-69fq-xp46-6x23). To update: pull the new tag, read its digest with
# `docker image inspect <image> --format '{{index .RepoDigests 0}}'`, change it here, run the script.
$terraformImage = 'hashicorp/terraform:1.17.3@sha256:6d6999dfef9c3b8c2e2b34bd13cd8c5f856b17565933d505c62add4893891a0f'
$tflintImage = 'ghcr.io/terraform-linters/tflint:v0.66.0@sha256:65b9944a9274c4989492c1d79998c2801664bf8a55fddb4bd3a9e6d73a006ddc'
$trivyImage = 'aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36'

$source = Join-Path (git rev-parse --show-toplevel) 'infra/hetzner'
if (-not (Test-Path -LiteralPath $source)) { throw "$source not found." }

# On Windows: Docker Desktop's Linux engine whatever the current context is (as the deploy scripts do). On Linux the
# container runs as the caller, so the files it writes can be deleted again.
$context = if ($IsWindows -and -not $env:DOCKER_HOST) { @('--context', 'desktop-linux') } else { @() }
$user = if ($IsWindows) { @() } else { @('--user', "$(id -u):$(id -g)", '--env', 'HOME=/tmp') }

function Invoke-Check([string] $Name, [string] $Image, [string[]] $Arguments) {
    Write-Host "==> $Name" -ForegroundColor Cyan
    docker @context run --rm @user --mount "type=bind,source=$work,target=/src" --workdir /src $Image @Arguments
    if ($LASTEXITCODE -ne 0) {
        if ($inActions) { Write-Host "::error title=Infra::$Name failed (see the log of this job)" }
        Write-Host "FAILED: $Name" -ForegroundColor Red
        exit 1
    }
}

$work = Join-Path ([IO.Path]::GetTempPath()) "infra-check-$([Guid]::NewGuid().ToString('N'))"
try {
    Copy-Item -LiteralPath $source -Destination $work -Recurse
    # Nothing local goes into the containers.
    Get-ChildItem -LiteralPath $work -Recurse -Force |
        Where-Object { $_.Name -eq '.terraform' -or $_.Name -like '*.tfstate*' -or $_.Name -like '*.tfvars' } |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    if ($IsLinux) { chmod -R a+rwX $work }

    Invoke-Check 'terraform fmt -check' $terraformImage @('fmt', '-check', '-recursive', '-diff', '-no-color')
    Invoke-Check 'terraform init' $terraformImage @('init', '-backend=false', '-input=false', '-no-color')
    Invoke-Check 'terraform validate' $terraformImage @('validate', '-no-color')
    Invoke-Check 'terraform test' $terraformImage @('test', '-no-color')
    Invoke-Check 'tflint' $tflintImage @('--chdir=/src', '--format=compact')
    Invoke-Check 'trivy config' $trivyImage @('config', '--exit-code', '1', '--severity', 'MEDIUM,HIGH,CRITICAL', '--quiet', '/src')

    Write-Host 'Infrastructure checks passed.' -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

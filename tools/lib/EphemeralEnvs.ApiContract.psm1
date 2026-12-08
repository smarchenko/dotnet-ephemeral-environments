#Requires -Version 7.2

# Helpers of tools/api-contract-check.ps1: running oasdiff.
# Keep this file ASCII-only: Windows PowerShell reads BOM-less files as cp1252.

$ErrorActionPreference = 'Stop'

# The digest pins the content, the tag is for the reader: change both together.
$script:OasdiffImage = 'tufin/oasdiff:v1.41.0@sha256:cb7cd2acde680a724c9d08c27bc687c83628c02c5869ead033b857935fb4e9f4'

# Runs oasdiff in its container. File arguments are names relative to -Folder, which it sees read-only; it has no
# network. Returns Output (stdout only, so JSON can be parsed), Errors (stderr) and ExitCode (above 1 = it did not run).
function Invoke-Oasdiff {
    param(
        [Parameter(Mandatory)] [string] $Folder,
        [Parameter(Mandatory)] [string[]] $Arguments
    )
    $source = (Resolve-Path -LiteralPath $Folder).ProviderPath
    # On Windows, Docker Desktop's Linux engine whatever the current context is (as the deploy scripts do).
    $context = if ($IsWindows -and -not $env:DOCKER_HOST) { @('--context', 'desktop-linux') } else { @() }

    $PSNativeCommandUseErrorActionPreference = $false
    $all = @(docker @context run --rm --network none --mount "type=bind,source=$source,target=/specs,readonly" `
            --workdir /specs $script:OasdiffImage @Arguments 2>&1)
    $code = $LASTEXITCODE

    [pscustomobject]@{
        Output   = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
        Errors   = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) -join "`n"
        ExitCode = $code
    }
}

Export-ModuleMember -Function Invoke-Oasdiff

#Requires -Version 7.2

# Helpers of tools/api-contract-check.ps1: the pinned oasdiff binary.
# Keep this file ASCII-only: Windows PowerShell reads BOM-less files as cp1252.

$ErrorActionPreference = 'Stop'

# The name oasdiff gives the release asset of this machine. Only what the checks run on: a developer's Windows, CI's Linux.
function Get-OasdiffPlatform {
    param(
        [Parameter(Mandatory)] [bool] $OnWindows,
        [Parameter(Mandatory)] [bool] $OnLinux,
        [Parameter(Mandatory)] [string] $Architecture
    )
    if ($Architecture -eq 'X64') {
        if ($OnWindows) { return 'windows_amd64' }
        if ($OnLinux) { return 'linux_amd64' }
    }
    $os = if ($OnWindows) { 'Windows' } elseif ($OnLinux) { 'Linux' } else { 'this OS' }
    throw "Unsupported platform for oasdiff: $os, $Architecture. Pinned are 64-bit (X64) Windows and Linux (tools/oasdiff/version.json)."
}

function Assert-FileSha256 {
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Expected
    )
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $Expected) {
        throw "Checksum mismatch of ${Path}: expected $($Expected.ToLowerInvariant()), got $actual."
    }
}

# Returns the path of the oasdiff executable of the pinned version. The archive is downloaded once, but verified on every
# run and extracted afresh, so nothing an earlier or interrupted run left behind is ever executed.
function Install-Oasdiff {
    param(
        [Parameter(Mandatory)] [string] $VersionFile,
        [Parameter(Mandatory)] [string] $CacheRoot,
        [Parameter(Mandatory)] [string] $Platform,
        [scriptblock] $Download = {
            param($url, $destination)
            $ProgressPreference = 'SilentlyContinue'
            Invoke-WebRequest -Uri $url -OutFile $destination
        }
    )
    $pinned = Get-Content -Raw -LiteralPath $VersionFile | ConvertFrom-Json
    $version = $pinned.version
    $expected = $pinned.sha256.$Platform
    if (-not $expected) { throw "$VersionFile has no checksum for platform $Platform." }

    $name = "oasdiff_${version}_${Platform}.tar.gz"
    $folder = (New-Item -ItemType Directory -Force (Join-Path $CacheRoot $version)).FullName
    $archive = Join-Path $folder $name

    if (-not (Test-Path -LiteralPath $archive)) {
        # Under another name until it is complete: an interrupted download is not mistaken for the archive.
        $partial = "$archive.partial"
        & $Download "https://github.com/oasdiff/oasdiff/releases/download/v$version/$name" $partial
        Move-Item -LiteralPath $partial -Destination $archive -Force
    }
    try { Assert-FileSha256 -Path $archive -Expected $expected }
    catch {
        # The next run downloads it again.
        Remove-Item -LiteralPath $archive -Force
        throw
    }

    $installed = Join-Path $folder $Platform
    $extracting = "$installed.extracting"
    Remove-Item -LiteralPath $installed, $extracting -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory $extracting | Out-Null
    # Relative paths: GNU tar (Git for Windows) reads "C:\..." as a remote host.
    Push-Location -LiteralPath $folder
    try {
        tar -xzf $name -C "$Platform.extracting"
        if ($LASTEXITCODE -ne 0) { throw "Extracting $archive failed (tar exit code $LASTEXITCODE)." }
    }
    finally { Pop-Location }
    Move-Item -LiteralPath $extracting -Destination $installed

    $executable = if ($Platform -like 'windows_*') { 'oasdiff.exe' } else { 'oasdiff' }
    return Join-Path $installed $executable
}

Export-ModuleMember -Function Get-OasdiffPlatform, Assert-FileSha256, Install-Oasdiff

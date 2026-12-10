#Requires -Version 7.2
<#
.SYNOPSIS
    Prepares the runner for `ssh ee-server` (the preview workflow): the CI key, ~/.ssh/config and a pinned known_hosts.
.DESCRIPTION
    Reads EE_SERVER_ADDRESS, EE_SSH_KEY and EE_SERVER_HOSTKEY from the environment (secrets of the Environment
    `preview`); prints none of them.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../lib/EphemeralEnvs.Ci.psm1" -Force

foreach ($name in 'EE_SERVER_ADDRESS', 'EE_SSH_KEY', 'EE_SERVER_HOSTKEY') {
    if (-not [Environment]::GetEnvironmentVariable($name)) { throw "$name is not set (secrets and variables of the Environment 'preview', docs/server.md)." }
}
$sshDir = Join-Path $HOME '.ssh'
New-Item -ItemType Directory -Force $sshDir | Out-Null
$keyPath = Join-Path $sshDir 'ee_ci'
# The key file must end with a newline, and only the owner may read it.
[IO.File]::WriteAllText($keyPath, ($env:EE_SSH_KEY.TrimEnd() + "`n"))
if (-not $IsWindows) { chmod 600 $keyPath }
[IO.File]::WriteAllText((Join-Path $sshDir 'config'), (New-SshConfig -Address $env:EE_SERVER_ADDRESS -KeyPath $keyPath))
[IO.File]::WriteAllText((Join-Path $sshDir 'known_hosts'), ((New-KnownHostsLine -Address $env:EE_SERVER_ADDRESS -HostKey $env:EE_SERVER_HOSTKEY) + "`n"))
Write-Host 'ssh is ready for ee-server.'

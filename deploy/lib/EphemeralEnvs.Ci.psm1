# Helpers of the preview workflow (.github/workflows/preview.yml): safe names, the runner's ssh files, the pull request
# comment. Pure functions, tested in tests/deploy/Ci.Tests.ps1; the workflow only wires them to steps.

$ErrorActionPreference = 'Stop'

function Assert-SafeRefName {
    <#
    .SYNOPSIS
        Throws unless the value is safe to hand to git, ssh, docker and gh: 1-200 characters of [A-Za-z0-9._/-], not
        starting with '-' (would be read as an option) and without '..'. Branch names and inputs come from outside.
    #>
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Value,
        [Parameter(Mandatory)] [string] $Name
    )
    if ($Value.Length -lt 1 -or $Value.Length -gt 200 -or $Value -notmatch '^[A-Za-z0-9._/-]+\z' -or $Value.StartsWith('-') -or $Value.Contains('..')) {
        throw "$Name '$Value' is not allowed (1-200 characters of letters, digits, . _ / -; no leading '-', no '..')."
    }
}

function Assert-SafeFlags {
    <#
    .SYNOPSIS
        Throws unless the flags (the -Flags list of deploy.ps1: Name, Name=false, Api:Name, Web:Name=true, comma
        separated) are plain: empty, or up to 200 characters of letters, digits and _ : , = . -. They come from outside.
    #>
    param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Value)
    if ($Value -ne '' -and $Value -notmatch '^[A-Za-z0-9_:,=.-]{1,200}\z') {
        throw "Flags '$Value' are not allowed (up to 200 characters of letters, digits and _ : , = . -)."
    }
}

function ConvertTo-FlagsList {
    <# .SYNOPSIS The label ee.flags of an env (Api:A=true;Web:B=false) as the list deploy.ps1 -Flags takes (Api:A=true,Web:B=false). #>
    [OutputType([string])]
    param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Label)
    $list = $Label -replace ';', ','
    Assert-SafeFlags $list
    $list
}

function ConvertFrom-EnvListJson {
    <# .SYNOPSIS The envs of `list.ps1 -Json` as objects with Env and Flags (already as a -Flags list). #>
    param([Parameter(Mandatory)] [AllowEmptyString()] [string] $Json)
    foreach ($row in @($Json | ConvertFrom-Json)) {
        [pscustomobject]@{ Env = "$($row.Env)"; Flags = ConvertTo-FlagsList "$($row.Flags)" }
    }
}

function Assert-SafeAddress([string] $Address) {
    $ipv4 = '^(\d{1,3}\.){3}\d{1,3}\z'
    $hostName = '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\z'
    if ($Address -notmatch $ipv4 -and $Address -notmatch $hostName) { throw "Server address '$Address' is not an IPv4 address or a host name." }
}

function New-SshConfig {
    <# .SYNOPSIS The ~/.ssh/config block of the runner: Host ee-server, user deploy, the CI key only, a known host only. #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Address,
        [Parameter(Mandatory)] [string] $KeyPath
    )
    Assert-SafeAddress $Address
    if ($KeyPath -match '[\r\n]') { throw 'Key path must be one line.' }
    @(
        'Host ee-server'
        "    HostName $Address"
        '    User deploy'
        "    IdentityFile $KeyPath"
        '    IdentitiesOnly yes'
        '    StrictHostKeyChecking yes'
        ''
    ) -join "`n"
}

function New-KnownHostsLine {
    <# .SYNOPSIS A known_hosts line pinning the server's host key (type and key; a whole ssh-keyscan line is accepted). #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Address,
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $HostKey
    )
    Assert-SafeAddress $Address
    $tokens = @("$HostKey".Trim() -split '\s+' | Where-Object { $_ })
    if ($tokens.Count -lt 2) { throw 'The host key must be "<type> <key>", e.g. "ssh-ed25519 AAAA...".' }
    $type, $key = $tokens[-2], $tokens[-1]
    if ($type -notmatch '^(ssh-[a-z0-9]+|ecdsa-sha2-[a-z0-9]+)$' -or $key -notmatch '^[A-Za-z0-9+/=]+$') { throw 'The host key is malformed.' }
    "$Address $type $key"
}

function Get-PreviewMarker([Parameter(Mandatory)] [string] $Env) { "<!-- ee-preview:$Env -->" }

# A value inside a code span: no backticks, no line breaks, so it cannot open markup, mentions or headings.
function ConvertTo-CodeSpan([AllowEmptyString()] [string] $Value) {
    '`' + (($Value -replace '[`\r\n]', '').Trim()) + '`'
}

function New-EnvTable {
    <#
    .SYNOPSIS
        Markdown table of the envs (rows of `list.ps1 -Json`) for the summary of a run. Values come from labels on the
        server, so each goes through a code span and a pipe cannot add a column. Web is a link only for our own https address.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Rows)
    if ($Rows.Count -eq 0) { return 'No environments.' }
    $cell = { param([string] $Value) (ConvertTo-CodeSpan $Value) -replace '\|', '\|' }
    $lines = @('| Env | Branch | Flags | Commit | Deployed | Web |', '| --- | --- | --- | --- | --- | --- |')
    foreach ($row in $Rows) {
        $flags = if ($row.Flags) { & $cell "$($row.Flags)" } else { 'defaults' }
        $web = if ("$($row.Url)" -match '^https://[A-Za-z0-9.-]+$') { "$($row.Url)" } else { & $cell "$($row.Url)" }
        $lines += "| $(& $cell "$($row.Env)") | $(& $cell "$($row.Branch)") | $flags | $(& $cell "$($row.Commit)") | $(& $cell "$($row.DeployedAt)") | $web |"
    }
    $lines -join "`n"
}

function New-PreviewComment {
    <# .SYNOPSIS Text of the one comment a preview env gets on its pull request (edited on every deploy). #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Env,
        [Parameter(Mandatory)] [string] $Branch,
        [Parameter(Mandatory)] [string] $Commit,
        [Parameter(Mandatory)] [string] $DeployedAt,
        [Parameter(Mandatory)] [string] $WebUrl,
        [Parameter(Mandatory)] [string] $ApiUrl,
        [Parameter(Mandatory)] [ValidateSet('passed', 'failed', 'skipped')] [string] $Smoke,
        [string] $RunUrl,
        # The -Flags list the env runs with; empty = the defaults of the apps.
        [AllowEmptyString()] [string] $Flags = ''
    )
    $icon = switch ($Smoke) { 'passed' { 'passed' } 'failed' { 'FAILED' } default { 'skipped' } }
    $lines = @(
        (Get-PreviewMarker -Env $Env)
        "### Preview $(ConvertTo-CodeSpan $Env)"
        ''
        "- Web: $(ConvertTo-CodeSpan $WebUrl)"
        "- API: $(ConvertTo-CodeSpan $ApiUrl) (Swagger: ``/swagger``)"
        "- Branch: $(ConvertTo-CodeSpan $Branch), commit $(ConvertTo-CodeSpan $Commit)"
        "- Flags: $(if ($Flags) { ConvertTo-CodeSpan $Flags } else { 'defaults' })"
        "- Deployed: $(ConvertTo-CodeSpan $DeployedAt)"
        "- Smoke test (Bruno): **$icon**"
    )
    if ($RunUrl) { $lines += "- Run: $RunUrl" }
    $lines += @('', 'The page asks for the preview password (user `qa`).')
    $lines -join "`n"
}

function New-PreviewRemovedComment {
    <# .SYNOPSIS The same comment after the env is destroyed. #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Env,
        [Parameter(Mandatory)] [string] $Branch
    )
    @((Get-PreviewMarker -Env $Env), "### Preview $(ConvertTo-CodeSpan $Env)", '', "Preview removed (branch $(ConvertTo-CodeSpan $Branch)).") -join "`n"
}

function Select-PreviewComment {
    <# .SYNOPSIS The comment to edit: written by github-actions[bot] and starting with the marker. Anyone can copy a marker. #>
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Comments,
        [Parameter(Mandatory)] [string] $Marker
    )
    $Comments | Where-Object { $_.user.login -ceq 'github-actions[bot]' -and "$($_.body)".StartsWith($Marker, [StringComparison]::Ordinal) } |
        Select-Object -First 1
}

Export-ModuleMember -Function Assert-SafeRefName, New-EnvTable, Assert-SafeFlags, ConvertTo-FlagsList, ConvertFrom-EnvListJson, New-SshConfig, New-KnownHostsLine, Get-PreviewMarker, New-PreviewComment,
New-PreviewRemovedComment, Select-PreviewComment, ConvertTo-CodeSpan

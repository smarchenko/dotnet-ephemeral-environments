#Requires -Version 7.2

# Helpers of tools/api-contract-check.ps1: running oasdiff and the exceptions file (docs/api/breaking-allowed.txt).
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

# The entries of an exceptions file, each { Change; Reason; Line }. Throws on anything that is not a comment, a blank
# line or a change with "# reason: ..." right above it: a file we do not understand allows nothing.
function Get-ExceptionEntries {
    param([AllowNull()] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $Lines)

    $reason = $null
    $number = 0
    foreach ($raw in $Lines) {
        $number++
        $line = $raw.Trim()
        if ($line -match '^#\s*reason:(?<text>.*)$') {
            $reason = $Matches.text.Trim()
            continue
        }
        if ($line -and -not $line.StartsWith('#')) {
            if ($line -notmatch '^(GET|PUT|POST|DELETE|OPTIONS|HEAD|PATCH|TRACE) /\S* \S') {
                throw "Line ${number}: `"$line`" is not a change as oasdiff prints it (METHOD /path description)."
            }
            if (-not $reason) {
                throw "Line ${number}: `"$line`" has no reason: write `"# reason: <why this break is fine>`" right above it."
            }
            [pscustomobject]@{ Change = $line; Reason = $reason; Line = $number }
        }
        # A reason is for the line right below it, nothing else.
        $reason = $null
    }
}

# The entries that count: those the head adds. By number of occurrences, so that a change allowed once before can be
# allowed again with one more entry, while an entry already in the base allows nothing. Letter case is ignored, as
# oasdiff ignores it. The base is not validated: it was, when it was a head.
function Get-EffectiveExceptions {
    param(
        [AllowNull()] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $BaseLines,
        [AllowNull()] [AllowEmptyCollection()] [AllowEmptyString()] [string[]] $HeadLines
    )
    $inBase = @{}
    foreach ($raw in $BaseLines) {
        $line = $raw.Trim()
        if ($line -and -not $line.StartsWith('#')) { $inBase[$line] = 1 + $inBase[$line] }
    }
    foreach ($entry in @(Get-ExceptionEntries -Lines $HeadLines)) {
        if ($inBase[$entry.Change] -gt 0) { $inBase[$entry.Change]-- }
        else { $entry }
    }
}

# One element of `oasdiff breaking --format json` as a line of the exceptions file (and of oasdiff's --err-ignore).
function Format-BreakingChange {
    param([Parameter(Mandatory)] [object] $Change)
    return "$($Change.operation) $($Change.path) $($Change.text)"
}

# The entries that match none of the changes: an exception that is not needed (or was typed wrong).
function Get-UnusedExceptions {
    param(
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Entries,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Changes
    )
    $found = @(foreach ($change in $Changes) { Format-BreakingChange -Change $change })
    foreach ($entry in $Entries) {
        if ($found -notcontains $entry.Change) { $entry }
    }
}

Export-ModuleMember -Function Invoke-Oasdiff, Get-ExceptionEntries, Get-EffectiveExceptions, Format-BreakingChange,
    Get-UnusedExceptions

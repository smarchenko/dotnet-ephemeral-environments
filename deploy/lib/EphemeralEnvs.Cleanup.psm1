# The decisions and texts of the nightly cleanup (deploy/ci/cleanup.ps1). Pure functions, tested in
# tests/deploy/Cleanup.Tests.ps1: no server, no GitHub.

$ErrorActionPreference = 'Stop'
# No -Force: it would unload the module from a caller that already imported it.
Import-Module "$PSScriptRoot/EphemeralEnvs.Ci.psm1"
Import-Module "$PSScriptRoot/EphemeralEnvs.Deploy.psm1"

# A label string, or what ConvertFrom-Json made of an ISO date, as a UTC time; $null when it is neither.
function ConvertTo-UtcTime([object] $Value) {
    if ($Value -is [DateTimeOffset]) { return $Value.ToUniversalTime() }
    if ($Value -is [DateTime]) {
        $time = if ($Value.Kind -eq [DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc) } else { $Value }
        return [DateTimeOffset]::new($time.ToUniversalTime())
    }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [Globalization.DateTimeStyles] 'AssumeUniversal, AdjustToUniversal'
    if ([DateTimeOffset]::TryParse("$Value", [Globalization.CultureInfo]::InvariantCulture, $styles, [ref] $parsed)) { return $parsed }
    $null
}

function New-CleanupAction([string] $Action, [string] $Env, [string] $Branch = '', [int] $Days = 0, [int] $Pr = 0, [string] $Reason = '') {
    [pscustomobject]@{ Action = $Action; Env = $Env; Branch = $Branch; Days = $Days; Pr = $Pr; Reason = $Reason }
}

function Get-CleanupPlan {
    <#
    .SYNOPSIS
        What to do about the envs and databases of the server: actions destroy, drop, remind, report (nothing = not
        returned). An env is never destroyed for its age; only a closed pull request of this repository does that.
        PullRequests: branch -> objects Number, State (open|closed), ClosedAt, Repo (the head repository).
    #>
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Envs,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Databases,
        [Parameter(Mandatory)] [hashtable] $PullRequests,
        [Parameter(Mandatory)] [string] $Repository,
        [Parameter(Mandatory)] [datetime] $Now,
        [int] $StaleDays = 7
    )
    $time = ConvertTo-UtcTime $Now

    foreach ($row in $Envs) {
        $name = "$($row.Env)"
        $branch = "$($row.Branch)"
        if (Test-ProductionEnv -EnvName $name) { continue }
        if ($name -notmatch '^[a-z0-9][a-z0-9-]*\z') { New-CleanupAction report $name $branch -Reason 'env name not in normal form'; continue }
        try { Assert-SafeRefName -Value $branch -Name 'branch' }
        catch { New-CleanupAction report $name $branch -Reason 'unsafe branch name'; continue }
        $deployed = ConvertTo-UtcTime $row.DeployedAt
        if ($null -eq $deployed) { New-CleanupAction report $name $branch -Reason 'deploy time unknown'; continue }

        # A fork can have a branch of the same name: its pull request says nothing about our env.
        $own = @(@($PullRequests[$branch]) | Where-Object { $_ -and "$($_.Repo)" -eq $Repository })
        $open = @($own | Where-Object State -eq 'open')
        if (-not $open) {
            $closed = @($own | Where-Object {
                    $at = ConvertTo-UtcTime $_.ClosedAt
                    $_.State -eq 'closed' -and $null -ne $at -and $at -gt $deployed
                })
            if ($closed) {
                $number = [int] $closed[0].Number
                New-CleanupAction destroy $name $branch -Pr $number -Reason "pull request #$number closed"
                continue
            }
        }
        $age = $time - $deployed
        if ($age -ge [TimeSpan]::FromDays($StaleDays)) {
            $number = if ($open) { [int] $open[0].Number } else { 0 }
            New-CleanupAction remind $name $branch -Days ([Math]::Floor($age.TotalDays)) -Pr $number
        }
    }

    foreach ($database in $Databases) {
        $name = "$($database.Env)"
        # Younger than a day may be a first deploy that has no containers yet.
        if ((Test-ProductionEnv -EnvName $name) -or $null -eq $database.AgeHours -or $database.AgeHours -lt 24) { continue }
        New-CleanupAction drop $name -Reason 'database without an env'
    }
}

function Get-ReminderMarker([Parameter(Mandatory)] [string] $Env) { "<!-- ee-reminder:$Env -->" }

function New-ReminderComment {
    <# .SYNOPSIS The comment that reminds about a stale env (its own comment, so GitHub notifies once). #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Env,
        [Parameter(Mandatory)] [int] $Days
    )
    @(
        (Get-ReminderMarker -Env $Env)
        "⏰ Env $(ConvertTo-CodeSpan $Env) was last deployed $Days days ago and still takes room on the server."
        "Not needed? Actions → preview → Run workflow → destroy, env $(ConvertTo-CodeSpan $Env)"
    ) -join "`n"
}

function New-CleanupSummary {
    <# .SYNOPSIS Markdown of one run for the job summary; with -DryRun it says what would happen. #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Plan,
        [string[]] $Images = @(),
        [string[]] $Failures = @(),
        [switch] $DryRun
    )
    $lines = @("### Nightly cleanup$(if ($DryRun) { ' (dry run: nothing was changed)' })")

    $removed = @($Plan | Where-Object Action -In 'destroy', 'drop')
    if ($removed) {
        $lines += '', "**$(if ($DryRun) { 'Would remove' } else { 'Removed' })**"
        $lines += $removed | ForEach-Object { "- $(ConvertTo-CodeSpan $_.Env): $($_.Reason)" }
    }
    $reminded = @($Plan | Where-Object Action -eq 'remind')
    if ($reminded) {
        $lines += '', "**$(if ($DryRun) { 'Would remind' } else { 'Reminders' })**"
        $lines += $reminded | ForEach-Object {
            "- $(ConvertTo-CodeSpan $_.Env): $($_.Days) days, $(if ($_.Pr) { "PR #$($_.Pr)" } else { 'no pull request' })"
        }
    }
    $reported = @($Plan | Where-Object Action -eq 'report')
    if ($reported) {
        $lines += '', '**Left alone**'
        $lines += $reported | ForEach-Object { "- $(ConvertTo-CodeSpan $_.Env): $($_.Reason)" }
    }
    if ($Images) {
        $lines += '', "**$(if ($DryRun) { 'Would remove images' } else { 'Images removed' }): $($Images.Count)**"
        $lines += $Images | ForEach-Object { "- $(ConvertTo-CodeSpan $_)" }
    }
    if ($Failures) {
        $lines += '', '**Failed**'
        $lines += $Failures | ForEach-Object { "- $($_ -replace '[\r\n]+', ' ')" }
    }
    if ($lines.Count -eq 1) { $lines += '', 'Nothing to clean up.' }
    $lines -join "`n"
}

Export-ModuleMember -Function Get-CleanupPlan, Get-ReminderMarker, New-ReminderComment, New-CleanupSummary

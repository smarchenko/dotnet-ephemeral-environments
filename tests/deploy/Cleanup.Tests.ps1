# What the nightly cleanup decides (spec 2026-12-11, rules table): a pure function, no server and no GitHub.
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy/Cleanup.Tests.ps1 -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Cleanup.psm1" -Force
    $script:now = [DateTime]::new(2026, 12, 20, 0, 0, 0, [DateTimeKind]::Utc)

    function script:New-EnvRow([string] $Env = 'x', [string] $Branch = 'feature/x', [object] $DeployedAt = '2026-12-19T00:00:00Z') {
        [pscustomobject]@{ Env = $Env; Branch = $Branch; DeployedAt = $DeployedAt }
    }
    function script:New-Pr([int] $Number = 7, [string] $State = 'open', [object] $ClosedAt = $null, [object] $Repo = 'me/repo') {
        [pscustomobject]@{ Number = $Number; State = $State; ClosedAt = $ClosedAt; Repo = $Repo }
    }
    function script:Get-Plan([object[]] $Envs = @(), [object[]] $Databases = @(), [hashtable] $PullRequests = @{}, [int] $StaleDays = 7) {
        @(Get-CleanupPlan -Envs $Envs -Databases $Databases -PullRequests $PullRequests -Repository 'me/repo' -Now $script:now -StaleDays $StaleDays)
    }
}

Describe 'Get-CleanupPlan: envs' {
    It 'does nothing with a fresh env of an open pull request' {
        Get-Plan -Envs (New-EnvRow) -PullRequests @{ 'feature/x' = @(New-Pr) } | Should -BeNullOrEmpty
    }
    It 'reminds about a stale env of an open pull request, on that pull request' {
        $plan = Get-Plan -Envs (New-EnvRow -DeployedAt '2026-12-11T00:00:00Z') -PullRequests @{ 'feature/x' = @(New-Pr -Number 35) }
        $plan.Count | Should -Be 1
        $plan[0].Action | Should -Be 'remind'
        $plan[0].Env | Should -Be 'x'
        $plan[0].Pr | Should -Be 35
        $plan[0].Days | Should -Be 9
    }
    It 'destroys an env whose pull request was closed after its last deploy' {
        $plan = Get-Plan -Envs (New-EnvRow) -PullRequests @{ 'feature/x' = @(New-Pr -Number 31 -State closed -ClosedAt '2026-12-19T01:00:00Z') }
        $plan.Count | Should -Be 1
        $plan[0].Action | Should -Be 'destroy'
        $plan[0].Branch | Should -Be 'feature/x'
        $plan[0].Pr | Should -Be 31
    }
    It 'keeps an env deployed again after the pull request was closed' {
        Get-Plan -Envs (New-EnvRow) -PullRequests @{ 'feature/x' = @(New-Pr -State closed -ClosedAt '2026-12-18T23:00:00Z') } |
            Should -BeNullOrEmpty
    }
    It 'keeps an env whose branch has an open pull request besides a closed one' {
        $prs = @((New-Pr -Number 1 -State closed -ClosedAt '2026-12-19T01:00:00Z'), (New-Pr -Number 2))
        Get-Plan -Envs (New-EnvRow) -PullRequests @{ 'feature/x' = $prs } | Should -BeNullOrEmpty
    }
    It 'never destroys an env of a branch without a pull request; reminds once it is stale' {
        Get-Plan -Envs (New-EnvRow) | Should -BeNullOrEmpty
        $plan = Get-Plan -Envs (New-EnvRow -DeployedAt '2026-11-29T00:00:00Z')
        $plan.Action | Should -Be 'remind'
        $plan.Pr | Should -Be 0
        $plan.Days | Should -Be 21
    }
    It 'ignores a closed pull request of another repository: <_>' -ForEach 'stranger/repo', $null {
        $pr = New-Pr -State closed -ClosedAt '2026-12-19T01:00:00Z' -Repo $_
        Get-Plan -Envs (New-EnvRow) -PullRequests @{ 'feature/x' = @($pr) } | Should -BeNullOrEmpty
    }
    It 'does nothing at all with production, not even a reminder: <_>' -ForEach 'prod', 'production' {
        $pr = New-Pr -State closed -ClosedAt '2026-12-19T01:00:00Z'
        $envs = New-EnvRow -Env $_ -DeployedAt '2026-11-01T00:00:00Z'
        $databases = [pscustomobject]@{ Env = $_; AgeHours = 1000 }
        Get-Plan -Envs $envs -Databases $databases -PullRequests @{ 'feature/x' = @($pr) } | Should -BeNullOrEmpty
    }
    It 'counts an env as stale from exactly stale_days, not a minute earlier' {
        (Get-Plan -Envs (New-EnvRow -DeployedAt '2026-12-13T00:00:00Z')).Days | Should -Be 7
        Get-Plan -Envs (New-EnvRow -DeployedAt '2026-12-13T00:01:00Z') | Should -BeNullOrEmpty
    }
    It 'takes stale_days 0 as: every env is stale' {
        (Get-Plan -Envs (New-EnvRow) -StaleDays 0).Action | Should -Be 'remind'
    }
    It 'reads a deploy time as a label string, a UTC time and a local time alike' {
        $text = '2026-12-13T00:00:00Z'
        $utc = [DateTime]::new(2026, 12, 13, 0, 0, 0, [DateTimeKind]::Utc)
        foreach ($value in $text, $utc, $utc.ToLocalTime()) {
            (Get-Plan -Envs (New-EnvRow -DeployedAt $value)).Days | Should -Be 7
            $closed = New-Pr -State closed -ClosedAt ([DateTime]::new(2026, 12, 13, 0, 1, 0, [DateTimeKind]::Utc))
            (Get-Plan -Envs (New-EnvRow -DeployedAt $value) -PullRequests @{ 'feature/x' = @($closed) }).Action | Should -Be 'destroy'
        }
    }
    It 'only reports an env with an unsafe branch name: <_>\' -ForEach 'a;b', '' {
        $plan = Get-Plan -Envs (New-EnvRow -Branch $_ -DeployedAt '2026-11-01T00:00:00Z')
        $plan.Count | Should -Be 1
        $plan[0].Action | Should -Be 'report'
    }
    It 'only reports an env whose deploy time cannot be read: <_>\' -ForEach '', 'x' {
        $pr = New-Pr -State closed -ClosedAt '2026-12-19T01:00:00Z'
        $plan = Get-Plan -Envs (New-EnvRow -DeployedAt $_) -PullRequests @{ 'feature/x' = @($pr) }
        $plan.Count | Should -Be 1
        $plan[0].Action | Should -Be 'report'
    }
    It 'only reports an env name that is not in normal form' {
        (Get-Plan -Envs (New-EnvRow -Env 'A b')).Action | Should -Be 'report'
    }
}

Describe 'Get-CleanupPlan: databases without an env' {
    It 'drops one that is at least 24 hours old: <_>' -ForEach 24, 25 {
        $plan = Get-Plan -Databases ([pscustomobject]@{ Env = 'broken'; AgeHours = $_ })
        $plan.Action | Should -Be 'drop'
        $plan.Env | Should -Be 'broken'
    }
    It 'keeps a younger one and one of unknown age' {
        $databases = @([pscustomobject]@{ Env = 'a'; AgeHours = 23 }, [pscustomobject]@{ Env = 'b'; AgeHours = $null })
        Get-Plan -Databases $databases | Should -BeNullOrEmpty
    }
}

Describe 'the reminder comment' {
    It 'starts with its own marker and says which env, how old and how to remove it' {
        Get-ReminderMarker -Env 'flag-on' | Should -BeExactly '<!-- ee-reminder:flag-on -->'
        $body = New-ReminderComment -Env 'flag-on' -Days 9
        ($body -split "`n")[0] | Should -BeExactly '<!-- ee-reminder:flag-on -->'
        $body | Should -BeLike '*⏰ Env ``flag-on`` was last deployed 9 days ago and still takes room on the server.*'
        $body | Should -BeLike '*Not needed? Actions → preview → Run workflow → destroy, env ``flag-on``*'
    }
}

Describe 'New-CleanupSummary' {
    It 'says so when there is nothing to do' {
        New-CleanupSummary -Plan @() | Should -BeLike '*Nothing to clean up.*'
    }
    It 'names what was removed, reminded about, left alone, and what failed' {
        $plan = @(
            [pscustomobject]@{ Action = 'destroy'; Env = 'old-fix'; Branch = 'fix/a'; Days = 0; Pr = 31; Reason = 'pull request #31 closed' }
            [pscustomobject]@{ Action = 'drop'; Env = 'broken'; Branch = ''; Days = 0; Pr = 0; Reason = 'database without an env' }
            [pscustomobject]@{ Action = 'remind'; Env = 'demo'; Branch = 'feature/d'; Days = 21; Pr = 0; Reason = '' }
            [pscustomobject]@{ Action = 'report'; Env = 'odd'; Branch = 'a;b'; Days = 0; Pr = 0; Reason = 'unsafe branch name' }
        )
        $text = New-CleanupSummary -Plan $plan -Images 'reg/api:abc' -Failures 'destroy x: boom'
        $text | Should -BeLike '*Removed*``old-fix``*#31*``broken``*Reminders*``demo``*21 days*no pull request*'
        $text | Should -BeLike '*Left alone*``odd``*unsafe branch name*'
        $text | Should -BeLike '*reg/api:abc*'
        $text | Should -BeLike '*Failed*destroy x: boom*'
        $text | Should -Not -BeLike '*Would*'
    }
    It 'says would in a dry run' {
        $plan = @([pscustomobject]@{ Action = 'destroy'; Env = 'old'; Branch = 'fix/a'; Days = 0; Pr = 31; Reason = 'pull request #31 closed' })
        $text = New-CleanupSummary -Plan $plan -DryRun
        $text | Should -BeLike '*dry run*Would remove*``old``*'
    }
}

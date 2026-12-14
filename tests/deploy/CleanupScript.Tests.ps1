# Tests of deploy/ci/cleanup.ps1 and of the reminder comment scripts: the real scripts in a copy of deploy/, with a
# fake server (module and destroy.ps1) and a fake `gh`. Each run is its own pwsh, as in the workflow.
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    $script:root = Resolve-Path "$PSScriptRoot/../.."
    $script:deploy = Join-Path $TestDrive 'deploy'
    $null = New-Item -ItemType Directory -Force $script:deploy
    Copy-Item (Join-Path $script:root 'deploy/ci') $script:deploy -Recurse
    Copy-Item (Join-Path $script:root 'deploy/lib') $script:deploy -Recurse

    Set-Content (Join-Path $script:deploy 'lib/EphemeralEnvs.Deploy.psm1') @'
function Use-DockerEnv { param([scriptblock] $ScriptBlock, [switch] $Server) if (-not $Server) { throw 'not the server' } & $ScriptBlock }
function Get-ServerInventory {
    if ($env:FAKE_INVENTORY_FAILS) { throw 'SQL failed' }
    $inventory = $env:FAKE_INVENTORY | ConvertFrom-Json
    foreach ($row in $inventory.Envs) { if ($row.DeployedAt -is [DateTime]) { $row.DeployedAt = $row.DeployedAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } }
    $inventory
}
function Invoke-EnvImagePrune { param([switch] $DryRun, [switch] $PassThru) Add-Content $env:FAKE_LOG "prune dryrun=$DryRun"; if ($PassThru) { 'ee/api:old' } }
function Test-ProductionEnv { param([string] $EnvName) $EnvName -in 'prod', 'production' }
'@
    # Like the real one, it reloads the module: the caller must still work after it.
    Set-Content (Join-Path $script:deploy 'destroy.ps1') @'
param([switch] $Server, [string] $Env, [string] $AsBranch, [string] $IfDeployedAt)
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force
Add-Content $env:FAKE_LOG "destroy Server=$Server Env=$Env AsBranch=$AsBranch"
Add-Content $env:FAKE_LOG "expects $Env $IfDeployedAt"
if ($Env -eq $env:FAKE_FAIL) { throw "boom $Env" }
'@

    $script:gh = @'
function global:gh {
    $call = $args -join ' '
    $body = @($input) -join ''
    Add-Content $env:FAKE_LOG "gh $call $body"
    $global:LASTEXITCODE = 0
    if ($call -match '^api repos/me/repo/pulls\?head=me:(?<branch>[^&]+)&') {
        if ($env:FAKE_GH_FAILS -ceq $Matches.branch) { $global:LASTEXITCODE = 1; return }
        $all = $env:FAKE_PULLS | ConvertFrom-Json -AsHashtable
        if ($all -and $all.ContainsKey($Matches.branch)) { ConvertTo-Json @($all[$Matches.branch]) -Depth 5 } else { '[]' }
    }
    elseif ($call -match '^api repos/me/repo/issues/(?<pr>\d+)/comments') {
        $all = $env:FAKE_COMMENTS | ConvertFrom-Json -AsHashtable
        if ($all -and $all.ContainsKey($Matches.pr)) { ConvertTo-Json @($all[$Matches.pr]) -Depth 5 } else { '[]' }
    }
}
'@

    function script:Invoke-Ci([string] $Script, [string] $Arguments = '') {
        $env:FAKE_LOG = Join-Path $TestDrive "log-$([guid]::NewGuid()).txt"
        $env:GITHUB_STEP_SUMMARY = Join-Path $TestDrive "summary-$([guid]::NewGuid()).md"
        New-Item -ItemType File $env:FAKE_LOG, $env:GITHUB_STEP_SUMMARY | Out-Null
        $path = Join-Path $script:deploy "ci/$Script"
        $output = & pwsh -NoProfile -Command "$($script:gh)`n& '$path' $Arguments`nexit `$LASTEXITCODE" 2>&1
        [pscustomobject]@{
            Code    = $LASTEXITCODE
            Output  = $output -join "`n"
            Log     = @(Get-Content $env:FAKE_LOG)
            Summary = "$(Get-Content -Raw $env:GITHUB_STEP_SUMMARY)"
        }
    }

    function script:New-Row([string] $Env, [string] $Branch) {
        @{ Env = $Env; Branch = $Branch; DeployedAt = [DateTime]::UtcNow.AddDays(-10).ToString('yyyy-MM-ddTHH:mm:ssZ') }
    }
    function script:New-Pull([int] $Number, [string] $State, [string] $Branch) {
        @{
            number    = $Number; state = $State
            closed_at = if ($State -eq 'closed') { [DateTime]::UtcNow.AddDays(-1).ToString('yyyy-MM-ddTHH:mm:ssZ') }
            head      = @{ ref = $Branch; repo = @{ full_name = 'me/repo' } }
        }
    }
    function script:New-Comment([int] $Id, [string] $Body, [string] $Login = 'github-actions[bot]') {
        @{ id = $Id; body = $Body; user = @{ login = $Login } }
    }
    function script:Set-Server([object[]] $Envs = @(), [object[]] $Databases = @(), [hashtable] $Pulls = @{}, [hashtable] $Comments = @{}) {
        $env:FAKE_INVENTORY = ConvertTo-Json @{ Envs = $Envs; Databases = $Databases } -Depth 5
        $env:FAKE_PULLS = ConvertTo-Json $Pulls -Depth 6
        $env:FAKE_COMMENTS = ConvertTo-Json $Comments -Depth 6
    }
    function script:Get-Writes($Result) { @($Result.Log | Where-Object { $_ -match '^gh .*-X (POST|PATCH|DELETE)' }) }
    function script:Get-Destroys($Result) { @($Result.Log | Where-Object { $_ -like 'destroy *' }) }

    $script:savedRepository = $env:GITHUB_REPOSITORY
    $env:GITHUB_REPOSITORY = 'me/repo'
}

AfterAll {
    $env:GITHUB_REPOSITORY = $script:savedRepository
    Remove-Item env:GITHUB_STEP_SUMMARY -ErrorAction SilentlyContinue
    Get-ChildItem env: | Where-Object Name -like 'FAKE_*' | ForEach-Object { Remove-Item "env:$($_.Name)" }
}

Describe 'cleanup.ps1' {
    BeforeEach {
        Remove-Item env:FAKE_INVENTORY_FAILS, env:FAKE_GH_FAILS, env:FAKE_FAIL -ErrorAction SilentlyContinue
        # Two envs of closed pull requests and a database without an env.
        Set-Server -Envs (New-Row 'a' 'feature/a'), (New-Row 'b' 'feature/b') -Databases @{ Env = 'lost'; AgeHours = 30 } `
            -Pulls @{ 'feature/a' = @(New-Pull 1 'closed' 'feature/a'); 'feature/b' = @(New-Pull 2 'closed' 'feature/b') } `
            -Comments @{ '1' = @(New-Comment 11 "<!-- ee-preview:a -->`nup") }
    }

    It 'removes nothing when the server cannot be read' {
        $env:FAKE_INVENTORY_FAILS = '1'
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Code | Should -Not -Be 0
        $r.Log.Count | Should -Be 0
    }

    It 'removes nothing when the pull requests of one branch cannot be read' {
        $env:FAKE_GH_FAILS = 'feature/b'
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Code | Should -Not -Be 0
        (Get-Destroys $r).Count | Should -Be 0
        (Get-Writes $r).Count | Should -Be 0
        @($r.Log | Where-Object { $_ -like 'prune*' }).Count | Should -Be 0
    }

    It 'destroys, drops, edits the preview comment and prunes' {
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Code | Should -Be 0 -Because $r.Output
        Get-Destroys $r | Should -Be @(
            'destroy Server=True Env=a AsBranch=feature/a'
            'destroy Server=True Env=b AsBranch=feature/b'
            'destroy Server=True Env=lost AsBranch=')
        @(Get-Writes $r | Where-Object { $_ -like '*-X PATCH repos/me/repo/issues/comments/11 *Preview removed*' }).Count | Should -Be 1
        $r.Log | Should -Contain 'prune dryrun=False'
        $r.Summary | Should -Match 'Removed'
        $r.Summary | Should -Match 'ee/api:old'
    }

    It 'tells destroy which deploy it decided about' {
        $inventory = $env:FAKE_INVENTORY | ConvertFrom-Json
        $at = $inventory.Envs[0].DeployedAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Log | Should -Contain "expects a $at"
        $r.Log | Should -Contain 'expects lost '
    }

    It 'keeps its summary free of the preview comments it edits' {
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Code | Should -Be 0 -Because $r.Output
        $r.Summary | Should -Not -Match 'Preview removed'
    }

    It 'does not ask GitHub about an unsafe branch name, and only reports its env' {
        Set-Server -Envs (New-Row 'bad' 'a&state=open')
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Code | Should -Be 0 -Because $r.Output
        @($r.Log | Where-Object { $_ -like 'gh *' }).Count | Should -Be 0
        (Get-Destroys $r).Count | Should -Be 0
        $r.Summary | Should -Match 'unsafe branch name'
    }

    It 'goes on after a failed removal, ends red and does not call it removed' {
        $env:FAKE_FAIL = 'a'
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Code | Should -Not -Be 0
        (Get-Destroys $r).Count | Should -Be 3
        (Get-Writes $r).Count | Should -Be 0 -Because 'the env that failed keeps its preview comment'
        $removed, $failed = $r.Summary -split '\*\*Failed\*\*'
        $failed | Should -Match 'boom a'
        $removed | Should -Not -Match '`a`:'
        $removed | Should -Match '`b`:'
    }

    It 'with -DryRun changes nothing and says what it would do' {
        Set-Server -Envs (New-Row 'a' 'feature/a'), (New-Row 'c' 'feature/c') -Databases @{ Env = 'lost'; AgeHours = 30 } `
            -Pulls @{ 'feature/a' = @(New-Pull 1 'closed' 'feature/a'); 'feature/c' = @(New-Pull 3 'open' 'feature/c') }
        $r = Invoke-Ci 'cleanup.ps1' '-DryRun'
        $r.Code | Should -Be 0 -Because $r.Output
        (Get-Destroys $r).Count | Should -Be 0
        (Get-Writes $r).Count | Should -Be 0
        $r.Log | Should -Contain 'prune dryrun=True'
        $r.Summary | Should -Match 'Would remove'
        $r.Summary | Should -Match 'Would remind'
    }

    It 'adds the reminder once' {
        Set-Server -Envs (New-Row 'c' 'feature/c') -Pulls @{ 'feature/c' = @(New-Pull 3 'open' 'feature/c') }
        $r = Invoke-Ci 'cleanup.ps1'
        $r.Code | Should -Be 0 -Because $r.Output
        $writes = @(Get-Writes $r)
        $writes.Count | Should -Be 1
        $writes[0] | Should -BeLike '*-X POST repos/me/repo/issues/3/comments *ee-reminder:c*10 days ago*'
        (Get-Destroys $r).Count | Should -Be 0
    }

    It 'edits the reminder the next night instead of adding one' {
        Set-Server -Envs (New-Row 'c' 'feature/c') -Pulls @{ 'feature/c' = @(New-Pull 3 'open' 'feature/c') } `
            -Comments @{ '3' = @(New-Comment 33 "<!-- ee-reminder:c -->`nold") }
        $writes = @(Get-Writes (Invoke-Ci 'cleanup.ps1'))
        $writes.Count | Should -Be 1
        $writes[0] | Should -BeLike '*-X PATCH repos/me/repo/issues/comments/33 *'
    }

    It 'leaves a comment of a person that copies the marker alone' {
        Set-Server -Envs (New-Row 'c' 'feature/c') -Pulls @{ 'feature/c' = @(New-Pull 3 'open' 'feature/c') } `
            -Comments @{ '3' = @(New-Comment 44 "<!-- ee-reminder:c -->`nmine" 'someone') }
        $writes = @(Get-Writes (Invoke-Ci 'cleanup.ps1'))
        $writes.Count | Should -Be 1
        $writes[0] | Should -BeLike '*-X POST repos/me/repo/issues/3/comments *'
    }

    It 'does not take the pull request of a branch that differs only in case' {
        Set-Server -Envs (New-Row 'u' 'Feature/x'), (New-Row 'l' 'feature/x') `
            -Pulls @{ 'feature/x' = @(New-Pull 4 'closed' 'feature/x') }
        $r = Invoke-Ci 'cleanup.ps1'
        Get-Destroys $r | Should -Be @('destroy Server=True Env=l AsBranch=feature/x')
    }
}

Describe 'the reminder goes away' {
    BeforeAll {
        Set-Server -Comments @{ '3' = @(
                (New-Comment 33 "<!-- ee-reminder:c -->`nbot")
                (New-Comment 44 "<!-- ee-reminder:d -->`nmine" 'someone')
            )
        }
    }

    It 'remove-reminder.ps1 deletes the comment of the bot' {
        $writes = @(Get-Writes (Invoke-Ci 'remove-reminder.ps1' '-Env c -Pr 3'))
        $writes.Count | Should -Be 1
        $writes[0] | Should -BeLike '*-X DELETE repos/me/repo/issues/comments/33*'
    }

    It 'remove-reminder.ps1 deletes nothing of a person, or when there is none' -ForEach 'd', 'e' {
        $r = Invoke-Ci 'remove-reminder.ps1' "-Env $_ -Pr 3"
        $r.Code | Should -Be 0 -Because $r.Output
        (Get-Writes $r).Count | Should -Be 0
    }

    It 'update-comment.ps1 deletes it after a destroy' {
        $r = Invoke-Ci 'update-comment.ps1' '-Env c -Branch feature/c -Removed -Pr 3'
        $r.Code | Should -Be 0 -Because $r.Output
        @(Get-Writes $r | Where-Object { $_ -like '*-X DELETE repos/me/repo/issues/comments/33*' }).Count | Should -Be 1
    }
}

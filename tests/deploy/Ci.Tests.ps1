# Tests of the helpers the preview workflow uses: safe names, the ssh config, the pull request comment.
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Ci.psm1" -Force
    $script:root = Resolve-Path "$PSScriptRoot/../.."
}

Describe 'Assert-SafeRefName' {
    It 'accepts a normal branch name' {
        { Assert-SafeRefName -Value 'feature/Add-X_1.2' -Name 'branch' } | Should -Not -Throw
    }
    It "rejects <_>" -ForEach @('', '-rf', 'a;b', 'a b', '$(x)', 'a..b', 'a`b', 'a|b', 'a&b', 'a"b', 'a<b', "a`nb", "ok`n", ('a' * 201)) {
        { Assert-SafeRefName -Value $_ -Name 'branch' } | Should -Throw "*branch*not allowed*"
    }
}

Describe 'Assert-SafeFlags' {
    It 'accepts <_>' -ForEach @('', 'ProductStats', 'Web:NewBadge', 'Api:ProductStats=false,Web:NewBadge') {
        { Assert-SafeFlags $_ } | Should -Not -Throw
    }
    It 'rejects <_>' -ForEach @('a;b', 'a b', '$(x)', 'a|b', 'a`b', "ok`n", ('a' * 201)) {
        { Assert-SafeFlags $_ } | Should -Throw '*not allowed*'
    }
}

Describe 'ConvertTo-FlagsList' {
    It 'turns the label of the server into the list deploy.ps1 takes' {
        ConvertTo-FlagsList 'Api:A=true;Web:B=false' | Should -Be 'Api:A=true,Web:B=false'
    }
    It 'keeps an empty label empty' { ConvertTo-FlagsList '' | Should -Be '' }
    It 'refuses a label that is not flags' { { ConvertTo-FlagsList 'a;b b' } | Should -Throw }
}

Describe 'ConvertFrom-EnvListJson' {
    It 'gives each env and its flags as a list' {
        $json = '[{"Env":"a","Branch":"feature/a","Flags":"Api:A=true;Web:A=true"},{"Env":"b","Branch":"feature/a","Flags":""}]'
        $rows = @(ConvertFrom-EnvListJson $json)
        $rows.Count | Should -Be 2
        $rows[0].Env | Should -Be 'a'
        $rows[0].Flags | Should -Be 'Api:A=true,Web:A=true'
        $rows[1].Flags | Should -Be ''
    }
    It 'gives nothing for an empty list' { @(ConvertFrom-EnvListJson '[]').Count | Should -Be 0 }
}

Describe 'New-EnvTable' {
    BeforeAll {
        $script:rows = @(
            [pscustomobject]@{ Env = 'flag-on'; Branch = 'feature/x'; Commit = 'abcdef123456'; DeployedAt = '2026-12-10T08:00:00Z'; Flags = 'Api:A=true;Web:A=true'; Url = 'https://flag-on.preview.example.test' }
            [pscustomobject]@{ Env = 'flag-off'; Branch = 'feature/x'; Commit = 'abcdef123456'; DeployedAt = '2026-12-10T08:05:00Z'; Flags = ''; Url = 'https://flag-off.preview.example.test' }
        )
    }
    It 'has a header, a separator and one line per env' {
        $lines = (New-EnvTable $script:rows) -split "`n"
        $lines.Count | Should -Be 4
        $lines[0] | Should -Be '| Env | Branch | Flags | Commit | Deployed | Web |'
        $lines[1] | Should -Match '^\|(\s*---\s*\|){6}$'
    }
    It 'shows the flags of each env and says defaults for none' {
        $text = New-EnvTable $script:rows
        $text | Should -Match 'Api:A=true;Web:A=true'
        $text | Should -Match 'flag-off.*defaults'
    }
    It 'links the Web address' {
        New-EnvTable $script:rows | Should -Match 'https://flag-on\.preview\.example\.test'
    }
    It 'keeps six columns when a value has a pipe, a backtick or a newline' {
        $hostile = @($script:rows[0].PSObject.Copy())
        $hostile[0].Branch = "a|b`c`nd"
        $hostile[0].Flags = 'x|y'
        $line = ((New-EnvTable $hostile) -split "`n")[2]
        @($line -split '(?<!\\)\|').Count | Should -Be 8
    }
    It 'says so when there is no env' {
        New-EnvTable @() | Should -Be 'No environments.'
    }
}

Describe 'New-SshConfig' {
    It 'writes the block the workflow needs' {
        $text = New-SshConfig -Address '203.0.113.7' -KeyPath '/home/runner/.ssh/ee_ci'
        $text | Should -Match '(?m)^Host ee-server$'
        $text | Should -Match '(?m)^\s+HostName 203\.0\.113\.7$'
        $text | Should -Match '(?m)^\s+User deploy$'
        $text | Should -Match '(?m)^\s+IdentityFile /home/runner/\.ssh/ee_ci$'
        $text | Should -Match '(?m)^\s+IdentitiesOnly yes$'
        $text | Should -Match '(?m)^\s+StrictHostKeyChecking yes$'
    }
    It 'takes a host name too' {
        { New-SshConfig -Address 'server.example.test' -KeyPath '/k' } | Should -Not -Throw
    }
    It 'rejects <_> as an address' -ForEach @('1.2.3.4; rm -rf /', '', 'a b', "1.2.3.4`nProxyCommand x", "203.0.113.7`n", "host.example`n", '-oProxyCommand=x') {
        { New-SshConfig -Address $_ -KeyPath '/k' } | Should -Throw
    }
}

Describe 'New-KnownHostsLine' {
    It 'pins the key to the address' {
        New-KnownHostsLine -Address '203.0.113.7' -HostKey 'ssh-ed25519 AAAAC3Nza' | Should -Be '203.0.113.7 ssh-ed25519 AAAAC3Nza'
    }
    It 'accepts a whole ssh-keyscan line and keeps only type and key' {
        New-KnownHostsLine -Address '203.0.113.7' -HostKey '198.51.100.1 ssh-ed25519 AAAAC3Nza' | Should -Be '203.0.113.7 ssh-ed25519 AAAAC3Nza'
    }
    It 'refuses an empty or malformed key' -ForEach @('', 'nonsense', 'ssh-ed25519') {
        { New-KnownHostsLine -Address '203.0.113.7' -HostKey $_ } | Should -Throw
    }
}

Describe 'Preview comments' {
    BeforeAll {
        $script:args1 = @{
            Env = 'pr-7'; Branch = 'feature/x'; Commit = 'abcdef123456'; DeployedAt = '2026-12-10T08:00:00Z'
            WebUrl = 'https://pr-7.preview.example.test'; ApiUrl = 'https://pr-7-api.preview.example.test'
            RunUrl = 'https://github.com/o/r/actions/runs/1'
        }
    }
    It 'starts with the marker of the env' {
        (New-PreviewComment @script:args1 -Smoke passed) -split "`n" | Select-Object -First 1 | Should -Be '<!-- ee-preview:pr-7 -->'
        Get-PreviewMarker -Env 'pr-7' | Should -Be '<!-- ee-preview:pr-7 -->'
    }
    It 'shows links, commit and the smoke result' {
        $text = New-PreviewComment @script:args1 -Smoke passed
        $text | Should -Match 'https://pr-7\.preview\.example\.test'
        $text | Should -Match 'https://pr-7-api\.preview\.example\.test'
        $text | Should -Match 'abcdef123456'
        $text | Should -Match 'passed'
        (New-PreviewComment @script:args1 -Smoke failed) | Should -Match 'failed'
    }
    It 'shows the flags of the env, or says defaults' {
        $lines = (New-PreviewComment @script:args1 -Smoke passed -Flags 'Api:A=true,Web:A=true') -split "`n"
        $lines | Should -Contain '- Flags: `Api:A=true,Web:A=true`'
        (New-PreviewComment @script:args1 -Smoke passed) -split "`n" | Should -Contain '- Flags: defaults'
    }
    It 'never mentions a password or an authorization value' {
        $text = New-PreviewComment @script:args1 -Smoke passed
        # The text may say that a password is asked; it must never carry one.
        $text | Should -Not -Match '(?i)authorization|basic [A-Za-z0-9+/=]{6,}|password\s*[:=]'
    }
    It 'puts values in code spans: backticks, newlines and mentions cannot break out' {
        $hostile = @{} + $script:args1
        $hostile.Branch = 'x`y --> @someone' + "`n# heading"
        $text = New-PreviewComment @hostile -Smoke passed
        $text | Should -Match '`xy --> @someone# heading`'
        ($text -split "`n").Count | Should -Be ((New-PreviewComment @script:args1 -Smoke passed) -split "`n").Count
    }
    It 'rejects a smoke value that is not passed, failed or skipped' {
        { New-PreviewComment @script:args1 -Smoke 'maybe' } | Should -Throw
    }
    It 'has a removed form with the same marker' {
        $text = New-PreviewRemovedComment -Env 'pr-7' -Branch 'feature/x'
        ($text -split "`n")[0] | Should -Be '<!-- ee-preview:pr-7 -->'
        $text | Should -Match 'removed'
    }
}

Describe 'Select-PreviewComment' {
    BeforeAll {
        $marker = '<!-- ee-preview:pr-7 -->'
        $script:comments = @(
            [pscustomobject]@{ id = 1; user = [pscustomobject]@{ login = 'stranger' }; body = "$marker`nfake" }
            [pscustomobject]@{ id = 2; user = [pscustomobject]@{ login = 'github-actions[bot]' }; body = "hello" }
            [pscustomobject]@{ id = 3; user = [pscustomobject]@{ login = 'github-actions[bot]' }; body = "<!-- ee-preview:other -->`nx" }
            [pscustomobject]@{ id = 4; user = [pscustomobject]@{ login = 'github-actions[bot]' }; body = "$marker`nreal" }
        )
    }
    It 'picks the bots comment with the marker, ignoring a stranger who copied it' {
        (Select-PreviewComment -Comments $script:comments -Marker '<!-- ee-preview:pr-7 -->').id | Should -Be 4
    }
    It 'returns nothing when there is none' {
        Select-PreviewComment -Comments $script:comments -Marker '<!-- ee-preview:zzz -->' | Should -BeNullOrEmpty
        Select-PreviewComment -Comments @() -Marker '<!-- ee-preview:pr-7 -->' | Should -BeNullOrEmpty
    }
}

Describe 'CI scripts' {
    It '<_> exists and parses' -ForEach 'set-comment.ps1', 'write-ssh-config.ps1' {
        $path = Join-Path $script:root "deploy/ci/$_"
        $path | Should -Exist
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
}

# Tests of tools/lib/EphemeralEnvs.ApiContract.psm1. They run the real oasdiff image: Docker (Linux engine) is needed.
# Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../tools/lib/EphemeralEnvs.ApiContract.psm1" -Force

    function New-Document([string] $Path, [string[]] $Endpoints) {
        $paths = [ordered]@{}
        foreach ($endpoint in $Endpoints) {
            $paths[$endpoint] = @{ get = @{ responses = @{ '200' = @{ description = 'OK' } } } }
        }
        @{ openapi = '3.1.1'; info = @{ title = 'x'; version = '1' }; paths = $paths } |
            ConvertTo-Json -Depth 8 | Set-Content -Path $Path
    }
}

Describe 'Invoke-Oasdiff' {
    BeforeAll {
        New-Document "$TestDrive/base.json" '/kept', '/removed'
        New-Document "$TestDrive/head.json" '/kept'
        Set-Content -Path "$TestDrive/broken.json" -Value 'not a document'
    }

    It 'reports no change between equal documents' {
        $result = Invoke-Oasdiff -Folder $TestDrive -Arguments 'breaking', 'base.json', 'base.json', '--format', 'json'

        $result.ExitCode | Should -Be 0
        @($result.Output | ConvertFrom-Json).Count | Should -Be 0
    }

    It 'returns only the JSON of oasdiff, with the fields the check reads' {
        $result = Invoke-Oasdiff -Folder $TestDrive -Arguments 'breaking', 'base.json', 'head.json', '--format', 'json'

        $changes = @($result.Output | ConvertFrom-Json)
        $changes.Count | Should -Be 1
        $changes[0].operation | Should -Be 'GET'
        $changes[0].path | Should -Be '/removed'
        $changes[0].level | Should -Be 3
        $changes[0].text | Should -Not -BeNullOrEmpty
    }

    It 'passes on the exit code of oasdiff: 1 for a breaking change with --fail-on ERR' {
        $result = Invoke-Oasdiff -Folder $TestDrive -Arguments 'breaking', 'base.json', 'head.json', '--fail-on', 'ERR'

        $result.ExitCode | Should -Be 1
    }

    It 'exits above 1 and says why when a document cannot be read' {
        $result = Invoke-Oasdiff -Folder $TestDrive -Arguments 'breaking', 'base.json', 'broken.json'

        $result.ExitCode | Should -BeGreaterThan 1
        $result.Errors | Should -BeLike '*broken.json*'
    }
}

Describe 'Get-ExceptionEntries' {
    It 'reads each entry with the reason right above it and its line number' {
        $entries = @(Get-ExceptionEntries -Lines @(
                '# Allowed breaking changes.',
                '',
                '# reason: nobody calls it',
                'GET /old API path removed without deprecation',
                '',
                '# reason: the Web stopped using it',
                'POST /old API path removed without deprecation'))

        $entries.Change | Should -Be @('GET /old API path removed without deprecation', 'POST /old API path removed without deprecation')
        $entries.Reason | Should -Be @('nobody calls it', 'the Web stopped using it')
        $entries.Line | Should -Be @(4, 7)
    }

    It 'tolerates CRLF endings and surrounding spaces' {
        $entry = Get-ExceptionEntries -Lines @("  #  reason:   why  `r", "  GET /old gone  `r")

        $entry.Change | Should -BeExactly 'GET /old gone'
        $entry.Reason | Should -BeExactly 'why'
    }

    It 'is empty for a file with only comments, an empty file and no file' {
        @(Get-ExceptionEntries -Lines @('# reason: left over', '', '# a comment')).Count | Should -Be 0
        @(Get-ExceptionEntries -Lines @()).Count | Should -Be 0
        @(Get-ExceptionEntries -Lines $null).Count | Should -Be 0
    }

    It 'fails for an entry without a reason right above it: <name>' -ForEach @(
        @{ name = 'none'; lines = @('GET /old gone') }
        @{ name = 'empty reason'; lines = @('# reason:   ', 'GET /old gone') }
        @{ name = 'blank line between'; lines = @('# reason: why', '', 'GET /old gone') }
        @{ name = 'comment between'; lines = @('# reason: why', '# more', 'GET /old gone') }
        @{ name = 'reason of the entry above'; lines = @('# reason: why', 'GET /a gone', 'GET /old gone') }
    ) {
        { Get-ExceptionEntries -Lines $lines } | Should -Throw 'Line *"GET /old gone" has no reason*'
    }

    It 'fails for a line that is not a change as oasdiff prints it' {
        { Get-ExceptionEntries -Lines @('# reason: why', 'allow everything') } | Should -Throw 'Line 2: "allow everything" is not*'
    }
}

Describe 'Get-EffectiveExceptions' {
    BeforeAll {
        $script:old = @('# reason: then', 'GET /old gone')
        $script:new = @('# reason: now', 'GET /new gone')
    }

    It 'takes only the entries the head adds' {
        (Get-EffectiveExceptions -BaseLines $old -HeadLines ($old + $new)).Change | Should -Be 'GET /new gone'
    }

    It 'takes every head entry when the base has no file' {
        @(Get-EffectiveExceptions -BaseLines $null -HeadLines ($old + $new)).Count | Should -Be 2
    }

    It 'takes nothing from the base: not an unchanged entry, not a reworded reason, not another letter case' {
        @(Get-EffectiveExceptions -BaseLines $old -HeadLines $old).Count | Should -Be 0
        @(Get-EffectiveExceptions -BaseLines $old -HeadLines @('# reason: reworded', 'get /OLD gone')).Count | Should -Be 0
        @(Get-EffectiveExceptions -BaseLines $old -HeadLines @()).Count | Should -Be 0
    }

    It 'allows the same change again with one more entry and its own reason' {
        $entry = @(Get-EffectiveExceptions -BaseLines $old -HeadLines ($old + @('# reason: again', 'GET /old gone')))

        $entry.Count | Should -Be 1
        $entry[0].Reason | Should -Be 'again'
    }

    It 'validates the head, but not the base' {
        { Get-EffectiveExceptions -BaseLines @('GET /old gone') -HeadLines @('GET /new gone') } | Should -Throw '*has no reason*'
        { Get-EffectiveExceptions -BaseLines @('junk') -HeadLines $new } | Should -Not -Throw
    }
}

Describe 'Get-UnusedExceptions' {
    It 'returns the entries that match no change, ignoring letter case as oasdiff does' {
        $entries = @(Get-ExceptionEntries -Lines @('# reason: a', 'get /A gone', '# reason: b', 'GET /b gone'))
        $changes = @([pscustomobject]@{ operation = 'GET'; path = '/a'; text = 'gone' })

        (Get-UnusedExceptions -Entries $entries -Changes $changes).Change | Should -Be 'GET /b gone'
    }

    It 'returns every entry when there is no change at all' {
        $entries = @(Get-ExceptionEntries -Lines @('# reason: a', 'GET /a gone'))

        @(Get-UnusedExceptions -Entries $entries -Changes @()).Count | Should -Be 1
        @(Get-UnusedExceptions -Entries @() -Changes @()).Count | Should -Be 0
    }
}

# The format is a promise about oasdiff: the line we print for a change, pasted into the file, allows that change only.
Describe 'Format-BreakingChange with oasdiff' {
    It 'prints a line that --err-ignore accepts for that change and no other' {
        $folder = (New-Item -ItemType Directory -Force "$TestDrive/ignore").FullName
        New-Document "$folder/base.json" '/keep', '/a', '/a/b', '/b'
        New-Document "$folder/head.json" '/keep'
        $compare = 'breaking', 'base.json', 'head.json', '--format', 'json'
        $changes = @((Invoke-Oasdiff -Folder $folder -Arguments $compare).Output | ConvertFrom-Json)

        $line = Format-BreakingChange -Change ($changes | Where-Object path -eq '/a/b')
        Set-Content -Path "$folder/ignore.txt" -Value $line
        $left = @((Invoke-Oasdiff -Folder $folder -Arguments ($compare + '--err-ignore', 'ignore.txt')).Output | ConvertFrom-Json)

        $line | Should -BeLike 'GET /a/b *'
        ($left.path | Sort-Object) | Should -Be @('/a', '/b')
        { Get-ExceptionEntries -Lines @('# reason: x', $line) } | Should -Not -Throw
    }
}

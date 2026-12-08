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

# Tests of tools/api-contract-check.ps1 against throwaway git repositories. They run the real oasdiff image: Docker
# (Linux engine) is needed. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    $script:check = (Resolve-Path "$PSScriptRoot/../../tools/api-contract-check.ps1").Path
    $script:removed = 'GET /removed API path removed without deprecation'

    function Write-Document([string] $Repository, [string[]] $Endpoints) {
        $paths = [ordered]@{}
        foreach ($endpoint in $Endpoints) {
            $paths[$endpoint] = @{ get = @{ responses = @{ '200' = @{ description = 'OK' } } } }
        }
        New-Item -ItemType Directory -Force "$Repository/docs/api" | Out-Null
        @{ openapi = '3.1.1'; info = @{ title = 'x'; version = '1' }; paths = $paths } |
            ConvertTo-Json -Depth 8 | Set-Content -Path "$Repository/docs/api/openapi.json"
    }

    function Write-Exceptions([string] $Repository, [string[]] $Lines) {
        New-Item -ItemType Directory -Force "$Repository/docs/api" | Out-Null
        Set-Content -Path "$Repository/docs/api/breaking-allowed.txt" -Value $Lines
    }

    function Save-Commit([string] $Repository) {
        git -C $Repository add -A
        git -C $Repository -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm x --allow-empty
    }

    # A repository whose branch 'base' holds /kept and /removed; the checkout is on a branch of it.
    function New-Repository([switch] $WithoutSnapshot) {
        $repository = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
        git init -q $repository
        Set-Content -Path "$repository/readme" -Value 'x'
        if (-not $WithoutSnapshot) { Write-Document $repository '/kept', '/removed' }
        Save-Commit $repository
        git -C $repository branch base
        git -C $repository switch -qc feature
        return $repository
    }

    function Invoke-Check([string] $Repository, [string] $BaseRef = 'base') {
        $output = pwsh -NoProfile -File $check -BaseRef $BaseRef -RepositoryRoot $Repository 2>&1 | Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
    }
}

Describe 'api-contract-check.ps1' {
    It 'passes when the base has no snapshot yet, and says so' {
        $repository = New-Repository -WithoutSnapshot
        Write-Document $repository '/kept'

        $result = Invoke-Check $repository

        $result.ExitCode | Should -Be 0
        $result.Output | Should -BeLike '*No API snapshot*nothing to compare*'
    }

    It 'passes when the contract did not change' {
        $result = Invoke-Check (New-Repository)

        $result.ExitCode | Should -Be 0
        $result.Output | Should -BeLike '*No breaking changes*'
    }

    It 'passes when something is only added' {
        $repository = New-Repository
        Write-Document $repository '/kept', '/removed', '/added'

        (Invoke-Check $repository).ExitCode | Should -Be 0
    }

    It 'fails on an uncommitted break and prints the line to allow it, as it is' {
        $repository = New-Repository
        Write-Document $repository '/kept'

        $result = Invoke-Check $repository

        $result.ExitCode | Should -Be 1
        ($result.Output -split "`r?`n") | Should -Contain "    $removed"
        $result.Output | Should -BeLike '*breaking-allowed.txt*'
        $result.Output | Should -BeLike '*docs/api-contract.md*'
    }

    It 'passes when the head allows the break with a reason, and shows what was allowed' {
        $repository = New-Repository
        Write-Document $repository '/kept'
        Write-Exceptions $repository '# reason: nobody calls it', $removed
        Save-Commit $repository

        $result = Invoke-Check $repository

        $result.ExitCode | Should -Be 0
        $result.Output | Should -BeLike "*Allowed*$removed*nobody calls it*"
        $result.Output | Should -BeLike '*Only allowed breaking changes*'
        $result.Output | Should -Not -BeLike '*No breaking changes*'
    }

    It 'does not accept an entry that the base already has' {
        $repository = New-Repository
        git -C $repository switch -q base
        Write-Exceptions $repository '# reason: an earlier pull request', $removed
        Save-Commit $repository
        git -C $repository switch -qc later
        Write-Document $repository '/kept'

        (Invoke-Check $repository).ExitCode | Should -Be 1
    }

    It 'warns about an entry that allows nothing, without failing' {
        $repository = New-Repository
        Write-Exceptions $repository '# reason: fixed since', $removed

        $result = Invoke-Check $repository

        $result.ExitCode | Should -Be 0
        $result.Output | Should -BeLike "*line 2*allows nothing*$removed*"
    }

    It 'compares with the point the branch left the base, not with what the base got since' {
        $repository = New-Repository
        git -C $repository switch -q base
        Write-Document $repository '/kept', '/removed', '/newer'
        Save-Commit $repository
        git -C $repository switch -q feature

        (Invoke-Check $repository).ExitCode | Should -Be 0
    }

    It 'fails when the snapshot was deleted' {
        $repository = New-Repository
        Remove-Item "$repository/docs/api/openapi.json"

        $result = Invoke-Check $repository

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -BeLike '*openapi.json is missing*'
    }

    It 'fails on an exceptions file it does not understand, even with nothing to compare' {
        $repository = New-Repository -WithoutSnapshot
        Write-Exceptions $repository $removed

        $result = Invoke-Check $repository

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -BeLike '*has no reason*'
    }

    It 'fails when oasdiff cannot read a document' {
        $repository = New-Repository
        Set-Content -Path "$repository/docs/api/openapi.json" -Value 'not a document'

        $result = Invoke-Check $repository

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -BeLike '*oasdiff failed*'
    }

    It 'fails when Docker cannot be reached' {
        $repository = New-Repository
        $dockerHost = $env:DOCKER_HOST
        try {
            $env:DOCKER_HOST = 'tcp://127.0.0.1:1'
            $result = Invoke-Check $repository
        }
        finally { $env:DOCKER_HOST = $dockerHost }

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -BeLike '*oasdiff failed*'
    }

    It 'fails on a base that git does not know' {
        $result = Invoke-Check (New-Repository) -BaseRef 'no-such-branch'

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -BeLike '*no-such-branch*'
    }

    It 'annotates why it could not run, not only the exit code' {
        $repository = New-Repository
        Write-Exceptions $repository $removed
        $actions = $env:GITHUB_ACTIONS
        try {
            $env:GITHUB_ACTIONS = 'true'
            $result = Invoke-Check $repository
        }
        finally { $env:GITHUB_ACTIONS = $actions }

        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -BeLike '*::error title=API contract::Line 1:*has no reason*'
    }

    It 'annotates the break in GitHub Actions' {
        $repository = New-Repository
        Write-Document $repository '/kept'
        $actions = $env:GITHUB_ACTIONS
        try {
            $env:GITHUB_ACTIONS = 'true'
            $result = Invoke-Check $repository
        }
        finally { $env:GITHUB_ACTIONS = $actions }

        $result.Output | Should -BeLike "*::error title=API contract::$removed*"
    }
}

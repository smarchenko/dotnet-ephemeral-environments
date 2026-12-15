#Requires -Modules Pester
# tools/coverage.ps1 runs the .NET tests with coverage and puts a summary into the job summary. A red test run must
# stay red, and a report from an older run must never be shown as the current one. `dotnet` is mocked.
# The state shared with the mock lives in $global:CoverageTest (a mock body does not see the test's $script: scope).
# GITHUB_ACTIONS is cleared: on a runner the script would print `::error`, which GitHub shows as a real error annotation
# on the PR for a failure these tests cause on purpose.

BeforeAll {
    $script:Script = Join-Path $PSScriptRoot '../../tools/coverage.ps1'
}

Describe 'coverage.ps1' {
    BeforeEach {
        $id = [Guid]::NewGuid().ToString('N')
        $global:CoverageTest = @{
            Out        = Join-Path $TestDrive "cov-$id"
            Summary    = Join-Path $TestDrive "summary-$id.md"
            Calls      = [System.Collections.Generic.List[string]]::new()
            TestExit   = 0
            ReportExit = 0
            OldSeen    = $null
        }
        New-Item -ItemType File -Path $global:CoverageTest.Summary | Out-Null
        $script:savedSummaryVar = $env:GITHUB_STEP_SUMMARY
        $script:savedActionsVar = $env:GITHUB_ACTIONS
        $env:GITHUB_ACTIONS = $null
        $env:GITHUB_STEP_SUMMARY = $global:CoverageTest.Summary

        Mock dotnet {
            $state = $global:CoverageTest
            $state.Calls.Add(($args -join ' '))
            switch ($args[0]) {
                'test' {
                    $state.OldSeen = Test-Path (Join-Path $state.Out 'results/old/coverage.cobertura.xml')
                    $global:LASTEXITCODE = $state.TestExit
                }
                'reportgenerator' {
                    if ($state.ReportExit -eq 0) {
                        New-Item -ItemType Directory -Path (Join-Path $state.Out 'report') -Force | Out-Null
                        Set-Content -LiteralPath (Join-Path $state.Out 'report/SummaryGithub.md') -Value '# Coverage: 87%'
                    }
                    $global:LASTEXITCODE = $state.ReportExit
                }
                default { $global:LASTEXITCODE = 0 }
            }
        }
    }

    AfterEach {
        $env:GITHUB_STEP_SUMMARY = $script:savedSummaryVar
        $env:GITHUB_ACTIONS = $script:savedActionsVar
        Remove-Variable CoverageTest -Scope Global -ErrorAction Ignore
    }

    It 'fails and writes no summary when the tests fail' {
        $state = $global:CoverageTest
        $state.TestExit = 1
        { & $script:Script -OutputDir $state.Out -NoBuild } | Should -Throw -ExpectedMessage '*dotnet test failed*'
        (Get-Content -LiteralPath $state.Summary -Raw) | Should -BeNullOrEmpty
        $state.Calls | Where-Object { $_ -like 'reportgenerator*' } | Should -BeNullOrEmpty
    }

    It 'appends the summary to GITHUB_STEP_SUMMARY' {
        $state = $global:CoverageTest
        & $script:Script -OutputDir $state.Out -NoBuild
        (Get-Content -LiteralPath $state.Summary -Raw) | Should -Match 'Coverage: 87%'
    }

    It 'fails when the report cannot be made' {
        $state = $global:CoverageTest
        $state.ReportExit = 1
        { & $script:Script -OutputDir $state.Out -NoBuild } | Should -Throw -ExpectedMessage '*ReportGenerator failed*'
        (Get-Content -LiteralPath $state.Summary -Raw) | Should -BeNullOrEmpty
    }

    It 'removes the results of an earlier run before the tests start' {
        $state = $global:CoverageTest
        New-Item -ItemType Directory -Path (Join-Path $state.Out 'results/old') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $state.Out 'results/old/coverage.cobertura.xml') -Value '<old/>'
        & $script:Script -OutputDir $state.Out -NoBuild
        $state.OldSeen | Should -Be $false
    }
}

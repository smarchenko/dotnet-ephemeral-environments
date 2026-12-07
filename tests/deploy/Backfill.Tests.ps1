# Unit tests of the backfill step of the deploy scripts. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../deploy/lib/EphemeralEnvs.Deploy.psm1" -Force
}

Describe 'Test-ComposeHasService' {
    # A commit from before backfills existed deploys with its own compose file: no `backfill` service, no failure.
    It 'finds a service by its name' {
        $compose = "services:`n  migrate:`n    image: x`n  backfill:`n    image: x`n  api:`n    image: y`n"
        Test-ComposeHasService -ComposeText $compose -Service backfill | Should -BeTrue
    }

    It 'does not find <Name>' -ForEach @(
        @{ Name = 'a missing one'; Text = "services:`n  migrate:`n    image: x`n" }
        @{ Name = 'a longer name'; Text = "services:`n  backfill-later:`n    image: x`n" }
        @{ Name = 'a mention in a comment'; Text = "# run backfill:`nservices:`n  api:`n    image: y`n" }
        @{ Name = 'a nested key'; Text = "services:`n  api:`n    environment:`n      backfill: 1`n" }
        @{ Name = 'an empty file'; Text = '' }
    ) {
        Test-ComposeHasService -ComposeText $Text -Service backfill | Should -BeFalse
    }
}

Describe 'Invoke-EnvBackfill' {
    BeforeAll {
        Mock -ModuleName EphemeralEnvs.Deploy Invoke-Native {}
    }

    It 'skips an env whose compose file has no backfill service' {
        $file = Join-Path $TestDrive 'old-compose.yml'
        Set-Content $file "services:`n  migrate:`n    image: x`n"

        InModuleScope EphemeralEnvs.Deploy -Parameters @{ File = $file } {
            param($File) Invoke-EnvBackfill -ComposeFile $File -ComposeArgs @() 6>$null
        }

        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-Native -Times 0
    }

    It 'runs it when the compose file has the service' {
        $file = Join-Path $TestDrive 'new-compose.yml'
        Set-Content $file "services:`n  backfill:`n    image: x`n"

        InModuleScope EphemeralEnvs.Deploy -Parameters @{ File = $file } {
            param($File) Invoke-EnvBackfill -ComposeFile $File -ComposeArgs @() 6>$null
        }

        Should -Invoke -ModuleName EphemeralEnvs.Deploy Invoke-Native -Times 1
    }
}

# load.ps1 shows what a backfill does to the traffic: the latency of the calls, not only the failures.
Describe 'Get-LatencySummary' {
    It 'gives the average, the 95th percentile and the maximum' {
        $summary = Get-LatencySummary -Milliseconds (1..100 | ForEach-Object { [double] $_ })

        $summary.Count | Should -Be 100
        $summary.AverageMs | Should -Be 50.5
        $summary.P95Ms | Should -Be 95
        $summary.MaxMs | Should -Be 100
    }

    It 'works for one call' {
        $summary = Get-LatencySummary -Milliseconds @(7.0)

        ($summary.AverageMs, $summary.P95Ms, $summary.MaxMs) | Should -Be @(7, 7, 7)
    }

    It 'is empty without calls' {
        (Get-LatencySummary -Milliseconds @()).Count | Should -Be 0
    }
}

Describe 'Format-LatencySummary' {
    It 'is a short line' {
        Format-LatencySummary -Summary (Get-LatencySummary -Milliseconds @(10.0, 30.0)) | Should -Be '2 calls, avg 20 ms, p95 30 ms, max 30 ms'
    }

    It 'says so when there were no calls' {
        Format-LatencySummary -Summary (Get-LatencySummary -Milliseconds @()) | Should -Be 'no calls'
    }
}

# The tool logs JSON; backfill.ps1 shows its progress lines readably and hides the rest of the database chatter.
Describe 'Format-BackfillLogLine' {
    It 'shows the message of a DbTool line' {
        $line = '{"LogLevel":"Information","Category":"EphemeralEnvs.DbTool.Backfills.BackfillRunner","Message":"Backfill x: batch 3, 15000 of 100000 rows done, 9000 rows/s"}'
        Format-BackfillLogLine -Line $line | Should -Be 'Backfill x: batch 3, 15000 of 100000 rows done, 9000 rows/s'
    }

    It 'hides database command lines' {
        $line = '{"LogLevel":"Information","Category":"Microsoft.EntityFrameworkCore.Database.Command","Message":"Executed DbCommand"}'
        Format-BackfillLogLine -Line $line | Should -BeNullOrEmpty
    }

    It 'always shows a warning or an error' {
        $line = '{"LogLevel":"Error","Category":"Microsoft.EntityFrameworkCore.Query","Message":"it broke"}'
        Format-BackfillLogLine -Line $line | Should -Be 'it broke'
    }

    It 'passes through what is not JSON' {
        Format-BackfillLogLine -Line 'Unhandled exception. plain text' | Should -Be 'Unhandled exception. plain text'
    }
}

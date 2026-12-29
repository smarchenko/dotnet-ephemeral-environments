#Requires -Modules Pester
# The CI job image-checks runs tools/image-check.ps1, needs no secrets, and the exceptions of Trivy carry a reason and an
# expiry date. Spec: docs/superpowers/specs/2026-12-21-stage-5b-2-image-scans-design.md

BeforeAll {
    $script:root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ci = (Get-Content -Raw (Join-Path $script:root '.github/workflows/ci.yml')) -replace "`r", ''

    # The text of one job of ci.yml: from `  <job>:` to the next job (or the end).
    function script:Get-Job([string] $Job) {
        if ($script:ci -match "(?ms)^  ${Job}:\n(?<body>.*?)(?=^  [\w-]+:\n|\z)") { $Matches.body }
    }

    # The ids of the entries of a Trivy ignore file that have no statement or no expiry date that is a date.
    function script:Get-BadExceptions([string] $Text) {
        # A list item at the top level of the file that does not start with `id:` is not looked at by the split below, so it is reported.
        $items = @(($Text -replace "`r", '') -split "`n" | Where-Object { $_ -match '^\s*-\s' })
        if ($items) {
            $top = ($items | ForEach-Object { $_.Length - $_.TrimStart().Length } | Measure-Object -Minimum).Minimum
            $items | Where-Object { ($_.Length - $_.TrimStart().Length) -eq $top -and $_ -notmatch '^\s*-\s+id:\s*\S' } |
                ForEach-Object { "entry without id first: $($_.Trim())" }
        }
        $entries = [regex]::Split(($Text -replace "`r", ''), '(?m)^\s*-\s+id:[ \t]*') | Select-Object -Skip 1
        foreach ($entry in $entries) {
            $id = ($entry -split "`n")[0].Trim()
            # Spaces and tabs only after the colon: `\s*` would run over the line break and read the next field as the value.
            $statement = if ($entry -match '(?m)^[ \t]*statement:[ \t]*(?<v>\S.*)$') { $Matches.v.Trim().Trim('"', "'") }
            $date = if ($entry -match '(?m)^[ \t]*expired_at:[ \t]*(?<v>\S+)[ \t]*$') { $Matches.v }
            $parsed = [datetime]::MinValue
            if (-not $statement -or -not $date -or -not [datetime]::TryParse($date, [ref] $parsed)) { $id }
        }
    }
}

Describe 'the job image-checks in ci.yml' {
    It 'runs tools/image-check.ps1 with pwsh' {
        $job = Get-Job 'image-checks'
        $job | Should -Not -BeNullOrEmpty
        $job | Should -Match '(?m)^\s+shell: pwsh\n\s+run: \./tools/image-check\.ps1\s*$'
    }
    It 'needs no secrets and asks for no more than the read access of the file' {
        $job = Get-Job 'image-checks'
        $job | Should -Not -BeNullOrEmpty
        $job | Should -Not -Match 'secrets\.'
        $job | Should -Not -Match '(?m)^\s+permissions:'
    }
}

Describe '.trivyignore.yaml' {
    It 'finds an exception without a statement or without an expiry date' {
        $sample = @'
vulnerabilities:
  - id: CVE-1
    statement: not reachable, nothing of ours calls it
    expired_at: 2027-03-01
  - id: CVE-2
    expired_at: 2027-03-01
  - id: CVE-3
    statement: no date
  - id: CVE-4
    statement: not a date
    expired_at: soon
'@
        Get-BadExceptions $sample | Should -Be @('CVE-2', 'CVE-3', 'CVE-4')
    }
    It 'finds an entry that does not start with id, and leaves the lists inside an entry alone' {
        $sample = @'
vulnerabilities:
  - statement: written first, so the id is not where the check looks
    id: CVE-5
    expired_at: 2027-03-01
  - {id: CVE-6, statement: flow style, expired_at: 2027-03-01}
  - id: CVE-7
    paths:
      - "usr/lib/x"
    statement: a list inside a good entry
    expired_at: 2027-03-01
'@
        $bad = @(Get-BadExceptions $sample)
        $bad.Count | Should -Be 2
        $bad -join ';' | Should -Not -Match 'CVE-7'
    }
    It 'finds entries with more than one space after the dash, and an empty statement' {
        $sample = @'
vulnerabilities:
  -  id: CVE-8
     expired_at: 2027-03-01
  - id: CVE-9
    statement:
    expired_at: 2027-03-01
  - id: CVE-10
    statement: ""
    expired_at: 2027-03-01
  -  id: CVE-11
     statement: fine
     expired_at: 2027-03-01
'@
        @(Get-BadExceptions $sample) | Should -Be @('CVE-8', 'CVE-9', 'CVE-10')
    }
    It 'has a statement and an expiry date on every exception (the file may not exist)' {
        $path = Join-Path $script:root '.trivyignore.yaml'
        $text = if (Test-Path -LiteralPath $path) { Get-Content -Raw -LiteralPath $path } else { '' }
        @(Get-BadExceptions $text) | Should -BeNullOrEmpty
    }
}

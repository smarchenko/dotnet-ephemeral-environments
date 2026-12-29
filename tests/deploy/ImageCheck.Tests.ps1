#Requires -Modules Pester
# tools/image-check.ps1 lints the Dockerfiles with hadolint, builds the three images and scans each with Trivy. Docker is
# replaced by a function in a child pwsh, so no container starts. Spec: docs/superpowers/specs/2026-12-21-stage-5b-2-image-scans-design.md

BeforeAll {
    $script:root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:file = Join-Path $script:root 'tools/image-check.ps1'

    # The fake docker records what it was asked ("hadolint", "build api", "save api", "trivy api", "rmi ee-scan/api:ci")
    # and the raw arguments, and answers with the exit code of that tool from $Hadolint, $Build, $Trivy (name -> code).
    function script:Invoke-Check([int] $Hadolint = 0, [hashtable] $Build = @{}, [hashtable] $Trivy = @{}, [switch] $IgnoreFile) {
        $id = [Guid]::NewGuid().ToString('N')
        $calls = Join-Path $TestDrive "calls-$id.txt"
        $raw = Join-Path $TestDrive "raw-$id.txt"
        $config = Join-Path $TestDrive "config-$id.json"
        $temp = Join-Path $TestDrive "temp-$id"
        New-Item -ItemType Directory -Path $temp | Out-Null
        @{ hadolint = $Hadolint; build = $Build; trivy = $Trivy } | ConvertTo-Json | Set-Content -LiteralPath $config
        # The script works in the git repository it is run from: a throwaway one, with or without an exceptions file.
        $repo = Join-Path $TestDrive "repo-$id"
        New-Item -ItemType Directory -Path $repo | Out-Null
        git -C $repo init -q
        if ($IgnoreFile) { Set-Content -LiteralPath (Join-Path $repo '.trivyignore.yaml') -Value "vulnerabilities:`n  - id: CVE-1`n" }
        $wrapper = @'
$env:TEMP = '__TEMP__'; $env:TMP = '__TEMP__'; $env:TMPDIR = '__TEMP__'
# As on a CI runner: no --context argument for docker (on Windows it is left out when DOCKER_HOST is set).
$env:DOCKER_HOST = 'tcp://127.0.0.1:1'
Set-Location -LiteralPath '__REPO__'
function docker {
    $line = $args -join ' '
    Add-Content -LiteralPath '__RAW__' -Value $line
    $config = Get-Content -Raw -LiteralPath '__CONFIG__' | ConvertFrom-Json -AsHashtable
    $global:LASTEXITCODE = 0
    if ($line -match 'hadolint/hadolint') {
        Add-Content -LiteralPath '__CALLS__' -Value 'hadolint'
        $global:LASTEXITCODE = [int]$config.hadolint
    }
    elseif ($line -match '^(--context \S+ )?build ') {
        $name = (($args[[array]::IndexOf($args, '-t') + 1]) -split '[/:]')[1]
        Add-Content -LiteralPath '__CALLS__' -Value "build $name"
        $global:LASTEXITCODE = [int]$config.build[$name]
    }
    elseif ($line -match '^(--context \S+ )?save ') {
        $name = (($args[-1]) -split '[/:]')[1]
        Add-Content -LiteralPath '__CALLS__' -Value "save $name"
        Set-Content -LiteralPath $args[[array]::IndexOf($args, '-o') + 1] -Value 'tar'
    }
    elseif ($line -match '^(--context \S+ )?rmi ') {
        Add-Content -LiteralPath '__CALLS__' -Value "rmi $($args[-1])"
    }
    elseif ($line -match 'aquasec/trivy') {
        $name = if ($line -match '/scan/(\w+)\.tar') { $Matches[1] }
        Add-Content -LiteralPath '__CALLS__' -Value "trivy $name"
        if ($line -match '--ignorefile /scan/\.trivyignore\.yaml' -and $line -match 'source=(?<s>[^,]+),target=/scan' -and (Test-Path -LiteralPath (Join-Path $Matches.s '.trivyignore.yaml'))) {
            Add-Content -LiteralPath '__CALLS__' -Value "ignorefile present $name"
        }
        $global:LASTEXITCODE = [int]$config.trivy[$name]
    }
}
& '__SCRIPT__'
exit $LASTEXITCODE
'@
        $wrapper = $wrapper.Replace('__TEMP__', $temp).Replace('__RAW__', $raw).Replace('__CONFIG__', $config).
            Replace('__REPO__', $repo).Replace('__CALLS__', $calls).Replace('__SCRIPT__', $script:file)
        $path = Join-Path $TestDrive "wrapper-$id.ps1"
        Set-Content -LiteralPath $path -Value $wrapper
        $output = & pwsh -NoProfile -File $path 2>&1
        [pscustomobject]@{
            ExitCode  = $LASTEXITCODE
            Output    = ($output | Out-String)
            Calls     = @(if (Test-Path -LiteralPath $calls) { Get-Content -LiteralPath $calls })
            Raw       = @(if (Test-Path -LiteralPath $raw) { Get-Content -LiteralPath $raw })
            Leftovers = @(Get-ChildItem -LiteralPath $temp -Recurse -Force)
        }
    }

    function script:Get-Calls($Run, [string] $Verb) { @($Run.Calls | Where-Object { $_ -match "^$Verb( |$)" }) }
}

Describe 'tools/image-check.ps1' {
    Context 'its tools' {
        It 'pins the hadolint and Trivy images by digest' {
            $text = Get-Content -Raw $script:file
            $text | Should -Match 'hadolint/hadolint:v?\d+\.\d+\.\d+@sha256:[0-9a-f]{64}'
            $text | Should -Match 'aquasec/trivy:v?\d+\.\d+\.\d+@sha256:[0-9a-f]{64}'
        }
        It 'uses the Trivy image of infra-check.ps1' {
            $pattern = 'aquasec/trivy:v?\d+\.\d+\.\d+@sha256:[0-9a-f]{64}'
            $mine = [regex]::Match((Get-Content -Raw $script:file), $pattern).Value
            $theirs = [regex]::Match((Get-Content -Raw (Join-Path $script:root 'tools/infra-check.ps1')), $pattern).Value
            $mine | Should -Not -BeNullOrEmpty
            $mine | Should -Be $theirs
        }
        It 'builds the Dockerfiles that deploy builds' {
            $pattern = 'src/EphemeralEnvs\.\w+/Dockerfile'
            $deploy = Get-Content -Raw (Join-Path $script:root 'deploy/lib/EphemeralEnvs.Deploy.psm1')
            $mine = [regex]::Matches((Get-Content -Raw $script:file), $pattern).Value | Sort-Object -Unique
            $theirs = [regex]::Matches($deploy, $pattern).Value | Sort-Object -Unique
            @($theirs).Count | Should -Be 3
            $mine | Should -Be $theirs
        }
        It '.hadolint.yaml fails from warning' {
            Get-Content -Raw (Join-Path $script:root '.hadolint.yaml') | Should -Match '(?m)^failure-threshold:\s*warning\s*$'
        }
    }

    Context 'a run' {
        It 'passes when everything is clean, and leaves nothing behind' {
            $run = Invoke-Check
            $run.ExitCode | Should -Be 0
            $run.Calls[0] | Should -Be 'hadolint'
            (Get-Calls $run 'build').Count | Should -Be 3
            (Get-Calls $run 'save').Count | Should -Be 3
            (Get-Calls $run 'trivy').Count | Should -Be 3
            foreach ($name in 'api', 'web', 'migrator') {
                $run.Calls | Should -Contain "rmi ee-scan/${name}:ci"
            }
            $run.Leftovers | Should -BeNullOrEmpty
        }
        It 'fails when hadolint finds a problem, and still builds and scans' {
            $run = Invoke-Check -Hadolint 1
            $run.ExitCode | Should -Be 1
            (Get-Calls $run 'build').Count | Should -Be 3
            (Get-Calls $run 'trivy').Count | Should -Be 3
        }
        It 'fails when Trivy finds a vulnerability in one image, and names it' {
            $run = Invoke-Check -Trivy @{ web = 1 }
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'FAILED: .*web'
            (Get-Calls $run 'trivy').Count | Should -Be 3
        }
        It 'fails when one image does not build, and still builds and scans the others' {
            $run = Invoke-Check -Build @{ migrator = 1 }
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'FAILED: .*migrator'
            (Get-Calls $run 'build').Count | Should -Be 3
            (Get-Calls $run 'trivy') | Should -Be @('trivy api', 'trivy web')
        }
        It 'fails when docker could not run Trivy' {
            $run = Invoke-Check -Trivy @{ api = 125 }
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'FAILED: .*api'
        }
        It 'cleans up also when a step fails' {
            $run = Invoke-Check -Trivy @{ web = 1 } -Build @{ migrator = 1 }
            $run.ExitCode | Should -Be 1
            $run.Leftovers | Should -BeNullOrEmpty
            $run.Calls | Should -Contain 'rmi ee-scan/api:ci'
            $run.Calls | Should -Contain 'rmi ee-scan/web:ci'
        }
        It 'hands the exceptions file to Trivy when the repository has one, and only then' {
            $with = Invoke-Check -IgnoreFile
            $with.ExitCode | Should -Be 0
            @($with.Raw | Where-Object { $_ -match 'aquasec/trivy' -and $_ -match '--ignorefile /scan/\.trivyignore\.yaml' }).Count | Should -Be 3
            (Get-Calls $with 'ignorefile').Count | Should -Be 3
            $without = Invoke-Check
            ($without.Raw -join "`n") | Should -Not -Match '--ignorefile'
        }
        It 'builds on the newest base images, not on a stale local copy' {
            $run = Invoke-Check
            $builds = @($run.Raw | Where-Object { $_ -match '^(--context \S+ )?build ' })
            $builds.Count | Should -Be 3
            foreach ($line in $builds) { $line | Should -Match ' --pull ' }
        }
        It 'scans with the agreed flags and without the Docker socket' {
            $run = Invoke-Check
            $trivy = @($run.Raw | Where-Object { $_ -match 'aquasec/trivy' })
            $trivy.Count | Should -Be 3
            foreach ($line in $trivy) {
                $line | Should -Match '--scanners vuln'
                $line | Should -Match '--severity HIGH,CRITICAL'
                $line | Should -Match '--ignore-unfixed'
                $line | Should -Match '--exit-code 1'
                $line | Should -Match '--input /scan/\w+\.tar'
            }
            ($run.Raw -join "`n") | Should -Not -Match 'docker\.sock'
        }
    }
}

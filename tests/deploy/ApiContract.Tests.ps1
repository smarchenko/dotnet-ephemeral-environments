# Unit tests of the pure parts of tools/api-contract-check.ps1. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    Import-Module "$PSScriptRoot/../../tools/lib/EphemeralEnvs.ApiContract.psm1" -Force

    # Tiny release archives with a fake executable (one per platform, as the real ones), and a version file that pins
    # their real checksums. Not both names in one archive: tar of Git for Windows takes "x" and "x.exe" for one file.
    function New-FakeRelease([string] $Folder) {
        $hashes = @{}
        foreach ($release in @(
                @{ Platform = 'windows_amd64'; File = 'oasdiff.exe'; Content = 'real windows binary' },
                @{ Platform = 'linux_amd64'; File = 'oasdiff'; Content = 'real linux binary' })) {
            $content = (New-Item -ItemType Directory -Force "$Folder/$($release.Platform)").FullName
            Set-Content -Path "$content/$($release.File)" -Value $release.Content -NoNewline
            Push-Location $content
            try { tar -czf "../$($release.Platform).tar.gz" $release.File } finally { Pop-Location }
            $hashes[$release.Platform] = (Get-FileHash "$Folder/$($release.Platform).tar.gz").Hash.ToLowerInvariant()
        }
        @{ version = '9.9.9'; sha256 = $hashes } | ConvertTo-Json | Set-Content -Path "$Folder/version.json"
    }
}

Describe 'Get-OasdiffPlatform' {
    It 'names the release asset of 64-bit Windows and Linux' {
        Get-OasdiffPlatform -OnWindows $true -OnLinux $false -Architecture 'X64' | Should -Be 'windows_amd64'
        Get-OasdiffPlatform -OnWindows $false -OnLinux $true -Architecture 'X64' | Should -Be 'linux_amd64'
    }

    It 'refuses any other platform' {
        { Get-OasdiffPlatform -OnWindows $false -OnLinux $false -Architecture 'X64' } | Should -Throw 'Unsupported platform*'
        { Get-OasdiffPlatform -OnWindows $false -OnLinux $true -Architecture 'Arm64' } | Should -Throw 'Unsupported platform*Arm64*'
    }
}

Describe 'Assert-FileSha256' {
    BeforeAll {
        Set-Content -Path "$TestDrive/abc.txt" -Value 'abc' -NoNewline
        $script:abc = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    }

    It 'accepts the expected hash, in either case' {
        { Assert-FileSha256 -Path "$TestDrive/abc.txt" -Expected $abc } | Should -Not -Throw
        { Assert-FileSha256 -Path "$TestDrive/abc.txt" -Expected $abc.ToUpperInvariant() } | Should -Not -Throw
    }

    It 'refuses another hash and names both' {
        $other = '0' * 64
        { Assert-FileSha256 -Path "$TestDrive/abc.txt" -Expected $other } | Should -Throw "Checksum mismatch*$other*$abc*"
    }
}

Describe 'Install-Oasdiff' {
    BeforeEach {
        $script:folder = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
        New-FakeRelease $folder
        $script:cache = "$folder/cache"
        $script:urls = [System.Collections.Generic.List[string]]::new()
        $script:download = {
            param($url, $destination)
            $urls.Add($url)
            $platform = if ($url -like '*windows*') { 'windows_amd64' } else { 'linux_amd64' }
            Copy-Item "$folder/$platform.tar.gz" $destination
        }
        function Install([string] $Platform = 'windows_amd64') {
            Install-Oasdiff -VersionFile "$folder/version.json" -CacheRoot $cache -Platform $Platform -Download $download
        }
    }

    It 'downloads the release archive of the platform and returns the executable' {
        $exe = Install

        Get-Content -Raw $exe | Should -Be 'real windows binary'
        Split-Path -Leaf $exe | Should -Be 'oasdiff.exe'
        $urls | Should -Be @('https://github.com/oasdiff/oasdiff/releases/download/v9.9.9/oasdiff_9.9.9_windows_amd64.tar.gz')
    }

    It 'returns the executable without .exe on Linux' {
        $exe = Install 'linux_amd64'

        Split-Path -Leaf $exe | Should -Be 'oasdiff'
        Get-Content -Raw $exe | Should -Be 'real linux binary'
    }

    It 'does not download again when the archive is cached' {
        Install | Out-Null
        Install | Out-Null

        $urls.Count | Should -Be 1
    }

    It 'leaves no executable and no archive when the download does not match the checksum' {
        $download = { param($url, $destination) Set-Content $destination 'something else' }

        { Install } | Should -Throw 'Checksum mismatch*'

        @(Get-ChildItem -Recurse -File $cache).Count | Should -Be 0
    }

    It 'verifies the cached archive on every run' {
        Install | Out-Null
        Set-Content "$cache/9.9.9/oasdiff_9.9.9_windows_amd64.tar.gz" 'tampered'

        { Install } | Should -Throw 'Checksum mismatch*'
    }

    It 'does not trust what an earlier run left extracted' {
        $exe = Install
        Set-Content -Path $exe -Value 'half-written' -NoNewline

        Get-Content -Raw (Install) | Should -Be 'real windows binary'
    }

    It 'refuses a platform the version file has no checksum for' {
        { Install 'darwin_amd64' } | Should -Throw '*no checksum*darwin_amd64*'
    }
}

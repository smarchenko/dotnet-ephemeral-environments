# Security invariants of .github/workflows/preview.yml (text checks; actionlint checks the syntax) and the script that
# turns a branch and an env input into env names. Run: pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"

BeforeAll {
    $script:root = Resolve-Path "$PSScriptRoot/../.."
    $script:path = Join-Path $script:root '.github/workflows/preview.yml'
    $script:text = if (Test-Path $script:path) { Get-Content -Raw $script:path } else { '' }
    $script:lines = if (Test-Path $script:path) { Get-Content $script:path } else { @() }

    # Lines inside `run:` (a block scalar or a one-liner): the shell code of the workflow.
    function script:Get-RunLines([string[]] $Lines = $script:lines) {
        $inRun = $false; $indent = 0
        foreach ($line in $Lines) {
            if ($inRun) {
                if ($line.Trim() -eq '') { continue }
                if (($line.Length - $line.TrimStart().Length) -gt $indent) { $line; continue }
                $inRun = $false
            }
            if ($line -match '^(?<i>\s*)(?<dash>- )?run:\s*(?<rest>.*)$') {
                # Kept before the next -match, which replaces $Matches.
                $rest = $Matches.rest
                $indent = $Matches.i.Length + $(if ($Matches.dash) { 2 } else { 0 })
                if ($rest -match '^[|>][-+]?\s*$') { $inRun = $true } else { $rest }
            }
        }
    }
}

Describe 'preview.yml' {
    It 'exists' { $script:path | Should -Exist }

    It 'runs on the button, on a push to a pull request branch and on close; never on open, label or pull_request_target' {
        $script:text | Should -Match '(?m)^\s*workflow_dispatch:'
        $script:text | Should -Match 'synchronize'
        $script:text | Should -Match 'closed'
        $script:text | Should -Not -Match 'pull_request_target'
        $script:text | Should -Not -Match '(?m)\b(opened|reopened|labeled)\b'
    }

    It 'offers the list action, and its job can read the repository and nothing else' {
        $script:text | Should -Match 'options: \[deploy, destroy, list\]'
        $script:text | Should -Match '(?m)^  list:\s*$'
        $script:text | Should -Match "inputs\.action == 'list'"
    }

    It 'gives every job only the permissions it needs: contents: read by default, packages: write only to deploy' {
        function Get-Permissions([string] $pattern) {
            $block = [regex]::Match($script:text, $pattern).Groups[1].Value
            @($block -split "`n" | Where-Object { $_ -match '^\s+([a-z-]+):\s*(\S+)' } | ForEach-Object { "$($Matches[1]): $($Matches[2])" } | Sort-Object)
        }
        Get-Permissions '(?m)^permissions:[ ]*\r?\n((?:[ ]+\S[^\r\n]*\r?\n)+)' | Should -Be @('contents: read')
        Get-Permissions '(?ms)^  deploy:.*?^    permissions:[ ]*\r?\n((?:[ ]{6}\S[^\r\n]*\r?\n)+)' | Should -Be @('contents: read', 'packages: write', 'pull-requests: write')
        Get-Permissions '(?ms)^  destroy:.*?^    permissions:[ ]*\r?\n((?:[ ]{6}\S[^\r\n]*\r?\n)+)' | Should -Be @('contents: read', 'pull-requests: write')
        Get-Permissions '(?ms)^  list:.*?^    permissions:[ ]*\r?\n((?:[ ]{6}\S[^\r\n]*\r?\n)+)' | Should -Be @('contents: read')
    }

    It 'takes the flags as an input and hands them to the scripts only through env:' {
        $script:text | Should -Match '(?ms)workflow_dispatch:.*?
      flags:\s*
        description:'
        $script:text | Should -Match 'FLAGS_INPUT: \$\{\{ inputs\.flags \}\}'
        $script:text | Should -Match 'FLAGS_MAP: \$\{\{ steps\.targets\.outputs\.flags \}\}'
        $script:text | Should -Match 'ConvertFrom-Json -AsHashtable'
    }

    It 'sees the code of a step that starts with "- run:", on one line and as a block' {
        Get-RunLines @('    steps:', '      - run: echo "${{ github.head_ref }}"') | Should -Be 'echo "${{ github.head_ref }}"'
        Get-RunLines @('      - run: |', '          echo "${{ github.head_ref }}"', '      - uses: x') | Should -Be '          echo "${{ github.head_ref }}"'
    }

    It 'uses the Environment preview in every job' {
        ([regex]::Matches($script:text, '(?m)^\s+environment: preview\s*$')).Count | Should -BeGreaterOrEqual 3
    }

    It 'guards every pull_request job against forks' {
        $guard = 'github.event.pull_request.head.repo.full_name == github.repository'
        ([regex]::Matches($script:text, [regex]::Escape($guard))).Count | Should -BeGreaterOrEqual 2
    }

    It 'never lets a deploy be cancelled halfway and bounds every job in time' {
        ([regex]::Matches($script:text, 'cancel-in-progress: false')).Count | Should -BeGreaterOrEqual 2
        ([regex]::Matches($script:text, 'timeout-minutes:')).Count | Should -BeGreaterOrEqual 3
    }

    It 'checks out without persisting the token, every time' {
        $checkouts = ([regex]::Matches($script:text, 'uses: actions/checkout@')).Count
        $checkouts | Should -BeGreaterOrEqual 2
        ([regex]::Matches($script:text, 'persist-credentials: false')).Count | Should -Be $checkouts
    }

    It 'destroys with the scripts of the base branch tip, not of the closed branch and not of a stale base.sha' {
        $script:text | Should -Match 'ref: \$\{\{ github\.event\.pull_request\.base\.ref \|\| github\.sha \}\}'
        $script:text | Should -Not -Match 'pull_request\.base\.sha'
    }

    It 'has no ${{ }} inside any run block: values reach the shell only through env:' {
        $bad = @(Get-RunLines | Where-Object { $_ -match '\$\{\{' })
        $bad | Should -BeNullOrEmpty -Because ($bad -join ' | ')
    }

    It 'installs the Bruno CLI without lifecycle scripts, before the SSH key is written' {
        $npm = $script:text.IndexOf('npm ci --ignore-scripts')
        $npm | Should -BeGreaterThan 0
        $ssh = $script:text.IndexOf('write-ssh-config.ps1')
        $ssh | Should -BeGreaterThan $npm
        $script:text | Should -Not -Match 'npm (ci|install)(?! --ignore-scripts)'
    }

    It 'uses only GitHub-owned actions' {
        $uses = @([regex]::Matches($script:text, '(?m)^\s*-?\s*uses:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value })
        $uses.Count | Should -BeGreaterThan 0
        $uses | Where-Object { $_ -notmatch '^actions/' } | Should -BeNullOrEmpty
    }

    It 'passes the password and the key only in env: of a step' {
        $script:text | Should -Match 'EE_SSH_KEY: \$\{\{ secrets\.EE_SSH_KEY \}\}'
        $script:text | Should -Match 'EE_BASIC_AUTH_PASSWORD: \$\{\{ secrets\.EE_BASIC_AUTH_PASSWORD \}\}'
    }

    It 'masks the derived Authorization value' {
        $script:text | Should -Match '::add-mask::'
    }

    It 'does not upload Bruno reports' {
        $script:text | Should -Not -Match 'upload-artifact'
    }
}

Describe 'deploy/ci/resolve-targets.ps1' {
    BeforeAll {
        $script:resolve = Join-Path $script:root 'deploy/ci/resolve-targets.ps1'
        function script:Invoke-Resolve([string[]] $Arguments) {
            $out = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
            $env:GITHUB_OUTPUT = $out
            try {
                $null = & pwsh -NoProfile -File $script:resolve @Arguments 2>&1
                @{ Code = $LASTEXITCODE; Out = $(if (Test-Path $out) { Get-Content $out } else { @() }) }
            }
            finally { Remove-Item env:GITHUB_OUTPUT -ErrorAction SilentlyContinue }
        }
    }
    It 'names the env after the branch, as locally' {
        $r = Invoke-Resolve @('-Branch', 'feature/Add-X')
        $r.Code | Should -Be 0
        $r.Out | Should -Contain 'targets=add-x'
        $r.Out | Should -Contain 'branch=feature/Add-X'
    }
    It 'uses the env input when given' {
        (Invoke-Resolve @('-Branch', 'feature/x', '-Env', 'demo')).Out | Should -Contain 'targets=demo'
    }
    It 'writes the flags of the target as a JSON map' {
        $r = Invoke-Resolve @('-Branch', 'feature/Add-X', '-Flags', 'ProductStats')
        $r.Code | Should -Be 0
        $r.Out | Should -Contain 'flags={"add-x":"ProductStats"}'
    }
    It 'writes an empty string when no flags are given' {
        (Invoke-Resolve @('-Branch', 'feature/x', '-Env', 'demo')).Out | Should -Contain 'flags={"demo":""}'
    }
    It 'refuses unsafe flags before writing anything' {
        $r = Invoke-Resolve @('-Branch', 'feature/x', '-Flags', 'a;b')
        $r.Code | Should -Not -Be 0
        $r.Out.Count | Should -Be 0
    }
    It 'rejects an unsafe branch: <_>\' -ForEach @('a;b', '-rf', 'a b', 'x$(id)') {
        (Invoke-Resolve @('-Branch', $_)).Code | Should -Not -Be 0
    }
    It 'rejects an env that is not in normal form' {
        (Invoke-Resolve @('-Branch', 'feature/x', '-Env', 'Demo X')).Code | Should -Not -Be 0
    }

    # A push: the envs and their flags come from the server, here from a fake list.ps1 next to a copy of the script.
    Context '-Existing' {
        BeforeAll {
            $deploy = Join-Path $TestDrive 'existing/deploy'
            $null = New-Item -ItemType Directory -Force (Join-Path $deploy 'ci')
            Copy-Item (Join-Path $script:root 'deploy/lib') $deploy -Recurse
            Copy-Item $script:resolve (Join-Path $deploy 'ci')
            Set-Content (Join-Path $deploy 'list.ps1') 'param([switch] $Server, [string] $Branch, [switch] $Json) $env:FAKE_ENVS'
            $script:realResolve = $script:resolve
            $script:resolve = Join-Path $deploy 'ci/resolve-targets.ps1'
        }
        AfterAll {
            $script:resolve = $script:realResolve
            Remove-Item env:FAKE_ENVS -ErrorAction SilentlyContinue
        }
        It 'takes the envs of the branch, each with the flags it has' {
            $env:FAKE_ENVS = '[{"Env":"flag-off","Flags":""},{"Env":"flag-on","Flags":"Api:A=true;Web:A=true"}]'
            $r = Invoke-Resolve @('-Branch', 'feature/x', '-Existing')
            $r.Code | Should -Be 0
            $r.Out | Should -Contain 'targets=flag-off flag-on'
            $r.Out | Should -Contain 'flags={"flag-off":"","flag-on":"Api:A=true,Web:A=true"}'
        }
        It 'has no target when the branch has no env' {
            $env:FAKE_ENVS = '[]'
            $r = Invoke-Resolve @('-Branch', 'feature/x', '-Existing')
            $r.Code | Should -Be 0
            $r.Out | Should -Contain 'targets='
            $r.Out | Should -Contain 'flags={}'
        }
    }
}

# The real list.ps1 next to a fake module instead of Docker: what resolve-targets and summarize-envs read.
Describe 'deploy/list.ps1 -Json' {
    BeforeAll {
        $deploy = Join-Path $TestDrive 'list/deploy'
        $null = New-Item -ItemType Directory -Force (Join-Path $deploy 'lib')
        Copy-Item (Join-Path $script:root 'deploy/list.ps1') $deploy
        Set-Content (Join-Path $deploy 'lib/EphemeralEnvs.Deploy.psm1') @'
function Use-DockerEnv { param([scriptblock] $ScriptBlock, [switch] $Server) & $ScriptBlock }
function Get-DeployedEnvs { if ($env:FAKE_ROWS) { $env:FAKE_ROWS | ConvertFrom-Json } }
function Get-EnvsOfBranch { param($Rows, $Branch) @($Rows | Where-Object Branch -ceq $Branch | ForEach-Object Env) }
'@
        $script:list = Join-Path $deploy 'list.ps1'
        function script:Invoke-List([string[]] $Arguments) { (& pwsh -NoProfile -File $script:list @Arguments) -join '' }
    }
    AfterAll { Remove-Item env:FAKE_ROWS -ErrorAction SilentlyContinue }

    It 'prints [] when the server has no env' {
        $env:FAKE_ROWS = ''
        Invoke-List @('-Json') | Should -BeExactly '[]'
    }
    It 'prints [] when the branch has no env' {
        $env:FAKE_ROWS = '[{"Env":"a","Branch":"feature/a","Orphan":false}]'
        Invoke-List @('-Json', '-Branch', 'feature/x') | Should -BeExactly '[]'
    }
    It 'prints an array even for one env, without the orphan databases' {
        $env:FAKE_ROWS = '[{"Env":"a","Branch":"feature/a","Orphan":false},{"Env":"gone","Branch":"(database only)","Orphan":true}]'
        $json = Invoke-List @('-Json')
        $json | Should -BeLike '`[{"Env":"a",*}`]'
        @($json | ConvertFrom-Json).Env | Should -Be 'a'
    }
}

Describe 'the other CI scripts' {
    It '<_> exists and parses' -ForEach 'update-comment.ps1', 'summarize-envs.ps1' {
        $path = Join-Path $script:root "deploy/ci/$_"
        $path | Should -Exist
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }
    It 'tools/workflow-check.ps1 pins its image by digest' {
        $file = Join-Path $script:root 'tools/workflow-check.ps1'
        $file | Should -Exist
        Get-Content -Raw $file | Should -Match 'actionlint:[0-9.]+@sha256:[0-9a-f]{64}'
    }
}

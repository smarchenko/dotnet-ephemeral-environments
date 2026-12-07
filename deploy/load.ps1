<#
.SYNOPSIS
    Steady traffic against an env, through Traefik, to see what a deploy does to users.
.DESCRIPTION
    Every interval: creates a product, reads it back, reads the newest page of the list. Prints a line for every
    failed call and, every 10 seconds (and at the end), the totals and how long the calls of that window took (average,
    95th percentile, maximum): what a deploy or a backfill does to the traffic. Runs until Ctrl+C. It WRITES: use it on envs whose
    data you may grow.
.EXAMPLE
    ./deploy/load.ps1 -Env prod
.EXAMPLE
    ./deploy/load.ps1 -Env demo -IntervalMs 100 -DurationSeconds 30
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $Env,

    [ValidateRange(0, 60000)] [int] $IntervalMs = 500,

    # 0 = until Ctrl+C.
    [ValidateRange(0, 86400)] [int] $DurationSeconds = 0
)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/lib/EphemeralEnvs.Deploy.psm1" -Force

$envName = Get-EnvName -Env $Env
$port = if ($env:EE_PROXY_PORT) { $env:EE_PROXY_PORT } else { '8080' }
$domain = if ($env:EE_DOMAIN) { $env:EE_DOMAIN } else { 'localhost' }
$base = "http://localhost:$port"
$apiHost = "$envName-api.$domain"

$script:ok = 0
$script:failed = 0
$script:window = [Collections.Generic.List[double]]::new()

# The response, or $null after reporting the failure.
function Invoke-Call([string] $Method, [string] $Path, [string] $Body) {
    $request = @{
        Method = $Method; Uri = "$base$Path"; Headers = @{ Host = $apiHost }; TimeoutSec = 5; SkipHttpErrorCheck = $true
    }
    if ($Body) { $request += @{ Body = $Body; ContentType = 'application/json' } }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        $response = Invoke-WebRequest @request
        $problem = if ($response.StatusCode -ge 400) { "HTTP $($response.StatusCode)" }
    }
    catch {
        $problem = $_.Exception.Message
    }
    $script:window.Add($watch.Elapsed.TotalMilliseconds)
    if ($problem) {
        $script:failed++
        Write-Host "$(Get-Date -Format 'HH:mm:ss.fff')  $Method $Path  $problem" -ForegroundColor Red
        return $null
    }
    $script:ok++
    $response
}

function Write-Totals {
    $color = if ($script:failed) { 'Yellow' } else { 'Green' }
    $latency = Format-LatencySummary -Summary (Get-LatencySummary -Milliseconds $script:window.ToArray())
    $script:window.Clear()
    Write-Host "$(Get-Date -Format 'HH:mm:ss')  totals: $($script:ok) ok, $($script:failed) failed | since the last line: $latency" -ForegroundColor $color
}

Write-Host "Load on http://$apiHost (via $base), every $IntervalMs ms. Ctrl+C stops."
$clock = [Diagnostics.Stopwatch]::StartNew()
$nextTotals = 10
try {
    while ($DurationSeconds -eq 0 -or $clock.Elapsed.TotalSeconds -lt $DurationSeconds) {
        $body = @{ name = "Load $(Get-Date -Format 'HH:mm:ss.fff')"; price = 1 } | ConvertTo-Json -Compress
        $created = Invoke-Call -Method POST -Path '/products' -Body $body
        if ($created) {
            $id = ($created.Content | ConvertFrom-Json).id
            Invoke-Call -Method GET -Path "/products/$id" | Out-Null
        }
        Invoke-Call -Method GET -Path '/products?limit=50' | Out-Null

        if ($clock.Elapsed.TotalSeconds -ge $nextTotals) {
            Write-Totals
            $nextTotals += 10
        }
        Start-Sleep -Milliseconds $IntervalMs
    }
}
finally {
    Write-Totals
}

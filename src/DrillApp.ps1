<#
.SYNOPSIS
    PATCH DRILL: harmless test app.
.DESCRIPTION
    Reads its version ONCE at startup, then keeps running. Installing a newer
    version changes the file on disk, but this process keeps the old version
    until it restarts. That gap is what the drill measures.

    It makes no network connections and writes only inside its drill folder.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Root
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$culture       = [Globalization.CultureInfo]::InvariantCulture
$utf8          = New-Object System.Text.UTF8Encoding($false)
$markerPath    = Join-Path $Root '.patchfiredrill-root'
$versionPath   = Join-Path (Join-Path $Root 'app') 'version.json'
$stateDir      = Join-Path $Root 'state'
$heartbeatPath = Join-Path $stateDir 'heartbeat.json'
$tempPath      = Join-Path $stateDir 'heartbeat.tmp'
$stopPath      = Join-Path $stateDir 'stop.signal'

# The version is loaded here and never again.
$loadedVersion = [string]([IO.File]::ReadAllText($versionPath) | ConvertFrom-Json).version
$startedUtc    = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o', $culture)

function Write-Heartbeat {
    $json = [ordered]@{
        schemaVersion   = 1
        processId       = $PID
        processStartUtc = $startedUtc
        version         = $loadedVersion
        heartbeatUtc    = [DateTime]::UtcNow.ToString('o', $culture)
    } | ConvertTo-Json

    [IO.File]::WriteAllText($tempPath, $json, $utf8)
    if (Test-Path -LiteralPath $heartbeatPath) {
        # Swap the file in one step so a reader never sees half a file.
        [IO.File]::Replace($tempPath, $heartbeatPath, [NullString]::Value)
    }
    else {
        [IO.File]::Move($tempPath, $heartbeatPath)
    }
}

try { $Host.UI.RawUI.WindowTitle = 'PATCH DRILL: harmless test app' } catch { Write-Verbose 'No window title.' }
Write-Host ''
Write-Host '  PATCH DRILL: harmless test app' -ForegroundColor Yellow
Write-Host "  Running version $loadedVersion"
Write-Host '  This is part of a planned drill. It is not a real alert.'
Write-Host '  Leave this window open. The drill tool closes it for you.'

$tick = 0
try {
    while (Test-Path -LiteralPath $markerPath) {
        if (Test-Path -LiteralPath $stopPath) {
            $signal = ''
            try { $signal = ([IO.File]::ReadAllText($stopPath)).Trim() } catch { $signal = '' }
            if ($signal -eq 'all' -or $signal -eq [string]$PID) { break }
        }
        if (($tick % 4) -eq 0) {
            # A reader can briefly hold the file open. The next beat tries again.
            try { Write-Heartbeat } catch { Write-Verbose $_.Exception.Message }
        }
        $tick++
        Start-Sleep -Milliseconds 500
    }
}
finally {
    foreach ($path in @($heartbeatPath, $tempPath)) {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
}
exit 0

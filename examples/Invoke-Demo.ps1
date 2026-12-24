<#
.SYNOPSIS
    Runs a full patch drill on this PC in under a minute, saves a report, then cleans up.
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 60)][int]$PauseSeconds = 3,
    [string]$ReportPath = (Join-Path ([IO.Path]::GetTempPath()) 'PatchDrill-demo-report.html')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Join-Path (Split-Path $PSScriptRoot -Parent) 'src') 'PatchDrill.psd1') -Force
$root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PatchDrill-Demo'
$collected = Join-Path ([IO.Path]::GetTempPath()) ('PatchDrill-results-' + [Guid]::NewGuid().ToString('N'))

function Show-Step {
    param([string]$Text)
    $s = Get-PatchDrillStatus -Root $root
    Write-Host ''
    Write-Host $Text -ForegroundColor Cyan
    Write-Host ("  Status: {0} | installed {1} | running {2}" -f $s.Status, $s.InstalledVersion, $s.RunningVersion)
    Write-Host "  $($s.Detail)"
    Start-Sleep -Seconds $PauseSeconds
}

Write-Host 'PATCH DRILL DEMO: nothing here is a real security alert.' -ForegroundColor Yellow
Remove-PatchDrill -Root $root
try {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchDrillApp -Root $root)
    [void](Start-PatchDrill -Root $root)
    Show-Step '1. The drill starts. This PC has the old version.'
    [void](Add-PatchDrillEvent -Name Noticed -Root $root)
    Start-Sleep -Seconds $PauseSeconds
    [void](Add-PatchDrillEvent -Name Approved -Root $root)
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    Show-Step '2. The fix is installed. Many tools would call this done.'
    [void](Restart-PatchDrillApp -Root $root)
    $result = Update-PatchDrill -Root $root
    Show-Step '3. The app restarted. Now the fix is active.'

    Write-Host ''
    Write-Host 'Timeline' -ForegroundColor Cyan
    $result.Timeline | Format-Table Stage, LocalTime, MinutesInStep, MinutesFromStart -AutoSize | Out-Host
    Write-Host "Total time until the fix was active: $($result.TotalMinutes) minutes"
    [void](Export-PatchDrillResult -Path $collected -Root $root)
    $report = New-PatchDrillReport -ResultsPath $collected -OutputPath $ReportPath -Force
    Write-Host "Report: $($report.Path)" -ForegroundColor Cyan
}
finally {
    if (Test-Path -LiteralPath $collected) { Remove-Item -LiteralPath $collected -Recurse -Force }
    Remove-PatchDrill -Root $root
    Write-Host 'Cleanup finished.'
}

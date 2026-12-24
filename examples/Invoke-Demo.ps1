<#
.SYNOPSIS
    Runs a full patch drill on this PC in under a minute, saves a report, then cleans up.
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 60)][int]$PauseSeconds = 3,
    [string]$ReportPath = (Join-Path ([IO.Path]::GetTempPath()) 'PatchFireDrill-demo-report.html')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Join-Path (Split-Path $PSScriptRoot -Parent) 'src') 'PatchFireDrill.psd1') -Force
$root = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PatchFireDrill-Demo'
$collected = Join-Path ([IO.Path]::GetTempPath()) ('PatchFireDrill-results-' + [Guid]::NewGuid().ToString('N'))

function Show-Step {
    param([string]$Text)
    $s = Get-PatchFireDrillStatus -Root $root
    Write-Host ''
    Write-Host $Text -ForegroundColor Cyan
    Write-Host ("  Status: {0} | installed {1} | running {2}" -f $s.Status, $s.InstalledVersion, $s.RunningVersion)
    Write-Host "  $($s.Detail)"
    Start-Sleep -Seconds $PauseSeconds
}

Write-Host 'PATCH DRILL DEMO: nothing here is a real security alert.' -ForegroundColor Yellow
Remove-PatchFireDrill -Root $root
try {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)
    [void](Start-PatchFireDrill -Root $root)
    Show-Step '1. The drill starts. This PC has the old version.'
    [void](Add-PatchFireDrillEvent -Name Noticed -Root $root)
    Start-Sleep -Seconds $PauseSeconds
    [void](Add-PatchFireDrillEvent -Name Approved -Root $root)
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    Show-Step '2. The fix is installed. Many tools would call this done.'
    [void](Restart-PatchFireDrillApp -Root $root)
    $result = Update-PatchFireDrill -Root $root
    Show-Step '3. The app restarted. Now the fix is active.'

    Write-Host ''
    Write-Host 'Timeline' -ForegroundColor Cyan
    $result.Timeline | Format-Table Stage, LocalTime, MinutesInStep, MinutesFromStart -AutoSize | Out-String | Write-Host
    Write-Host "Total time until the fix was active: $($result.TotalMinutes) minutes"
    [void](Export-PatchFireDrillResult -Path $collected -Root $root)
    $report = New-PatchFireDrillReport -ResultsPath $collected -OutputPath $ReportPath -Force
    Write-Host "Report: $($report.Path)" -ForegroundColor Cyan
}
finally {
    if (Test-Path -LiteralPath $collected) { Remove-Item -LiteralPath $collected -Recurse -Force }
    Remove-PatchFireDrill -Root $root
    Write-Host 'Cleanup finished.'
}

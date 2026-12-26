<#
.SYNOPSIS
    Times PatchFireDrill and compares it with the last baseline saved on this PC.
.DESCRIPTION
    Measures one status check, a restart until the fix is Active, and building a
    report from made-up results. The practice app runs without showing its window.

    "Slower" means the middle time is above the slowest run in the baseline.
    Baselines stay on this PC, because times from different PCs can't be compared.
.EXAMPLE
    .\tools\Measure-Drill.ps1 -SaveBaseline
.EXAMPLE
    .\tools\Measure-Drill.ps1
#>
[CmdletBinding()]
param(
    [ValidateRange(3, 50)][int]$Runs = 5,
    [ValidateRange(1, 5000)][int]$ReportSize = 500,
    [string]$BaselinePath,
    [switch]$SaveBaseline,
    [switch]$FailIfSlower
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path (Join-Path $project 'src') 'PatchFireDrill.psd1') -Force
# Keeps the practice app's window from popping up. Scripts called from here inherit this.
$PSDefaultParameterValues = @{ 'Start-PatchFireDrillApp:Hidden' = $true; 'Restart-PatchFireDrillApp:Hidden' = $true }
$culture = [Globalization.CultureInfo]::InvariantCulture

if (-not $BaselinePath) {
    $BaselinePath = Join-Path (Join-Path $project 'benchmarks') "baseline-ps$($PSVersionTable.PSVersion.Major).json"
}
$BaselinePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BaselinePath)

function Measure-Step {
    # The first run is a warm-up and is not counted.
    param([string]$Name, [scriptblock]$Code, [int]$Repeat = 1)
    $times = @(for ($run = 0; $run -le $Runs; $run++) {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 0; $i -lt $Repeat; $i++) { [void](& $Code) }
        $clock.Stop()
        if ($run -gt 0) { $clock.Elapsed.TotalMilliseconds / $Repeat }
    })
    $sorted = @($times | Sort-Object)
    $half   = [int][Math]::Floor($sorted.Count / 2)
    $middle = $sorted[$half]
    if ($sorted.Count % 2 -eq 0) { $middle = ($sorted[$half - 1] + $sorted[$half]) / 2 }
    [pscustomobject]@{
        Name     = $Name
        MedianMs = [Math]::Round($middle, 2)
        FastMs   = [Math]::Round($sorted[0], 2)
        SlowMs   = [Math]::Round($sorted[$sorted.Count - 1], 2)
    }
}

$work    = Join-Path ([IO.Path]::GetTempPath()) ('PatchFireDrill benchmark ' + [Guid]::NewGuid().ToString('N'))
$root    = Join-Path $work 'drill'
$results = Join-Path $work 'results'
$page    = Join-Path $work 'report.html'
$measured = @()
try {
    [void][IO.Directory]::CreateDirectory($results)
    $begin = [DateTime]::UtcNow.AddHours(-6)
    for ($n = 1; $n -le $ReportSize; $n++) {
        $json = [ordered]@{
            schemaVersion = 1; drillId = [Guid]::NewGuid().ToString(); title = 'Benchmark'
            computerName = "TEST-PC-$n"; fixedVersion = '1.0.1'; status = 'Active'; detail = ''
            checkedUtc = [DateTime]::UtcNow.ToString('o', $culture)
            events = @(
                [ordered]@{ name = 'Started';   utc = $begin.ToString('o', $culture) }
                [ordered]@{ name = 'Noticed';   utc = $begin.AddMinutes(30).ToString('o', $culture) }
                [ordered]@{ name = 'Approved';  utc = $begin.AddMinutes(90).ToString('o', $culture) }
                [ordered]@{ name = 'Installed'; utc = $begin.AddMinutes(120).ToString('o', $culture) }
                [ordered]@{ name = 'Active';    utc = $begin.AddMinutes(240).ToString('o', $culture) }
            )
        } | ConvertTo-Json -Depth 5
        [IO.File]::WriteAllText((Join-Path $results "TEST-PC-$n.json"), $json)
    }

    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)

    $measured += Measure-Step 'One status check' -Repeat 20 {
        if (-not (Get-PatchFireDrillStatus -Root $root).IsFixed) { throw 'The status check was not Active.' }
    }
    $measured += Measure-Step 'Restart until Active' {
        if (-not (Restart-PatchFireDrillApp -Root $root).IsFixed) { throw 'The restart did not end as Active.' }
    }
    $measured += Measure-Step "Report from $ReportSize results" {
        $report = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -Force
        if ($report.FixedCount -ne $ReportSize) { throw "The report counted $($report.FixedCount) of $ReportSize PCs as fixed." }
    }
}
finally {
    try { Remove-PatchFireDrill -Root $root -WarningAction SilentlyContinue } catch { Write-Warning $_.Exception.Message }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

$old = @{}
if (Test-Path -LiteralPath $BaselinePath) {
    $saved = [IO.File]::ReadAllText($BaselinePath) | ConvertFrom-Json
    foreach ($item in @($saved.measurements)) { $old[[string]$item.Name] = $item }
}

$slower = 0
$table = foreach ($now in $measured) {
    $before = $null; $change = $null; $verdict = 'No baseline'
    if ($old.ContainsKey($now.Name)) {
        $was    = $old[$now.Name]
        $before = [double]$was.MedianMs
        if ($before -gt 0) { $change = [Math]::Round(($now.MedianMs - $before) / $before * 100, 1) }
        $verdict = 'OK'
        if ($now.MedianMs -gt [double]$was.SlowMs) { $verdict = 'Slower'; $slower++ }
    }
    [pscustomobject]@{
        Measurement = $now.Name; 'Middle ms' = $now.MedianMs; 'Fastest ms' = $now.FastMs; 'Slowest ms' = $now.SlowMs
        'Baseline ms' = $before; 'Change %' = $change; Result = $verdict
    }
}
Write-Host "PowerShell $($PSVersionTable.PSVersion), $Runs runs of each"
Write-Host ($table | Format-Table -AutoSize | Out-String -Width 160)

if ($SaveBaseline) {
    [void][IO.Directory]::CreateDirectory((Split-Path $BaselinePath -Parent))
    $record = [ordered]@{
        schemaVersion = 1; savedUtc = [DateTime]::UtcNow.ToString('o', $culture)
        powerShell = $PSVersionTable.PSVersion.ToString(); measurements = $measured
    } | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($BaselinePath, $record)
    Write-Host "Baseline saved to $BaselinePath"
}
elseif ($old.Count -eq 0) { Write-Host 'No baseline yet. Add -SaveBaseline to save these times.' }

if ($FailIfSlower -and $slower -gt 0) { exit 1 }
exit 0

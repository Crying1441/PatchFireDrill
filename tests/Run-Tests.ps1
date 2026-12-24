<#
.SYNOPSIS
    Runs every PatchDrill test. Needs nothing beyond Windows PowerShell 5.1.
.DESCRIPTION
    Uses temporary folders and cleans them up. Test app windows open and close
    during the run. Exits with code 1 if any test fails.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$project  = Split-Path $PSScriptRoot -Parent
$manifest = Join-Path (Join-Path $project 'src') 'PatchDrill.psd1'
Import-Module $manifest -Force
$script:Passed = 0
$script:Failed = 0
$culture = [Globalization.CultureInfo]::InvariantCulture

function Assert-Equal {
    param($Actual, $Expected, [string]$What = 'Value')
    if ($Actual -ne $Expected) { throw "$What was '$Actual', expected '$Expected'." }
}
function Assert-Throws {
    param([scriptblock]$Code, [string]$Like)
    $message = $null
    try { [void](& $Code) } catch { $message = $_.Exception.Message }
    if ($null -eq $message) { throw "Expected an error like '$Like', but nothing failed." }
    if ($message -notlike $Like) { throw "Expected an error like '$Like', got '$message'." }
}
function Assert-Status {
    param([string]$Expected)
    $s = Get-PatchDrillStatus -Root $root
    if ($s.Status -ne $Expected) { throw "Status was '$($s.Status)' ($($s.Detail)), expected '$Expected'." }
    Assert-Equal $s.IsFixed ($Expected -eq 'Active') 'IsFixed'
}
function Write-Text { param([string]$Path, [string]$Text) [IO.File]::WriteAllText($Path, $Text) }
function Read-Beat {
    # Retries because the test app may be replacing the file.
    for ($i = 1; $i -le 20; $i++) {
        try { return ([IO.File]::ReadAllText($heartbeat) | ConvertFrom-Json) }
        catch { if ($i -eq 20) { throw }; Start-Sleep -Milliseconds 100 }
    }
}
function Write-Beat {
    param([int]$Id, [DateTime]$Start, [DateTime]$Beat, [string]$Version = '1.0.1')
    Write-Text $heartbeat ([ordered]@{
        schemaVersion = 1; processId = $Id; processStartUtc = $Start.ToString('o', $culture)
        version = $Version; heartbeatUtc = $Beat.ToString('o', $culture)
    } | ConvertTo-Json)
}
function Test-Case {
    param([string]$Name, [scriptblock]$Code)
    # The space in the folder name checks that paths are quoted correctly.
    $root = Join-Path ([IO.Path]::GetTempPath()) ('PatchDrill test ' + [Guid]::NewGuid().ToString('N'))
    $versionFile = Join-Path (Join-Path $root 'app') 'version.json'
    $heartbeat   = Join-Path (Join-Path $root 'state') 'heartbeat.json'
    $drillFile   = Join-Path (Join-Path $root 'drill') 'drill.json'
    try {
        & $Code
        $script:Passed++
        Write-Host "PASS  $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        Write-Host "FAIL  $Name" -ForegroundColor Red
        Write-Host "      $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
    }
    finally {
        try { Remove-PatchDrill -Root $root -WarningAction SilentlyContinue } catch { Write-Verbose 'Test folder was not a drill folder.' }
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
function Start-TestDrill {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchDrillApp -Root $root)
    [void](Start-PatchDrill -Root $root)
}

Write-Host "PowerShell $($PSVersionTable.PSVersion) on $([Environment]::OSVersion.VersionString)"

# Phase 1: the test app and checker

Test-Case 'Core idea: Vulnerable, then InstalledNotActive, then Active' {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchDrillApp -Root $root)
    Assert-Status 'Vulnerable'
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    Assert-Status 'InstalledNotActive'
    Start-Sleep -Seconds 5
    Assert-Status 'InstalledNotActive'
    $s = Get-PatchDrillStatus -Root $root
    Assert-Equal $s.InstalledVersion '1.0.1' 'InstalledVersion'
    Assert-Equal $s.RunningVersion '1.0.0' 'RunningVersion'
    [void](Restart-PatchDrillApp -Root $root)
    Assert-Status 'Active'
}
Test-Case 'A closed app is NotRunning, not fixed' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    Assert-Status 'NotRunning'
    [void](Start-PatchDrillApp -Root $root)
    Assert-Status 'Active'
    Stop-PatchDrillApp -Root $root
    Assert-Status 'NotRunning'
}
Test-Case 'An app killed without warning is NotRunning' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    [void](Start-PatchDrillApp -Root $root)
    $id = [int](Read-Beat).processId
    $p = Get-Process -Id $id
    $p.Kill(); [void]$p.WaitForExit(5000)
    Assert-Status 'NotRunning'
}
Test-Case 'Starting twice keeps one app' {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchDrillApp -Root $root)
    $first = (Read-Beat).processId
    [void](Start-PatchDrillApp -Root $root)
    $second = (Read-Beat).processId
    Assert-Equal $second $first 'Process number'
}
Test-Case 'No install is Unknown' { Assert-Status 'Unknown' }
Test-Case 'A damaged version file is Unknown' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    foreach ($bad in @('', '{ broken', '{}', '{"version":"abc","installedUtc":"x"}')) {
        Write-Text $versionFile $bad
        Assert-Status 'Unknown'
    }
}
Test-Case 'A damaged heartbeat is Unknown' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    foreach ($bad in @('', '{ broken', '{}')) {
        Write-Text $heartbeat $bad
        Assert-Status 'Unknown'
    }
}
Test-Case 'A half-finished install is Unknown, and reinstalling repairs it' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    Write-Text (Join-Path (Join-Path $root 'app') 'install.pending') '1.0.1'
    Assert-Status 'Unknown'
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    Assert-Status 'NotRunning'
}
Test-Case 'A reused process number is not mistaken for the app' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    $now = [DateTime]::UtcNow
    Write-Beat -Id $PID -Start $now.AddDays(-9) -Beat $now
    Assert-Status 'NotRunning'
}
Test-Case 'An old or future heartbeat is Unknown' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    $start = (Get-Process -Id $PID).StartTime.ToUniversalTime()
    foreach ($minutes in @(-5, 5)) {
        Write-Beat -Id $PID -Start $start -Beat ([DateTime]::UtcNow.AddMinutes($minutes))
        Assert-Status 'Unknown'
    }
}
Test-Case 'Closing the app never ends another program' {
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    $me = Get-Process -Id $PID
    Write-Beat -Id $PID -Start $me.StartTime.ToUniversalTime() -Beat ([DateTime]::UtcNow)
    Stop-PatchDrillApp -Root $root   # If this were wrong, the test run itself would end here.
    Assert-Status 'NotRunning'
}
Test-Case 'Folders PatchDrill did not create are left alone' {
    [void](New-Item -ItemType Directory -Path $root)
    $file = Join-Path $root 'keep.txt'
    Write-Text $file 'mine'
    Assert-Throws { Install-PatchDrillApp -Version 1.0.0 -Root $root } '*not created by PatchDrill*'
    Assert-Throws { Remove-PatchDrill -Root $root } '*not created by PatchDrill*'
    Assert-Equal ([IO.File]::ReadAllText($file)) 'mine' 'File'
}
Test-Case 'A whole drive is refused' {
    Assert-Throws { Install-PatchDrillApp -Version 1.0.0 -Root ([IO.Path]::GetPathRoot($root)) } '*whole drive*'
}
Test-Case 'Cleanup closes the app, leaves nothing and can run twice' {
    Start-TestDrill
    $id = [int](Read-Beat).processId
    Remove-PatchDrill -Root $root
    Assert-Equal (Test-Path -LiteralPath $root) $false 'Folder still there'
    Assert-Equal ($null -eq (Get-Process -Id $id -ErrorAction SilentlyContinue)) $true 'App closed'
    Remove-PatchDrill -Root $root
}
Test-Case 'Cleanup keeps files it does not know' {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    $file = Join-Path $root 'notes.txt'
    Write-Text $file 'mine'
    Remove-PatchDrill -Root $root -WarningAction SilentlyContinue
    Assert-Equal (Test-Path -LiteralPath $file) $true 'File kept'
}

# Phase 2: the drill clock

Test-Case 'A drill needs the old version installed and running' {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    Assert-Throws { Start-PatchDrill -Root $root } '*must begin with version 1.0.0*'
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    [void](Start-PatchDrillApp -Root $root)
    Assert-Throws { Start-PatchDrill -Root $root } '*must begin with version 1.0.0*'
}
Test-Case 'A full drill records all five stages in order' {
    Start-TestDrill
    [void](Add-PatchDrillEvent -Name Noticed -Root $root)
    [void](Add-PatchDrillEvent -Name Approved -Root $root)
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    $middle = Update-PatchDrill -Root $root
    Assert-Equal $middle.IsComplete $false 'Complete before restart'
    Assert-Equal ($null -eq $middle.TotalMinutes) $true 'Total blank before restart'
    [void](Restart-PatchDrillApp -Root $root)
    $end = Update-PatchDrill -Root $root
    Assert-Equal $end.IsComplete $true 'Complete'
    Assert-Equal ((@($end.Timeline) | ForEach-Object { $_.Stage }) -join ',') 'Started,Noticed,Approved,Installed,Active' 'Stages'
    Assert-Equal @($end.Warnings).Count 0 'Warnings'
}
Test-Case 'Checking late does not change the measured times' {
    Start-TestDrill
    [void](Install-PatchDrillApp -Version 1.0.1 -Root $root)
    [void](Restart-PatchDrillApp -Root $root)
    $real = [string](Read-Beat | ForEach-Object {
        if ($_.processStartUtc -is [DateTime]) { $_.processStartUtc.ToString('o', $culture) } else { $_.processStartUtc } })
    Start-Sleep -Seconds 3
    $first = Update-PatchDrill -Root $root
    Assert-Equal @($first.Timeline)[-1].Utc $real 'Active time'
    [void](Restart-PatchDrillApp -Root $root)
    $second = Update-PatchDrill -Root $root
    Assert-Equal @($second.Timeline)[-1].Utc $real 'Active time after another restart'
}
Test-Case 'Totals match a hand calculation' {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    Write-Text $drillFile '{"schemaVersion":1,"drillId":"11111111-1111-1111-1111-111111111111","title":"t","computerName":"PC","fixedVersion":"1.0.1","events":[{"name":"Started","utc":"2026-01-05T14:00:00.0000000Z"},{"name":"Noticed","utc":"2026-01-05T14:45:00.0000000Z"},{"name":"Approved","utc":"2026-01-05T16:00:00.0000000Z"},{"name":"Installed","utc":"2026-01-05T20:30:00.0000000Z"},{"name":"Active","utc":"2026-01-06T14:30:00.0000000Z"}]}'
    $d = Get-PatchDrill -Root $root
    Assert-Equal ((@($d.Timeline) | ForEach-Object { $_.MinutesInStep }) -join ',') '0,45,75,270,1080' 'Steps'
    Assert-Equal $d.TotalMinutes 1470 'Total'
}
Test-Case 'Times that run backwards are flagged, not hidden' {
    [void](Install-PatchDrillApp -Version 1.0.0 -Root $root)
    Write-Text $drillFile '{"schemaVersion":1,"drillId":"11111111-1111-1111-1111-111111111111","title":"t","computerName":"PC","fixedVersion":"1.0.1","events":[{"name":"Started","utc":"2026-01-05T14:00:00.0000000Z"},{"name":"Active","utc":"2026-01-05T13:00:00.0000000Z"}]}'
    $d = Get-PatchDrill -Root $root
    Assert-Equal $d.IsComplete $false 'Complete'
    Assert-Equal @($d.Warnings).Count 1 'Warnings'
}
Test-Case 'Bad event times and repeats are refused' {
    Start-TestDrill
    Assert-Throws { Add-PatchDrillEvent -Name Noticed -At (Get-Date).AddHours(1) -Root $root } '*in the future*'
    Assert-Throws { Add-PatchDrillEvent -Name Noticed -At (Get-Date).AddHours(-1) -Root $root } '*out of order*'
    [void](Add-PatchDrillEvent -Name Approved -Root $root)
    Start-Sleep -Milliseconds 50
    Assert-Throws { Add-PatchDrillEvent -Name Noticed -Root $root } '*out of order*'
    Assert-Throws { Add-PatchDrillEvent -Name Approved -Root $root } '*already logged*'
}
Test-Case 'A second drill cannot overwrite the first' {
    Start-TestDrill
    Assert-Throws { Start-PatchDrill -Root $root } '*already exists*'
}
Test-Case 'The advisory is clearly marked as a drill' {
    Start-TestDrill
    $lines = @([IO.File]::ReadAllLines((Get-PatchDrill -Root $root).AdvisoryPath))
    Assert-Equal ($lines[0] -like '*DRILL - THIS IS NOT A REAL SECURITY ALERT*') $true 'First line'
    Assert-Equal ($lines[-1] -like '*DRILL - THIS IS NOT A REAL SECURITY ALERT*') $true 'Last line'
}
Test-Case 'A damaged drill record gives a clear error' {
    Start-TestDrill
    foreach ($bad in @('', '{ broken', '{}', '{"schemaVersion":1,"events":[]}')) {
        Write-Text $drillFile $bad
        Assert-Throws { Get-PatchDrill -Root $root } '*damaged*'
    }
}
Test-Case 'The drill survives closing PowerShell' {
    Start-TestDrill
    $shell = (Get-Process -Id $PID).Path
    $code  = "Import-Module '{0}'; (Get-PatchDrill -Root '{1}').DrillId" -f $manifest.Replace("'", "''"), $root.Replace("'", "''")
    $other = & $shell -NoProfile -Command $code
    Assert-Equal ([string]$other).Trim() (Get-PatchDrill -Root $root).DrillId 'Drill ID'
}

# Project rules

Test-Case 'Scripts are plain ASCII and make no network calls' {
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $project 'src') -File)) {
        $text = [IO.File]::ReadAllText($file.FullName)
        if ($text -match '[^\x00-\x7F]') { throw "$($file.Name) has non-ASCII text, which PowerShell 5.1 can misread." }
        if ($text -match 'Invoke-WebRequest|Invoke-RestMethod|Net\.WebClient|HttpClient|Invoke-Expression|DownloadString') {
            throw "$($file.Name) uses a command this project does not allow."
        }
    }
}

Write-Host ''
Write-Host "$script:Passed passed, $script:Failed failed"
if ($script:Failed -gt 0) { exit 1 }
exit 0

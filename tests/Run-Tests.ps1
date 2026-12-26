<#
.SYNOPSIS
    Runs every PatchFireDrill test. Needs nothing beyond Windows PowerShell 5.1.
.DESCRIPTION
    Uses temporary folders and cleans them up. The test app runs without
    showing its window. Exits with code 1 if any test fails.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$project  = Split-Path $PSScriptRoot -Parent
$manifest = Join-Path (Join-Path $project 'src') 'PatchFireDrill.psd1'
Import-Module $manifest -Force
# Keeps the practice app's window from popping up. Scripts called from here inherit this.
$PSDefaultParameterValues = @{ 'Start-PatchFireDrillApp:Hidden' = $true; 'Restart-PatchFireDrillApp:Hidden' = $true }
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
    $s = Get-PatchFireDrillStatus -Root $root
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
    $root = Join-Path ([IO.Path]::GetTempPath()) ('PatchFireDrill test ' + [Guid]::NewGuid().ToString('N'))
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
        try { Remove-PatchFireDrill -Root $root -WarningAction SilentlyContinue } catch { Write-Verbose 'Test folder was not a drill folder.' }
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
function Start-TestDrill {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)
    [void](Start-PatchFireDrill -Root $root)
}

Write-Host "PowerShell $($PSVersionTable.PSVersion) on $([Environment]::OSVersion.VersionString)"

# Phase 1: the test app and checker

Test-Case 'Core idea: Vulnerable, then InstalledNotActive, then Active' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)
    Assert-Status 'Vulnerable'
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    Assert-Status 'InstalledNotActive'
    Start-Sleep -Seconds 5
    Assert-Status 'InstalledNotActive'
    $s = Get-PatchFireDrillStatus -Root $root
    Assert-Equal $s.InstalledVersion '1.0.1' 'InstalledVersion'
    Assert-Equal $s.RunningVersion '1.0.0' 'RunningVersion'
    [void](Restart-PatchFireDrillApp -Root $root)
    Assert-Status 'Active'
}
Test-Case 'A closed app is NotRunning, not fixed' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    Assert-Status 'NotRunning'
    [void](Start-PatchFireDrillApp -Root $root)
    Assert-Status 'Active'
    Stop-PatchFireDrillApp -Root $root
    Assert-Status 'NotRunning'
}
Test-Case 'An app killed without warning is NotRunning' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)
    $id = [int](Read-Beat).processId
    $p = Get-Process -Id $id
    [void]$p.Handle   # Holding this keeps the ended program listed, which once fooled the checker.
    $p.Kill(); [void]$p.WaitForExit(5000)
    for ($i = 0; $i -lt 10; $i++) { Assert-Status 'NotRunning' }
    $p.Dispose()
}
Test-Case 'Starting twice keeps one app' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)
    $first = (Read-Beat).processId
    [void](Start-PatchFireDrillApp -Root $root)
    $second = (Read-Beat).processId
    Assert-Equal $second $first 'Process number'
}
Test-Case 'The app can run without showing its window' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    Assert-Equal (Start-PatchFireDrillApp -Hidden -Root $root).RunningVersion '1.0.0' 'RunningVersion'
    Assert-Equal (Get-Process -Id ([int](Read-Beat).processId)).MainWindowHandle ([IntPtr]::Zero) 'Window after start'
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    Assert-Equal (Restart-PatchFireDrillApp -Hidden -Root $root).Status 'Active' 'Status'
    Assert-Equal (Get-Process -Id ([int](Read-Beat).processId)).MainWindowHandle ([IntPtr]::Zero) 'Window after restart'
}
Test-Case 'No install is Unknown' { Assert-Status 'Unknown' }
Test-Case 'A damaged version file is Unknown' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    foreach ($bad in @('', '{ broken', '{}', '{"version":"abc","installedUtc":"x"}')) {
        Write-Text $versionFile $bad
        Assert-Status 'Unknown'
    }
}
Test-Case 'A damaged heartbeat is Unknown' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    foreach ($bad in @('', '{ broken', '{}')) {
        Write-Text $heartbeat $bad
        Assert-Status 'Unknown'
    }
}
Test-Case 'A half-finished install is Unknown, and reinstalling repairs it' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    Write-Text (Join-Path (Join-Path $root 'app') 'install.pending') '1.0.1'
    Assert-Status 'Unknown'
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    Assert-Status 'NotRunning'
}
Test-Case 'A reused process number is not mistaken for the app' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    $now = [DateTime]::UtcNow
    Write-Beat -Id $PID -Start $now.AddDays(-9) -Beat $now
    Assert-Status 'NotRunning'
}
Test-Case 'An old or future heartbeat is Unknown' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    $start = (Get-Process -Id $PID).StartTime.ToUniversalTime()
    foreach ($minutes in @(-5, 5)) {
        Write-Beat -Id $PID -Start $start -Beat ([DateTime]::UtcNow.AddMinutes($minutes))
        Assert-Status 'Unknown'
    }
}
Test-Case 'Closing the app never ends another program' {
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    $me = Get-Process -Id $PID
    Write-Beat -Id $PID -Start $me.StartTime.ToUniversalTime() -Beat ([DateTime]::UtcNow)
    Stop-PatchFireDrillApp -Root $root   # If this were wrong, the test run itself would end here.
    Assert-Status 'NotRunning'
}
Test-Case 'Folders PatchFireDrill did not create are left alone' {
    [void](New-Item -ItemType Directory -Path $root)
    $file = Join-Path $root 'keep.txt'
    Write-Text $file 'mine'
    Assert-Throws { Install-PatchFireDrillApp -Version 1.0.0 -Root $root } '*not created by PatchFireDrill*'
    Assert-Throws { Remove-PatchFireDrill -Root $root } '*not created by PatchFireDrill*'
    Assert-Equal ([IO.File]::ReadAllText($file)) 'mine' 'File'
}
Test-Case 'A whole drive is refused' {
    Assert-Throws { Install-PatchFireDrillApp -Version 1.0.0 -Root ([IO.Path]::GetPathRoot($root)) } '*whole drive*'
}
Test-Case 'Cleanup closes the app, leaves nothing and can run twice' {
    Start-TestDrill
    $id = [int](Read-Beat).processId
    Remove-PatchFireDrill -Root $root
    Assert-Equal (Test-Path -LiteralPath $root) $false 'Folder still there'
    Assert-Equal ($null -eq (Get-Process -Id $id -ErrorAction SilentlyContinue)) $true 'App closed'
    Remove-PatchFireDrill -Root $root
}
Test-Case 'Cleanup keeps files it does not know' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    $file = Join-Path $root 'notes.txt'
    Write-Text $file 'mine'
    Remove-PatchFireDrill -Root $root -WarningAction SilentlyContinue
    Assert-Equal (Test-Path -LiteralPath $file) $true 'File kept'
}

# Phase 2: the drill clock

Test-Case 'A drill needs the old version installed and running' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    Assert-Throws { Start-PatchFireDrill -Root $root } '*must begin with version 1.0.0*'
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)
    Assert-Throws { Start-PatchFireDrill -Root $root } '*must begin with version 1.0.0*'
}
Test-Case 'A full drill records all five stages in order' {
    Start-TestDrill
    [void](Add-PatchFireDrillEvent -Name Noticed -Root $root)
    [void](Add-PatchFireDrillEvent -Name Approved -Root $root)
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    $middle = Update-PatchFireDrill -Root $root
    Assert-Equal $middle.IsComplete $false 'Complete before restart'
    Assert-Equal ($null -eq $middle.TotalMinutes) $true 'Total blank before restart'
    [void](Restart-PatchFireDrillApp -Root $root)
    $end = Update-PatchFireDrill -Root $root
    Assert-Equal $end.IsComplete $true 'Complete'
    Assert-Equal ((@($end.Timeline) | ForEach-Object { $_.Stage }) -join ',') 'Started,Noticed,Approved,Installed,Active' 'Stages'
    Assert-Equal @($end.Warnings).Count 0 'Warnings'
}
Test-Case 'Checking late does not change the measured times' {
    Start-TestDrill
    [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $root)
    [void](Restart-PatchFireDrillApp -Root $root)
    $real = [string](Read-Beat | ForEach-Object {
        if ($_.processStartUtc -is [DateTime]) { $_.processStartUtc.ToString('o', $culture) } else { $_.processStartUtc } })
    Start-Sleep -Seconds 3
    $first = Update-PatchFireDrill -Root $root
    Assert-Equal @($first.Timeline)[-1].Utc $real 'Active time'
    [void](Restart-PatchFireDrillApp -Root $root)
    $second = Update-PatchFireDrill -Root $root
    Assert-Equal @($second.Timeline)[-1].Utc $real 'Active time after another restart'
}
Test-Case 'Totals match a hand calculation' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    Write-Text $drillFile '{"schemaVersion":1,"drillId":"11111111-1111-1111-1111-111111111111","title":"t","computerName":"PC","fixedVersion":"1.0.1","events":[{"name":"Started","utc":"2026-01-05T14:00:00.0000000Z"},{"name":"Noticed","utc":"2026-01-05T14:45:00.0000000Z"},{"name":"Approved","utc":"2026-01-05T16:00:00.0000000Z"},{"name":"Installed","utc":"2026-01-05T20:30:00.0000000Z"},{"name":"Active","utc":"2026-01-06T14:30:00.0000000Z"}]}'
    $d = Get-PatchFireDrill -Root $root
    Assert-Equal ((@($d.Timeline) | ForEach-Object { $_.MinutesInStep }) -join ',') '0,45,75,270,1080' 'Steps'
    Assert-Equal $d.TotalMinutes 1470 'Total'
    Assert-Equal "$(@($d.Timeline)[1])" 'Noticed at 45 min' 'Printed step'
}
Test-Case 'Times that run backwards are flagged, not hidden' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    Write-Text $drillFile '{"schemaVersion":1,"drillId":"11111111-1111-1111-1111-111111111111","title":"t","computerName":"PC","fixedVersion":"1.0.1","events":[{"name":"Started","utc":"2026-01-05T14:00:00.0000000Z"},{"name":"Active","utc":"2026-01-05T13:00:00.0000000Z"}]}'
    $d = Get-PatchFireDrill -Root $root
    Assert-Equal $d.IsComplete $false 'Complete'
    Assert-Equal @($d.Warnings).Count 1 'Warnings'
}
Test-Case 'Bad event times and repeats are refused' {
    Start-TestDrill
    Assert-Throws { Add-PatchFireDrillEvent -Name Noticed -At (Get-Date).AddHours(1) -Root $root } '*in the future*'
    Assert-Throws { Add-PatchFireDrillEvent -Name Noticed -At (Get-Date).AddHours(-1) -Root $root } '*out of order*'
    [void](Add-PatchFireDrillEvent -Name Approved -Root $root)
    Start-Sleep -Milliseconds 50
    Assert-Throws { Add-PatchFireDrillEvent -Name Noticed -Root $root } '*out of order*'
    Assert-Throws { Add-PatchFireDrillEvent -Name Approved -Root $root } '*already logged*'
}
Test-Case 'A second drill cannot overwrite the first' {
    Start-TestDrill
    Assert-Throws { Start-PatchFireDrill -Root $root } '*already exists*'
}
Test-Case 'A shared start in the future is refused and starts nothing' {
    [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $root)
    [void](Start-PatchFireDrillApp -Root $root)
    Assert-Throws { Start-PatchFireDrill -At ([DateTime]::UtcNow.AddMinutes(10)) -Root $root } '*in the future*'
    Assert-Equal (Test-Path -LiteralPath $drillFile) $false 'Drill record'
    [void](Start-PatchFireDrill -Root $root)
}
Test-Case 'The advisory is clearly marked as a drill' {
    Start-TestDrill
    $lines = @([IO.File]::ReadAllLines((Get-PatchFireDrill -Root $root).AdvisoryPath))
    Assert-Equal ($lines[0] -like '*DRILL - THIS IS NOT A REAL SECURITY ALERT*') $true 'First line'
    Assert-Equal ($lines[-1] -like '*DRILL - THIS IS NOT A REAL SECURITY ALERT*') $true 'Last line'
}
Test-Case 'A damaged drill record gives a clear error' {
    Start-TestDrill
    foreach ($bad in @('', '{ broken', '{}', '{"schemaVersion":1,"events":[]}')) {
        Write-Text $drillFile $bad
        Assert-Throws { Get-PatchFireDrill -Root $root } '*damaged*'
    }
}
Test-Case 'The drill survives closing PowerShell' {
    Start-TestDrill
    $shell = (Get-Process -Id $PID).Path
    $code  = "Import-Module '{0}'; (Get-PatchFireDrill -Root '{1}').DrillId" -f $manifest.Replace("'", "''"), $root.Replace("'", "''")
    $other = & $shell -NoProfile -Command $code
    Assert-Equal ([string]$other).Trim() (Get-PatchFireDrill -Root $root).DrillId 'Drill ID'
}

# Phase 3: results and the report

function Write-Result {
    # Minutes after the start for each stage; -1 leaves a stage out.
    param([string]$Pc, [double[]]$At, [string]$Status = 'Active', [double]$AgeHours = 0, [string]$File = $Pc, [string]$Title = 'Test',
        [DateTime]$Begin = [DateTime]::UtcNow.AddDays(-3))
    $stages = @('Noticed', 'Approved', 'Installed', 'Active')
    $list   = @([ordered]@{ name = 'Started'; utc = $begin.ToString('o', $culture) })
    for ($i = 0; $i -lt $At.Count; $i++) {
        if ($At[$i] -ge 0) { $list += [ordered]@{ name = $stages[$i]; utc = $begin.AddMinutes($At[$i]).ToString('o', $culture) } }
    }
    [void][IO.Directory]::CreateDirectory($results)
    Write-Text (Join-Path $results "$File.json") ([ordered]@{
        schemaVersion = 1; drillId = [Guid]::NewGuid().ToString(); title = $Title; computerName = $Pc; fixedVersion = '1.0.1'
        status = $Status; detail = ''; checkedUtc = [DateTime]::UtcNow.AddHours(-$AgeHours).ToString('o', $culture); events = $list
    } | ConvertTo-Json -Depth 5)
}
function Test-Report {
    param([string]$Name, [scriptblock]$Body)
    Test-Case $Name {
        $results = Join-Path $root 'results'
        $page    = Join-Path $root 'report.html'
        [void][IO.Directory]::CreateDirectory($results)
        & $Body
    }
}

Test-Report 'A real drill exports a result and builds a report' {
    $drillRoot = Join-Path $root 'drill app'
    try {
        [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $drillRoot)
        [void](Start-PatchFireDrillApp -Root $drillRoot)
        [void](Start-PatchFireDrill -Root $drillRoot)
        [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $drillRoot)
        [void](Export-PatchFireDrillResult -Path $results -Root $drillRoot)
        $before = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page
        Assert-Equal $before.FixedCount 0 'Fixed before restart'
        [void](Restart-PatchFireDrillApp -Root $drillRoot)
        [void](Export-PatchFireDrillResult -Path $results -Root $drillRoot)
        $after = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -Force
        Assert-Equal $after.AllFixed $true 'All fixed after restart'
        Assert-Equal $after.LongestMinutes (Get-PatchFireDrill -Root $drillRoot).TotalMinutes 'Total'
    }
    finally { Remove-PatchFireDrill -Root $drillRoot }
}
Test-Report 'PCs given one start time measure from the same moment' {
    $moment = [DateTime]::UtcNow.AddMinutes(-10)
    $moment = $moment.AddTicks(-($moment.Ticks % [TimeSpan]::TicksPerSecond))
    # The same moment, written the way PCs in two time zones might be given it.
    $given = [ordered]@{
        'PC-1' = $moment.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", $culture)
        'PC-2' = $moment.AddMinutes(330).ToString("yyyy-MM-dd'T'HH:mm:ss'+05:30'", $culture)
    }
    foreach ($pc in $given.Keys) {
        $drillRoot = Join-Path $root $pc
        try {
            [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $drillRoot)
            [void](Start-PatchFireDrillApp -Root $drillRoot)
            $d = Start-PatchFireDrill -At $given[$pc] -Root $drillRoot
            Assert-Equal @($d.Timeline)[0].Utc $moment.ToString('o', $culture) "$pc start"
            $issued = 'Issued:    ' + $moment.ToString('yyyy-MM-dd HH:mm:ss', $culture) + ' UTC'
            Assert-Equal ([IO.File]::ReadAllText($d.AdvisoryPath).Contains($issued)) $true "$pc advisory time"
            # Someone noticed after the shared start, but before this PC joined.
            $d = Add-PatchFireDrillEvent -Name Noticed -At $moment.AddMinutes(4) -Root $drillRoot
            Assert-Equal @($d.Timeline)[1].MinutesFromStart 4 "$pc noticed"
            $file = Export-PatchFireDrillResult -Path (Join-Path $root 'export') -Root $drillRoot
            $data = [IO.File]::ReadAllText($file.FullName) -replace '("computerName":\s*)"[^"]*"', ('$1"' + $pc + '"')
            Write-Text (Join-Path $results "$pc.json") $data
        }
        finally { Remove-PatchFireDrill -Root $drillRoot }
    }
    $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page
    Assert-Equal $r.PcCount 2 'PCs'
    Assert-Equal $r.SharedStartUtc $moment.ToString('o', $culture) 'Shared start'
}
Test-Report 'The report says whether PCs shared a start time' {
    $begin = [DateTime]::SpecifyKind([DateTime]'2026-01-05T14:00:00', [DateTimeKind]::Utc)
    Write-Result 'PC-1' @(1, 2, 3, 4) -Begin $begin
    Write-Result 'PC-2' @(1, 2, 3, 9) -Begin $begin
    $same = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -ExpectedComputer 'GONE'
    Assert-Equal $same.SharedStartUtc $begin.ToString('o', $culture) 'Shared start'
    $text = [IO.File]::ReadAllText($page)
    Assert-Equal $text.Contains('All times are measured from the same start: 2026-01-05 14:00:00 UTC.') $true 'Shared start shown'
    Assert-Equal $text.Contains('different times') $false 'Warning shown for a shared start'

    Write-Result 'PC-3' @(1, 2, 3, 4) -Begin $begin.AddMinutes(25)
    $mixed = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -Force
    Assert-Equal ($null -eq $mixed.SharedStartUtc) $true 'Shared start blank when mixed'
    Assert-Equal $mixed.FixedCount 3 'Fixed'
    $text = [IO.File]::ReadAllText($page)
    Assert-Equal $text.Contains('These PCs started at different times, up to 25 min apart') $true 'Different starts shown'
    Assert-Equal $text.Contains('measured from the same start') $false 'Shared start claimed when mixed'
}
Test-Report 'Report totals match a hand calculation' {
    Write-Result 'PC-1' @(30, 90, 240, 300)
    Write-Result 'PC-2' @(60, 120, 180, 1500)
    $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page
    Assert-Equal $r.AllFixed $true 'AllFixed'
    Assert-Equal $r.LongestMinutes 1500 'Longest'
    Assert-Equal $r.SlowestStep 'Restarting' 'Slowest step'
    $text = [IO.File]::ReadAllText($page)
    # Averages: 45, 60, (150+60)/2 = 105 and (60+1320)/2 = 690 minutes.
    foreach ($part in @('45 min', '1 h<', '1 h 45 min', '11 h 30 min', 'after 1 d 1 h<')) {
        if (-not $text.Contains($part)) { throw "The report is missing '$part'." }
    }
}
Test-Report 'Only Active PCs count as fixed' {
    Write-Result 'PC-1' @(1, 2, 3, 4)
    Write-Result 'PC-2' @(1, 2, 3, 4) -Status 'NotRunning'
    Write-Result 'PC-3' @(1, 2, 3) -Status 'InstalledNotActive'
    Write-Result 'PC-4' @(1) -Status 'Vulnerable'
    Write-Result 'PC-5' @(1, 2, 3) -Status 'Active'    # Says Active, but has no Active time.
    $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page
    Assert-Equal $r.PcCount 5 'PCs'
    Assert-Equal $r.FixedCount 1 'Fixed'
    Assert-Equal $r.AllFixed $false 'AllFixed'
}
Test-Report 'Missing, old, future, repeated and damaged results are never fixed' {
    Write-Result 'OLD' @(1, 2, 3, 4) -AgeHours 25
    Write-Result 'FUTURE' @(1, 2, 3, 4) -AgeHours -2
    Write-Result 'TWICE' @(1, 2, 3, 4)
    Write-Result 'TWICE' @(1, 2, 3, 4) -File 'TWICE-copy'
    Write-Text (Join-Path $results 'BROKEN.json') '{ broken'
    Write-Text (Join-Path $results 'EMPTY.json') ''
    $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -ExpectedComputer 'OLD', 'GONE'
    Assert-Equal $r.PcCount 6 'PCs'
    Assert-Equal $r.FixedCount 0 'Fixed'
}
Test-Report 'Names and titles cannot add code to the report' {
    Write-Result '<script>alert(1)</script>' @(1, 2, 3, 4) -File 'PC' -Title '<img src=x onerror=alert(1)>'
    [void](New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -ExpectedComputer '"><b>x')
    $text = [IO.File]::ReadAllText($page)
    if ($text -match '<script|<img|<b>') { throw 'The report contains unescaped HTML.' }
    if (-not $text.Contains('&lt;script&gt;')) { throw 'The PC name is missing.' }
    if ($text -match 'https?://') { throw 'The report links to the web.' }
}
Test-Report 'The report will not overwrite a file unless told to' {
    Write-Result 'PC-1' @(1, 2, 3, 4)
    Write-Text $page 'mine'
    Assert-Throws { New-PatchFireDrillReport -ResultsPath $results -OutputPath $page } '*already exists*'
    Assert-Equal ([IO.File]::ReadAllText($page)) 'mine' 'File'
}
Test-Report 'An empty or missing results folder gives a clear error' {
    Assert-Throws { New-PatchFireDrillReport -ResultsPath $results -OutputPath $page } '*no results*'
    Assert-Throws { New-PatchFireDrillReport -ResultsPath (Join-Path $root 'nope') -OutputPath $page } '*does not exist*'
}
Test-Report 'Numbers use the same format in every language' {
    $thread = [Threading.Thread]::CurrentThread
    $old = $thread.CurrentCulture
    try {
        $thread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('de-DE')
        Write-Result 'PC-1' @(10, 11, 12, 15)
        [void](New-PatchFireDrillReport -ResultsPath $results -OutputPath $page)
    }
    finally { $thread.CurrentCulture = $old }
    if ([IO.File]::ReadAllText($page) -match 'width:\d+,\d') { throw 'A bar width uses a comma.' }
}
Test-Report 'Watching saves each change and stops once the fix is active' {
    $drillRoot = Join-Path $root 'drill app'
    $job = $null; $lock = $null
    function Wait-Saved {
        param([string]$Status)
        for ($i = 0; $i -lt 150; $i++) {
            $file = @(Get-ChildItem -LiteralPath $results -Filter '*.json')
            if ($file.Count -eq 1) {
                try { if (([IO.File]::ReadAllText($file[0].FullName) | ConvertFrom-Json).status -eq $Status) { return $file[0].FullName } }
                catch { Write-Verbose 'The file is being saved.' }
            }
            Start-Sleep -Milliseconds 200
        }
        throw "No '$Status' result was saved. The watch is $($job.State)."
    }
    try {
        [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $drillRoot)
        [void](Start-PatchFireDrillApp -Root $drillRoot)
        [void](Start-PatchFireDrill -Root $drillRoot)
        $job = Start-Job -ArgumentList $manifest, $results, $drillRoot -ScriptBlock {
            param($Manifest, $Path, $Root)
            Import-Module $Manifest
            Watch-PatchFireDrill -Path $Path -Root $Root -IntervalSeconds 1 -TimeoutMinutes 3 -WarningAction SilentlyContinue
        }
        $saved = Wait-Saved 'Vulnerable'
        [void](Install-PatchFireDrillApp -Version 1.0.1 -Root $drillRoot)
        [void](Wait-Saved 'InstalledNotActive')
        Assert-Equal $job.State 'Running' 'Watch before restart'

        # Block saving while the fix becomes active. The watch must not give up or claim success.
        for ($i = 0; $null -eq $lock; $i++) {
            try { $lock = [IO.File]::Open($saved, 'Open', 'Read', 'None') } catch { if ($i -ge 20) { throw }; Start-Sleep -Milliseconds 50 }
        }
        [void](Restart-PatchFireDrillApp -Root $drillRoot)
        Start-Sleep -Seconds 3
        Assert-Equal $job.State 'Running' 'Watch while saving is blocked'
        $lock.Dispose()

        [void](Wait-Job $job -Timeout 60)
        Assert-Equal $job.State 'Completed' 'Watch after restart'
        $end = Receive-Job $job
        Assert-Equal $end.IsFixed $true 'IsFixed'
        Assert-Equal $end.Path $saved 'Saved file'
        $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page
        Assert-Equal $r.AllFixed $true 'AllFixed'
        Assert-Equal $r.LongestMinutes $end.TotalMinutes 'Total'
    }
    finally {
        if ($null -ne $lock) { $lock.Dispose() }
        if ($null -ne $job) { Remove-Job $job -Force }
        Remove-PatchFireDrill -Root $drillRoot
    }
}
Test-Report 'Watching can time out, and never hides a failed save' {
    $drillRoot = Join-Path $root 'drill app'
    try {
        [void](Install-PatchFireDrillApp -Version 1.0.0 -Root $drillRoot)
        Assert-Throws { Watch-PatchFireDrill -Path $results -Root $drillRoot -TimeoutMinutes 0 } '*No drill has been started*'
        [void](Start-PatchFireDrillApp -Root $drillRoot)
        [void](Start-PatchFireDrill -Root $drillRoot)
        $end = Watch-PatchFireDrill -Path $results -Root $drillRoot -TimeoutMinutes 0 -WarningAction SilentlyContinue
        Assert-Equal $end.IsFixed $false 'IsFixed'
        Assert-Equal $end.Status 'Vulnerable' 'Status'
        Assert-Equal (Test-Path -LiteralPath $end.Path) $true 'Result saved'
        $blocked = Join-Path $root 'a file, not a folder'
        Write-Text $blocked 'mine'
        Assert-Throws { Watch-PatchFireDrill -Path $blocked -Root $drillRoot -TimeoutMinutes 0 -WarningAction SilentlyContinue } '*could not be saved*'
        Assert-Equal ([IO.File]::ReadAllText($blocked)) 'mine' 'File'
    }
    finally { Remove-PatchFireDrill -Root $drillRoot }
}
Test-Report 'The report counts PCs with the fix installed but not running' {
    Write-Result 'PC-1' @(1, 2, 3, 4)
    $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page
    Assert-Equal $r.InstalledNotActiveCount 0 'Count when finished'
    Assert-Equal ([IO.File]::ReadAllText($page).Contains('still running the old version')) $false 'Line shown when finished'
    Write-Result 'PC-2' @(1, 2, 3) -Status 'InstalledNotActive'
    Write-Result 'PC-3' @(1, 2, 3) -Status 'NotRunning'
    Write-Result 'PC-4' @(1, 2, 3) -Status 'InstalledNotActive' -AgeHours 25   # Too old to trust.
    $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -Force
    Assert-Equal $r.InstalledNotActiveCount 1 'Count'
    Assert-Equal $r.FixedCount 1 'Fixed'
    Assert-Equal ([IO.File]::ReadAllText($page).Contains('Installed but still running the old version: 1 of 4 PCs')) $true 'Line shown'
}
Test-Report 'The spreadsheet matches the report and is marked as a drill' {
    $csv = Join-Path $root 'report.csv'
    $begin = [DateTime]::SpecifyKind([DateTime]'2026-01-05T14:00:00', [DateTimeKind]::Utc)
    Write-Result 'PC-1' @(1, 2, 3, 4.5) -Begin $begin
    Write-Result 'PC-2' @(1, 2, 3, 4) -Begin $begin -Status 'NotRunning'
    Write-Result '=cmd|calc' @(1, -1, 3, 4) -Begin $begin -File 'PC-3'
    $thread = [Threading.Thread]::CurrentThread
    $old = $thread.CurrentCulture
    try {
        $thread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('de-DE')
        $r = New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -CsvPath $csv -ExpectedComputer 'GONE'
    }
    finally { $thread.CurrentCulture = $old }
    Assert-Equal $r.CsvPath $csv 'CsvPath'
    $rows = @(Import-Csv -LiteralPath $csv)
    Assert-Equal $rows.Count 4 'Rows'
    Assert-Equal @($rows | Where-Object { $_.Notice -notlike '*DRILL*' }).Count 0 'Rows not marked as a drill'
    Assert-Equal @($rows | Where-Object { $_.CountsAsFixed -eq 'Yes' }).Count $r.FixedCount 'Fixed'
    $one = $rows | Where-Object { $_.Computer -eq 'PC-1' }
    Assert-Equal $one.MinutesUntilActive '4.5' 'Minutes'
    Assert-Equal $one.StartedUtc '2026-01-05 14:00:00' 'Started'
    Assert-Equal $one.ActiveUtc '2026-01-05 14:04:30' 'Active'
    Assert-Equal ($rows | Where-Object { $_.Computer -eq 'PC-2' }).MinutesUntilActive '' 'Minutes for a closed app'
    $gone = $rows | Where-Object { $_.Computer -eq 'GONE' }
    Assert-Equal "$($gone.Status)|$($gone.CountsAsFixed)|$($gone.StartedUtc)" 'Unknown|No|' 'Missing PC'
    # Spreadsheets run text that starts with =, +, - or @ as a formula.
    $odd = @($rows | Where-Object { $_.Computer -like '*cmd*' })[0]
    Assert-Equal $odd.Computer "'=cmd|calc" 'Formula made safe'
    Assert-Equal $odd.ApprovedUtc '' 'Stage not logged'
}
Test-Report 'The spreadsheet will not overwrite a file unless told to' {
    $csv = Join-Path $root 'report.csv'
    Write-Result 'PC-1' @(1, 2, 3, 4)
    Write-Text $csv 'mine'
    Assert-Throws { New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -CsvPath $csv } '*already exists*'
    Assert-Equal ([IO.File]::ReadAllText($csv)) 'mine' 'File'
    Assert-Equal (Test-Path -LiteralPath $page) $false 'Report written anyway'
    Assert-Throws { New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -CsvPath $page -Force } '*different files*'
    [void](New-PatchFireDrillReport -ResultsPath $results -OutputPath $page -CsvPath $csv -Force)
    Assert-Equal @(Import-Csv -LiteralPath $csv).Count 1 'Rows'
}
Test-Case 'The demo runs and cleans up after itself' {
    $page = Join-Path $root 'demo report.html'
    & (Join-Path (Join-Path $project 'examples') 'Invoke-Demo.ps1') -PauseSeconds 0 -ReportPath $page 6>$null | Out-Null
    Assert-Equal (Test-Path -LiteralPath $page) $true 'Report'
    $left = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PatchFireDrill-Demo'
    Assert-Equal (Test-Path -LiteralPath $left) $false 'Demo folder still there'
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

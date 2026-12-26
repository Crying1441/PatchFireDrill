# PatchFireDrill: measures how long a fix takes to become ACTIVE, not just installed.
# Works with Windows PowerShell 5.1. No network access, admin rights or dependencies.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:VulnerableVersion = '1.0.0'
$script:FixedVersion      = '1.0.1'
$script:StaleSeconds      = 15
$script:Stages            = @('Started', 'Noticed', 'Approved', 'Installed', 'Active')
$script:Culture           = [Globalization.CultureInfo]::InvariantCulture
$script:Utf8              = New-Object System.Text.UTF8Encoding($false)

#region Private helpers

function Get-DefaultRoot {
    Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PatchFireDrill'
}

function Get-DrillPath {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) { throw 'The drill folder path is empty.' }
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Root)
    $full = [IO.Path]::GetFullPath($full)
    if ($full.StartsWith('\\')) { throw 'Use a folder on this PC, not a network folder.' }
    if ($full -eq [IO.Path]::GetPathRoot($full)) { throw 'The drill folder cannot be a whole drive.' }
    $full = $full.TrimEnd('\', '/')
    $app = Join-Path $full 'app'; $state = Join-Path $full 'state'; $drill = Join-Path $full 'drill'
    [pscustomobject]@{
        Root = $full; App = $app; State = $state; Drill = $drill
        Marker    = Join-Path $full '.patchfiredrill-root'
        AppScript = Join-Path $app 'DrillApp.ps1'
        Version   = Join-Path $app 'version.json'
        Pending   = Join-Path $app 'install.pending'
        Heartbeat = Join-Path $state 'heartbeat.json'
        HeartTemp = Join-Path $state 'heartbeat.tmp'
        Stop      = Join-Path $state 'stop.signal'
        DrillFile = Join-Path $drill 'drill.json'
        DrillTemp = Join-Path $drill 'drill.tmp'
        Advisory  = Join-Path $drill 'ADVISORY.txt'
    }
}

function Assert-NotLink {
    param([string[]]$Path)
    foreach ($item in $Path) {
        if (Test-Path -LiteralPath $item) {
            $attributes = (Get-Item -LiteralPath $item -Force).Attributes
            if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "'$item' is a link to another place. PatchFireDrill will not use it."
            }
        }
    }
}

function Assert-DrillRoot {
    # PatchFireDrill only touches folders that it created and marked.
    param($Paths)
    if (-not (Test-Path -LiteralPath $Paths.Marker -PathType Leaf)) {
        throw "'$($Paths.Root)' was not created by PatchFireDrill, so it was left alone."
    }
    Assert-NotLink -Path @($Paths.Root, $Paths.App, $Paths.State, $Paths.Drill)
}

function Initialize-DrillRoot {
    param($Paths)
    if (Test-Path -LiteralPath $Paths.Root) {
        $contents = @(Get-ChildItem -LiteralPath $Paths.Root -Force)
        if ($contents.Count -gt 0) { Assert-DrillRoot $Paths }
    }
    foreach ($folder in @($Paths.Root, $Paths.App, $Paths.State, $Paths.Drill)) {
        [void][IO.Directory]::CreateDirectory($folder)
    }
    if (-not (Test-Path -LiteralPath $Paths.Marker)) {
        [IO.File]::WriteAllText($Paths.Marker, 'Created by PatchFireDrill. Remove with Remove-PatchFireDrill.', $script:Utf8)
    }
    Assert-DrillRoot $Paths
}

function Read-JsonFile {
    # Retries briefly because the test app may be replacing the file.
    param([string]$Path)
    $text = $null
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        try { $text = [IO.File]::ReadAllText($Path); break }
        catch {
            if ($attempt -eq 5) { throw }
            Start-Sleep -Milliseconds 100
        }
    }
    $data = $text | ConvertFrom-Json
    if ($null -eq $data) { throw "'$Path' is empty." }
    $data
}

function ConvertTo-UtcDate {
    # Windows PowerShell keeps JSON dates as text. PowerShell 7 converts them.
    param($Value)
    if ($Value -is [DateTime]) { return $Value.ToUniversalTime() }
    [DateTime]::ParseExact([string]$Value, 'o', $script:Culture,
        [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
}

function Format-UtcDate {
    param([DateTime]$Value)
    $Value.ToUniversalTime().ToString('o', $script:Culture)
}

function Get-InstalledState {
    param($Paths)
    $result = [pscustomobject]@{ Ok = $false; Version = $null; InstalledUtc = $null; Detail = '' }
    if (-not (Test-Path -LiteralPath $Paths.Marker)) { $result.Detail = 'The test app is not installed.'; return $result }
    if (Test-Path -LiteralPath $Paths.Pending) { $result.Detail = 'An install started but did not finish.'; return $result }
    if (-not (Test-Path -LiteralPath $Paths.Version) -or -not (Test-Path -LiteralPath $Paths.AppScript)) {
        $result.Detail = 'The test app is not installed, or files are missing.'; return $result
    }
    try {
        $data = Read-JsonFile $Paths.Version
        $result.Version      = [Version][string]$data.version
        $result.InstalledUtc = ConvertTo-UtcDate $data.installedUtc
        $result.Ok           = $true
    }
    catch { $result.Detail = 'The installed version could not be read.' }
    $result
}

function Get-RunningState {
    # State is one of: Running, NotRunning, Unknown.
    param($Paths)
    $result = [pscustomobject]@{ State = 'NotRunning'; Version = $null; StartUtc = $null; Process = $null; Detail = 'The test app is closed.' }
    if (-not (Test-Path -LiteralPath $Paths.Heartbeat)) { return $result }
    try {
        $beat      = Read-JsonFile $Paths.Heartbeat
        $processId = [int]$beat.processId
        $startUtc  = ConvertTo-UtcDate $beat.processStartUtc
        $beatUtc   = ConvertTo-UtcDate $beat.heartbeatUtc
        $version   = [Version][string]$beat.version
    }
    catch {
        if (-not (Test-Path -LiteralPath $Paths.Heartbeat)) { return $result }
        $result.State = 'Unknown'; $result.Detail = 'The running version could not be read.'
        return $result
    }

    # Windows reuses process numbers, so the start time must match too.
    $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
    if ($null -eq $process) { return $result }
    try {
        # Windows can list a program for a moment after it has ended.
        if ($process.HasExited) { return $result }
        $actualStart = $process.StartTime.ToUniversalTime()
    }
    catch { return $result }
    if ([Math]::Abs(($actualStart - $startUtc).TotalSeconds) -gt 1) { return $result }

    $result.Version = $version; $result.StartUtc = $startUtc; $result.Process = $process
    if ([Math]::Abs(([DateTime]::UtcNow - $beatUtc).TotalSeconds) -gt $script:StaleSeconds) {
        $result.State = 'Unknown'; $result.Detail = 'The test app is not responding, or the clock changed.'
        return $result
    }
    $result.State = 'Running'; $result.Detail = ''
    $result
}

function ConvertTo-Drill {
    # Validates a drill record from a file. Throws if anything is missing or odd.
    param($Raw)
    if ([int]$Raw.schemaVersion -ne 1) { throw 'Unsupported file version.' }
    $events = @(foreach ($entry in @($Raw.events)) {
        if ($script:Stages -notcontains [string]$entry.name) { throw 'Unknown event.' }
        [pscustomobject]@{ name = [string]$entry.name; utc = ConvertTo-UtcDate $entry.utc }
    })
    $names = @($events | ForEach-Object { $_.name })
    if ($names -notcontains 'Started') { throw 'No start time.' }
    if (@($names | Select-Object -Unique).Count -ne $names.Count) { throw 'Repeated event.' }
    if ([string]::IsNullOrWhiteSpace([string]$Raw.computerName)) { throw 'No computer name.' }
    [pscustomobject]@{
        drillId = ([Guid][string]$Raw.drillId).ToString(); title = [string]$Raw.title
        computerName = [string]$Raw.computerName; fixedVersion = ([Version][string]$Raw.fixedVersion).ToString()
        events = $events
    }
}

function Read-Drill {
    param($Paths)
    if (-not (Test-Path -LiteralPath $Paths.DrillFile)) { throw 'No drill has been started. Run Start-PatchFireDrill first.' }
    Assert-DrillRoot $Paths
    try { ConvertTo-Drill (Read-JsonFile $Paths.DrillFile) }
    catch { throw "The drill record is damaged and can't be trusted: $($_.Exception.Message)" }
}

function Save-Drill {
    param($Paths, $Drill)
    $json = [ordered]@{
        schemaVersion = 1; drillId = $Drill.drillId; title = $Drill.title
        computerName = $Drill.computerName; fixedVersion = $Drill.fixedVersion
        events = @($Drill.events | Sort-Object { [array]::IndexOf($script:Stages, $_.name) } | ForEach-Object {
            [ordered]@{ name = $_.name; utc = Format-UtcDate $_.utc }
        })
    } | ConvertTo-Json -Depth 5
    [IO.File]::WriteAllText($Paths.DrillTemp, $json, $script:Utf8)
    if (Test-Path -LiteralPath $Paths.DrillFile) {
        [IO.File]::Replace($Paths.DrillTemp, $Paths.DrillFile, [NullString]::Value)
    }
    else { [IO.File]::Move($Paths.DrillTemp, $Paths.DrillFile) }
}

function Get-DrillEvent {
    param($Drill, [string]$Name)
    $Drill.events | Where-Object { $_.name -eq $Name } | Select-Object -First 1
}

function Measure-Drill {
    param($Drill)
    $start    = (Get-DrillEvent $drill 'Started').utc
    $previous = $start
    $warnings = @()

    $timeline = @(foreach ($stage in $script:Stages) {
        $entry = Get-DrillEvent $drill $stage
        if ($null -eq $entry) { continue }
        $step = [Math]::Round(($entry.utc - $previous).TotalMinutes, 2)
        if ($entry.utc -lt $previous) {
            $step = $null
            $warnings += "'$stage' is earlier than the step before it. Check the PC clock and logged times."
        }
        $previous = $entry.utc
        [pscustomobject]@{
            Stage = $stage; LocalTime = $entry.utc.ToLocalTime(); Utc = Format-UtcDate $entry.utc
            MinutesInStep = $step; MinutesFromStart = [Math]::Round(($entry.utc - $start).TotalMinutes, 2)
        } | Add-Member -MemberType ScriptMethod -Name ToString -Force -PassThru -Value {
            # Keeps the timeline short when PowerShell prints a whole drill.
            '{0} at {1} min' -f $this.Stage, $this.MinutesFromStart
        }
    })
    $active = Get-DrillEvent $drill 'Active'
    $total  = $null
    if ($null -ne $active -and $active.utc -ge $start) { $total = [Math]::Round(($active.utc - $start).TotalMinutes, 2) }
    [pscustomobject]@{ Timeline = $timeline; TotalMinutes = $total; Warnings = $warnings }
}

#endregion
#region Test app (Phase 1)

function Install-PatchFireDrillApp {
    <#
    .SYNOPSIS
        Installs a version of the harmless test app: 1.0.0 (vulnerable) or 1.0.1 (fixed).
    .DESCRIPTION
        Never restarts a running app. That is deliberate: it shows the gap
        between a fix being installed and being active.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('1.0.0', '1.0.1')][string]$Version,
        [string]$Root = (Get-DefaultRoot)
    )
    $paths = Get-DrillPath $Root
    Initialize-DrillRoot $paths

    $current = Get-InstalledState $paths
    if (-not ($current.Ok -and $current.Version -eq [Version]$Version)) {
        # If this stops halfway, the pending file makes the status Unknown.
        [IO.File]::WriteAllText($paths.Pending, $Version, $script:Utf8)
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'DrillApp.ps1') -Destination $paths.AppScript -Force
        $json = [ordered]@{ version = $Version; installedUtc = Format-UtcDate ([DateTime]::UtcNow) } | ConvertTo-Json
        [IO.File]::WriteAllText($paths.Version, $json, $script:Utf8)
        [IO.File]::Delete($paths.Pending)
    }
    Get-PatchFireDrillStatus -Root $paths.Root
}

function Start-PatchFireDrillApp {
    <#
    .SYNOPSIS
        Opens the test app in a visible window.
    .PARAMETER Hidden
        Runs the app without showing its window. Meant for automated tests, not real drills.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot), [switch]$Hidden)
    $paths = Get-DrillPath $Root
    Assert-DrillRoot $paths
    $installed = Get-InstalledState $paths
    if (-not $installed.Ok) { throw "$($installed.Detail) Run Install-PatchFireDrillApp first." }

    $running = Get-RunningState $paths
    if ($null -ne $running.Process) { return (Get-PatchFireDrillStatus -Root $paths.Root) }

    foreach ($old in @($paths.Heartbeat, $paths.HeartTemp, $paths.Stop)) {
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
    }

    $shell = 'powershell.exe'
    if ($PSVersionTable.PSEdition -eq 'Core') {
        $shell = 'pwsh'
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') { $shell = 'pwsh.exe' }
    }
    $window = @{}
    if ($Hidden) { $window.WindowStyle = 'Hidden' }
    $process = Start-Process @window -FilePath (Join-Path $PSHOME $shell) -WorkingDirectory $PSHOME -PassThru -ArgumentList @(
        '-NoProfile', '-File', ('"{0}"' -f $paths.AppScript), '-Root', ('"{0}"' -f $paths.Root))

    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while ([DateTime]::UtcNow -lt $deadline) {
        $running = Get-RunningState $paths
        if ($running.State -eq 'Running') { return (Get-PatchFireDrillStatus -Root $paths.Root) }
        if ($process.HasExited) { break }
        Start-Sleep -Milliseconds 250
    }
    throw 'The test app did not start. See "If scripts are blocked" in README.md.'
}

function Stop-PatchFireDrillApp {
    <#
    .SYNOPSIS
        Closes the test app. Asks it to exit first, and only ends it by force if it does not.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot))
    $paths = Get-DrillPath $Root
    Assert-DrillRoot $paths
    [void][IO.Directory]::CreateDirectory($paths.State)

    $running = Get-RunningState $paths
    [IO.File]::WriteAllText($paths.Stop, 'all', $script:Utf8)
    # Never wait on, or end, this window or a program that isn't PowerShell.
    $isApp = $null -ne $running.Process -and $running.Process.Id -ne $PID -and
        @('powershell', 'pwsh') -contains $running.Process.ProcessName
    if ($isApp) {
        if (-not $running.Process.WaitForExit(10000)) {
            $running.Process.Kill()
            [void]$running.Process.WaitForExit(5000)
        }
    }
    else { Start-Sleep -Milliseconds 1500 }  # Lets an app with a damaged heartbeat see the signal.

    foreach ($old in @($paths.Stop, $paths.Heartbeat, $paths.HeartTemp)) {
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
    }
}

function Restart-PatchFireDrillApp {
    <#
    .SYNOPSIS
        Closes and reopens the test app so it loads the installed version.
    .PARAMETER Hidden
        Reopens the app without showing its window. Meant for automated tests, not real drills.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot), [switch]$Hidden)
    Stop-PatchFireDrillApp -Root $Root
    Start-PatchFireDrillApp -Root $Root -Hidden:$Hidden
}

function Get-PatchFireDrillStatus {
    <#
    .SYNOPSIS
        Reports whether the fix is installed AND running.
    .DESCRIPTION
        Status is Vulnerable, InstalledNotActive, Active, NotRunning or Unknown.
        Only Active counts as fixed.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot))
    $paths     = Get-DrillPath $Root
    $installed = Get-InstalledState $paths
    $running   = Get-RunningState $paths
    $fixed     = [Version]$script:FixedVersion
    $detail    = ''

    if (-not $installed.Ok)                  { $status = 'Unknown'; $detail = $installed.Detail }
    elseif ($installed.Version -lt $fixed)   { $status = 'Vulnerable'; $detail = 'The old version is installed.' }
    elseif ($running.State -eq 'Unknown')    { $status = 'Unknown'; $detail = $running.Detail }
    elseif ($running.State -eq 'NotRunning') { $status = 'NotRunning'; $detail = 'The fix is installed, but the app is closed.' }
    elseif ($running.Version -lt $fixed)     { $status = 'InstalledNotActive'; $detail = 'The fix is installed, but the old version is still running.' }
    else                                     { $status = 'Active'; $detail = 'The fix is installed and running.' }

    $runningVersion = $null
    if ($running.State -eq 'Running') { $runningVersion = $running.Version.ToString() }
    $installedVersion = $null
    if ($installed.Ok) { $installedVersion = $installed.Version.ToString() }

    [pscustomobject]@{
        ComputerName     = [Environment]::MachineName
        Status           = $status
        IsFixed          = ($status -eq 'Active')
        InstalledVersion = $installedVersion
        RunningVersion   = $runningVersion
        CheckedUtc       = Format-UtcDate ([DateTime]::UtcNow)
        Detail           = $detail
    }
}

#endregion
#region Drill clock (Phase 2)

function Start-PatchFireDrill {
    <#
    .SYNOPSIS
        Writes a clearly marked drill advisory and starts the clock.
    .PARAMETER At
        When the drill started. Defaults to now. Give every PC the same value to
        measure them all from one moment. End it with Z for UTC, such as
        2026-01-05T14:00:00Z. Without a time zone, it is read as this PC's local time.
    #>
    [CmdletBinding()]
    param(
        [ValidateLength(1, 100)][string]$Title = 'Critical update for the PatchFireDrill test app',
        [string]$Root = (Get-DefaultRoot),
        [DateTime]$At = [DateTime]::UtcNow
    )
    $paths = Get-DrillPath $Root
    Assert-DrillRoot $paths
    $start = $At.ToUniversalTime()
    if ($start -gt [DateTime]::UtcNow.AddSeconds(1)) { throw 'The start time is in the future. Run this again once it has passed.' }
    if (Test-Path -LiteralPath $paths.DrillFile) {
        throw 'A drill record already exists. Save the results you need, then run Remove-PatchFireDrill.'
    }
    $status = Get-PatchFireDrillStatus -Root $paths.Root
    if ($status.Status -ne 'Vulnerable' -or $status.RunningVersion -ne $script:VulnerableVersion) {
        throw 'A drill must begin with version 1.0.0 installed and running. Run Install-PatchFireDrillApp -Version 1.0.0, then Start-PatchFireDrillApp.'
    }

    $drill = [pscustomobject]@{
        drillId = [Guid]::NewGuid().ToString(); title = $Title; computerName = [Environment]::MachineName
        fixedVersion = $script:FixedVersion
        events = @([pscustomobject]@{ name = 'Started'; utc = $start })
    }
    $advisory = @(
        '*** DRILL - THIS IS NOT A REAL SECURITY ALERT - DRILL ***', ''
        "Title:     $Title"
        "Drill ID:  $($drill.drillId)"
        "Issued:    $($start.ToString('yyyy-MM-dd HH:mm:ss', $script:Culture)) UTC"
        "Affected:  PatchFireDrill test app $script:VulnerableVersion"
        "Fixed in:  PatchFireDrill test app $script:FixedVersion", ''
        'Action: handle this through your normal patch process.'
        'The drill ends when the fixed version is running, not when it is installed.', ''
        '*** DRILL - THIS IS NOT A REAL SECURITY ALERT - DRILL ***'
    ) -join "`r`n"
    [IO.File]::WriteAllText($paths.Advisory, $advisory, $script:Utf8)
    Save-Drill $paths $drill
    Get-PatchFireDrill -Root $paths.Root
}

function Add-PatchFireDrillEvent {
    <#
    .SYNOPSIS
        Logs when the advisory was noticed or the fix was approved.
    .PARAMETER At
        When it really happened, in local time. Defaults to now.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('Noticed', 'Approved')][string]$Name,
        [DateTime]$At = [DateTime]::UtcNow,
        [string]$Root = (Get-DefaultRoot)
    )
    $paths = Get-DrillPath $Root
    $drill = Read-Drill $paths
    $utc   = $At.ToUniversalTime()
    if (Get-DrillEvent $drill $Name) { throw "'$Name' is already logged." }
    if ($utc -gt [DateTime]::UtcNow.AddSeconds(1)) { throw 'The time is in the future.' }

    $position = [array]::IndexOf($script:Stages, $Name)
    foreach ($entry in $drill.events) {
        $other = [array]::IndexOf($script:Stages, $entry.name)
        if (($other -lt $position -and $utc -lt $entry.utc) -or ($other -gt $position -and $utc -gt $entry.utc)) {
            throw "'$Name' is out of order with '$($entry.name)'. Use -At to give the time it really happened."
        }
    }
    $drill.events = @($drill.events) + [pscustomobject]@{ name = $Name; utc = $utc }
    Save-Drill $paths $drill
    Get-PatchFireDrill -Root $paths.Root
}

function Update-PatchFireDrill {
    <#
    .SYNOPSIS
        Checks this PC and records when the fix was installed and became active.
    .DESCRIPTION
        Uses the real install time and app start time, not the time of the check.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot))
    $paths     = Get-DrillPath $Root
    $drill     = Read-Drill $paths
    $status    = Get-PatchFireDrillStatus -Root $paths.Root
    $installed = Get-InstalledState $paths
    $changed   = $false

    if ($installed.Ok -and $installed.Version -ge [Version]$drill.fixedVersion -and -not (Get-DrillEvent $drill 'Installed')) {
        $drill.events = @($drill.events) + [pscustomobject]@{ name = 'Installed'; utc = $installed.InstalledUtc }
        $changed = $true
    }
    if ($status.IsFixed -and -not (Get-DrillEvent $drill 'Active')) {
        $running = Get-RunningState $paths
        if ($running.State -eq 'Running') {
            $drill.events = @($drill.events) + [pscustomobject]@{ name = 'Active'; utc = $running.StartUtc }
            $changed = $true
        }
    }
    if ($changed) { Save-Drill $paths $drill }
    Get-PatchFireDrill -Root $paths.Root
}

function Get-PatchFireDrill {
    <#
    .SYNOPSIS
        Shows the drill timeline. TotalMinutes stays blank until the fix is active.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot))
    $paths    = Get-DrillPath $Root
    $drill    = Read-Drill $paths
    $times    = Measure-Drill $drill

    [pscustomobject]@{
        DrillId = $drill.drillId; Title = $drill.title; ComputerName = $drill.computerName
        IsComplete = ($null -ne $times.TotalMinutes); TotalMinutes = $times.TotalMinutes
        Timeline = $times.Timeline; Warnings = $times.Warnings; AdvisoryPath = $paths.Advisory
    }
}

function Remove-PatchFireDrill {
    <#
    .SYNOPSIS
        Closes the test app and removes everything PatchFireDrill added.
    .DESCRIPTION
        Deletes only files it knows about, in a folder it created. Safe to run twice.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Root = (Get-DefaultRoot))
    $paths = Get-DrillPath $Root
    if (-not (Test-Path -LiteralPath $paths.Root)) { Write-Verbose 'Nothing to remove.'; return }
    Assert-DrillRoot $paths
    if (-not $PSCmdlet.ShouldProcess($paths.Root, 'Remove PatchFireDrill files')) { return }

    Stop-PatchFireDrillApp -Root $paths.Root
    $files = @($paths.AppScript, $paths.Version, $paths.Pending, $paths.Heartbeat, $paths.HeartTemp,
        $paths.Stop, $paths.DrillFile, $paths.DrillTemp, $paths.Advisory)
    foreach ($file in $files) {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    }
    foreach ($folder in @($paths.App, $paths.State, $paths.Drill)) {
        if ((Test-Path -LiteralPath $folder) -and @(Get-ChildItem -LiteralPath $folder -Force).Count -eq 0) {
            [IO.Directory]::Delete($folder)
        }
    }
    # The marker goes last, so a cleanup that stops halfway can be run again.
    $left = @(Get-ChildItem -LiteralPath $paths.Root -Force | Where-Object { $_.Name -ne '.patchfiredrill-root' })
    if ($left.Count -gt 0) {
        Write-Warning "Kept '$($paths.Root)' because it holds files PatchFireDrill did not create."
        return
    }
    [IO.File]::Delete($paths.Marker)
    [IO.Directory]::Delete($paths.Root)
}

#endregion

#region Report (Phase 3)

function Export-PatchFireDrillResult {
    <#
    .SYNOPSIS
        Saves this PC's drill result as one JSON file, named after the PC.
    .PARAMETER Path
        The folder that collects results. It is not removed by Remove-PatchFireDrill.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Root = (Get-DefaultRoot)
    )
    $paths = Get-DrillPath $Root
    [void](Update-PatchFireDrill -Root $paths.Root)
    $drill  = Read-Drill $paths
    $status = Get-PatchFireDrillStatus -Root $paths.Root
    $folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    [void][IO.Directory]::CreateDirectory($folder)
    $json = [ordered]@{
        schemaVersion = 1; drillId = $drill.drillId; title = $drill.title
        computerName = $drill.computerName; fixedVersion = $drill.fixedVersion
        status = $status.Status; detail = $status.Detail; checkedUtc = $status.CheckedUtc
        events = @($drill.events | ForEach-Object { [ordered]@{ name = $_.name; utc = Format-UtcDate $_.utc } })
    } | ConvertTo-Json -Depth 5
    $file = Join-Path $folder ($drill.computerName + '.json')
    [IO.File]::WriteAllText($file, $json, $script:Utf8)
    Get-Item -LiteralPath $file
}

function Watch-PatchFireDrill {
    <#
    .SYNOPSIS
        Saves this PC's drill result again and again until the fix is active.
    .DESCRIPTION
        Give every PC the same folder and the results collect themselves. If the
        folder can't be reached, it keeps trying. Press Ctrl+C to stop early.
        The last saved result stays in the folder.
    .PARAMETER Path
        The folder that collects results. It is not removed by Remove-PatchFireDrill.
    .PARAMETER TimeoutMinutes
        When to give up. Defaults to one day. Use 0 to check and save once.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [ValidateRange(1, 3600)][int]$IntervalSeconds = 60,
        [ValidateRange(0, 10080)][int]$TimeoutMinutes = 1440,
        [string]$Root = (Get-DefaultRoot)
    )
    $paths    = Get-DrillPath $Root
    $deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
    $warned   = $false
    while ($true) {
        # Outside the try, so a missing or damaged drill stops the watch at once.
        $drill = Update-PatchFireDrill -Root $paths.Root
        $file = $null; $status = $null; $problem = $null
        try {
            $file = Export-PatchFireDrillResult -Path $Path -Root $paths.Root
            # Trust what was saved, not what was meant to be saved.
            $status = [string](Read-JsonFile $file.FullName).status
            $drill  = Get-PatchFireDrill -Root $paths.Root
        }
        catch { $problem = $_.Exception.Message }

        $done = $null -eq $problem -and $status -eq 'Active' -and $drill.IsComplete
        $left = ($deadline - [DateTime]::UtcNow).TotalSeconds
        if ($done -or $left -le 0) { break }
        if ($null -ne $problem -and -not $warned) {
            Write-Warning "The result could not be saved, so this will keep trying: $problem"
            $warned = $true
        }
        Start-Sleep -Milliseconds ([int](1000 * [Math]::Min($IntervalSeconds, $left)))
    }
    if ($null -ne $problem) { throw "The result could not be saved: $problem" }
    if (-not $done) { Write-Warning "Stopped watching before the fix was active. The last status was $status." }
    [pscustomobject]@{
        ComputerName = $drill.ComputerName; Status = $status; IsFixed = $done
        TotalMinutes = $drill.TotalMinutes; Path = $file.FullName
    }
}

function New-UnknownResult {
    param([string]$ComputerName, [string]$Detail)
    [pscustomobject]@{
        ComputerName = $ComputerName; Status = 'Unknown'; IsFixed = $false; Detail = $Detail
        Title = $null; TotalMinutes = $null; Timeline = @(); Warnings = @()
    }
}

function Read-Result {
    # Anything that can't be trusted becomes Unknown. It never becomes fixed.
    param([IO.FileInfo]$File, [int]$MaxAgeHours)
    try {
        if ($File.Length -gt 1MB) { throw 'The file is too large.' }
        $raw     = Read-JsonFile $File.FullName
        $drill   = ConvertTo-Drill $raw
        $checked = ConvertTo-UtcDate $raw.checkedUtc
        $status  = [string]$raw.status
        if (@('Vulnerable', 'InstalledNotActive', 'Active', 'NotRunning', 'Unknown') -notcontains $status) { throw 'Unknown status.' }
        $detail  = [string]$raw.detail
    }
    catch { return New-UnknownResult $File.BaseName 'The result file is damaged.' }

    $age = [DateTime]::UtcNow - $checked
    if ($age.TotalHours -gt $MaxAgeHours) { return New-UnknownResult $drill.computerName "The result is more than $MaxAgeHours hours old." }
    if ($age.TotalMinutes -lt -5) { return New-UnknownResult $drill.computerName "The result is dated in the future. Check the PC's clock." }

    $times = Measure-Drill $drill
    if ($status -eq 'Active' -and $null -eq $times.TotalMinutes) {
        $status = 'Unknown'; $detail = 'The fix looks active, but its time was not recorded correctly.'
    }
    [pscustomobject]@{
        ComputerName = $drill.computerName; Status = $status; IsFixed = ($status -eq 'Active'); Detail = $detail
        Title = $drill.title; TotalMinutes = $times.TotalMinutes; Timeline = $times.Timeline; Warnings = $times.Warnings
    }
}

function Format-Duration {
    param($Minutes)
    if ($null -eq $Minutes) { return '-' }
    if ($Minutes -lt 1) { return ('{0} sec' -f [int][Math]::Round($Minutes * 60)) }
    $total = [int][Math]::Round($Minutes)
    $days = [Math]::Floor($total / 1440); $hours = [Math]::Floor(($total % 1440) / 60); $mins = $total % 60
    $parts = @()
    if ($days -gt 0) { $parts += "$days d" }
    if ($hours -gt 0) { $parts += "$hours h" }
    if ($mins -gt 0) { $parts += "$mins min" }
    $parts -join ' '
}

function ConvertTo-SafeHtml { param($Text) [Net.WebUtility]::HtmlEncode([string]$Text) }

function ConvertTo-SafeCell {
    # Spreadsheets run text that starts with these characters as a formula.
    param($Text)
    $value = [string]$Text
    if ($value -match '^[=+\-@\t\r\n]') { return "'" + $value }
    $value
}

function ConvertTo-ReportRow {
    # One spreadsheet row for each PC. Times are UTC.
    param($Result)
    $row = [ordered]@{
        Notice = 'PATCH DRILL: not a real security alert'
        Computer = ConvertTo-SafeCell $Result.ComputerName; Status = $Result.Status; CountsAsFixed = 'No'; MinutesUntilActive = ''
    }
    if ($Result.IsFixed) {
        $row.CountsAsFixed = 'Yes'
        $row.MinutesUntilActive = ([double]$Result.TotalMinutes).ToString($script:Culture)
    }
    foreach ($stage in $script:Stages) {
        $row["${stage}Utc"] = ''
        foreach ($entry in @($Result.Timeline)) {
            if ($entry.Stage -eq $stage) {
                $row["${stage}Utc"] = (ConvertTo-UtcDate $entry.Utc).ToString('yyyy-MM-dd HH:mm:ss', $script:Culture)
            }
        }
    }
    $row.Notes = ConvertTo-SafeCell ((@($Result.Detail) + @($Result.Warnings) | Where-Object { $_ }) -join ' ')
    [pscustomobject]$row
}

function New-PatchFireDrillReport {
    <#
    .SYNOPSIS
        Builds a one-page HTML report from a folder of drill results.
    .PARAMETER ExpectedComputer
        PCs that should have reported. Any that did not are listed as Unknown.
    .PARAMETER MaxAgeHours
        Results older than this are listed as Unknown. Raise it for a drill that
        runs longer than a day, so PCs that finished early still count.
    .PARAMETER CsvPath
        Also saves the results as a spreadsheet file, with one row for each PC.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ResultsPath,
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [string[]]$ExpectedComputer = @(),
        [ValidateRange(1, 8760)][int]$MaxAgeHours = 24,
        [switch]$Force,
        [string]$CsvPath
    )
    $resolver = $ExecutionContext.SessionState.Path
    $folder   = $resolver.GetUnresolvedProviderPathFromPSPath($ResultsPath)
    $output   = $resolver.GetUnresolvedProviderPathFromPSPath($OutputPath)
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { throw "The results folder '$folder' does not exist." }
    $csv      = $null
    if ($CsvPath) {
        $csv = $resolver.GetUnresolvedProviderPathFromPSPath($CsvPath)
        if ([IO.Path]::GetFullPath($csv) -eq [IO.Path]::GetFullPath($output)) { throw 'The report and the spreadsheet must be different files.' }
    }
    foreach ($file in @($output, $csv | Where-Object { $_ })) {
        if ((Test-Path -LiteralPath $file) -and -not $Force) { throw "'$file' already exists. Use -Force to replace it." }
    }

    $read = @(Get-ChildItem -LiteralPath $folder -File | Where-Object { $_.Extension -eq '.json' } |
        ForEach-Object { Read-Result $_ $MaxAgeHours })
    $results = @($read | Group-Object ComputerName | ForEach-Object {
        if ($_.Count -gt 1) { New-UnknownResult $_.Name 'More than one result names this PC.' } else { $_.Group[0] }
    })
    $seen = @($results | ForEach-Object { $_.ComputerName })
    $results += @($ExpectedComputer | Where-Object { $_ -and $seen -notcontains $_ } | Select-Object -Unique |
        ForEach-Object { New-UnknownResult $_ 'No result was received.' })
    if ($results.Count -eq 0) { throw 'There are no results to report.' }
    $results = @($results | Sort-Object @{ Expression = 'IsFixed' }, @{ Expression = 'ComputerName' })

    $fixed    = @($results | Where-Object { $_.IsFixed })
    $allFixed = ($fixed.Count -eq $results.Count)
    $waiting  = @($results | Where-Object { $_.Status -eq 'InstalledNotActive' }).Count
    $longest  = $null
    if ($fixed.Count -gt 0) { $longest = ($fixed | Measure-Object TotalMinutes -Maximum).Maximum }

    # Average each step across the PCs that recorded it.
    $labels = @{ Noticed = 'Noticing'; Approved = 'Approving'; Installed = 'Deploying'; Active = 'Restarting' }
    $steps  = @(foreach ($stage in @('Noticed', 'Approved', 'Installed', 'Active')) {
        $values = @($results | ForEach-Object { $_.Timeline } |
            Where-Object { $_.Stage -eq $stage -and $null -ne $_.MinutesInStep } | ForEach-Object { $_.MinutesInStep })
        if ($values.Count -gt 0) {
            [pscustomobject]@{ Step = $labels[$stage]; Minutes = ($values | Measure-Object -Average).Average; Count = $values.Count }
        }
    })
    $slowest = $steps | Sort-Object Minutes -Descending | Select-Object -First 1
    $slowestName = $null
    if ($null -ne $slowest) { $slowestName = $slowest.Step }

    # Totals can only be compared fairly if every PC started at the same moment.
    $starts = @($results | ForEach-Object { $_.Timeline } | Where-Object { $_.Stage -eq 'Started' } |
        ForEach-Object { ConvertTo-UtcDate $_.Utc } | Sort-Object -Unique)
    $sharedStart = $null; $startNote = ''
    if ($starts.Count -eq 1) {
        $sharedStart = Format-UtcDate $starts[0]
        $startNote = "All times are measured from the same start: $($starts[0].ToString('yyyy-MM-dd HH:mm:ss', $script:Culture)) UTC."
    }
    elseif ($starts.Count -gt 1) {
        $apart = [Math]::Max(1 / 60, ($starts[-1] - $starts[0]).TotalMinutes)
        $startNote = "These PCs started at different times, up to $(Format-Duration $apart) apart. Each PC's times are measured from its own start."
    }

    $titles = @($results | ForEach-Object { $_.Title } | Where-Object { $_ } | Select-Object -Unique)
    $headline = 'Not finished: {0} of {1} PCs are running the fix' -f $fixed.Count, $results.Count
    if ($allFixed) { $headline = 'Finished: every PC was running the fix after {0}' -f (Format-Duration $longest) }

    $html = New-Object System.Text.StringBuilder
    [void]$html.AppendLine(@'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>Patch drill report</title>
<style>
body{font:16px/1.5 "Segoe UI",Arial,sans-serif;color:#1d2733;background:#fff;max-width:960px;margin:0 auto;padding:24px}
.drill{background:#fff3cd;border:1px solid #d9b84a;padding:8px 12px;font-weight:600}
h1{font-size:28px;line-height:1.25;margin:24px 0 4px}h2{font-size:20px;margin:32px 0 8px}p{margin:4px 0}
.muted{color:#55606e}table{border-collapse:collapse;width:100%}
th,td{text-align:left;padding:8px 10px;border-bottom:1px solid #d8dee6;vertical-align:top}th{background:#f3f5f8}
.num{text-align:right;white-space:nowrap}.ok{color:#176b35;font-weight:600}.no{color:#a32020;font-weight:600}
.bar{background:#e6ebf1;height:14px;min-width:120px}.bar div{background:#2b6cb0;height:14px}.bar .top{background:#b7581a}
@media print{body{padding:0}.bar,.bar div,.drill{-webkit-print-color-adjust:exact;print-color-adjust:exact}}
</style></head><body>
<p class="drill">PATCH DRILL: this report is from a practice exercise, not a real security alert.</p>
'@)
    [void]$html.AppendLine("<h1>$(ConvertTo-SafeHtml $headline)</h1>")
    if ($waiting -gt 0) {
        [void]$html.AppendLine("<p>Installed but still running the old version: $waiting of $($results.Count) PCs.</p>")
    }
    if ($null -ne $slowest) {
        [void]$html.AppendLine("<p>Slowest step: <strong>$(ConvertTo-SafeHtml $slowest.Step)</strong>, averaging $(Format-Duration $slowest.Minutes).</p>")
    }
    [void]$html.AppendLine("<p class=`"muted`">$(ConvertTo-SafeHtml ($titles -join '; '))</p>")
    if ($startNote) { [void]$html.AppendLine("<p class=`"muted`">$(ConvertTo-SafeHtml $startNote)</p>") }

    if ($steps.Count -gt 0) {
        $max = ($steps | Measure-Object Minutes -Maximum).Maximum
        [void]$html.AppendLine('<h2>Where the time went</h2><table><tr><th>Step</th><th class="num">Average</th><th class="num">PCs</th><th>Compared with the slowest step</th></tr>')
        foreach ($step in $steps) {
            $width = 0
            if ($max -gt 0) { $width = [Math]::Round(100 * $step.Minutes / $max, 1) }
            $class = ''
            if ($step.Step -eq $slowestName) { $class = ' class="top"' }
            [void]$html.AppendLine(('<tr><td>{0}</td><td class="num">{1}</td><td class="num">{2}</td><td><div class="bar"><div{3} style="width:{4}%"></div></div></td></tr>' -f
                $step.Step, (Format-Duration $step.Minutes), $step.Count, $class, $width.ToString($script:Culture)))
        }
        [void]$html.AppendLine('</table><p class="muted">If a step was not logged, its time is counted in the next step.</p>')
    }

    $names = @{ Vulnerable = 'Vulnerable'; InstalledNotActive = 'Installed, not active'; Active = 'Active'; NotRunning = 'Not running'; Unknown = 'Unknown' }
    [void]$html.AppendLine('<h2>Each PC</h2><table><tr><th>PC</th><th>Status</th><th class="num">Time until active</th><th>Notes</th></tr>')
    foreach ($pc in $results) {
        $class = 'no'; $time = '-'
        if ($pc.IsFixed) { $class = 'ok'; $time = Format-Duration $pc.TotalMinutes }
        $notes = (@($pc.Detail) + @($pc.Warnings) | Where-Object { $_ }) -join ' '
        [void]$html.AppendLine(('<tr><td>{0}</td><td class="{1}">{2}</td><td class="num">{3}</td><td>{4}</td></tr>' -f
            (ConvertTo-SafeHtml $pc.ComputerName), $class, $names[$pc.Status], $time, (ConvertTo-SafeHtml $notes)))
    }
    [void]$html.AppendLine('</table><p class="muted">Only "Active" counts as fixed. Closed, unknown and missing PCs never do.</p>')
    [void]$html.AppendLine("<p class=`"muted`">Created $([DateTime]::Now.ToString('yyyy-MM-dd HH:mm', $script:Culture)) by PatchFireDrill.</p></body></html>")

    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($output))
    [IO.File]::WriteAllText($output, $html.ToString(), $script:Utf8)
    if ($csv) {
        $rows = @($results | ForEach-Object { ConvertTo-ReportRow $_ } | ConvertTo-Csv -NoTypeInformation)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($csv))
        # Excel needs the marker at the start of the file to read accented letters.
        [IO.File]::WriteAllLines($csv, [string[]]$rows, (New-Object System.Text.UTF8Encoding($true)))
    }
    [pscustomobject]@{
        Path = $output; PcCount = $results.Count; FixedCount = $fixed.Count; AllFixed = $allFixed
        LongestMinutes = $longest; SlowestStep = $slowestName; SharedStartUtc = $sharedStart
        InstalledNotActiveCount = $waiting; CsvPath = $csv
    }
}

#endregion

Export-ModuleMember -Function @(
    'Install-PatchFireDrillApp', 'Start-PatchFireDrillApp', 'Stop-PatchFireDrillApp', 'Restart-PatchFireDrillApp',
    'Get-PatchFireDrillStatus', 'Start-PatchFireDrill', 'Add-PatchFireDrillEvent', 'Update-PatchFireDrill',
    'Get-PatchFireDrill', 'Export-PatchFireDrillResult', 'Watch-PatchFireDrill',
    'New-PatchFireDrillReport', 'Remove-PatchFireDrill')

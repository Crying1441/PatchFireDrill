# PatchDrill: measures how long a fix takes to become ACTIVE, not just installed.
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
    Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PatchDrill'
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
        Marker    = Join-Path $full '.patchdrill-root'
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
                throw "'$item' is a link to another place. PatchDrill will not use it."
            }
        }
    }
}

function Assert-DrillRoot {
    # PatchDrill only touches folders that it created and marked.
    param($Paths)
    if (-not (Test-Path -LiteralPath $Paths.Marker -PathType Leaf)) {
        throw "'$($Paths.Root)' was not created by PatchDrill, so it was left alone."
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
        [IO.File]::WriteAllText($Paths.Marker, 'Created by PatchDrill. Remove with Remove-PatchDrill.', $script:Utf8)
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
    try { $actualStart = $process.StartTime.ToUniversalTime() } catch { return $result }
    if ([Math]::Abs(($actualStart - $startUtc).TotalSeconds) -gt 1) { return $result }

    $result.Version = $version; $result.StartUtc = $startUtc; $result.Process = $process
    if ([Math]::Abs(([DateTime]::UtcNow - $beatUtc).TotalSeconds) -gt $script:StaleSeconds) {
        $result.State = 'Unknown'; $result.Detail = 'The test app is not responding, or the clock changed.'
        return $result
    }
    $result.State = 'Running'; $result.Detail = ''
    $result
}

function Read-Drill {
    param($Paths)
    if (-not (Test-Path -LiteralPath $Paths.DrillFile)) { throw 'No drill has been started. Run Start-PatchDrill first.' }
    Assert-DrillRoot $Paths
    try {
        $raw = Read-JsonFile $Paths.DrillFile
        if ([int]$raw.schemaVersion -ne 1) { throw 'Unsupported file version.' }
        $events = @(foreach ($entry in @($raw.events)) {
            if ($script:Stages -notcontains [string]$entry.name) { throw 'Unknown event.' }
            [pscustomobject]@{ name = [string]$entry.name; utc = ConvertTo-UtcDate $entry.utc }
        })
        $names = @($events | ForEach-Object { $_.name })
        if ($names -notcontains 'Started') { throw 'No start time.' }
        if (@($names | Select-Object -Unique).Count -ne $names.Count) { throw 'Repeated event.' }
        [pscustomobject]@{
            drillId = ([Guid][string]$raw.drillId).ToString(); title = [string]$raw.title
            computerName = [string]$raw.computerName; fixedVersion = ([Version][string]$raw.fixedVersion).ToString()
            events = $events
        }
    }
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

#endregion
#region Test app (Phase 1)

function Install-PatchDrillApp {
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
    Get-PatchDrillStatus -Root $paths.Root
}

function Start-PatchDrillApp {
    <#
    .SYNOPSIS
        Opens the test app in a visible window.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot))
    $paths = Get-DrillPath $Root
    Assert-DrillRoot $paths
    $installed = Get-InstalledState $paths
    if (-not $installed.Ok) { throw "$($installed.Detail) Run Install-PatchDrillApp first." }

    $running = Get-RunningState $paths
    if ($null -ne $running.Process) { return (Get-PatchDrillStatus -Root $paths.Root) }

    foreach ($old in @($paths.Heartbeat, $paths.HeartTemp, $paths.Stop)) {
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
    }

    $shell = 'powershell.exe'
    if ($PSVersionTable.PSEdition -eq 'Core') {
        $shell = 'pwsh'
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') { $shell = 'pwsh.exe' }
    }
    $process = Start-Process -FilePath (Join-Path $PSHOME $shell) -WorkingDirectory $PSHOME -PassThru -ArgumentList @(
        '-NoProfile', '-File', ('"{0}"' -f $paths.AppScript), '-Root', ('"{0}"' -f $paths.Root))

    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while ([DateTime]::UtcNow -lt $deadline) {
        $running = Get-RunningState $paths
        if ($running.State -eq 'Running') { return (Get-PatchDrillStatus -Root $paths.Root) }
        if ($process.HasExited) { break }
        Start-Sleep -Milliseconds 250
    }
    throw 'The test app did not start. See "If scripts are blocked" in README.md.'
}

function Stop-PatchDrillApp {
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

function Restart-PatchDrillApp {
    <#
    .SYNOPSIS
        Closes and reopens the test app so it loads the installed version.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot))
    Stop-PatchDrillApp -Root $Root
    Start-PatchDrillApp -Root $Root
}

function Get-PatchDrillStatus {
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

function Start-PatchDrill {
    <#
    .SYNOPSIS
        Writes a clearly marked drill advisory and starts the clock.
    #>
    [CmdletBinding()]
    param(
        [ValidateLength(1, 100)][string]$Title = 'Critical update for the PatchDrill test app',
        [string]$Root = (Get-DefaultRoot)
    )
    $paths = Get-DrillPath $Root
    Assert-DrillRoot $paths
    if (Test-Path -LiteralPath $paths.DrillFile) {
        throw 'A drill record already exists. Save the results you need, then run Remove-PatchDrill.'
    }
    $status = Get-PatchDrillStatus -Root $paths.Root
    if ($status.Status -ne 'Vulnerable' -or $status.RunningVersion -ne $script:VulnerableVersion) {
        throw 'A drill must begin with version 1.0.0 installed and running. Run Install-PatchDrillApp -Version 1.0.0, then Start-PatchDrillApp.'
    }

    $now   = [DateTime]::UtcNow
    $drill = [pscustomobject]@{
        drillId = [Guid]::NewGuid().ToString(); title = $Title; computerName = [Environment]::MachineName
        fixedVersion = $script:FixedVersion
        events = @([pscustomobject]@{ name = 'Started'; utc = $now })
    }
    $advisory = @(
        '*** DRILL - THIS IS NOT A REAL SECURITY ALERT - DRILL ***', ''
        "Title:     $Title"
        "Drill ID:  $($drill.drillId)"
        "Issued:    $($now.ToString('yyyy-MM-dd HH:mm:ss', $script:Culture)) UTC"
        "Affected:  PatchDrill test app $script:VulnerableVersion"
        "Fixed in:  PatchDrill test app $script:FixedVersion", ''
        'Action: handle this through your normal patch process.'
        'The drill ends when the fixed version is running, not when it is installed.', ''
        '*** DRILL - THIS IS NOT A REAL SECURITY ALERT - DRILL ***'
    ) -join "`r`n"
    [IO.File]::WriteAllText($paths.Advisory, $advisory, $script:Utf8)
    Save-Drill $paths $drill
    Get-PatchDrill -Root $paths.Root
}

function Add-PatchDrillEvent {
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
    Get-PatchDrill -Root $paths.Root
}

function Update-PatchDrill {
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
    $status    = Get-PatchDrillStatus -Root $paths.Root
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
    Get-PatchDrill -Root $paths.Root
}

function Get-PatchDrill {
    <#
    .SYNOPSIS
        Shows the drill timeline. TotalMinutes stays blank until the fix is active.
    #>
    [CmdletBinding()]
    param([string]$Root = (Get-DefaultRoot))
    $paths    = Get-DrillPath $Root
    $drill    = Read-Drill $paths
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
        }
    })
    $active = Get-DrillEvent $drill 'Active'
    $total  = $null
    if ($null -ne $active -and $active.utc -ge $start) { $total = [Math]::Round(($active.utc - $start).TotalMinutes, 2) }

    [pscustomobject]@{
        DrillId = $drill.drillId; Title = $drill.title; ComputerName = $drill.computerName
        IsComplete = ($null -ne $total); TotalMinutes = $total
        Timeline = $timeline; Warnings = $warnings; AdvisoryPath = $paths.Advisory
    }
}

function Remove-PatchDrill {
    <#
    .SYNOPSIS
        Closes the test app and removes everything PatchDrill added.
    .DESCRIPTION
        Deletes only files it knows about, in a folder it created. Safe to run twice.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([string]$Root = (Get-DefaultRoot))
    $paths = Get-DrillPath $Root
    if (-not (Test-Path -LiteralPath $paths.Root)) { Write-Verbose 'Nothing to remove.'; return }
    Assert-DrillRoot $paths
    if (-not $PSCmdlet.ShouldProcess($paths.Root, 'Remove PatchDrill files')) { return }

    Stop-PatchDrillApp -Root $paths.Root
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
    $left = @(Get-ChildItem -LiteralPath $paths.Root -Force | Where-Object { $_.Name -ne '.patchdrill-root' })
    if ($left.Count -gt 0) {
        Write-Warning "Kept '$($paths.Root)' because it holds files PatchDrill did not create."
        return
    }
    [IO.File]::Delete($paths.Marker)
    [IO.Directory]::Delete($paths.Root)
}

#endregion

Export-ModuleMember -Function @(
    'Install-PatchDrillApp', 'Start-PatchDrillApp', 'Stop-PatchDrillApp', 'Restart-PatchDrillApp',
    'Get-PatchDrillStatus', 'Start-PatchDrill', 'Add-PatchDrillEvent', 'Update-PatchDrill',
    'Get-PatchDrill', 'Remove-PatchDrill')

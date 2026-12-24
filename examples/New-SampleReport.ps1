<#
.SYNOPSIS
    Builds a sample report from five made-up PCs. No drill is run.
#>
[CmdletBinding()]
param([string]$ReportPath = (Join-Path ([IO.Path]::GetTempPath()) 'PatchFireDrill-sample-report.html'))

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Join-Path (Split-Path $PSScriptRoot -Parent) 'src') 'PatchFireDrill.psd1') -Force
$folder  = Join-Path ([IO.Path]::GetTempPath()) ('PatchFireDrill-sample-' + [Guid]::NewGuid().ToString('N'))
$culture = [Globalization.CultureInfo]::InvariantCulture
$begin   = [DateTime]::UtcNow.AddDays(-3)
$stages  = @('Noticed', 'Approved', 'Installed', 'Active')
$samples = @(
    @{ Pc = 'SAMPLE-PC-01'; Status = 'Active';             Detail = 'The fix is installed and running.'; At = @(95, 260, 510, 1290) }
    @{ Pc = 'SAMPLE-PC-02'; Status = 'Active';             Detail = 'The fix is installed and running.'; At = @(95, 260, 535, 640) }
    @{ Pc = 'SAMPLE-PC-03'; Status = 'Active';             Detail = 'The fix is installed and running.'; At = @(95, 260, 520, 2875) }
    @{ Pc = 'SAMPLE-PC-04'; Status = 'InstalledNotActive'; Detail = 'The fix is installed, but the old version is still running.'; At = @(95, 260, 545) }
)
try {
    [void][IO.Directory]::CreateDirectory($folder)
    foreach ($sample in $samples) {
        $events = @([ordered]@{ name = 'Started'; utc = $begin.ToString('o', $culture) })
        for ($i = 0; $i -lt $sample.At.Count; $i++) {
            $events += [ordered]@{ name = $stages[$i]; utc = $begin.AddMinutes($sample.At[$i]).ToString('o', $culture) }
        }
        $json = [ordered]@{
            schemaVersion = 1; drillId = '00000000-0000-0000-0000-000000000001'; title = 'Sample data: these PCs are made up'
            computerName = $sample.Pc; fixedVersion = '1.0.1'; status = $sample.Status; detail = $sample.Detail
            checkedUtc = [DateTime]::UtcNow.ToString('o', $culture); events = $events
        } | ConvertTo-Json -Depth 5
        [IO.File]::WriteAllText((Join-Path $folder "$($sample.Pc).json"), $json)
    }
    New-PatchFireDrillReport -ResultsPath $folder -OutputPath $ReportPath -ExpectedComputer 'SAMPLE-PC-05' -Force
}
finally { if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force } }

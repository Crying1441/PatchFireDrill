<#
.SYNOPSIS
    Builds the release zip and its SHA-256 hash from the current commit.
.PARAMETER NotesPath
    Also saves this version's part of CHANGELOG.md here, for the release notes.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$OutputPath,
    [string]$NotesPath
)

$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$output  = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$version = (Import-PowerShellDataFile (Join-Path $project 'src\PatchFireDrill.psd1')).ModuleVersion

$inside = $false
$notes  = @(foreach ($line in [IO.File]::ReadAllLines((Join-Path $project 'CHANGELOG.md'))) {
    if ($line -like '## *') { $inside = ($line.Trim() -eq "## $version"); continue }
    if ($inside) { $line }
})
$notes = ($notes -join "`n").Trim()
if (-not $notes) { throw "CHANGELOG.md has no entry for version $version." }

[void][IO.Directory]::CreateDirectory($output)
$name = "PatchFireDrill-$version.zip"
$zip  = Join-Path $output $name

# Packs only committed files, with no extra top folder inside the zip.
git -C $project archive --format=zip -o $zip HEAD
if ($LASTEXITCODE -ne 0) { throw 'git could not build the zip.' }

$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText((Join-Path $output 'SHA256SUMS.txt'), "$hash  $name`n")
if ($NotesPath) {
    $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($NotesPath)
    [IO.File]::WriteAllText($file, "$notes`n")
}
Write-Host "$hash  $name"

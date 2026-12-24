<#
.SYNOPSIS
    Builds the release zip and its SHA-256 hash from the current commit.
#>
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$OutputPath)

$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$output  = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
$version = (Import-PowerShellDataFile (Join-Path $project 'src\PatchFireDrill.psd1')).ModuleVersion

$changes = [IO.File]::ReadAllText((Join-Path $project 'CHANGELOG.md'))
if (-not $changes.Contains("## $version")) { throw "CHANGELOG.md has no entry for version $version." }

[void][IO.Directory]::CreateDirectory($output)
$name = "PatchFireDrill-$version.zip"
$zip  = Join-Path $output $name

# Packs only committed files, with no extra top folder inside the zip.
git -C $project archive --format=zip -o $zip HEAD
if ($LASTEXITCODE -ne 0) { throw 'git could not build the zip.' }

$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText((Join-Path $output 'SHA256SUMS.txt'), "$hash  $name`n")
Write-Host "$hash  $name"

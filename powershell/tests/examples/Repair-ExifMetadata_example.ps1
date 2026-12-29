<#
Example: Repair-ExifMetadata_example.ps1
Demonstrates repairing/fixing EXIF metadata using Repair-MediaFiles -Perf -Step Repair.
Usage: .\Repair-ExifMetadata_example.ps1 -Path 'C:\MyPhotos'

Examples:
    # Repair using a generated CSV from the given folder
    .\Repair-ExifMetadata_example.ps1 -Path 'C:\MyPhotos'

    # Or call the module directly with a pre-generated CSV via the public API:
    Repair-MediaFiles -Perf -Step Repair -SourcePath 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

Write-Output "Starting Repair EXIF example for path: $Path"

function Ensure-ExamplePrereqs {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$RequireFFmpeg,
        [switch]$RequireExifTool,
        [string]$ModuleName = 'MediaProcessing',
        [string]$DebugOut = $null,
        [string]$ErrFile = $null
    )

    [void]$DebugOut
    [void]$ErrFile
    if (-not (Test-Path -LiteralPath $Path)) { Write-Error "Path '$Path' not found. Aborting."; return $false }
    if (-not (Get-Module -Name $ModuleName)) { if (Get-Module -ListAvailable -Name $ModuleName) { try { Import-Module -Name $ModuleName -ErrorAction SilentlyContinue } catch { Write-Verbose "Ensure-ExamplePrereqs: Import-Module $ModuleName failed: $($_.Exception.Message)" } } }
    if (-not (Get-Module -Name $ModuleName)) { Write-Warning "$ModuleName module not found; example may fail."; return $false }
    if ($RequireFFmpeg) { if (-not (Get-Command -Name 'ffmpeg' -ErrorAction SilentlyContinue)) { Write-Warning "ffmpeg not available; skipping conversion example. Install ffmpeg to run conversion" ; return $false } }
    if ($RequireExifTool) { if (-not (Get-Command -Name 'exiftool' -ErrorAction SilentlyContinue)) { Write-Warning "exiftool not available; EXIF repair cannot proceed." ; return $false } }
    return $true
}

$sanityPath = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$false -RequireExifTool
if (-not $ok) {
    if (-not (Test-Path -LiteralPath $Path)) { exit 1 }
    if (-not (Get-Command -Name 'exiftool' -ErrorAction SilentlyContinue)) { exit 0 }
    exit 1
}

$res = Repair-MediaFiles -Perf -Step Repair -SourcePath $Path
Write-Output "Repair summary: $($res | Out-String)"
Write-Output "Done."


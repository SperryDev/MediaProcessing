<#
Example: Rename-LivePhotos_example.ps1
Demonstrates detecting and renaming Apple Live Photo pairs by operating on a folder (non-CSV invocation).
Usage: .\Rename-LivePhotos_example.ps1 -Path 'C:\MyPhotos'

Examples:
    # Generate a CSV and rename Live Photo pairs
    .\Rename-LivePhotos_example.ps1 -Path 'C:\MyPhotos'

    # If you already have a CSV, run the module directly via Repair-MediaFiles:
    Repair-MediaFiles -Perf -Step Rename -SourcePath 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

$script:ExampleTempRoot = Join-Path $PSScriptRoot '..\test-data\tmp'
if (-not (Test-Path -LiteralPath $script:ExampleTempRoot)) {
    New-Item -Path $script:ExampleTempRoot -ItemType Directory -Force | Out-Null
}

Write-Output "Starting Rename Live Photos example for path: $Path"
$debugOut = Join-Path $script:ExampleTempRoot 'rename_livephotos_example_debug.txt'
'' | Out-File -FilePath $debugOut -Encoding UTF8 -Force
$sanityPath = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$false -RequireExifTool:$false -DebugOut $debugOut
if (-not $ok) { exit 1 }

Write-Output "Renaming Live Photos..."
try {
    $ren = Repair-MediaFiles -Perf -Step Rename -SourcePath $Path
    "DEBUG: Rename result: $($ren | Out-String)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
}
catch {
    "DEBUG: Rename failed: $($_.Exception.Message)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
}
Write-Output "Done."


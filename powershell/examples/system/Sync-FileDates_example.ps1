<#
Example: Sync-FileDates_example.ps1
Demonstrates synchronizing filesystem timestamps to EXIF dates using `Repair-MediaFiles -Perf -Step Sync`.
Usage: .\Sync-FileDates_example.ps1 -Path 'C:\MyPhotos'

Examples:
    # Folder-based invocation (scans folder for EXIF data)
    .\Sync-FileDates_example.ps1 -Path 'C:\MyPhotos'

    # Use the public entrypoint to synchronize timestamps
    .\Sync-FileDates_example.ps1 -Path 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = ".",
    [Parameter(Mandatory = $false)][switch]$UseBatch
)

$sanityPath = Join-Path $PSScriptRoot '..\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

Write-Output "Starting Sync-FileDates example for path: $Path (UseBatch: $UseBatch)"

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$false -RequireExifTool
if (-not $ok) { exit 1 }

$res = Repair-MediaFiles -Perf -Step Sync -SourcePath $Path
Write-Output "Sync result: $($res | Out-String)"

Write-Output "Done."



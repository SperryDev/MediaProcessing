<#
Example: Rename-Screenshots_example.ps1
Demonstrates renaming screenshot image files by operating on a folder (non-CSV invocation).
Usage: .\Rename-Screenshots_example.ps1 -Path 'C:\MyPhotos'

Examples:
    # Rename screenshots in the folder (preferred):
    .\Rename-Screenshots_example.ps1 -Path 'C:\MyPhotos'

    # If you already have a JSON batch, run the module directly through the public entrypoint:
    Repair-MediaFiles -Perf -Step Screenshots -SourcePath 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

$sanityPath = Join-Path $PSScriptRoot '..\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

Write-Output "Starting Rename Screenshots example for path: $Path"

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$false -RequireExifTool:$false
if (-not $ok) { exit 1 }

Write-Output "Renaming screenshots..."
$ren = Repair-MediaFiles -Perf -Step Screenshots -SourcePath $Path
Write-Output "Rename result: $($ren | Out-String)"
Write-Output "Done."



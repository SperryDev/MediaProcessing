<#
Example: Check-Integrity_example.ps1
Demonstrates scanning a folder for corrupted files and moving them into a `Corrupt` subfolder.
Usage: .\Check-Integrity_example.ps1 -Path 'C:\MyPhotos'

Examples:
    # Run integrity check on a folder (default Corrupt subfolder)
    .\Check-Integrity_example.ps1 -Path 'C:\MyPhotos'

    # Move corrupt items to a custom folder:
    .\Check-Integrity_example.ps1 -Path 'C:\MyPhotos' ; Repair-MediaFiles -Perf -Step Integrity -SourcePath 'C:\MyPhotos'

    # Call module directly if you already have a batch file:
    Repair-MediaFiles -Perf -Step Integrity -SourcePath 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

$sanityPath = Join-Path $PSScriptRoot '..\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

# make sure the module is loaded; do not force reload if already imported
$modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
if ((Test-Path -LiteralPath $modulePath) -and -not (Get-Module -Name MediaProcessing)) {
    Import-Module -Name (Resolve-Path -LiteralPath $modulePath).Path -ErrorAction SilentlyContinue
}

Write-Output "Starting integrity-check example for path: $Path"

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$true -RequireExifTool:$false
if (-not $ok) { exit 1 }

$res = Repair-MediaFiles -Perf -Step Integrity -SourcePath $Path
Write-Output "Integrity batch: $res"
Write-Output "Done."



<#
Example: Rename-Screenshots_example.ps1
Demonstrates renaming screenshot image files by operating on a folder (non-CSV invocation).
Usage: .\Rename-Screenshots_example.ps1 -Path 'C:\MyPhotos'

Examples:
    # Rename screenshots in the folder (preferred):
    .\Rename-Screenshots_example.ps1 -Path 'C:\MyPhotos'

    # If you already have a JSON batch, run the module directly via Repair-MediaFiles:
    Repair-MediaFiles -Perf -Step Screenshots -SourcePath 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

# Ensure module is loaded so example can call module functions
try {
    if (-not (Get-Module -Name MediaProcessing)) {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        if (Test-Path -LiteralPath $modulePath) {
            Import-Module -Name $modulePath -Force -ErrorAction Stop
        }
        elseif (Get-Module -ListAvailable -Name MediaProcessing) {
            Import-Module -Name MediaProcessing -DisableNameChecking -Force -ErrorAction Stop
        }
        else {
            Write-Warning 'MediaProcessing module not found; example may fail.'
        }
    }
}
catch {
    Write-Warning "Failed to import MediaProcessing module: $($_.Exception.Message)"
}

Write-Output "Starting Rename Screenshots example for path: $Path"

$sanityPath = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }
$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$false -RequireExifTool:$false
if (-not $ok) { exit 1 }

Write-Output "Renaming screenshots..."
$ren = Repair-MediaFiles -Perf -Step Screenshots -SourcePath $Path
Write-Output "Rename result: $($ren | Out-String)"
Write-Output "Done."


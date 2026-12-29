<#
Example: Check-Integrity_example.ps1
Demonstrates scanning a folder for corrupted files and moving them into a `Corrupt` subfolder.
Usage: .\Check-Integrity_example.ps1 -Path 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

# ensure module loaded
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

Write-Output "Starting integrity-check example for path: $Path"

$sanityPath = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$true -RequireExifTool:$false
if (-not $ok) { exit 1 }

$res = Repair-MediaFiles -Perf -Step Integrity -SourcePath $Path
Write-Output "Integrity batch: $res"
Write-Output "Done."


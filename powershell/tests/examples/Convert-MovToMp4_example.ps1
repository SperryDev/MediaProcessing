<#
Example: Convert-MovToMp4_example.ps1
Demonstrates converting MOV files to MP4 using `Repair-MediaFiles -Perf -Step Convert`.
Usage: .\Convert-MovToMp4_example.ps1 -Path 'C:\MyPhotos' [-DeleteOriginal]

Note: test-data copy preserves behavior but uses relative sanity-checks path.
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = ".",
    [Parameter(Mandatory = $false)][switch]$DeleteOriginal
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

Write-Output "Starting Convert MOV example for path: $Path"

$sanityPath = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$true -RequireExifTool:$false
if (-not $ok) { exit 1 }

$res = Convert-MovToMp4 -Path $Path -DeleteOriginal:$DeleteOriginal
Write-Output "Conversion summary: $($res | Out-String)"
Write-Output "Done."


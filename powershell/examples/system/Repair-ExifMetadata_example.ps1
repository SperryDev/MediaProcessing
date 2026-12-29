<#
Example: Repair-ExifMetadata_example.ps1
Demonstrates repairing/fixing EXIF metadata using Repair-MediaFiles -Perf -Step Repair.
Usage: .\Repair-ExifMetadata_example.ps1 -Path 'C:\MyPhotos'

Examples:
    # Repair using a generated JSON batch from the given folder
    .\Repair-ExifMetadata_example.ps1 -Path 'C:\MyPhotos'

    # Or call the module directly with a pre-generated JSON batch:
    Repair-MediaFiles -Perf -Step Repair -SourcePath 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

function Setup {
    $sanityPath = Join-Path $PSScriptRoot '..\sanity-checks.ps1'
    if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }
    $helpersPath = Join-Path $PSScriptRoot '..\example-helpers.ps1'
    if (Test-Path -LiteralPath $helpersPath) { . $helpersPath }

    $script:debugOut = script:Initialize-ExampleDebugOut

    $Path = script:Get-ExampleSourcePath -Path $Path

    Write-Output "Starting Repair EXIF example for path: $Path"

    $ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$false -RequireExifTool
    if (-not $ok) {
        if (-not (Test-Path -LiteralPath $Path)) { exit 1 }
        if (-not (Get-Command -Name 'exiftool' -ErrorAction SilentlyContinue)) { exit 0 }
        exit 1
    }
}

function Run {
    $res = Repair-MediaFiles -Perf -Step Repair -SourcePath $Path
    Write-Output "Repair summary: $($res | Out-String)"
    if ($res.UpdatedFiles -gt 0) {
        Write-Output "Updated $($res.UpdatedFiles) file(s). Batch updated at: $($res.BatchJsonPath)"
        $batch = (Get-Content -LiteralPath $res.BatchJsonPath -Raw) | ConvertFrom-Json
        $allFiles = $batch.folders | ForEach-Object { $_.files }
        $updated = $allFiles | Where-Object { $null -ne $_.updatedMeta }
        Write-Output "Files with updated meta:"
        $updated | Select-Object originalFileName, updatedMeta | Format-Table -AutoSize
    }
    Write-Output "Done."
}

Setup
Run



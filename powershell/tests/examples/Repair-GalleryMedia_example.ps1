<#
Example: Repair-GalleryMedia_example.ps1
Full example: run the canonical gallery import pipeline through `Repair-MediaFiles` (EXIF repair, MOV→MP4 conversion, date sync, and renaming).
Usage: .\Repair-GalleryMedia_example.ps1 -Path 'C:\MyPhotos'

Note: test-data copy preserves behavior but uses relative sanity-checks path.
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

$script:ExampleTempRoot = Join-Path $PSScriptRoot '..\test-data\tmp'
if (-not (Test-Path -LiteralPath $script:ExampleTempRoot)) {
    New-Item -Path $script:ExampleTempRoot -ItemType Directory -Force | Out-Null
}

function Get-ExampleEstimatedProcessingBytes {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath
    )

    [int64]$totalBytes = 0
    try {
        $files = @(Get-ChildItem -LiteralPath $SourcePath -File -Recurse -ErrorAction Stop)
        foreach ($file in $files) {
            try { $totalBytes += $file.Length }
            catch { Write-Verbose "Get-ExampleEstimatedProcessingBytes: file length query failed for $($file.FullName): $($_.Exception.Message)" }
        }
    }
    catch { Write-Verbose "Get-ExampleEstimatedProcessingBytes: directory scan failed for ${SourcePath}: $($_.Exception.Message)" }

    return $totalBytes
}

function Format-ExampleFileSize {
    param(
        [Parameter(Mandatory = $true)][Int64]$Bytes
    )

    if (Get-Command -Name Format-FileSize -ErrorAction SilentlyContinue) {
        return (Format-FileSize -Bytes $Bytes)
    }

    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N2} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

# Example debug output file (tests assert on this)
$debugOut = Join-Path $script:ExampleTempRoot 'example_output_debug.txt'
'' | Out-File -FilePath $debugOut -Encoding UTF8 -Force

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

Write-Output "Starting gallery import example for path: $Path"

$sanityPath = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

$ok = Ensure-ExamplePrereqs -Path $Path -RequireExifTool
if (-not $ok) { exit 1 }

$estimatedProcessingBytes = Get-ExampleEstimatedProcessingBytes -SourcePath $Path
Write-Output ("Estimated processing size: {0} ({1} bytes)" -f (Format-ExampleFileSize -Bytes $estimatedProcessingBytes), $estimatedProcessingBytes)

$requestedWorkingBytes = [int64][math]::Ceiling($estimatedProcessingBytes * 1.5)
Write-Output ("RAM disk cap for this example run: {0} ({1} bytes, 1.5x working space)" -f (Format-ExampleFileSize -Bytes $requestedWorkingBytes), $requestedWorkingBytes)

try {
    $cleanArgs = @{ SourcePath = $Path; Perf = $true }
    $result = Repair-MediaFiles @cleanArgs
    Write-Debug "Pipeline complete: ExtensionsFixed=$($result.ExtensionsFixed) ExifRepaired=$($result.ExifRepaired) Converted=$($result.Converted) DatesSynced=$($result.DatesSynced) PhotosRenamed=$($result.PhotosRenamed) VideosRenamed=$($result.VideosRenamed) LivePhotosRenamed=$($result.LivePhotosRenamed) Errors=$($result.Errors)"
    "Pipeline result: $($result | ConvertTo-Json -Depth 5 -Compress)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
}
catch {
    "Gallery import failed: $($_.Exception.Message)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
    throw
}
Write-Debug "Done."


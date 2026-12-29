<#
Example: Repair-SnapchatMetadata_downloaded_example.ps1
Runs the Snapchat import pipeline against a real downloaded Snapchat export at E:\snap_test\download_test.

The path may contain either an already-extracted export folder structure (memories/, chat_media/, json/)
or a single Snapchat export ZIP file. When a ZIP is found and the expected subfolders are absent it is
extracted in-place before the pipeline runs.

Usage:
  .\Repair-SnapchatMetadata_downloaded_example.ps1
  .\Repair-SnapchatMetadata_downloaded_example.ps1 -SnapchatExportPath 'E:\snap_test\download_test' -DestDir 'E:\snap_test\output'
#>
param(
    [Parameter(Mandatory = $false)][string]$SnapchatExportPath = 'E:/integration_tests/snap_test/download_test',
    [Parameter(Mandatory = $false)][string]$DestDir = 'E:/integration_tests/dest'
)

$script:ExampleTempRoot = Join-Path $PSScriptRoot '..\test-data\tmp'
if (-not (Test-Path -LiteralPath $script:ExampleTempRoot)) {
    New-Item -Path $script:ExampleTempRoot -ItemType Directory -Force | Out-Null
}

# Debug output file (integration tests assert on this)
$debugOut = Join-Path $script:ExampleTempRoot 'example_snap_downloaded_output_debug.txt'
'' | Out-File -FilePath $debugOut -Encoding UTF8 -Force

# ---- Module load ----------------------------------------------------------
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

# ---- Validate source path -------------------------------------------------
if (-not (Test-Path -LiteralPath $SnapchatExportPath)) {
    Write-Warning "SnapchatExportPath '$SnapchatExportPath' does not exist. Skipping."
    "SKIPPED: path not found" | Out-File -FilePath $debugOut -Append -Encoding UTF8
    return
}

# ---- ZIP detection and extraction -----------------------------------------
# Check whether the expected export structure is already present.
$memoriesDir = Join-Path $SnapchatExportPath 'memories'
$jsonDir     = Join-Path $SnapchatExportPath 'json'
$alreadyExtracted = (Test-Path -LiteralPath $memoriesDir) -or (Test-Path -LiteralPath $jsonDir)

if (-not $alreadyExtracted) {
    # Look for a single Snapchat export ZIP anywhere directly under the path.
    $zips = @(Get-ChildItem -LiteralPath $SnapchatExportPath -Filter '*.zip' -File -ErrorAction SilentlyContinue)
    if ($zips.Count -gt 0) {
        $zip = $zips[0]
        Write-Output "Export not yet extracted. Extracting '$($zip.Name)' to '$SnapchatExportPath' ..."
        "ZIP extracted: $($zip.FullName)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
        try {
            Expand-Archive -Path $zip.FullName -DestinationPath $SnapchatExportPath -Force
            Write-Output "Extraction complete."
        }
        catch {
            "Extraction failed: $($_.Exception.Message)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
            throw "Failed to extract '$($zip.FullName)': $($_.Exception.Message)"
        }
    }
    else {
        Write-Warning "No memories/ or json/ subfolder found and no ZIP present in '$SnapchatExportPath'."
        "SKIPPED: no export structure and no ZIP found" | Out-File -FilePath $debugOut -Append -Encoding UTF8
        return
    }
}
else {
    Write-Output "Export already extracted at '$SnapchatExportPath'."
    "Already extracted" | Out-File -FilePath $debugOut -Append -Encoding UTF8
}

# ---- Default DestDir under same parent ------------------------------------
if (-not $DestDir) {
    $DestDir = Join-Path (Split-Path $SnapchatExportPath -Parent) 'download_test_output'
}

Write-Output "Starting Snapchat import example (downloaded)"
Write-Output "  SnapchatExportPath : $SnapchatExportPath"
Write-Output "  DestDir            : $DestDir"

try {
    $result = Repair-MediaFiles -Perf -Pipeline snapchat -SourcePath $SnapchatExportPath -DestDir $DestDir
    Write-Output ("Result: MemoriesProcessed={0} ChatMediaProcessed={1} GalleryProcessed={2} OrphansRenamed={3} GPSEmbedded={4} Converted={5} Errors={6}" -f
        $result.MemoriesProcessed, $result.ChatMediaProcessed, $result.GalleryProcessed,
        $result.OrphansRenamed, $result.GPSEmbedded, $result.Converted, $result.Errors)
    Write-Debug "Pipeline result: $($result | ConvertTo-Json -Depth 5 -Compress)"
    "Pipeline result: $($result | ConvertTo-Json -Depth 5 -Compress)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
}
catch {
    "Snapchat import failed: $($_.Exception.Message)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
    throw
}
Write-Debug "Done."


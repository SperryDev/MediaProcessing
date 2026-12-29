<#
Example: Repair-SnapchatMetadata_example.ps1
Enriches Snapchat export files with metadata from memories_history.json and chat_history.json.
Usage: .\Repair-SnapchatMetadata_example.ps1 [-SnapchatExportPath <path>] [-DestDir <path>]

Defaults point at the built-in test fixture under tests/test-data/snap/ so the
script can be run without arguments for a quick smoke test.
#>
param(
    [Parameter(Mandatory = $false)][string]$SnapchatExportPath,
    [Parameter(Mandatory = $false)][string]$DestDir
)

$script:ExampleTempRoot = Join-Path $PSScriptRoot '..\test-data\tmp'
if (-not (Test-Path -LiteralPath $script:ExampleTempRoot)) {
    New-Item -Path $script:ExampleTempRoot -ItemType Directory -Force | Out-Null
}

# Example debug output file (integration tests assert on this)
$debugOut = Join-Path $script:ExampleTempRoot 'example_snap_output_debug.txt'
'' | Out-File -FilePath $debugOut -Encoding UTF8 -Force

# Ensure module is loaded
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

# Default paths point at the test fixture so the script runs stand-alone
$testSnapRoot = Join-Path $PSScriptRoot '..\..\tests\test-data\snap'
if (-not (Test-Path -LiteralPath $testSnapRoot)) {
    $testSnapRoot = Join-Path $PSScriptRoot '..\test-data\snap'
}

if (-not $SnapchatExportPath) { $SnapchatExportPath = $testSnapRoot }

# Restore test-data from zip if it was cleaned up
$snapZip = Join-Path $testSnapRoot 'raw\snap.zip'
$memoriesDir = Join-Path $SnapchatExportPath 'memories'
if ((-not (Test-Path -LiteralPath $memoriesDir)) -and (Test-Path -LiteralPath $snapZip)) {
    Write-Output "Restoring snap test-data from $snapZip ..."
    Expand-Archive -Path $snapZip -DestinationPath $testSnapRoot -Force
}

# Default DestDir to a subfolder under TEMP
if (-not $DestDir) {
    $DestDir = Join-Path $script:ExampleTempRoot ('snap_example_out_{0}' -f [guid]::NewGuid().ToString())
}

Write-Output "Starting Snapchat pipeline example"
Write-Output "  SnapchatExportPath : $SnapchatExportPath"
Write-Output "  DestDir            : $DestDir"

try {
    $result = Repair-MediaFiles -Perf -Pipeline snapchat -SourcePath $SnapchatExportPath -DestDir $DestDir
    Write-Output ("Result: MemoriesProcessed={0} ChatMediaProcessed={1} GalleryProcessed={2} GPSEmbedded={3} Errors={4}" -f `
        $result.MemoriesProcessed, $result.ChatMediaProcessed,
        $result.GalleryProcessed, $result.GPSEmbedded, $result.Errors)
    Write-Debug "Pipeline result: $($result | ConvertTo-Json -Depth 5 -Compress)"
    "Pipeline result: $($result | ConvertTo-Json -Depth 5 -Compress)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
}
catch {
    "Snapchat pipeline failed: $($_.Exception.Message)" | Out-File -FilePath $debugOut -Append -Encoding UTF8
    throw
}
Write-Debug "Done."


<#
Example: Repair-SnapchatMetadata_example.ps1
Enriches and processes Snapchat export files using the full media pipeline.

Usage:
    # Provide a custom unzipped export folder (memories + chat media only)
    .\Repair-SnapchatMetadata_example.ps1 -SnapchatExportPath 'C:\Snapchat\export' -DestDir 'E:\dest'

    # Provide a folder of Snapchat export .zip files (extracted automatically)
    .\Repair-SnapchatMetadata_example.ps1 -SnapchatExportPath 'C:\Snapchat\zips' -DestDir 'E:\dest'

    # Process an iCloud/iMazing Snapchat camera-roll folder only (no export needed)
    .\Repair-SnapchatMetadata_example.ps1 -ICloudGalleryPath 'E:\snap_gallery' -DestDir 'E:\dest'

    # Process both export and gallery together
    .\Repair-SnapchatMetadata_example.ps1 -SnapchatExportPath 'C:\Snapchat\export' -ICloudGalleryPath 'E:\snap_gallery' -DestDir 'E:\dest'

    # -DestDir is required — processed files land in <DestDir>/snapchat
    # Pipeline behaviour (geocoding, re-encode, etc.) is controlled via Global-Batch.json steps.*
#>
param(
    [Parameter(Mandatory = $false)][string]$SnapchatExportPath = '',
    [Parameter(Mandatory = $false)][string]$JsonPath,
    [Parameter(Mandatory = $false)][string]$ICloudGalleryPath,
    [Parameter(Mandatory = $true)][string]$DestDir = ''
)

function Setup {
    $sanityPath = Join-Path $PSScriptRoot 'sanity-checks.ps1'
    if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }
    $helpersPath = Join-Path $PSScriptRoot 'example-helpers.ps1'
    if (Test-Path -LiteralPath $helpersPath) { . $helpersPath }

    if (-not [string]::IsNullOrWhiteSpace($SnapchatExportPath)) { $SnapchatExportPath = script:Resolve-InputPath $SnapchatExportPath }
    if (-not [string]::IsNullOrWhiteSpace($ICloudGalleryPath))  { $ICloudGalleryPath  = script:Resolve-InputPath $ICloudGalleryPath }
    $DestDir = script:Get-ExampleDestDir -DestDir $DestDir -ExampleName 'snapchat'

    if ([string]::IsNullOrWhiteSpace($SnapchatExportPath) -and [string]::IsNullOrWhiteSpace($ICloudGalleryPath)) {
        Write-Error 'Provide at least one of -SnapchatExportPath or -ICloudGalleryPath.'
        exit 1
    }

    $script:resolvedExport = $null
    if (-not [string]::IsNullOrWhiteSpace($SnapchatExportPath)) {
        $exportExists = [System.IO.Directory]::Exists($SnapchatExportPath) -or
                        [System.IO.File]::Exists($SnapchatExportPath) -or
                        (Test-Path -LiteralPath $SnapchatExportPath)
        if ($exportExists) {
            $script:resolvedExport = $SnapchatExportPath
        }
        elseif ([string]::IsNullOrWhiteSpace($ICloudGalleryPath)) {
            Write-Error "SnapchatExportPath '$SnapchatExportPath' not found. Aborting."
            exit 1
        }
        else {
            Write-Warning "SnapchatExportPath '$SnapchatExportPath' not found — proceeding with gallery only."
        }
    }

    $script:resolvedGallery = if (-not [string]::IsNullOrWhiteSpace($ICloudGalleryPath)) { $ICloudGalleryPath } else { $null }

    $prereqPath = if ($script:resolvedExport) { $script:resolvedExport } else { $script:resolvedGallery }
    $ok = Ensure-ExamplePrereqs -Path $prereqPath -RequireExifTool
    if (-not $ok) { exit 1 }

    script:Assert-RepairMediaFilesAvailable
}

function Run {
    $sw = script:Start-ExampleTimer
    try {
        script:Write-ExampleLaunchHeader -ScriptName 'Repair-SnapchatMetadata' -BoundParameters $script:BoundParams
        $snapArgs = @{ DestDir = $DestDir; Perf = $true }
        if ($script:resolvedExport)   { $snapArgs.SourcePath        = $script:resolvedExport }
        if ($script:resolvedGallery)  { $snapArgs.ICloudGalleryPath = $script:resolvedGallery }
        if ($JsonPath)                { $snapArgs.JsonPath          = $JsonPath }
        $result = Repair-SnapchatMetadata @snapArgs

        Write-Output ('Repair-SnapchatMetadata complete: memories={0} chatMedia={1} gallery={2} orphans={3} gpsEmbedded={4} dupes={5} errors={6}' -f
            $result.MemoriesProcessed, $result.ChatMediaProcessed, $result.GalleryProcessed,
            $result.OrphansRenamed, $result.GPSEmbedded, $result.DuplicatesFound, $result.Errors)
    }
    catch { throw }
    finally { script:Write-ExampleElapsed -Timer $sw }
}

$script:BoundParams = $PSBoundParameters
Setup
Run

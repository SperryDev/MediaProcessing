
function Repair-MediaFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath = '.',
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$Perf,
        [Parameter(Mandatory = $false)]
        [ValidateSet('gallery', 'subgallery', 'snapchat', 'instagram', 'tiktok')]
        [string]$Pipeline = 'gallery',
        [Parameter(Mandatory = $false)][string]$GalleryName,
        [Parameter(Mandatory = $false)]
        [ValidateSet('Repair', 'Rename', 'Convert', 'Enrich', 'Sync', 'Thumbnail', 'Integrity', 'Nsfw', 'Screenshots')]
        [string]$Step
    )

    return Repair-MediaFilesInternal @PSBoundParameters
}

# Canonical implementations
# Many public functions were moved out of the monolithic module into dedicated
# `src/*.ps1` files. This module dot-sources those canonical script files via
# the `$scriptFunctions` list below — edit the corresponding `src/<name>.ps1`
# file when changing implementation. Compatibility wrappers (CSV-first names)
# remain in their own scripts where applicable.
# See `src/` for implementation locations (e.g. CommonFunctions.ps1, BatchJson.ps1,
# RepairExifMetadata.ps1, InvokeFFmpeg.ps1, Rename-Files.ps1, etc.

# See src/RepairExifMetadata.ps1 for the full implementation.

# `Get-FolderSize` (canonical implementation) moved to `src/CommonFunctions.ps1` — use that helper for folder-size calculations.

# `Test-ExifToolAvailable` moved to `src/CommonFunctions.ps1` — use the canonical availability check there.

# `Test-FFmpegAvailable` moved to `src/CommonFunctions.ps1` — use that canonical helper for FFmpeg detection.

# `Test-IsSSD` moved to `src/CommonFunctions.ps1` — use the canonical helper there.

# Copy-FilesToTemp delegated to `src/BatchJson.ps1` — single canonical implementation lives there.
# See: src/BatchJson.ps1

# Test-IsAdmin delegated to `src/CommonFunctions.ps1` — single canonical implementation lives there.

<#
    .SYNOPSIS
    Removes an ImDisk RAM disk by drive letter.
    .PARAMETER DriveLetter
    Drive letter to remove (e.g., 'R' or 'R:').
    .OUTPUTS
    PSCustomObject { Success (bool), Error (string), Diagnostics (array) }
    #>
<#
    .SYNOPSIS
    Cleans up a processing temporary area allocated by New-ProcessingTempFolder.

    .PARAMETER TempResult
    The PSCustomObject returned from New-ProcessingTempFolder (preferred).

    .PARAMETER TempPath
    Alternative temp path to remove when TempResult not available.

    .PARAMETER RamDiskCreated
    Whether the temp area is backed by a RAM disk.

    .PARAMETER DriveLetter
    Drive letter of the RAM disk (e.g., 'R:' or 'R').
    .PARAMETER ClearEnvVarName
    Optional environment variable name to clear when matched (e.g., 'ConvertMovTempPath').

    .OUTPUTS
    PSCustomObject { Success(bool), Error(string), Diagnostics(array) }
    #>
# Set-IndexingDisabled moved to `src/BatchJson.ps1`.

# Get-ImageExtensionPattern delegated to CommonFunctions.psm1
# Implementation lives in: src/CommonFunctions.ps1


# Get-VideoExtensionPattern delegated to CommonFunctions.ps1
# Implementation lives in: src/CommonFunctions.ps1


# Format-FileSize delegated to CommonFunctions.ps1
# Implementation lives in: src/CommonFunctions.ps1

# Get-BaseNameWithoutNumberSuffix delegated to CommonFunctions.ps1
# Implementation lives in: src/CommonFunctions.ps1
# Test-ValidExifDate delegated to CommonFunctions.ps1
# Implementation lives in: src/CommonFunctions.ps1


# ConvertFrom-ExifDateString delegated to CommonFunctions.ps1
# See: src/CommonFunctions.ps1 for canonical implementation

# Get-ExifDateFromRow — canonical implementation in `src/helpers/CommonFunctions.ps1`.

# `Write-ProgressBatch` moved to `src/BatchJson.ps1` — single canonical implementation now lives there.

# Test-ExifDateFields — canonical implementation in `src/helpers/CommonFunctions.ps1` (full regex incl. Instagram sentinel).


# Module installation and repair helpers
# Canonical implementations for `Install-MediaProcessing` and `Repair-MediaProcessing`
# live in `src/helpers/system/InstallMediaProcessing.ps1` and are dot-sourced by
# the module loader via the `$scriptFunctions` list. The inline implementation was
# removed here to avoid duplicate definitions and keep a single source of truth.
# See `src/helpers/system/InstallMediaProcessing.ps1` for the full implementation.



# Dot-source script files to load function definitions
# `ProcessingTemp.ps1` contains RAM-disk / temp-folder helpers and must be sourced first.
$scriptFunctions = @(
    'helpers\system\SecurityScan.ps1',
    'helpers\system\FfmpegWrapper.ps1',
    'helpers\system\ImageMagickWrapper.ps1',
    'helpers\system\RawTherapeeWrapper.ps1',
    'helpers\system\CjxlWrapper.ps1',
    'helpers\system\LibVipsWrapper.ps1',
    'helpers\system\GpuDetection.ps1',
    'helpers\system\ProcessingTemp.ps1',
    'helpers\system\ArchiveUtilities.ps1',
    'helpers\system\PrereqHelpers.ps1',
    'helpers\system\GlobalSettings.ps1',
    'helpers\system\Logging.ps1',
    'helpers\system\ErrorReports.ps1',
    'helpers\system\OnnxInference.ps1',
    'helpers\system\ArtClassificationModel.ps1',
    'helpers\system\SceneClassificationModel.ps1',
    'helpers\system\OutfitClassificationModel.ps1',
    'helpers\system\LocalLlmWrapper.ps1',
    'helpers\system\ContentModeration.ps1',
    'helpers\system\FaceDetection.ps1',
    'helpers\system\ModelManager.ps1',
    'helpers\system\PrereqHelpers.ps1',
    'helpers\system\MediaUpgrade.ps1',
    'helpers\system\MediaValidation.ps1',
    'helpers\system\InstallMediaProcessing.ps1',
    'helpers\core\BatchJson.ps1',
    'helpers\core\CommonFunctions.ps1',
    'helpers\core\MetadataSchema.ps1',
    'helpers\core\MediaInputContext.ps1',
    'helpers\system\MetadataStore.ps1',
    'helpers\system\MetadataWriter.ps1',
    'helpers\core\ContentHash.ps1',
    'helpers\core\CameraLensLookup.ps1',
    'helpers\core\CrossBatchDuplicates.ps1',
    'helpers\core\GeocodingCache.ps1',
    'helpers\core\CameraNormalization.ps1',
    'helpers\core\CameraProfileManager.ps1',
    'helpers\core\ColorProfile.ps1',
    'steps\ConvertMovToMp4.ps1',
    'helpers\core\ImageConversionUtilities.ps1',
    'steps\ConvertStillMedia.ps1',
    'steps\ConvertRawToDng.ps1',
    'steps\Copy-ToTemp.ps1',
    'steps\Invoke-PipelineSetup.ps1',
    'steps\Copy-Back.ps1',
    'steps\Find-MediaDuplicates.ps1',
    'steps\Find-NearDuplicates.ps1',
    'helpers\core\NearDuplicateDetection.ps1',
    'steps\RepairExifMetadata.ps1',
    'helpers\core\MetadataEnrichment.ps1',
    'steps\EnrichMediaMetadata.ps1',
    'steps\RepairFileExtensions.ps1',
    'steps\Check-Integrity.ps1',
    'steps\Invoke-PipelineCleanup.ps1',
    'steps\Invoke-BatchCleanup.ps1',
    'helpers\core\SidecarGeneration.ps1',
    'steps\Write-MediaMetadata.ps1',
    'steps\Sync-StackMetadata.ps1',
    'steps\SyncFileDates.ps1',
    'steps\Rename-Files.ps1',
    'steps\AddEmbeddedThumbnail.ps1',
    'steps\Detect-NsfwImages.ps1',
    'steps\Detect-BlurImages.ps1',
    'steps\Detect-ArtMedia.ps1',
    'steps\Classify-SceneMedia.ps1',
    'steps\Detect-OutfitMedia.ps1',
    'helpers\core\AiEnrichment.ps1',
    'helpers\orchestrators\PipelineUtilities.ps1',
    'helpers\orchestrators\OrchestratorRuntime.ps1',
    'helpers\orchestrators\PipelineEngine.ps1',
    'helpers\orchestrators\GalleryMediaProcessing.ps1',
    'orchestrators\Repair-GalleryMedia.ps1',
    'Repair-MediaFiles.ps1',
    'Import-MediaFiles.ps1',
    'steps\InvokeUnzipMedia.ps1',
    'steps\Invoke-DefenderScan.ps1',
    'steps\Invoke-AiEnrichment.ps1',
    'steps\CrossLibraryDedup.ps1',
    'steps\Invoke-OutputLayout.ps1',
    'steps\Invoke-SessionBackfill.ps1',
    'helpers\orchestrators\SnapchatProcessing.ps1',
    'orchestrators\Repair-SnapchatMetadata.ps1',
    'helpers\orchestrators\InstagramProcessing.ps1',
    'orchestrators\Repair-InstagramMetadata.ps1',
    'helpers\orchestrators\TikTokProcessing.ps1',
    'orchestrators\Repair-TikTokMedia.ps1'
)

# Verify required DLLs are present — fail fast at module load rather than silently degrading.
$script:RequiredDlls = @('GeoTimeZone.dll', 'TimeZoneConverter.dll', 'MetadataExtractor.dll', 'XmpCore.dll')
$script:LibDir = Join-Path $PSScriptRoot 'requirements\lib'
if (-not (Test-Path -LiteralPath $script:LibDir)) {
    $script:LibDir = Join-Path $PSScriptRoot 'lib'
}
$script:MissingDlls = $script:RequiredDlls | Where-Object { -not (Test-Path -LiteralPath (Join-Path $script:LibDir $_)) }
if ($script:MissingDlls) {
    throw "MediaProcessing module: required DLL(s) missing from '$script:LibDir': $($script:MissingDlls -join ', '). Ensure all DLLs are present before importing the module."
}

# Load all scripts at import time so functions are in module scope.
$script:LoadedScriptBasenames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($__script in $scriptFunctions) {
    $__scriptPath = Join-Path $PSScriptRoot $__script
    if (-not (Test-Path -LiteralPath $__scriptPath)) {
        throw "MediaProcessing module: required script file missing: $__scriptPath"
    }
    try {
        . $__scriptPath
        [void]$script:LoadedScriptBasenames.Add([System.IO.Path]::GetFileName($__script))
    }
    catch {
        throw "MediaProcessing module: failed to load '$__scriptPath': $($_.Exception.Message)"
    }
}
Remove-Variable __script, __scriptPath -ErrorAction SilentlyContinue

function Get-MediaProcessingScriptSet {
    param([string]$Step)
    return [string[]]$script:LoadedScriptBasenames
}

Export-ModuleMember -Function @('Repair-MediaFiles')


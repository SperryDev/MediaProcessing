<#
.SYNOPSIS
    Enriches and processes Snapchat export files with metadata from Snapchat's
    JSON data export, then runs the full media-processing pipeline.

.DESCRIPTION
    Accepts either a Snapchat data-export folder (already unzipped, containing
    memories/, chat_media/, and json/ subdirectories) or a folder of Snapchat
    export .zip files.  When zips are provided they are extracted first,
    handling filename conflicts by appending -1, -2, etc. before the extension.

    Processing modes (run in sequence when paths are supplied):

    1. memories/ folder — matches files by UUID embedded in the filename
       (YYYY-MM-DD_UUID-main.ext / YYYY-MM-DD_UUID-overlay.ext) to
       memories_history.json.  Embeds DateTimeOriginal, GPS coordinates,
       media-type keyword, and source/rights tags.  Both main and overlay files
       of a pair are included; the final name carries a -main / -overlay suffix.

    2. chat_media/ folder — matches files by the base64 Media ID in the filename
       (YYYY-MM-DD_b~<id>.ext) to chat_history.json entries (pipe-separated
       Media IDs field).  Embeds DateTimeOriginal, message Content as
       XMP-dc:Description, Sent/Received keyword, Was Saved keyword when
       applicable, and the conversation partner's username as a keyword.

    3. ICloudGalleryPath — an iCloud/iMazing export treated as a memories-only
       source: matched to memories_history.json by UUID or datetime stem, then
       run through the full pipeline.

    Files that cannot be matched to any JSON entry are renamed with the
    standard Snapchat prefix and a warning is written to the console and log.

    After all folders are processed a cross-folder deduplication sweep runs
    over the entire export root, prioritising copies in memories/ and
    chat_media/ over gallery copies.

.PARAMETER SnapchatExportPath
    Path to either:
    a) A folder containing Snapchat export .zip files (extracted automatically)
    b) An already-unzipped Snapchat export folder (containing memories/,
       chat_media/, and/or json/ subdirectories)

.PARAMETER JsonPath
    Optional override for the Snapchat json/ folder. If omitted, derived as
    <SnapchatExportPath>/json.  Required when only -ICloudGalleryPath is used.

.PARAMETER ICloudGalleryPath
    Optional.  Path to an iCloud/iMazing export of Snapchat camera-roll files.
    Matched to memories_history.json by UUID or datetime stem and run through
    the full pipeline.

.PARAMETER OutputLayout
    Controls how processed files are organised under <DestDir>/snapchat and
    which sidecar format is generated alongside each media file.
    When omitted (default), the layout is read from DestDir/batches/Global-Batch.json
    (processing.outputLayout), then from the batch file's settings.outputLayout, then
    defaults to 'PhotoPrism'.
    'PhotoPrism'      — flat layout; ExifTool JSON sidecars (<basename>.json).
    'Flat'            — identical to PhotoPrism; generic flat layout, ExifTool JSON sidecars.
    'Lightroom'       — flat layout; XMP + Google Photos JSON sidecars.
    'GooglePhotos'    — flat layout; Google Photos JSON sidecars (<file.ext>.json).
    'MicrosoftPhotos' — flat layout; no sidecars generated.
    'ByMode'          — files are placed in <DestDir>/snapchat/memories, /chat_media,
                        or /gallery depending on section; no sidecars generated.

.PARAMETER SkipGeocoding
    Skips GPS → location-name resolution. GPS coordinates are still embedded;
    only the Nominatim city/country lookup is skipped.

.OUTPUTS
    PSCustomObject with:
        MemoriesProcessed   -- files processed from memories/ folder
        ChatMediaProcessed  -- files processed from chat_media/ folder
        GalleryProcessed    -- files processed from ICloudGalleryPath
        OrphansRenamed      -- unmatched files renamed with Snapchat prefix
        OverlayFilesFound   -- memories overlay files included
        GPSEmbedded         -- files that received GPS coordinates
        DuplicatesFound     -- duplicate files quarantined
        CorruptDetected     -- corrupt files quarantined
        ExifRepaired        -- EXIF dates/timestamps repaired
        LivePhotosPaired    -- HEIC+MOV Live Photo pairs identified
        Converted           -- MOV→MP4 conversions
        StillConverted      -- HEIC→JPEG conversions
        ScreenshotsRenamed  -- screenshots renamed
        DatesSynced         -- filesystem timestamps synced to EXIF
        Errors              -- count of non-fatal errors
        BatchJsonPath       -- path to last Snapchat-Global-Batch.json
#>

# ---------------------------------------------------------------------------
# Private helpers
# ---------------------------------------------------------------------------

function Resolve-SnapchatGalleryDir {
    # Plans and (where safe to do now) begins gallery ZIP extraction.
    # Deferred and batched extractions are noted but not executed here — the
    # dispatchGallery scriptblock handles those at run time after the export
    # sections have cleared the RAM disk.
    # Returns {GalleryDir, GalleryBatched, GalleryZipBatches, GalExtDest}.
    param(
        [Parameter(Mandatory = $true)][string]$ICloudGalleryPath,
        [Parameter(Mandatory = $false)][object]$GalleryZipFile,
        [Parameter(Mandatory = $false)][long]$GalleryZipUncompressedBytes,
        [Parameter(Mandatory = $false)][object]$TempAlloc
    )

    if (-not ([System.IO.Directory]::Exists($ICloudGalleryPath) -or
              (Test-Path -LiteralPath $ICloudGalleryPath -PathType Container))) {
        Write-Warning "Repair-SnapchatMedia: ICloudGalleryPath '$ICloudGalleryPath' not found — gallery mode skipped. Verify the folder exists and is accessible."
        return $null
    }

    $galleryDir         = $ICloudGalleryPath
    $galleryBatched     = $false
    $galleryZipBatches  = $null
    $galExtDest         = $null

    if ($null -ne $GalleryZipFile) {
        $galNeededMB = [math]::Round($GalleryZipUncompressedBytes / 1MB, 0)
        $galExtDest  = $galleryDir   # fallback: in-place

        if ($TempAlloc -and $TempAlloc.Success -and $TempAlloc.TempPath) {
            $totalRamDiskBytes = [long]0
            try {
                $driveRoot  = [System.IO.Path]::GetPathRoot($TempAlloc.TempPath)
                $driveInfo  = [System.IO.DriveInfo]::new($driveRoot)
                $totalRamDiskBytes = $driveInfo.TotalSize
            }
            catch { Write-Verbose "Resolve-SnapchatGalleryDir: could not query RAM disk total size: $_" }
            $estimatedFree = [long]([math]::Max($totalRamDiskBytes - 50MB, 0))

            if ($GalleryZipUncompressedBytes -le 0 -or $estimatedFree -ge $GalleryZipUncompressedBytes) {
                $galExtDest = [System.IO.Path]::Combine([System.IO.Path]::GetPathRoot($TempAlloc.TempPath).TrimEnd('\', '/'), 'GalleryExtract')
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -Message ("Gallery ZIP '$($GalleryZipFile.Name)' ($galNeededMB MB) will be extracted to RAM disk at '$galExtDest' after export sections complete (estimated free: $([math]::Round($estimatedFree/1MB,0)) MB).")
            }
            else {
                $galleryBatched    = $true
                $galExtDest        = [System.IO.Path]::Combine([System.IO.Path]::GetPathRoot($TempAlloc.TempPath).TrimEnd('\', '/'), 'GalleryExtract')
                $galleryZipBatches = Split-ZipEntriesBySize -ZipFiles @($GalleryZipFile.FullName) -BudgetBytes $estimatedFree
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -Message ("Gallery ZIP needs $galNeededMB MB but RAM disk has ~$([math]::Round($estimatedFree/1MB,0)) MB — will batch-extract in {0} batch(es) through RAM disk." -f $galleryZipBatches.Count)
                Write-Output ('  [Gallery ZIP] Will batch-extract in {0} batch(es) through RAM disk.' -f $galleryZipBatches.Count)
            }
        }
        else {
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                -Message "No RAM disk available — extracting gallery ZIP '$($GalleryZipFile.Name)' in-place."
        }

        if (-not $galleryBatched -and $galExtDest -ne $galleryDir) {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message "Gallery extraction deferred to Part 3 (destination: '$galExtDest')."
        }
        elseif (-not $galleryBatched) {
            try {
                Expand-Archive -Path $GalleryZipFile.FullName -DestinationPath $galExtDest -Force -ErrorAction Stop
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'Exception' -Function 'Repair-SnapchatMetadata' `
                    -Message "Gallery ZIP extraction failed: $($_.Exception.Message)"
            }
        }

        if (-not $galleryBatched -and $null -ne $galExtDest) {
            $galleryDir = if ($galExtDest -ne $ICloudGalleryPath) { $galExtDest } else { $galleryDir }
            $galleryDir = Get-GalleryMediaDir -Path $galleryDir
        }
    }

    return [PSCustomObject]@{
        GalleryDir         = $galleryDir
        GalleryBatched     = $galleryBatched
        GalleryZipBatches  = $galleryZipBatches
        GalExtDest         = $galExtDest
    }
}

# ---------------------------------------------------------------------------
# Public: Repair-SnapchatMedia
# ---------------------------------------------------------------------------
function Repair-SnapchatMedia {
    [CmdletBinding()]
    # PSReviewUnusedParameter: several outer params are captured by the $processFolder
    # scriptblock closure. PSScriptAnalyzer does not trace into nested scriptblocks.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    param(
        # Path to a Snapchat export folder (unzipped) or a folder of .zip files.
        [Parameter(Mandatory = $false)][string]$SourcePath,
        # Optional override for the json/ folder. Required when only
        # -ICloudGalleryPath is provided.
        [Parameter(Mandatory = $false)][string]$JsonPath,
        # Optional iCloud/iMazing Snapchat camera-roll folder.
        # Processed like memories: UUID/datetime-stem matching + full pipeline.
        [Parameter(Mandatory = $false)][string]$ICloudGalleryPath,
        # Destination directory. Processed files are written to <DestDir>/snapchat.
        # Original source files are removed after successful write-back.
        # Pass an empty string '' only when called programmatically as an in-place sub-step.
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$Perf
    )
    # Operational params removed from public surface — resolved from global settings via ResolvedParams.
    $SkipGeocoding        = $false
    $DuplicatesFolder     = 'Duplicates'
    $CorruptFolder        = 'Corrupt'
    $SkipDedup            = $false
    $SkipIntegrity        = $false
    $ThrottleLimit        = 16
    $SkipJpegReencode     = $false
    $SkipWebPReencode     = $false
    $SkipPngReencode      = $false
    $SkipThumbnails       = $false
    $TempPath             = $null
    $VideoEncoderPreference = @()
    $OutputLayout         = ''

    $stats = @{
        MemoriesProcessed   = 0
        ChatMediaProcessed  = 0
        GalleryProcessed    = 0
        OrphansRenamed      = 0
        OverlayFilesFound   = 0
        GPSEmbedded         = 0
        MemoriesOrphans     = 0
        ChatOrphans         = 0
        GalleryOrphans      = 0
        MetadataEnriched    = 0
        DuplicatesFound     = 0
        CorruptDetected     = 0
        ExifRepaired        = 0
        LivePhotosPaired    = 0
        Converted           = 0
        StillConverted      = 0
        ThumbnailsEmbedded  = 0
        ScreenshotsRenamed  = 0
        DatesSynced         = 0
        BatchesConsolidated = 0
        Errors              = 0
        BatchJsonPath       = $null
    }
    $errorHandle = $null
    $errorReportRefs = [System.Collections.ArrayList]::new()

    # ---- Normalise path inputs: strip trailing separators and canonicalise via GetFullPath ----
    if (-not [string]::IsNullOrWhiteSpace($SourcePath)) { $SourcePath = [System.IO.Path]::GetFullPath($SourcePath.TrimEnd('/\')) }
    if (-not [string]::IsNullOrWhiteSpace($ICloudGalleryPath)) { $ICloudGalleryPath = [System.IO.Path]::GetFullPath($ICloudGalleryPath.TrimEnd('/\')) }
    if (-not [string]::IsNullOrWhiteSpace($DestDir)) { $DestDir = [System.IO.Path]::GetFullPath($DestDir.TrimEnd('/\')) }

    $SnapchatExportPath = $SourcePath

    # ---- Validate at least one path is provided ----------------------------------
    if ([string]::IsNullOrWhiteSpace($SnapchatExportPath) -and
        [string]::IsNullOrWhiteSpace($ICloudGalleryPath)) {
        throw 'Repair-SnapchatMedia: At least one of -SnapchatExportPath or -ICloudGalleryPath must be provided.'
    }

    # Initialize DestDir-backed settings and logging BEFORE the first log write so
    # F5/debug runs write into <DestDir>/logs rather than the current workspace root.
    $snapErrorOutputRoot = if ($DestDir) { Join-Path $DestDir 'error_reports' }
    elseif (-not [string]::IsNullOrWhiteSpace($SnapchatExportPath)) { Join-Path $SnapchatExportPath 'error_reports' }
    else { Join-Path (Get-Location).Path 'error_reports' }
    $loggingBasePath = if ($DestDir) {
        $DestDir
    }
    elseif (-not [string]::IsNullOrWhiteSpace($SnapchatExportPath)) {
        $SnapchatExportPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($ICloudGalleryPath)) {
        $ICloudGalleryPath
    }
    else {
        (Get-Location).Path
    }
    $orchContext = Start-OrchestratorRun `
        -Pipeline 'Repair-SnapchatMedia' `
        -DestDir $DestDir `
        -EstimatedBytes 536870912 `
        -IndexPaths @($DestDir) `
        -FunctionName 'Repair-SnapchatMedia' `
        -LoggingBasePath $loggingBasePath `
        -ErrorRoot $snapErrorOutputRoot `
        -BoundParameters $PSBoundParameters `
        -SkipThumbnails:$SkipThumbnails `
        -SkipTempAllocation
    $destCtx = $orchContext.DestCtx
    $errorHandle = $orchContext.ErrorHandle
    if ($orchContext.ResolvedParams) {
        $skipGeocoding          = $orchContext.ResolvedParams.SkipGeocoding
        $skipDedup              = $orchContext.ResolvedParams.SkipDedup
        $skipIntegrity          = $orchContext.ResolvedParams.SkipIntegrity
        $skipJpegReencode       = $orchContext.ResolvedParams.SkipJpegReencode
        $skipWebPReencode       = $orchContext.ResolvedParams.SkipWebPReencode
        $skipPngReencode        = $orchContext.ResolvedParams.SkipPngReencode
        $skipThumbnails         = $orchContext.ResolvedParams.SkipThumbnails
        $canDetectOutfits       = $orchContext.ResolvedParams.CanDetectOutfits
        $VideoEncoderPreference = $orchContext.ResolvedParams.VideoEncoderPreference
        $TempPath               = $orchContext.ResolvedParams.TempPath
    }
    $modelReadyState   = $orchContext.ModelReadyState
    $modelReserveBytes = $orchContext.ModelReserveBytes
    $caps              = $orchContext.Caps
    $skipNsfwDetection = $false
    if ($orchContext.ResolvedParams -and $orchContext.ResolvedParams.Contains('SkipNsfwDetection')) {
        $skipNsfwDetection = [bool]$orchContext.ResolvedParams.SkipNsfwDetection
    }

    # ---- Measure all pipeline inputs and pre-allocate RAM disk ------------------
    $__inputs = Measure-SnapchatInputs -SnapchatExportPath $SnapchatExportPath -ICloudGalleryPath $ICloudGalleryPath
    $__exportZipBytes     = $__inputs.ExportZipBytes
    $__galleryZipBytes    = $__inputs.GalleryZipBytes
    $__galleryZipFile     = $__inputs.GalleryZipFile
    $__exportHasMemories  = $__inputs.ExportHasMemories
    $__exportHasChatMedia = $__inputs.ExportHasChatMedia
    $__exportZips         = $__inputs.ExportZips
    $__ramNeededMB        = $__inputs.RamNeededMB

    $tempAlloc        = $null
    $__ramNeededBytes = [long]($__ramNeededMB * 1MB)
    if ($__ramNeededBytes -gt 0) {
        try {
            $tempAlloc = Get-ProcessingTempAllocation -RequiredBytes $__ramNeededBytes -BaseTempPath $TempPath -AllowFallbackLocal -ModelReserveBytes $modelReserveBytes
            if ($tempAlloc -and $tempAlloc.Success -and $tempAlloc.TempPath) {
                Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMedia' `
                    -Message "Pre-allocated $($tempAlloc.DiskType) at '$($tempAlloc.TempPath)' ($__ramNeededMB MB requested)."
                Write-Output "  Pre-allocated $($tempAlloc.DiskType) at '$($tempAlloc.TempPath)' ($__ramNeededMB MB requested)."
            }
            else {
                $__reason = if ($tempAlloc -and $tempAlloc.Error) { $tempAlloc.Error } else { 'unknown reason' }
                $__msg    = "RAM disk pre-allocation failed ($__reason) — ZIPs will extract in-place and sections will allocate temp individually."
                Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMedia' -Message $__msg
                Write-Output "  [RAM disk] $__msg"
                $tempAlloc = $null
            }
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'TempAllocFailed' -Function 'Repair-SnapchatMedia' `
                -Message "Pre-allocation failed: $($_.Exception.Message) — in-place fallback."
            $tempAlloc = $null
        }
    }
    Write-Output ''

    # ---- Resolve export root: extract ZIPs to RAM disk (or in-place) ----------
    $exportRoot           = $null
    $__exportDestPath     = ''
    $__usedSectionWiseExtraction = $false
    if (-not [string]::IsNullOrWhiteSpace($SnapchatExportPath)) {
        $__exportResult              = Resolve-SnapchatExportRoot `
            -SnapchatExportPath $SnapchatExportPath `
            -ExportZipBytes     $__exportZipBytes `
            -ExportZips         $__exportZips `
            -ExportHasMemories  $__exportHasMemories `
            -TempAlloc          $tempAlloc
        $exportRoot                  = $__exportResult.ExportRoot
        $__exportDestPath            = $__exportResult.ExportDestPath
        $__usedSectionWiseExtraction = $__exportResult.UsedSectionWiseExtraction
    }

    # ---- Resolve effective json/ path -------------------------------------------
    $effectiveJsonPath = $null
    if (-not [string]::IsNullOrWhiteSpace($JsonPath)) {
        $effectiveJsonPath = $JsonPath
    }
    elseif ($null -ne $exportRoot) {
        $candidate = Join-Path $exportRoot 'json'
        if (Test-Path -LiteralPath $candidate) { $effectiveJsonPath = $candidate }
    }
    if ($effectiveJsonPath -and -not (Test-Path -LiteralPath $effectiveJsonPath)) {
        Write-Verbose "Repair-SnapchatMedia: JsonPath '$effectiveJsonPath' not found — JSON metadata unavailable."
        $effectiveJsonPath = $null
    }

    # ---- Identify source directories --------------------------------------------
    $memoriesDir = $null
    $chatMediaDir = $null
    if ($null -ne $exportRoot) {
        $m = Join-Path $exportRoot 'memories'
        $c = Join-Path $exportRoot 'chat_media'
        if (Test-Path -LiteralPath $m) {
            $memoriesDir = $m
            if (Test-Path -LiteralPath (Join-Path $exportRoot 'downloads')) {
                # Prefer a populated downloads/ export when memories/ exists but contains no files.
                try {
                    $hasMemoryFiles = @(Get-ChildItem -LiteralPath $m -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1).Count -gt 0
                }
                catch {
                    $hasMemoryFiles = $false
                }
                if (-not $hasMemoryFiles) {
                    $memoriesDir = Join-Path $exportRoot 'downloads'
                }
            }
        }
        elseif (Test-Path -LiteralPath (Join-Path $exportRoot 'downloads')) {
            # Some Snapchat export versions name this folder 'downloads' instead of 'memories'.
            $memoriesDir = Join-Path $exportRoot 'downloads'
        }
        if (Test-Path -LiteralPath $c) {
            $chatMediaDir = $c
        }
        elseif ($__usedSectionWiseExtraction -and $__exportHasChatMedia) {
            # Section-wise extraction: chat_media/ hasn't been extracted yet (the background
            # runspace starts inside the outer try), but we pre-set the path now so that
            # $hasChatMedia and $sectionCount are correct for progress bar initialisation.
            $chatMediaDir = $c
        }
    }

    # ---- Gallery: extract ZIP to RAM disk (deferred if too large for batching) ---
    $galleryDir          = $null
    $__galleryBatched    = $false
    $__galleryZipBatches = $null
    $__galExtDest        = $null
    if (-not [string]::IsNullOrWhiteSpace($ICloudGalleryPath)) {
        $__galResult = Resolve-SnapchatGalleryDir `
            -ICloudGalleryPath           $ICloudGalleryPath `
            -GalleryZipFile              $__galleryZipFile `
            -GalleryZipUncompressedBytes $__galleryZipBytes `
            -TempAlloc                   $tempAlloc
        if ($null -ne $__galResult) {
            $galleryDir          = $__galResult.GalleryDir
            $__galleryBatched    = $__galResult.GalleryBatched
            $__galleryZipBatches = $__galResult.GalleryZipBatches
            $__galExtDest        = $__galResult.GalExtDest
        }
    }

    $hasMemories = $null -ne $memoriesDir
    $hasChatMedia = $null -ne $chatMediaDir
    $hasGallery = $null -ne $galleryDir

    if (-not $hasMemories -and -not $hasChatMedia -and -not $hasGallery) {
        throw 'Repair-SnapchatMedia: No source directories found. Provide a valid SnapchatExportPath or ICloudGalleryPath.'
    }

    # ---- Load memories_history.json → keyed by UUID and datetime stem -----------
    $memoriesMapUUID = @{}
    $memoriesMapStem = @{}
    if ($null -ne $effectiveJsonPath) {
        $__memMaps       = Import-SnapchatMemoriesMap -JsonDir $effectiveJsonPath -Stats $stats
        $memoriesMapUUID = $__memMaps.MapUUID
        $memoriesMapStem = $__memMaps.MapStem
    }

    # ---- Load chat_history.json → keyed by Media ID token ----------------------
    $chatMediaMap = @{}
    if ($null -ne $effectiveJsonPath) {
        $chatMediaMap = Import-SnapchatChatMap -JsonDir $effectiveJsonPath -Stats $stats
    }

    # ---- Pre-compute step total -------------------------------------------------
    $canConvertMov      = [bool]($caps.CanConvertMov)
    $canConvertStill    = [bool]($caps.CanConvertStill)
    $canEmbedThumbnails = [bool]($caps.CanEmbedThumbnails)
    $defenderAvailable  = [bool]($caps.DefenderAvailable)
    # Invoke-MediaPipeline now has 11 always-on steps (core rename/analysis/write/session flow).
    $sectionSteps = Get-PipelineStepCount -BaseCount 11 -SkipDedup ([bool]$skipDedup) -SkipIntegrity ([bool]$skipIntegrity) `
        -CanConvertMov $canConvertMov -CanConvertStill $canConvertStill -CanEmbedThumbnails $canEmbedThumbnails -CanDetectOutfits ([bool]$canDetectOutfits) -DefenderAvailable $defenderAvailable `
        -SkipNsfwDetection ([bool]$skipNsfwDetection)
    # $stepTotal and $stepIndex are reset per-section inside $processFolder.
    # The progress bar is also (re-)initialised per section there.
    $stepTotal = $sectionSteps
    $stepIndex = 0
    $cancelled = $false
    # Defender exclusion paths added during processing — removed unconditionally in outer finally.
    $defenderExclusionPaths = [System.Collections.ArrayList]::new()
    $defenderExclusionAdded = $false
    $__chatExtractTask = $null   # background runspace for section-wise chat_media/ extraction
    # $tempAlloc was pre-allocated in the setup block above; preserve the value here.
    $tempWorkDir = $null

    # DestDir-backed settings/logging were initialized before the first log write above.
    # Sidecar generation is deferred to Invoke-OutputLayout (post write-back); outputLayout
    # is resolved there from global settings or batch settings.outputLayout.

    # Suspend Windows Search indexing on all active source paths while pipeline runs.
    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
        -Action 'SuspendIndexing' -Message 'Suspending Windows Search indexing on source paths...'
    $indexStates = [System.Collections.ArrayList]::new()
    foreach ($__idxPath in @($exportRoot, $galleryDir) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique) {
        $__state = Suspend-FolderIndexing -Path $__idxPath
        [void]$indexStates.Add($__state)
    }

    $sectionCount = @($hasMemories, $hasChatMedia, $hasGallery) | Where-Object { $_ } | Measure-Object | Select-Object -ExpandProperty Count

    Register-ProcessingCancellationHandler
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Repair-SnapchatMedia' `
        -Message ("Starting Snapchat import. exportRoot='{0}' memories={1} chatMedia={2} gallery={3} stepsPerSection={4}." -f
        $exportRoot, $hasMemories, $hasChatMedia, $hasGallery, $sectionSteps)

    try {
        if (-not $canConvertMov) { Write-Verbose 'Repair-SnapchatMedia: FFmpeg unavailable — MOV→MP4 conversion skipped.' }
        if (-not $canConvertStill) { Write-Verbose 'Repair-SnapchatMedia: No image converter — still conversion skipped.' }

        # Build the preview batch description list from what's about to run.
        $__previewDescs = [System.Collections.ArrayList]::new()
        if ($hasMemories) { [void]$__previewDescs.Add('Memories') }
        if ($hasChatMedia) { [void]$__previewDescs.Add('Messages') }
        if ($hasGallery) {
            if ($__galleryBatched -and $null -ne $__galleryZipBatches -and $__galleryZipBatches.Count -gt 1) {
                for ($__pi = 1; $__pi -le $__galleryZipBatches.Count; $__pi++) {
                    [void]$__previewDescs.Add("Gallery ($__pi of $($__galleryZipBatches.Count))")
                }
            }
            else {
                [void]$__previewDescs.Add('Gallery')
            }
        }
        if ($__previewDescs.Count -gt 0) {
            Write-Output ("  Created {0} batch(es):" -f $__previewDescs.Count)
            for ($__pi = 0; $__pi -lt $__previewDescs.Count; $__pi++) {
                Write-Output ("    {0}) {1}" -f ($__pi + 1), $__previewDescs[$__pi])
            }
            Write-Output ''
        }

        Initialize-ChunkProgressBar -Label 'Repair-SnapchatMedia' -Total $sectionCount

        # ---- RAM disk: reuse the disk pre-allocated in the setup block above --------
        # All size measurement, user-facing table output, and RAM disk allocation were
        # performed before any ZIP extraction. Gallery ZIP extraction and subfolder descent
        # are also complete at this point. Just log the current allocation state.
        if ($tempAlloc -and $tempAlloc.Success -and $tempAlloc.TempPath) {
            $__onRam = [System.IO.Path]::GetPathRoot($tempAlloc.TempPath) -match '^[R-Z]:\\'
            $__diskType = if ($__onRam) { 'RAM disk' } else { 'local temp' }
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message "Using pre-allocated $__diskType at '$($tempAlloc.TempPath)'."
        }
        else {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message 'No pre-allocated disk — per-section allocations will manage temp individually.'
        }

        # ===========================================================================
        # Helper: process a single source directory through the full pipeline.
        # $mode: 'memories' | 'chat_media' | 'gallery'
        # ===========================================================================
        $processFolder = {
            param([string]$srcDir, [string]$mode, [string]$batchDescription = '')

            # Effective destination is computed once here and used throughout.
            # Batch JSON is written directly to this location from step 1 onward.
            $effectiveSnapDest = if ($null -ne $destCtx) { $destCtx.EffectivePath } elseif ($DestDir) { Get-OrchestratorEffectivePath -DestDir $DestDir -Pipeline 'Repair-SnapchatMedia' } else { $srcDir }
            $effectiveSnapSource = if ($DestDir) { script:Get-PipelineSourceRoot -DestDir $DestDir -Pipeline 'Repair-SnapchatMedia' } else { $null }
            if ($OutputLayout -eq 'ByMode') { $effectiveSnapDest = Join-Path $effectiveSnapDest $mode }

            # Each section gets its own progress bar so step counts stay meaningful.
            $stepIndex = 0
            $stepTotal = $sectionSteps
            $__barLabel = if (-not [string]::IsNullOrWhiteSpace($batchDescription)) { $batchDescription } else { "Repair-SnapchatMedia ($mode)" }

            # -------------------------------------------------------------------
            # Setup: Repair extensions, scan batch, allocate RAM/temp.
            # Match (step 1) combines annotation + copy-to-temp in one pass.
            # -------------------------------------------------------------------

            # Repair extensions before batch generation
            try {
                $extResult = Repair-FileExtensions -Path $srcDir
                $stats['Errors'] += $extResult.Errors
            }
            catch {
                Write-Verbose "Repair-SnapchatMetadata: Repair-FileExtensions ($mode) failed — $($_.Exception.Message)"
                $stats['Errors']++
            }

            # Generate batch
            $stdBatchPath = $null
            $batch = $null
            try {
                # Use DestDir for batch output if set
                $batchDestDir = if ($DestDir) { $DestDir } else { $null }
                $stdBatchPath = Get-FileListBatch -Path $srcDir -DestDir $batchDestDir -Description $batchDescription
                $batch = Read-BatchJson -Path $stdBatchPath
            }
            catch {
                Write-Verbose "Repair-SnapchatMetadata: batch generation ($mode) failed — $($_.Exception.Message)"
                $stats['Errors']++
                return $null
            }

            $allRecords = [System.Collections.ArrayList]::new()
            foreach ($bFolder in $batch.folders) {
                if (-not $bFolder) { continue }
                foreach ($bFile in $bFolder.files) {
                    if (-not $bFile) { continue }
                    [void]$allRecords.Add($bFile)
                }
            }
            Write-Verbose "Repair-SnapchatMetadata: $mode — $($allRecords.Count) records in batch."

            if ($allRecords.Count -eq 0) {
                Write-ProcessingLog -Level 'Warning' -EventType 'NoFilesFound' -Function 'Repair-SnapchatMetadata' `
                    -Message ("No media files found in '$srcDir' ($mode) — section skipped.")
                return $null
            }

            # Accumulate per-mode file count from the batch record list (not a
            # directory listing, which would include the batch JSON itself).
            switch ($mode) {
                'memories' { $stats['MemoriesProcessed'] += $allRecords.Count }
                'chat_media' { $stats['ChatMediaProcessed'] += $allRecords.Count }
                'gallery' { $stats['GalleryProcessed'] += $allRecords.Count }
            }

            # Allocate temp/RAM — reuse outer pre-allocated RAM disk when possible.
            # If srcDir is already on the RAM disk, skip copy-to-temp entirely (files
            # are already on fast storage from ZIP extraction).
            $innerTempAlloc = $null   # only set when a NEW temp is allocated (not reusing outer)
            $tempWorkDir = $null
            $srcOnRamDisk = $false
            try {
                # Size from exact file list; guards against Get-FolderSize returning $null.
                $requiredBytes = [long]0
                foreach ($bFile in $allRecords) {
                    $src = $bFile.resolvedPath
                    if ($src -and [System.IO.File]::Exists($src)) {
                        try { $requiredBytes += [System.IO.FileInfo]::new($src).Length } catch { Write-Verbose "Repair-SnapchatMetadata: could not read file size for '$src': $_" }
                    }
                }
                if ($requiredBytes -le 0) {
                    $fSize = Get-FolderSize -Path $srcDir -Recurse
                    $requiredBytes = if ($fSize -gt 0) { [long]$fSize } else { [long]256MB }
                }

                $alloc = Allocate-OrchestratorTempWorkDir -OuterTempAlloc $tempAlloc -SourcePath $srcDir -RequiredBytes $requiredBytes -TempPath $TempPath -SectionName "snap_$mode" -ModelReserveBytes $modelReserveBytes
                if ($alloc.TempWorkDir) {
                    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                        -Message ("Using temp work dir for {0}: '{1}'." -f $mode, $alloc.TempWorkDir)
                }
                elseif ($alloc.SrcOnRamDisk) {
                    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                        -Message ("Source '{0}' is already on RAM disk; skipping Copy-ToTemp for {1}." -f $srcDir, $mode)
                }

                $srcOnRamDisk = $alloc.SrcOnRamDisk
                $innerTempAlloc = $alloc.InnerTempAlloc
                $tempWorkDir = $alloc.TempWorkDir
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'TempAllocFailed' -Function 'Repair-SnapchatMetadata' `
                    -Message ('Temp allocation failed ({0}); processing in-place.' -f $_.Exception.Message)
                $tempWorkDir = $null
                $innerTempAlloc = $null
            }

            # Suppress indexing on the temp/RAM drive for the duration of this section.
            if ($tempWorkDir) {
                [void]$indexStates.Add((Suspend-FolderIndexing -Path $tempWorkDir))
            }

            # Precompute chunk sizes and the full section step total before processing begins.
            $tempAvailBytes = 0L
            if ($tempWorkDir -and -not $srcOnRamDisk) {
                try { $tempAvailBytes = Get-AvailableSpace -Path $tempWorkDir } catch { Write-Verbose "Repair-SnapchatMetadata: could not query available space on '$tempWorkDir': $_" }
                [System.Collections.ArrayList]$allChunks = Split-BatchFileRecords -FileRecords $allRecords.ToArray() -AvailableWorkingBytes $tempAvailBytes
            }
            elseif ($srcOnRamDisk -and $tempAlloc -and $tempAlloc.TempPath) {
                try { $tempAvailBytes = Get-AvailableSpace -Path $tempAlloc.TempPath } catch { $tempAvailBytes = 0L }
                $allChunks = [System.Collections.ArrayList]::new()
                [void]$allChunks.Add($allRecords)
            }
            else {
                $allChunks = [System.Collections.ArrayList]::new()
                [void]$allChunks.Add($allRecords)
            }
            $chunkCount = $allChunks.Count
            $baseSectionSteps = $sectionSteps
            # Per section StepStart events are:
            #   1) Match
            #   2) For each chunk: pipeline steps + Write-Back
            #   3) Sync-FileDates
            $sectionSteps = 1 + ($chunkCount * ($baseSectionSteps + 1)) + 1
            $stepTotal = $sectionSteps
            Write-Verbose ("Repair-SnapchatMetadata: $mode — {0} chunk(s), tempAvail={1} MB." -f $chunkCount, [math]::Round($tempAvailBytes / 1MB, 0))
            if ($chunkCount -gt 1) {
                Initialize-ChunkProgressBar -Label $__barLabel -Total $chunkCount
            }
            Initialize-OrchestratorProgressBar -Label $__barLabel -Total $stepTotal
            Write-ProcessingLog -Level 'Info' -EventType 'BatchStart' -Function 'Repair-SnapchatMetadata' `
                -Message ("Beginning section '{0}': {1} file(s) in {2} chunk(s), {3} step(s)." -f
                $mode, $allRecords.Count, $chunkCount, $stepTotal)

            # Ensure $innerTempAlloc is always released even if an unhandled exception escapes.
            # When reusing the outer RAM disk ($innerTempAlloc is $null), the outer finally handles cleanup.
            try {

                # Copy-ToTemp is deferred until AFTER Match (step 2) so that chunk splitting
                # can happen before any files are copied.  When srcOnRamDisk is true, no copy
                # is needed at all — files are already on fast storage.
                # Save original paths so we can restore them if copy fails.
                $origPaths = @{}
                foreach ($bFile in $allRecords) { $origPaths[[object]$bFile] = $bFile.resolvedPath }
                # Track directories already created in temp to avoid a Test-Path stat per file.
                $createdTempDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

                # Write step batch to dest/batches/snapchat/<mode>.json (never in media dir).
                # Without -DestDir fall back to writing alongside the media.
                $snapBatchName = "Snapchat-${mode}-Global-Batch.json"
                if (-not (Test-Path -LiteralPath $effectiveSnapDest)) {
                    New-Item -Path $effectiveSnapDest -ItemType Directory -Force | Out-Null
                }
                $snapBatchPath = if ($DestDir) {
                    $subdir = script:Get-PipelineSubdir -Pipeline 'Repair-SnapchatMedia'
                    $snapDir = Join-Path (Join-Path $DestDir 'batches') $subdir
                    if (-not (Test-Path -LiteralPath $snapDir)) {
                        New-Item -Path $snapDir -ItemType Directory -Force | Out-Null
                    }
                    Join-Path $snapDir "$mode.json"
                } else {
                    Join-Path $effectiveSnapDest $snapBatchName
                }
                try {
                    [void](Write-BatchJson -BatchObject $batch -Path $snapBatchPath)
                    if (Test-Path -LiteralPath $stdBatchPath) { Remove-Item -LiteralPath $stdBatchPath -Force -ErrorAction SilentlyContinue }
                }
                catch {
                    Write-Verbose "Repair-SnapchatMetadata: batch write ($mode) failed — $($_.Exception.Message)"
                    $stats['Errors']++
                }

                if (Test-ProcessingCancellationRequested) { $cancelled = $true }
                if ($cancelled) { return $snapBatchPath }   # finally block releases $tempAlloc

                # -------------------------------------------------------------------
                # Step 1: Match-<mode> (+copy-to-temp)
                # Extract FileMediaID, validate UUID, match to JSON, stage metadata.
                # Files are copied to $tempWorkDir during the same loop (one I/O pass
                # instead of a separate copy step after chunking).
                # -------------------------------------------------------------------
                $stepIndex++
                Advance-OrchestratorProgressBar
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal `
                    -Action ("Match-$mode") `
                    -Message ('Step {0} of {1}: Match-{2} (+copy-to-temp)' -f $stepIndex, $stepTotal, $mode)

                Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Repair-SnapchatMetadata' `
                    -Message ("Starting match for {0} file(s) in section '{1}'." -f $allRecords.Count, $mode)

                $__matchResult = Invoke-SnapchatMatchStep `
                    -Records          $allRecords `
                    -Mode             $mode `
                    -MemoriesMapUUID  $memoriesMapUUID `
                    -MemoriesMapStem  $memoriesMapStem `
                    -ChatMediaMap     $chatMediaMap `
                    -Stats            $stats `
                    -SrcDir           $srcDir `
                    -TempWorkDir      $tempWorkDir `
                    -SrcOnRamDisk     $srcOnRamDisk

                $stats['OrphansRenamed']    += $__matchResult.OrphanCount
                $stats['OverlayFilesFound'] += $__matchResult.OverlayCount
                $gpsPoints = $__matchResult.GpsPoints

                # Apply folder-context keywords to orphan files.
                # memories/ and chat_media/ are named Snapchat subfolders — folder name
                # alone is sufficient evidence regardless of match rate.
                # gallery/ requires ≥1 positive match to avoid tagging unrelated photos
                # in a mixed camera roll.
                $positiveMatchCount = $allRecords.Count - $orphanCount
                $applyPathInference = ($mode -ne 'gallery') -or ($positiveMatchCount -gt 0)
                if ($applyPathInference -and $orphanCount -gt 0) {
                    foreach ($bFile in $allRecords) {
                        if ($bFile.PSObject.Properties.Name -contains 'snapchatData' -and
                            $null -ne $bFile.snapchatData -and
                            -not $bFile.snapchatData.matched) {
                            Set-PathInferredKeywords -BFile $bFile -Mode $mode
                        }
                    }
                    Write-Verbose ("Repair-SnapchatMetadata: $mode — path-inferred 'Snapchat' keywords applied to {0} orphan(s)." -f $orphanCount)
                }

                # Geocoding pre-cluster
                if (-not $skipGeocoding -and $gpsPoints.Count -gt 0) {
                    try {
                        $null = Invoke-GeoPreCluster -GpsPoints $gpsPoints.ToArray()
                    }
                    catch {
                        Write-Verbose "Repair-SnapchatMetadata: GPS pre-cluster ($mode) warning: $($_.Exception.Message)"
                    }
                }

                # Bulk hash for dedup
                Invoke-SnapchatBulkHash -Records $allRecords -Mode $mode

                # Persist FileMediaID + staged metadata (pendingMeta) to batch on disk
                try {
                    [void](Write-BatchJson -BatchObject $batch -Path $snapBatchPath)
                }
                catch {
                    Write-Verbose "Repair-SnapchatMetadata: batch persist after match ($mode) failed — $($_.Exception.Message)"
                    $stats['Errors']++
                }

                $__matchedCount = $allRecords.Count - $__matchResult.OrphanCount
                Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function 'Repair-SnapchatMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal -Action "Match-$mode" -Outcome 'success' `
                    -Message ("Match-{0}: {1} file(s) in, {2} matched, {3} orphan(s), {4} GPS point(s)." -f `
                    $mode, $allRecords.Count, $__matchedCount, $__matchResult.OrphanCount, $gpsPoints.Count)

                if (Test-ProcessingCancellationRequested) { $cancelled = $true }
                if ($cancelled) { return $snapBatchPath }   # finally block releases $tempAlloc

                # -------------------------------------------------------------------
                # Chunk loop: copy → pipeline → write-back → merge → cleanup
                # -------------------------------------------------------------------
                for ($ci = 0; $ci -lt $chunkCount; $ci++) {
                    $chunkRecords = $allChunks[$ci]
                    if ($null -eq $chunkRecords -or $chunkRecords.Count -eq 0) { continue }

                    if ($chunkCount -gt 1) {
                        Advance-ChunkProgressBar
                    }

                    # Files were already copied to $tempWorkDir during the Match loop.
                    # No per-chunk copy step needed — resolvedPath already points to temp.
                    $chunkBatchPath = $snapBatchPath   # default: in-place uses main batch

                    if ($tempWorkDir -or $srcOnRamDisk) {
                        try {
                            $effectiveTempDir = if ($srcOnRamDisk) { $srcDir } else { $tempWorkDir }
                            $chunkTempPath = if (-not [string]::IsNullOrWhiteSpace($effectiveTempDir)) { $effectiveTempDir } else { $srcDir }
                            $chunkBatchPath = New-ChunkBatch `
                                -SourceBatch $batch -ChunkFiles $chunkRecords.ToArray() -TempChunkPath $chunkTempPath
                        }
                        catch {
                            Write-ProcessingLog -Level 'Warning' -EventType 'TempCopyFailed' `
                                -Function 'Repair-SnapchatMetadata' `
                                -Message ("Chunk $($ci + 1)/$chunkCount batch build failed ({0}); skipping chunk." -f $_.Exception.Message)
                            continue
                        }
                    }

                    $workDir = if ($srcOnRamDisk) { $srcDir } elseif ($tempWorkDir) { $tempWorkDir } else { $srcDir }

                    # Use the global section step counter so the orchestrator bar remains consistent across chunks.
                    $ciStepIndex = [ref]$stepIndex
                    $ciStepTotal = $stepTotal
                    $siRef = $ciStepIndex
                    $cRef = [ref]$cancelled
                    $gpuSettings = $null
                    if ($null -ne $destCtx) { $gpuSettings = $destCtx.GpuSettings }

                    # Virus scan the working directory before pipeline processing.
                    if ($defenderAvailable) {
                        $__scanMode       = $mode
                        $__scanChunkIndex = $ci
                        $__scanChunkCount = $chunkCount
                        $__scanFileCount  = $chunkRecords.Count
                        $scanContext = Invoke-OrchestratorStep -FunctionName 'Repair-SnapchatMetadata' -StepIndex $siRef -StepTotal $ciStepTotal -Action 'Invoke-DefenderScan' -ScriptBlock {
                            $__ctx = Invoke-DefenderScanForBatch -Batch $batch -ChunkIndex $__scanChunkIndex -Files $__scanFileCount -ScanPath $workDir -ChunkFiles $chunkRecords
                            Write-ProcessingLog -Level 'Info' -EventType 'SecurityScanSummary' -Function 'Repair-SnapchatMetadata' `
                                -Message ('[AV] {0} chunk {1}/{2}: scanned {3} file(s), threats={4}.' -f $__scanMode, ($__scanChunkIndex + 1), $__scanChunkCount, $__scanFileCount, $__ctx.ScanResult.Threats.Count)
                            $__ctx
                        }
                        $scanResult = $scanContext.ScanResult
                        $threatDetails = $scanContext.ThreatDetails
                        if (-not $scanResult.Clean) {
                            Write-ProcessingLog -Level 'Error' -EventType 'SecurityThreatDetected' -Function 'Repair-SnapchatMetadata' `
                                -Message ("Defender detected {0} threat(s) in '{1}'. Aborting pipeline." -f $scanResult.Threats.Count, $workDir)
                            foreach ($__t in $scanResult.Threats) {
                                Write-ProcessingLog -Level 'Warning' -EventType 'SecurityThreat' -Function 'Repair-SnapchatMetadata' `
                                    -Message ('  Threat: {0} | Resource: {1} | Action: {2}' -f $__t.ThreatName, $__t.TempFilePath, $__t.Action)
                            }
                            Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                                -StepNumber $ciStepIndex -StepDescription 'Invoke-DefenderScan' `
                                -SourcePath $workDir `
                                -ErrorDescription ('Defender detected {0} threat(s); pipeline aborted.' -f $scanResult.Threats.Count) `
                                -ErrorObject ($scanResult.Threats | ConvertTo-Json -Depth 5)
                            $cancelled = $true
                            return $snapBatchPath
                        }
                        if (-not $defenderExclusionAdded) {
                            $excPaths = @($workDir, $effectiveSnapDest) | Select-Object -Unique
                            foreach ($__excPath in $excPaths) {
                                Add-DefenderExclusion -Path $__excPath -ExclusionList $defenderExclusionPaths | Out-Null
                            }
                            $defenderExclusionAdded = $true
                        }
                    }

                    # Skip pipeline when no files in this chunk exist on disk — avoids wasted
                    # overhead when earlier chunks or prior runs have already moved/processed them.
                    $chunkHasFiles = $false
                    foreach ($ckFile in $chunkRecords) {
                        if ($ckFile.resolvedPath -and (Test-Path -LiteralPath $ckFile.resolvedPath)) { $chunkHasFiles = $true; break }
                    }

                    # Pipeline (dedup → repair → rename → enrich → write).
                    if ($chunkHasFiles) {
                        $pipelineBatchPath = Invoke-SnapPipeline `
                            -BatchJsonPath $chunkBatchPath -WorkDir $workDir `
                            -SkipDedup ([bool]$skipDedup) -SkipIntegrity ([bool]$skipIntegrity) `
                            -CanConvertMov $canConvertMov -CanConvertStill $canConvertStill `
                            -DuplicatesFolder $DuplicatesFolder -CorruptFolder $CorruptFolder `
                            -ThrottleLimit $ThrottleLimit `
                            -SkipJpegReencode ([bool]$skipJpegReencode) `
                            -SkipWebPReencode ([bool]$skipWebPReencode) `
                            -SkipPngReencode ([bool]$skipPngReencode) `
                            -SkipGeocoding ([bool]$skipGeocoding) `
                            -CanEmbedThumbnails $canEmbedThumbnails `
                            -CanDetectOutfits ([bool]$canDetectOutfits) `
                            -SkipNsfwDetection ([bool]$skipNsfwDetection) `
                            -VideoEncoderPreference $VideoEncoderPreference `
                            -Stats $stats -StepIndex $siRef -StepTotal $ciStepTotal `
                            -Cancelled $cRef `
                            -ModelReadyState $modelReadyState `
                            -GpuSettings $gpuSettings `
                            -WriteBackRoot $effectiveSnapDest `
                            -ErrorReportHandle $errorHandle

                        if ($pipelineBatchPath) {
                            $chunkBatchPath = $pipelineBatchPath
                        }
                    }
                    else {
                        Write-ProcessingLog -Level 'Verbose' -EventType 'StepSkipped' -Function 'Repair-SnapchatMetadata' `
                            -Message ("Chunk $($ci + 1)/$chunkCount ($mode): no files present on disk — pipeline skipped.")
                    }
                    $cancelled = $cRef.Value

                    if ($cancelled) { return $snapBatchPath }   # finally block releases $tempAlloc

                    # Write-Back: move processed chunk files from temp to $effectiveSnapDest.
                    $stepIndex++
                    Advance-OrchestratorProgressBar
                    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                        -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Write-Back' `
                        -Message ('Step {0} of {1}: Write-Back ({2})' -f $stepIndex, $stepTotal, $mode)
                    Invoke-SnapchatWriteBack -ChunkBatchPath $chunkBatchPath -SnapBatchPath $snapBatchPath -SrcDir $srcDir -TempWorkDir $tempWorkDir -SrcOnRamDisk:$srcOnRamDisk -EffectiveSnapDest $effectiveSnapDest -OutputLayout $OutputLayout -DestDirEnabled ([bool](-not [string]::IsNullOrWhiteSpace($DestDir))) -ChunkCount $chunkCount -ChunkIndex $ci -StepNumber $stepIndex -Stats $stats -ErrorReportHandle $errorHandle

                    if (Test-ProcessingCancellationRequested) { $cancelled = $true }
                    if ($cancelled) { break }
                }   # end chunk loop

            } # end try (temp-guard)
            finally {
                # Only release an inner-allocated temp; when reusing the outer RAM disk
                # we just clean up the section subfolder — the outer finally handles the disk.
                if ($null -ne $innerTempAlloc) {
                    if ($DestDir -and $innerTempAlloc.TempPath -and -not $innerTempAlloc.InPlace) {
                        Save-TempFolderOnFailure -TempPath $innerTempAlloc.TempPath -DestDir $DestDir `
                            -Pipeline 'Repair-SnapchatMedia' -ContextLabel $mode `
                            -CallerName 'Repair-SnapchatMetadata' | Out-Null
                    }
                    try { Remove-ProcessingTempFolder -TempResult $innerTempAlloc | Out-Null }
                    catch { Write-Verbose "Repair-SnapchatMetadata: Remove-ProcessingTempFolder failed: $_" }
                    $innerTempAlloc = $null
                }
                elseif ($tempWorkDir -and (Test-Path -LiteralPath $tempWorkDir)) {
                    # Section subfolder on outer RAM disk — remove contents to free space for next section.
                    try { Remove-Item -LiteralPath $tempWorkDir -Recurse -Force -ErrorAction SilentlyContinue }
                    catch { Write-Verbose "Repair-SnapchatMetadata: section temp cleanup failed: $_" }
                }
                $tempWorkDir = $null
            }

            # Copy non-media/non-batch files from the per-mode source dir to dest/source/snapchat.
            if ($DestDir) {
                $__srcDest = if ($effectiveSnapSource) { $effectiveSnapSource } else { $effectiveSnapDest }
                try {
                    $__srcResult = Copy-PipelineSourceFiles `
                        -SourcePath $srcDir `
                        -DestRoot   $__srcDest `
                        -CallerName 'Repair-SnapchatMetadata'
                    $stats['Errors'] += $__srcResult.Errors
                }
                catch { Write-Verbose "Repair-SnapchatMetadata: CopySourceFiles for '$srcDir' failed — $($_.Exception.Message)" }
            }

            # Export accumulated GPS cache state into the snap batch so it is available
            # for standalone Enrich-MediaMetadata runs and on-disk inspection.
            if (-not $cancelled -and (Test-Path -LiteralPath $snapBatchPath)) {
                try {
                    $gcBatch = Read-BatchJson -Path $snapBatchPath
                    Export-GeoCaches -BatchObject $gcBatch
                    [void](Write-BatchJson -BatchObject $gcBatch -Path $snapBatchPath)
                }
                catch {
                    Write-Verbose "Repair-SnapchatMetadata: GPS cache export ($mode) failed — $($_.Exception.Message)"
                }
            }

            # Sync-FileDates (runs once across all chunks, on the final $effectiveSnapDest).
            if (-not $cancelled) {
                if (Test-ProcessingCancellationRequested) { $cancelled = $true }
            }
            if (-not $cancelled) {
                $stepIndex++
                Advance-OrchestratorProgressBar
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Sync-FileDates' `
                    -Message ('Step {0} of {1}: Sync-FileDates ({2})' -f $stepIndex, $stepTotal, $mode)
                try {
                    $syncResult = Sync-FileDates -BasePath $effectiveSnapDest -BatchJsonPath $snapBatchPath
                    $stats['DatesSynced'] += $syncResult.UpdatedFiles
                    $stats['Errors'] += $syncResult.Errors
                }
                catch {
                    Write-Verbose "Repair-SnapchatMetadata: Sync-FileDates ($mode) failed — $($_.Exception.Message)"
                    $stats['Errors']++
                }

                # Generate sidecars at the final destination.
                # OutputLayout is resolved inside Invoke-OutputLayout from global settings,
                # batch settings.outputLayout, or the -OutputLayout param passed as override.
                try {
                    $olResult = Invoke-OutputLayout `
                        -BatchJsonPath $snapBatchPath `
                        -DestDir $DestDir `
                        -OutputLayout $OutputLayout `
                        -Path $effectiveSnapDest
                    $stats['Errors'] += $olResult.Errors
                    Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' `
                        -Function 'Repair-SnapchatMetadata' `
                        -Message ("OutputLayout ($mode): layout={0} written={1} skipped={2}" -f
                        $olResult.OutputLayout, $olResult.SidecarsWritten, $olResult.Skipped)
                }
                catch {
                    Write-Verbose "Repair-SnapchatMetadata: Invoke-OutputLayout ($mode) failed — $($_.Exception.Message)"
                    $stats['Errors']++
                }
            }

            return $snapBatchPath
        }

        # Dispatches gallery processing using the appropriate extraction strategy:
        # batched ZIP (large gallery), deferred full extraction (RAM disk freed post-export),
        # or already-extracted (in-place or pre-extracted folder).
        $dispatchGallery = {
            if ($__galleryBatched) {
                # ---- Batched gallery: extract subset → processFolder → clear → repeat ----
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -Message ('Processing gallery in {0} batch(es) through RAM disk.' -f $__galleryZipBatches.Count)
                $__batchIdx = 0
                foreach ($__entryBatch in $__galleryZipBatches) {
                    $__batchIdx++
                    if (Test-ProcessingCancellationRequested) { $cancelled = $true; break }
                    # Ensure extraction destination is clean
                    if (Test-Path -LiteralPath $__galExtDest) {
                        Remove-Item -LiteralPath $__galExtDest -Recurse -Force -ErrorAction SilentlyContinue
                    }
                    New-Item -Path $__galExtDest -ItemType Directory -Force | Out-Null

                    Write-ProcessingLog -Level 'Info' -EventType 'BatchStart' -Function 'Repair-SnapchatMetadata' `
                        -BatchIndex $__batchIdx -BatchTotal $__galleryZipBatches.Count `
                        -Message ("Gallery batch {0}/{1}: extracting {2} entries to '$__galExtDest'." -f $__batchIdx, $__galleryZipBatches.Count, $__entryBatch.Count)

                    Expand-ZipEntriesToDest -ZipPath $galleryZipFile.FullName `
                        -DestinationPath $__galExtDest -EntryNameFilter $__entryBatch

                    $__batchGalDir = Get-GalleryMediaDir -Path $__galExtDest

                    $__galDesc = if ($__galleryZipBatches.Count -gt 1) { "Gallery ($__batchIdx of $($__galleryZipBatches.Count))" } else { 'Gallery' }
                    $result = & $processFolder $__batchGalDir 'gallery' $__galDesc
                    if ($result) { $stats['BatchJsonPath'] = $result; [void]$collectedBatchDescriptions.Add($__galDesc) }

                    # Clear extraction dir to free RAM disk for next batch
                    if (Test-Path -LiteralPath $__galExtDest) {
                        Remove-Item -LiteralPath $__galExtDest -Recurse -Force -ErrorAction SilentlyContinue
                    }
                }
            }
            elseif ($__galExtDest -and $__galExtDest -ne $ICloudGalleryPath -and -not (Test-Path -LiteralPath $__galExtDest)) {
                # ---- Deferred full extraction (RAM disk freed above) ----
                New-Item -Path $__galExtDest -ItemType Directory -Force | Out-Null
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -Message "Extracting gallery ZIP to RAM disk at '$__galExtDest'."
                try {
                    Expand-Archive -Path $galleryZipFile.FullName -DestinationPath $__galExtDest -Force -ErrorAction Stop
                    $galleryDir = Get-GalleryMediaDir -Path $__galExtDest
                }
                catch {
                    Write-ProcessingLog -Level 'Warning' -EventType 'Exception' -Function 'Repair-SnapchatMetadata' `
                        -Message "Gallery ZIP deferred extraction failed: $($_.Exception.Message)"
                }
                $result = & $processFolder $galleryDir 'gallery' 'Gallery'
                if ($result) { $stats['BatchJsonPath'] = $result; [void]$collectedBatchDescriptions.Add('Gallery') }
            }
            else {
                # ---- Non-batched, already extracted (in-place or explicit extraction) ----
                $result = & $processFolder $galleryDir 'gallery' 'Gallery'
                if ($result) { $stats['BatchJsonPath'] = $result; [void]$collectedBatchDescriptions.Add('Gallery') }
            }
        }

        $modeIndex = 0

        # If section-wise extraction was used, start chat_media/ extraction in a background
        # runspace now — it will run concurrently with processFolder memories, completing
        # before Part 2 needs the files.  The finally block cleans up if anything goes wrong.
        if ($__usedSectionWiseExtraction -and $__exportHasChatMedia -and $null -ne $chatMediaDir -and
            -not (Test-Path -LiteralPath $chatMediaDir)) {
            $__chatExtractTask = Start-ZipSectionExtraction `
                -ZipPaths ($__exportZips | Select-Object -ExpandProperty FullName) `
                -DestPath $__exportDestPath `
                -PrefixFilter @('chat_media/')
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message 'Background extraction of chat_media/ started (runs during memories processing).'
            Write-Output '  [Export ZIP] Extracting chat_media/ in background (overlaps memories processing).'
        }

        # Parallel list of human-readable descriptions for the end-of-run batch summary.
        $collectedBatchDescriptions = [System.Collections.ArrayList]::new()

        # ===========================================================================
        # Part 1: memories/
        # ===========================================================================
        if ($hasMemories -and -not $cancelled) {
            $modeIndex++
            Advance-ChunkProgressBar
            $snapBefore = @{}; foreach ($k in $stats.Keys) { $snapBefore[$k] = $stats[$k] }
            $result = & $processFolder $memoriesDir 'memories' 'Memories'
            if ($result) { $stats['BatchJsonPath'] = $result; [void]$collectedBatchDescriptions.Add('Memories') }
            $modeFiles = $stats['MemoriesProcessed'] - $snapBefore['MemoriesProcessed']
            $modeOrphans = $stats['OrphansRenamed'] - $snapBefore['OrphansRenamed']
            $modeErrors = $stats['Errors'] - $snapBefore['Errors']
            $stats['MemoriesOrphans'] = $modeOrphans
            Write-ProcessingLog -Level 'Info' -EventType 'BatchFinished' -Function 'Repair-SnapchatMetadata' `
                -BatchIndex $modeIndex -BatchTotal $sectionCount `
                -Message ('Finished memories: {0} file(s), {1} orphan(s), {2} GPS, {3} converted, {4} error(s).' -f
                $modeFiles, $modeOrphans,
                ($stats['GPSEmbedded'] - $snapBefore['GPSEmbedded']),
                ($stats['Converted'] - $snapBefore['Converted']),
                $modeErrors)
        }

        # ===========================================================================
        # Part 2: chat_media/
        # ===========================================================================

        # Wait for background chat_media/ extraction before processing that section.
        if ($null -ne $__chatExtractTask) {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message 'Waiting for background chat_media/ extraction to complete...'
            Complete-ZipSectionExtraction -Task $__chatExtractTask
            $__chatExtractTask = $null
            # Verify the directory was actually created; suppress the section if it wasn't.
            if ($null -ne $chatMediaDir -and -not (Test-Path -LiteralPath $chatMediaDir)) {
                Write-ProcessingLog -Level 'Warning' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                    -Message 'chat_media/ directory not found after background extraction — section skipped.'
                $hasChatMedia = $false
            }
        }

        if ($hasChatMedia -and -not $cancelled) {
            $modeIndex++
            Advance-ChunkProgressBar
            $snapBefore = @{}; foreach ($k in $stats.Keys) { $snapBefore[$k] = $stats[$k] }
            $result = & $processFolder $chatMediaDir 'chat_media' 'Messages'
            if ($result) { $stats['BatchJsonPath'] = $result; [void]$collectedBatchDescriptions.Add('Messages') }
            $modeFiles = $stats['ChatMediaProcessed'] - $snapBefore['ChatMediaProcessed']
            $modeOrphans = $stats['OrphansRenamed'] - $snapBefore['OrphansRenamed']
            $modeErrors = $stats['Errors'] - $snapBefore['Errors']
            $stats['ChatOrphans'] = $modeOrphans
            Write-ProcessingLog -Level 'Info' -EventType 'BatchFinished' -Function 'Repair-SnapchatMetadata' `
                -BatchIndex $modeIndex -BatchTotal $sectionCount `
                -Message ('Finished chat_media: {0} file(s), {1} orphan(s), {2} converted, {3} error(s).' -f
                $modeFiles, $modeOrphans,
                ($stats['Converted'] - $snapBefore['Converted']),
                $modeErrors)
        }

        # ===========================================================================
        # Part 3: ICloudGalleryPath — treated as memories-only source
        # ===========================================================================

        # Free RAM disk space used by export extraction before processing gallery.
        if (-not [string]::IsNullOrWhiteSpace($__exportDestPath) -and
            (Test-Path -LiteralPath $__exportDestPath) -and
            $tempAlloc -and $tempAlloc.Success) {
            try {
                Remove-Item -LiteralPath $__exportDestPath -Recurse -Force -ErrorAction Stop
                Write-ProcessingLog -Level 'Info' -EventType 'Cleanup' -Function 'Repair-SnapchatMetadata' `
                    -Message "Cleared export extraction dir '$__exportDestPath' to free RAM disk for gallery."
            }
            catch { Write-Verbose "Repair-SnapchatMetadata: failed to clear export extraction dir: $_" }
        }

        if ($hasGallery -and -not $cancelled) {
            $modeIndex++
            Advance-ChunkProgressBar
            $snapBefore = @{}; foreach ($k in $stats.Keys) { $snapBefore[$k] = $stats[$k] }

            & $dispatchGallery

            $modeFiles = $stats['GalleryProcessed'] - $snapBefore['GalleryProcessed']
            $modeOrphans = $stats['OrphansRenamed'] - $snapBefore['OrphansRenamed']
            $modeErrors = $stats['Errors'] - $snapBefore['Errors']
            $stats['GalleryOrphans'] = $modeOrphans
            Write-ProcessingLog -Level 'Info' -EventType 'BatchFinished' -Function 'Repair-SnapchatMetadata' `
                -BatchIndex $modeIndex -BatchTotal $sectionCount `
                -Message ('Finished gallery: {0} file(s), {1} orphan(s), {2} GPS, {3} converted, {4} error(s).' -f
                $modeFiles, $modeOrphans,
                ($stats['GPSEmbedded'] - $snapBefore['GPSEmbedded']),
                ($stats['Converted'] - $snapBefore['Converted']),
                $modeErrors)
        }

        # ===========================================================================
        # Part 3b: Write pipeline batch index (dest/batches/snapchat.json).
        # Lists all per-mode step batches written during this run so cross-pipeline
        # dedup can load them without merging files into a single monolithic batch.
        # ===========================================================================
        # No legacy pipeline index is written for Snapchat step batches.

        # ===========================================================================
        # Part 4: Cross-folder dedup over the entire export root
        # Prioritises copies in memories/ and chat_media/ over gallery copies.
        # Runs only when both an export root and gallery are present.
        # ===========================================================================
        if ($hasMemories -and $hasChatMedia -and -not $cancelled) {
            if (Test-ProcessingCancellationRequested) { $cancelled = $true }
        }
        if ($hasMemories -and $hasChatMedia -and -not $cancelled -and -not $skipDedup) {
            Initialize-OrchestratorProgressBar -Label 'Repair-SnapchatMetadata (cross-dedup)' -Total 1
            $stepIndex = 0
            $stepTotal = 1
            $stepIndex++
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                -StepIndex $stepIndex -StepTotal $stepTotal -Action 'CrossFolder-Dedup' `
                -Message ('Step {0} of {1}: Cross-folder dedup over export root' -f $stepIndex, $stepTotal)
            try {
                $dedupResult = Find-MediaDuplicates -Path $exportRoot `
                    -DuplicatesFolder $DuplicatesFolder
                $stats['DuplicatesFound'] += $dedupResult.DuplicatesFound
                $stats['Errors'] += $dedupResult.Errors
                Write-Verbose ('Repair-SnapchatMetadata: Cross-folder dedup — {0} duplicate(s) quarantined.' -f
                    $dedupResult.DuplicatesFound)
            }
            catch {
                Write-Verbose "Repair-SnapchatMetadata: Cross-folder dedup failed — $($_.Exception.Message)"
                $stats['Errors']++
            }
        }

    } # end try
    finally {
        if ($script:MediaProcessingLoggingContext -and $script:MediaProcessingLoggingContext.filePath) {
            Add-LogErrorsToCollector -LogPath $script:MediaProcessingLoggingContext.filePath -ErrorReportHandle $errorHandle
        }
        Set-ErrorReportBatchPath -ErrorReportHandle $errorHandle -BatchJsonPath $stats['BatchJsonPath']
        if ($null -ne $collectedBatchDescriptions -and $collectedBatchDescriptions.Count -gt 0) {
            Set-ErrorReportBatchDescription -ErrorReportHandle $errorHandle -BatchDescription ($collectedBatchDescriptions -join ', ')
        }
        Set-ErrorReportPipelineErrors -ErrorReportHandle $errorHandle -PipelineErrors $stats['Errors']
        $reportPath = Complete-ErrorReport -ErrorReportHandle $errorHandle
        if ($reportPath) {
            Write-ProcessingLog -Level 'Info' -EventType 'ErrorReportWritten' -Function 'Repair-SnapchatMedia' `
                -Message ("Error report written: '$reportPath'.")
            if ($DestDir) {
                try { [void]$errorReportRefs.Add((Get-RelativePath -BasePath $DestDir -TargetPath $reportPath) -replace '\\', '/') }
                catch { [void]$errorReportRefs.Add(($reportPath -replace '\\', '/')) }
            }
        }

        if ($cancelled) {
            Write-ProcessingLog -Level 'Warning' -EventType 'UserCancellation' `
                -Function 'Repair-SnapchatMedia' `
                -Signal (Get-ProcessingCancellationSignal) `
                -Message 'Pipeline execution cancelled by user.'
        }

        if ($orchContext) {
            Complete-OrchestratorRun -Context $orchContext -SkipErrorReport -Cancelled:$cancelled
        }
        # Release the outer pre-allocated RAM disk (created before any section runs).
        # Per-section tempAlloc objects inside $processFolder have RamDiskCreated=$false
        # (reuse probe) so they never detach the disk themselves.
        if ($null -ne $tempAlloc) {
            if ($DestDir -and $tempAlloc.TempPath -and -not $tempAlloc.InPlace) {
                Save-TempFolderOnFailure -TempPath $tempAlloc.TempPath -DestDir $DestDir `
                    -Pipeline 'Repair-SnapchatMedia' -CallerName 'Repair-SnapchatMetadata' | Out-Null
            }
            try { Remove-ProcessingTempFolder -TempResult $tempAlloc | Out-Null }
            catch { Write-Verbose "Repair-SnapchatMetadata: outer Remove-ProcessingTempFolder failed: $_" }
            $tempAlloc = $null
        }
        # Ensure any background chat_media/ extraction runspace is released (guards against
        # early exits, exceptions, or cancellation before the wait block in Part 2 ran).
        if ($null -ne $__chatExtractTask) {
            try { Complete-ZipSectionExtraction -Task $__chatExtractTask }
            catch { Write-Verbose "Repair-SnapchatMetadata: finally: background chat_media cleanup error: $($_.Exception.Message)" }
            $__chatExtractTask = $null
        }
        # Clean up ZIP extraction temp dirs.  Safe only when DestDir is set — all processed
        # files have already been written out to $effectiveSnapDest.  In-place extractions
        # ($__exportDestPath = '' or $__galExtDest pointing inside the source paths) are skipped.
        if ($DestDir) {
            if (-not [string]::IsNullOrWhiteSpace($__exportDestPath) -and
                [System.IO.Directory]::Exists($__exportDestPath)) {
                try {
                    Remove-Item -LiteralPath $__exportDestPath -Recurse -Force -ErrorAction Stop
                    Write-ProcessingLog -Level 'Info' -EventType 'Cleanup' -Function 'Repair-SnapchatMetadata' `
                        -Message "Removed export extraction temp dir '$__exportDestPath'."
                }
                catch { Write-Verbose "Repair-SnapchatMetadata: failed to remove extraction temp '$__exportDestPath': $_" }
            }
            if (-not [string]::IsNullOrWhiteSpace($__galExtDest) -and
                (-not [string]::IsNullOrWhiteSpace($ICloudGalleryPath)) -and
                -not $__galExtDest.StartsWith($ICloudGalleryPath, [System.StringComparison]::OrdinalIgnoreCase) -and
                [System.IO.Directory]::Exists($__galExtDest)) {
                try {
                    Remove-Item -LiteralPath $__galExtDest -Recurse -Force -ErrorAction Stop
                    Write-ProcessingLog -Level 'Info' -EventType 'Cleanup' -Function 'Repair-SnapchatMetadata' `
                        -Message "Removed gallery extraction temp dir '$__galExtDest'."
                }
                catch { Write-Verbose "Repair-SnapchatMetadata: failed to remove gallery extraction temp '$__galExtDest': $_" }
            }
        }
        # Persist GPS cache and run stats to global settings.
        if ($null -ne $destCtx) {
            $totalProcessed = $stats['MemoriesProcessed'] + $stats['ChatMediaProcessed'] + $stats['GalleryProcessed']
            $destStats = @{
                totalFiles          = $totalProcessed
                processedFiles      = $totalProcessed - $stats['Errors']
                skippedFiles        = $stats['OrphansRenamed']
                errorFiles          = $stats['Errors']
                durationSeconds     = if ($null -ne $script:MediaProcessingLoggingContext) {
                    [Math]::Round(((Get-Date) - $script:MediaProcessingLoggingContext.startedAt).TotalSeconds, 1)
                }
                else { 0 }
                memoriesProcessed   = $stats['MemoriesProcessed']
                chatMediaProcessed  = $stats['ChatMediaProcessed']
                galleryProcessed    = $stats['GalleryProcessed']
                orphansRenamed      = $stats['OrphansRenamed']
                overlayFilesFound   = $stats['OverlayFilesFound']
                gpsEmbedded         = $stats['GPSEmbedded']
                metadataEnriched    = $stats['MetadataEnriched']
                exifRepaired        = $stats['ExifRepaired']
                converted           = $stats['Converted']
                stillConverted      = $stats['StillConverted']
                livePhotosPaired    = $stats['LivePhotosPaired']
                thumbnailsEmbedded  = $stats['ThumbnailsEmbedded']
                screenshotsRenamed  = $stats['ScreenshotsRenamed']
                duplicatesFound     = $stats['DuplicatesFound']
                corruptDetected     = $stats['CorruptDetected']
                datesSynced         = $stats['DatesSynced']
                batchesConsolidated = $stats['BatchesConsolidated']
            }
            if ($errorReportRefs.Count -gt 0) {
                $destStats['_errorReportPaths'] = @($errorReportRefs)
            }
            Complete-DestDir -DestDir $DestDir -Pipeline 'Repair-SnapchatMedia' -Stats $destStats
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' `
        -Function 'Repair-SnapchatMedia' -Outcome 'success' `
        -Message ('Repair-SnapchatMedia complete. memories={0} chatMedia={1} gallery={2} orphans={3} overlays={4} gps={5} dupes={6} corrupt={7} exifRepaired={8} live={9} converted={10} stillConverted={11} screenshots={12} datesSynced={13} batchesConsolidated={14} errors={15}' -f
        $stats['MemoriesProcessed'], $stats['ChatMediaProcessed'], $stats['GalleryProcessed'],
        $stats['OrphansRenamed'], $stats['OverlayFilesFound'], $stats['GPSEmbedded'],
        $stats['DuplicatesFound'], $stats['CorruptDetected'], $stats['ExifRepaired'],
        $stats['LivePhotosPaired'], $stats['Converted'], $stats['StillConverted'],
        $stats['ScreenshotsRenamed'], $stats['DatesSynced'], $stats['BatchesConsolidated'], $stats['Errors'])

    Write-SnapchatSummaryBlock -Title 'Repair-SnapchatMedia Complete' -Stats ([PSCustomObject]@{
            MemoriesProcessed  = $stats['MemoriesProcessed']
            ChatMediaProcessed = $stats['ChatMediaProcessed']
            GalleryProcessed   = $stats['GalleryProcessed']
            MemoriesOrphans    = $stats['MemoriesOrphans']
            ChatOrphans        = $stats['ChatOrphans']
            GalleryOrphans     = $stats['GalleryOrphans']
            OrphansRenamed     = $stats['OrphansRenamed']
            GPSEmbedded        = $stats['GPSEmbedded']
            ExifRepaired       = $stats['ExifRepaired']
            MetadataWritten    = $stats['MetadataEnriched']
            Converted          = $stats['Converted']
            StillConverted     = $stats['StillConverted']
            DuplicatesFound    = $stats['DuplicatesFound']
            CorruptDetected    = $stats['CorruptDetected']
            DatesSynced        = $stats['DatesSynced']
            LivePhotosPaired   = $stats['LivePhotosPaired']
            ScreenshotsRenamed = $stats['ScreenshotsRenamed']
            Errors             = $stats['Errors']
        })

    return [PSCustomObject]@{
        MemoriesProcessed   = $stats['MemoriesProcessed']
        ChatMediaProcessed  = $stats['ChatMediaProcessed']
        GalleryProcessed    = $stats['GalleryProcessed']
        OrphansRenamed      = $stats['OrphansRenamed']
        OverlayFilesFound   = $stats['OverlayFilesFound']
        GPSEmbedded         = $stats['GPSEmbedded']
        MetadataEnriched    = $stats['MetadataEnriched']
        DuplicatesFound     = $stats['DuplicatesFound']
        CorruptDetected     = $stats['CorruptDetected']
        ExifRepaired        = $stats['ExifRepaired']
        LivePhotosPaired    = $stats['LivePhotosPaired']
        Converted           = $stats['Converted']
        StillConverted      = $stats['StillConverted']
        ScreenshotsRenamed  = $stats['ScreenshotsRenamed']
        DatesSynced         = $stats['DatesSynced']
        BatchesConsolidated = $stats['BatchesConsolidated']
        Errors              = $stats['Errors']
        BatchJsonPath       = $stats['BatchJsonPath']
    }
}

function Repair-SnapchatMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string]$JsonPath,
        [Parameter(Mandatory = $false)][string]$ICloudGalleryPath,
        [Parameter(Mandatory = $false)][switch]$SkipGeocoding,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder = 'Duplicates',
        [Parameter(Mandatory = $false)][string]$CorruptFolder = 'Corrupt',
        [Parameter(Mandatory = $false)][switch]$SkipDedup,
        [Parameter(Mandatory = $false)][switch]$SkipIntegrity,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 16,
        [Parameter(Mandatory = $false)][switch]$SkipJpegReencode,
        [Parameter(Mandatory = $false)][switch]$SkipWebPReencode,
        [Parameter(Mandatory = $false)][switch]$SkipPngReencode,
        [Parameter(Mandatory = $false)][switch]$SkipThumbnails,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][string[]]$VideoEncoderPreference,
        [Parameter(Mandatory = $false)][ValidateSet('PhotoPrism', 'Flat', 'ByMode', 'Lightroom', 'MicrosoftPhotos', 'GooglePhotos', '')][string]$OutputLayout = '',
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$Perf
    )

    return Repair-SnapchatMedia @PSBoundParameters
}


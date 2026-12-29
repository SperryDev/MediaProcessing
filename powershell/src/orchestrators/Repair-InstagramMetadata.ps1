<#
.SYNOPSIS
    Enriches and processes Instagram data-export files with metadata from
    Instagram's JSON activity export, then runs the full media-processing pipeline.

.DESCRIPTION
    Accepts an unzipped Instagram data-export folder containing a media/ subfolder
    and an activity (your_instagram_activity/ or activity/) subfolder with JSON
    metadata files.

    Processing sections (run in sequence for each present subfolder):

    1. media/posts/          — Post images and videos matched to posts JSON
    2. media/stories/        — Story images and videos matched to stories JSON
    3. media/reels/          — Reel videos matched to reels JSON
    4. media/archived_posts/ — Archived post media matched to archived_posts JSON
    5. media/profile_photos/ — Profile photos matched to profile_photos JSON
    6. media/other/          — Orphan media not matched to any known JSON

    For each file the function looks up the matching Instagram JSON entry by the
    file's relative URI (e.g. media/posts/202401/img.jpg), embeds DateTimeOriginal,
    GPS coordinates, caption, hashtags, source/rights tags, and runs the full
    media-processing pipeline (EXIF repair → rename → enrich → write → sync).

    After all sections are processed a cross-section deduplication sweep runs
    over the entire output root.

.PARAMETER InstagramExportPath
    Path to an unzipped Instagram data-export folder (containing media/ and
    your_instagram_activity/ subdirectories).

.PARAMETER DestDir
    Destination directory. Processed media files are written flat to <DestDir>/media/instagram.
    Non-media source files (JSON exports, etc.) are copied to <DestDir>/source/instagram.
    Original source files are removed from the export folder after successful
    write-back.

.PARAMETER SkipGeocoding
    Skips GPS → location-name resolution. GPS coordinates are still embedded;
    only the Nominatim city/country lookup is skipped.

.OUTPUTS
    PSCustomObject with:
        PostsProcessed          -- files processed from media/posts/
        StoriesProcessed        -- files processed from media/stories/
        ReelsProcessed          -- files processed from media/reels/
        ArchivedPostsProcessed  -- files processed from media/archived_posts/
        ProfilePhotosProcessed  -- files processed from media/profile_photos/
        OtherProcessed          -- files processed from media/other/
        OrphansRenamed          -- files not matched to any JSON entry
        GPSEmbedded             -- files that received GPS coordinates
        MetadataEnriched        -- files that received Instagram metadata
        DuplicatesFound         -- duplicate files quarantined
        CorruptDetected         -- corrupt files quarantined
        ExifRepaired            -- EXIF dates/timestamps repaired
        Converted               -- MOV → MP4 conversions
        StillConverted          -- HEIC/WebP → JPEG conversions
        ScreenshotsRenamed      -- screenshots renamed
        DatesSynced             -- filesystem timestamps synced to EXIF
        BatchesConsolidated     -- per-section batch JSON files merged
        Errors                  -- count of non-fatal errors
        BatchJsonPath           -- path to canonical Global-Batch.json
#>

# ---------------------------------------------------------------------------
# Public: Repair-InstagramMedia
# ---------------------------------------------------------------------------
function Repair-InstagramMedia {
    [CmdletBinding()]
    # PSReviewUnusedParameter: several outer params are captured by nested
    # scriptblocks/closures.  PSScriptAnalyzer does not trace into them.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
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

    $stats = @{
        PostsProcessed         = 0
        StoriesProcessed       = 0
        ReelsProcessed         = 0
        ArchivedPostsProcessed = 0
        ProfilePhotosProcessed = 0
        OtherProcessed         = 0
        OrphansRenamed         = 0
        GPSEmbedded            = 0
        MetadataEnriched       = 0
        DuplicatesFound        = 0
        CorruptDetected        = 0
        ExifRepaired           = 0
        Converted              = 0
        StillConverted         = 0
        ThumbnailsEmbedded     = 0
        ScreenshotsRenamed     = 0
        DatesSynced            = 0
        BatchesConsolidated    = 0
        NonMediaFiles          = 0
        Errors                 = 0
        BatchJsonPath          = $null
    }
    $errorHandle = $null
    $errorReportRefs = [System.Collections.ArrayList]::new()
    $strategySectionInPlaceCount = 0
    $strategySectionStagedCount = 0
    $strategyLast = [PSCustomObject]@{
        Strategy = 'uninitialized'
        Reason = 'not evaluated'
        SourceIsSsd = $null
        MovShare = 0.0
        MovCount = 0
        TotalCount = 0
        TempPathOverride = $null
        ForceInPlace = $false
    }


    # ---- Path normalization ----
    $InstagramExportPath = [System.IO.Path]::GetFullPath($SourcePath.TrimEnd('/\\'))
    $DestDir = [System.IO.Path]::GetFullPath($DestDir.TrimEnd('/\\'))
    . "$PSScriptRoot/../helpers/core/CommonFunctions.ps1"
    . "$PSScriptRoot/../helpers/orchestrators/InstagramProcessing.ps1"

    $SourcePath = $InstagramExportPath

    # ---- Initialize DestDir settings and logging BEFORE the first log write ----
    $errorOutputRoot = if ($DestDir) { Join-Path $DestDir 'error_reports' } else { Join-Path $InstagramExportPath 'error_reports' }
    $loggingBasePath = if ($DestDir) { $DestDir } else { $InstagramExportPath }
    $orchContext = Start-OrchestratorRun `
        -Pipeline 'Repair-InstagramMedia' `
        -DestDir $DestDir `
        -EstimatedBytes $__ramNeededBytes `
        -IndexPaths @($DestDir) `
        -FunctionName 'Repair-InstagramMedia' `
        -LoggingBasePath $loggingBasePath `
        -ErrorRoot $errorOutputRoot `
        -BoundParameters $PSBoundParameters `
        -SkipThumbnails:$SkipThumbnails `
        -SkipTempAllocation
    $destCtx = $orchContext.DestCtx
    $errorHandle = $orchContext.ErrorHandle
    $indexStates = $orchContext.IndexStates
    $defenderExclusionPaths = $orchContext.DefenderExclusionPaths
    $skipNsfwDetection = $false
    if ($orchContext.ResolvedParams) {
        $skipGeocoding          = $orchContext.ResolvedParams.SkipGeocoding
        $skipDedup              = $orchContext.ResolvedParams.SkipDedup
        $skipIntegrity          = $orchContext.ResolvedParams.SkipIntegrity
        $skipJpegReencode       = $orchContext.ResolvedParams.SkipJpegReencode
        $skipWebPReencode       = $orchContext.ResolvedParams.SkipWebPReencode
        $skipPngReencode        = $orchContext.ResolvedParams.SkipPngReencode
        $skipThumbnails         = $orchContext.ResolvedParams.SkipThumbnails
        $skipNsfwDetection      = $orchContext.ResolvedParams.SkipNsfwDetection
        $canDetectOutfits       = $orchContext.ResolvedParams.CanDetectOutfits
        $VideoEncoderPreference = $orchContext.ResolvedParams.VideoEncoderPreference
        $TempPath               = $orchContext.ResolvedParams.TempPath
    }
    $modelReadyState   = $orchContext.ModelReadyState
    $modelReserveBytes = $orchContext.ModelReserveBytes
    $caps              = $orchContext.Caps

    # ---- Estimate input size and pre-allocate RAM before any extraction ----
    $__sizeEstimate = Measure-InstagramInputSize -ExportPath $InstagramExportPath
    $__isZipInput = [bool]$__sizeEstimate.IsZipInput
    $__inputBytes = [long]$__sizeEstimate.InputBytes
    $__ramNeededBytes = [long]$__sizeEstimate.RamNeededBytes
    $__ramNeededMB = [math]::Round($__ramNeededBytes / 1MB, 0)

    Write-Output ''
    Write-Output '  Instagram pipeline — input sizes:'
    if ($__isZipInput) {
        Write-Output ('    zip     {0,6} MB  (RAM estimate: zip × 1.2 + {1} MB overhead)' -f
            [math]::Round($__inputBytes / 1MB, 0), $__jsonOverheadMB)
    }
    elseif ($__inputBytes -gt 0) {
        Write-Output ('    media/  {0,6} MB' -f [math]::Round($__inputBytes / 1MB, 0))
    }
    Write-Output ('  RAM disk needed: {0} MB' -f $__ramNeededMB)
    Write-Output ''
    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMedia' `
        -Message ("Input scan: $([math]::Round($__inputBytes/1MB,0)) MB  RAM disk needed $__ramNeededMB MB  isZip=$__isZipInput.")

    # ---- Pre-allocate RAM disk (before extraction so ZIPs land on RAM) ----
    # Pre-allocates RAM disk for the full dataset before the section loop begins.
    # Uses Get-ProcessingTempAllocation directly (not Allocate-OrchestratorTempWorkDir)
    # because Instagram pre-allocates for ALL sections at once, not per-section.
    $tempAlloc = $null
    try {
        $tempAlloc = Get-ProcessingTempAllocation -RequiredBytes $__ramNeededBytes -AllowFallbackLocal -ModelReserveBytes $modelReserveBytes
        if ($tempAlloc -and $tempAlloc.Success -and $tempAlloc.TempPath) {
            $__diskType = $tempAlloc.DiskType
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMedia' `
                -Message "Pre-allocated $__diskType at '$($tempAlloc.TempPath)' ($__ramNeededMB MB requested)."
            Write-Output "  Pre-allocated $__diskType at '$($tempAlloc.TempPath)' ($__ramNeededMB MB requested)."
        }
        else {
            $__reason = if ($tempAlloc -and $tempAlloc.Error) { $tempAlloc.Error } else { 'unknown reason' }
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMedia' `
                -Message "RAM disk pre-allocation failed ($__reason) — sections will allocate temp individually."
            Write-Output "  [RAM disk] Pre-allocation failed ($__reason) — in-place fallback."
            $tempAlloc = $null
        }
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'TempAllocFailed' -Function 'Repair-InstagramMedia' `
            -Message "Pre-allocation failed: $($_.Exception.Message) — in-place fallback."
        $tempAlloc = $null
    }

    # ---- Extract ZIP to RAM (falls back to DestDir if RAM allocation failed) ----
    if ($__isZipInput) {
        $__extractBase = if ($tempAlloc -and $tempAlloc.TempPath) { $tempAlloc.TempPath } else { $DestDir }
        $extracted = Extract-ZipOrZipFolderToTemp -Path $InstagramExportPath -DestDir $__extractBase
        if ($extracted) { $InstagramExportPath = $extracted }
    }

    if (-not (Test-Path -LiteralPath $InstagramExportPath)) {
        throw "Repair-InstagramMedia: InstagramExportPath '$InstagramExportPath' does not exist."
    }

    $mediaDir = Join-Path $InstagramExportPath 'media'
    $activityDir = Join-Path $InstagramExportPath 'your_instagram_activity'
    if (-not (Test-Path -LiteralPath $activityDir)) {
        $activityDir = Join-Path $InstagramExportPath 'activity'
    }

    # ---- Read username from personal_information.json ----
    $instaUsername = Get-InstagramUsernameFromExport -ExportPath $InstagramExportPath
    Write-Verbose "Repair-InstagramMedia: resolved username '$instaUsername'."
    Write-Output ''

    # ---- Load Instagram JSON map once before section loop ----
    $instaMap = @{}
    $activityMediaPath = Join-Path $activityDir 'media'
    if (Test-Path -LiteralPath $activityMediaPath) {
        Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMedia' `
            -Action 'LoadJson' -Message "Loading Instagram JSON metadata from '$activityMediaPath'..."
        try {
            $instaMap = Read-InstagramJsonFiles -ActivityPath $activityMediaPath
            Write-Verbose ('Repair-InstagramMedia: Indexed {0} Instagram media entries.' -f $instaMap.Count)
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                -Message "Failed to load Instagram JSON metadata: $($_.Exception.Message)"
            $stats['Errors']++
        }
    }
    else {
        Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMedia' `
            -Message "No activity/media path found at '$activityMediaPath' — processing continues without JSON metadata (orphan mode)."
    }

    $canConvertMov = [bool]($caps.CanConvertMov)
    $canConvertStill = [bool]($caps.CanConvertStill)
    $canEmbedThumbnails = [bool]($caps.CanEmbedThumbnails)
    $defenderAvailable = [bool]($caps.DefenderAvailable)
    # Invoke-MediaPipeline now has 11 always-on steps (core rename/analysis/write/session flow).
    $sectionSteps = Get-PipelineStepCount -BaseCount 11 -SkipDedup ([bool]$SkipDedup) -SkipIntegrity ([bool]$SkipIntegrity) `
        -CanConvertMov $canConvertMov -CanConvertStill $canConvertStill -CanEmbedThumbnails $canEmbedThumbnails -CanDetectOutfits ([bool]$canDetectOutfits) -DefenderAvailable $defenderAvailable `
        -SkipNsfwDetection ([bool]$skipNsfwDetection)
    $stepTotal = $sectionSteps
    $stepIndex = 0
    $cancelled = $false
    # Defender exclusion paths added during processing — removed unconditionally in outer finally.
    $defenderExclusionPaths = [System.Collections.ArrayList]::new()
    $defenderExclusionAdded = $false

    # ---- Section definitions ----
    $sectionDefs = Get-InstagramSectionDefinitions
    $activeSections = Get-ActiveInstagramSections -MediaRoot $mediaDir
    if ($activeSections.Count -eq 0) {
        throw "Repair-InstagramMedia: No media subfolders found under '$mediaDir'. " +
        'Verify -InstagramExportPath is the root of an unzipped Instagram data export.'
    }

    # ---- DestDir-backed settings ----
    # Sidecar generation is deferred to Invoke-OutputLayout (post write-back); outputLayout
    # is resolved there from global settings or batch settings.outputLayout.

    # ---- Suspend Windows Search indexing ----
    $indexStates = [System.Collections.ArrayList]::new()
    foreach ($__idxPath in @($InstagramExportPath) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique) {
        [void]$indexStates.Add((Suspend-FolderIndexing -Path $__idxPath))
    }

    Register-ProcessingCancellationHandler
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Repair-InstagramMedia' `
        -Message ("Starting Instagram import. path='{0}' sections={1} jsonEntries={2} stepsPerSection={3}." -f
        $InstagramExportPath, $activeSections.Count, $instaMap.Count, $sectionSteps)

    try {
        if (-not $canConvertMov) {
            Write-Verbose 'Repair-InstagramMedia: FFmpeg unavailable — MOV→MP4 conversion skipped.'
        }
        if (-not $canConvertStill) {
            Write-Verbose 'Repair-InstagramMedia: No image converter — still conversion skipped.'
        }

        Initialize-ChunkProgressBar -Label 'Repair-InstagramMedia' -Total $activeSections.Count

        if ($tempAlloc -and $tempAlloc.Success -and $tempAlloc.TempPath) {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMedia' `
                -Message "Using pre-allocated temp at '$($tempAlloc.TempPath)'."
        }
        else {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMedia' `
                -Message 'No pre-allocated disk — per-section allocations will manage temp individually.'
        }

        # Finalise staging path now that username is known: dest/source/instagram/<username>
        # Media files are flattened to dest/media/instagram/<username> by Complete-DestDir.
        if ($DestDir -and $destCtx -and -not [string]::IsNullOrWhiteSpace($instaUsername)) {
            Set-DestCtxUsername -DestCtx $destCtx -DestDir $DestDir -Pipeline 'Repair-InstagramMedia' -Username $instaUsername
        }
        $effectiveInstaDest = if ($destCtx -and $destCtx.EffectivePath) { $destCtx.EffectivePath }
                              elseif ($DestDir) { Get-OrchestratorEffectivePath -DestDir $DestDir -Pipeline 'Repair-InstagramMedia' -Username $instaUsername }
                              else { $InstagramExportPath }
        $batchesDir = if ($DestDir) { Join-Path $DestDir 'batches' } else { $InstagramExportPath }
        if ($DestDir -and -not (Test-Path -LiteralPath $batchesDir)) { New-Item -Path $batchesDir -ItemType Directory -Force | Out-Null }
        # effectiveSourceDest is the same as effectiveInstaDest (both are SourceRoot).
        $effectiveSourceDest = if ($DestDir) { $effectiveInstaDest } else { $null }
        $lastSectionBatchPath = $null

        # ===========================================================================
        # Section loop: process each media subfolder through the full pipeline.
        # ===========================================================================
        foreach ($section in $activeSections) {
            if ($cancelled) { break }
            if (Test-ProcessingCancellationRequested) { $cancelled = $true; break }

            Advance-ChunkProgressBar
            $sectionFolder = if ($section.PSObject.Properties.Name -contains 'Folder') { [string]$section.Folder } else { '' }
            $srcDir = if ([string]::IsNullOrWhiteSpace($sectionFolder)) { '' } else { Join-Path $mediaDir $sectionFolder }
            $sectionName = $section.Name
            $statKey = $section.StatKey

            if ([string]::IsNullOrWhiteSpace($srcDir)) {
                Write-ProcessingLog -Level 'Warning' -EventType 'NoFilesFound' -Function 'Repair-InstagramMedia' `
                    -Message ("Section '{0}' has an empty source folder path — section skipped." -f $sectionName)
                continue
            }
            if (-not (Test-Path -LiteralPath $srcDir)) {
                Write-ProcessingLog -Level 'Warning' -EventType 'NoFilesFound' -Function 'Repair-InstagramMedia' `
                    -Message ("Section '{0}' source folder not found at '{1}' — section skipped." -f $sectionName, $srcDir)
                continue
            }

            $snapBefore = @{}
            foreach ($k in $stats.Keys) { $snapBefore[$k] = $stats[$k] }

            $stepIndex = 0
            $stepTotal = $sectionSteps

            # Repair file extensions before batch generation.
            try {
                $extResult = Repair-FileExtensions -Path $srcDir
                $stats['Errors'] += $extResult.Errors
                if ($extResult.Errors -gt 0) {
                    Add-ErrorReportEntriesFromResult -ErrorReportHandle $errorHandle -Severity 'Hard' `
                        -StepNumber -2 -StepDescription 'Repair-FileExtensions' `
                        -SourcePath $srcDir -Result $extResult
                }
            }
            catch {
                Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                    -Message "Repair-FileExtensions ($sectionName) failed: $($_.Exception.Message)"
                $stats['Errors']++
                Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                    -StepDescription 'Repair-FileExtensions' -SourcePath $srcDir -ErrorObject $_
            }

            # Generate batch JSON for this section.
            $stdBatchPath = $null
            $batch = $null
            try {
                $stdBatchPath = Get-FileListBatch -Path $srcDir
                $batch = Read-BatchJson -Path $stdBatchPath
            }
            catch {
                Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                    -Message "Batch generation ($sectionName) failed: $($_.Exception.Message)"
                $stats['Errors']++
                continue
            }

            $allRecords = [System.Collections.ArrayList]::new()
            foreach ($bFolder in $batch.folders) {
                if (-not $bFolder) { continue }
                foreach ($bFile in $bFolder.files) {
                    if (-not $bFile) { continue }
                    [void]$allRecords.Add($bFile)
                }
            }

            if ($allRecords.Count -eq 0) {
                Write-ProcessingLog -Level 'Warning' -EventType 'NoFilesFound' -Function 'Repair-InstagramMetadata' `
                    -Message ("No media files found in '$srcDir' ($sectionName) — section skipped.")
                continue
            }

            $__totalFilesInSection = @(Get-ChildItem -LiteralPath $srcDir -File -Recurse -ErrorAction SilentlyContinue).Count
            $__nonMediaInSection   = [math]::Max(0, $__totalFilesInSection - $allRecords.Count)
            $stats['NonMediaFiles'] += $__nonMediaInSection
            $stats[$statKey] += $allRecords.Count

            # ---- Temp allocation (mirrors Snapchat processFolder pattern) ----
            $innerTempAlloc = $null
            $tempWorkDir = $null
            $srcOnRamDisk = $false
            try {
                $requiredBytes = [long]0
                foreach ($bFile in $allRecords) {
                    if ($bFile.resolvedPath -and [System.IO.File]::Exists($bFile.resolvedPath)) {
                        try { $requiredBytes += [System.IO.FileInfo]::new($bFile.resolvedPath).Length } catch { Write-Verbose "Repair-InstagramMedia: could not read file size for '$($bFile.resolvedPath)': $($_.Exception.Message)" }
                    }
                }
                if ($requiredBytes -le 0) {
                    $fSize = Get-FolderSize -Path $srcDir -Recurse
                    $requiredBytes = if ($fSize -gt 0) { [long]$fSize } else { [long]256MB }
                }

                $sectionStrategy = Get-GalleryProcessingStrategy -SourcePath $srcDir -TempPath $TempPath -ExistingTempAlloc $tempAlloc -DoConversion:$canConvertMov -AllMainFiles $allRecords -EstimatedProcessingBytes $requiredBytes
                $strategyLast = $sectionStrategy
                if ($sectionStrategy.ForceInPlace) {
                    $strategySectionInPlaceCount++
                }
                else {
                    $strategySectionStagedCount++
                }
                Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMetadata' `
                    -Message ("Section '{0}' strategy: {1}; reason: {2}; sourceIsSsd={3}; movShare={4:P2}; movCount={5}; total={6}; tempOverride='{7}'" -f `
                        $sectionName, $sectionStrategy.Strategy, $sectionStrategy.Reason, $sectionStrategy.SourceIsSsd, $sectionStrategy.MovShare, $sectionStrategy.MovCount, $sectionStrategy.TotalCount, $sectionStrategy.TempPathOverride)

                if ($sectionStrategy.ForceInPlace) {
                    $alloc = [PSCustomObject]@{ TempWorkDir = $null; InnerTempAlloc = $null; SrcOnRamDisk = $false }
                }
                else {
                    $effectiveTempPath = if ($sectionStrategy.TempPathOverride) { $sectionStrategy.TempPathOverride } else { $TempPath }
                    $alloc = Allocate-OrchestratorTempWorkDir -OuterTempAlloc $tempAlloc -SourcePath $srcDir -RequiredBytes $requiredBytes -TempPath $effectiveTempPath -SectionName $sectionName -ModelReserveBytes $modelReserveBytes
                }
                if ($alloc.TempWorkDir) {
                    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMetadata' `
                        -Message ("Using temp work dir for section '$sectionName': '$($alloc.TempWorkDir)'.")
                }
                elseif ($alloc.SrcOnRamDisk) {
                    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-InstagramMetadata' `
                        -Message ("Section '$sectionName' source is already on RAM disk; processing in-place.")
                }

                $srcOnRamDisk = $alloc.SrcOnRamDisk
                $innerTempAlloc = $alloc.InnerTempAlloc
                $tempWorkDir = $alloc.TempWorkDir
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'TempAllocFailed' -Function 'Repair-InstagramMetadata' `
                    -Message ('Temp allocation failed ({0}); processing in-place.' -f $_.Exception.Message)
                $tempWorkDir = $null
                $innerTempAlloc = $null
            }

            if ($tempWorkDir) {
                [void]$indexStates.Add((Suspend-FolderIndexing -Path $tempWorkDir))
            }

            # Precompute chunk sizes and the full section step total before processing begins.
            $tempAvailBytes = 0L
            if ($tempWorkDir -and -not $srcOnRamDisk) {
                try { $tempAvailBytes = Get-AvailableSpace -Path $tempWorkDir } catch { Write-Verbose "Repair-InstagramMedia: could not query available space on '$tempWorkDir': $($_.Exception.Message)" }
                [System.Collections.ArrayList]$allChunks = Split-BatchFileRecords `
                    -FileRecords $allRecords.ToArray() -AvailableWorkingBytes $tempAvailBytes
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
            # Per section StepStart/StepSkipped events are:
            #   1) Match
            #   2) For each chunk: pipeline steps + Write-Back
            #   3) Deferred Sync-FileDates/OutputLayout notice (StepSkipped)
            $sectionSteps = 1 + ($chunkCount * ($baseSectionSteps + 1)) + 1
            $stepTotal = $sectionSteps
            Write-Verbose ("Repair-InstagramMetadata: $sectionName — {0} chunk(s)." -f $chunkCount)
            if ($chunkCount -gt 1) {
                Initialize-ChunkProgressBar `
                    -Label ("Repair-InstagramMetadata ($sectionName)") -Total $chunkCount
            }

            Initialize-OrchestratorProgressBar -Label ("Repair-InstagramMetadata ($sectionName)") -Total $stepTotal
            Write-ProcessingLog -Level 'Info' -EventType 'BatchStart' -Function 'Repair-InstagramMetadata' `
                -Message ("Beginning section '{0}': {1} file(s) in {2} chunk(s), {3} step(s)." -f
                $sectionName, $allRecords.Count, $chunkCount, $stepTotal)

            try {
                # Snapshot original resolved paths before any temp copies.
                $origPaths = @{}
                $createdTmpDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($bFile in $allRecords) { $origPaths[[object]$bFile] = $bFile.resolvedPath }

                $instaBatchPath = Get-InstagramSectionBatchPath `
                    -BatchesDir $batchesDir `
                    -Username $instaUsername `
                    -SectionName $sectionName `
                    -DestDir $DestDir
                try {
                    [void](Write-BatchJson -BatchObject $batch -Path $instaBatchPath)
                    if ($stdBatchPath -and (Test-Path -LiteralPath $stdBatchPath)) {
                        Remove-Item -LiteralPath $stdBatchPath -Force -ErrorAction SilentlyContinue
                    }
                    # no legacy batch index collection needed
                }
                catch {
                    Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                        -Message "Batch write ($sectionName) failed: $($_.Exception.Message)"
                    $stats['Errors']++
                }

                if (Test-ProcessingCancellationRequested) { $cancelled = $true }
                if ($cancelled) { continue }

                # -------------------------------------------------------------------
                # Step 1: Match-<section> (+copy-to-temp)
                # -------------------------------------------------------------------
                $stepIndex++
                Advance-OrchestratorProgressBar
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-InstagramMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal `
                    -Action "Match-$sectionName" `
                    -Message ('Step {0} of {1}: Match-{2} (+copy-to-temp)' -f $stepIndex, $stepTotal, $sectionName)
                Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Repair-InstagramMetadata' `
                    -Message ("Starting match for {0} file(s) in section '{1}'." -f $allRecords.Count, $sectionName)

                $gpsPoints = [System.Collections.ArrayList]::new()
                $orphanCount = 0

                foreach ($bFile in $allRecords) {
                    $origSrcPath = $origPaths[[object]$bFile]
                    $relUri = (Get-RelativePath -BasePath $InstagramExportPath -TargetPath $origSrcPath) -replace '\\', '/'
                    $instaRec = if ($instaMap.ContainsKey($relUri)) { $instaMap[$relUri] } else { $null }
                    if ($null -eq $instaRec) { $orphanCount++ }

                    $bFile | Add-Member -NotePropertyName 'instagramBatch' -NotePropertyValue $sectionName -Force

                    Add-InstagramMediaMetadata -InstaRec $instaRec -BFile $bFile `
                        -GpsPoints $gpsPoints -Stats $stats
                }

                if ($tempWorkDir -and -not $srcOnRamDisk) {
                    Copy-InstagramSectionFilesToTemp `
                        -BatchFiles $allRecords `
                        -SrcDir $srcDir `
                        -TempWorkDir $tempWorkDir `
                        -OrigPaths $origPaths
                }

                $stats['OrphansRenamed'] += $orphanCount
                Write-Verbose ("Repair-InstagramMetadata: $sectionName — {0} GPS points, {1} orphan(s)." -f
                    $gpsPoints.Count, $orphanCount)

                # GPS pre-cluster for geocoding warm-up.
                if (-not $SkipGeocoding -and $gpsPoints.Count -gt 0) {
                    try { $null = Invoke-GeoPreCluster -GpsPoints $gpsPoints.ToArray() }
                    catch {
                        Write-Verbose "Repair-InstagramMetadata: GPS pre-cluster ($sectionName) warning: $($_.Exception.Message)"
                    }
                }

                # Bulk content hash via exiftool metadata-strip.
                $hashTmpDir = Join-Path $env:TEMP "insta_hash_${sectionName}_${PID}"
                $hashArgFile = Join-Path $env:TEMP "insta_hash_args_${sectionName}_${PID}.txt"
                try {
                    New-Item -Path $hashTmpDir -ItemType Directory -Force | Out-Null
                    $hashLines = [System.Collections.ArrayList]::new()
                    [void]$hashLines.Add('-all=')
                    [void]$hashLines.Add('-o')
                    [void]$hashLines.Add("$hashTmpDir/")
                    foreach ($bFile in $allRecords) {
                        if ($bFile.resolvedPath) { [void]$hashLines.Add($bFile.resolvedPath) }
                    }
                    [System.IO.File]::WriteAllLines(
                        $hashArgFile, $hashLines, [System.Text.UTF8Encoding]::new($false))
                    $null = Invoke-ExifTool '-@' $hashArgFile

                    foreach ($bFile in $allRecords) {
                        $stripped = Join-Path $hashTmpDir $bFile.originalFileName
                        $hashSrc = if (Test-Path -LiteralPath $stripped) { $stripped }
                        else { $bFile.resolvedPath }
                        if ($hashSrc -and (Test-Path -LiteralPath $hashSrc)) {
                            $hashVal = (Get-FileHash -LiteralPath $hashSrc -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
                            if ($hashVal) {
                                $bFile | Add-Member -NotePropertyName 'contentHash' -NotePropertyValue $hashVal -Force
                                $bFile | Add-Member -NotePropertyName 'hashAlgorithm' -NotePropertyValue 'SHA256' -Force
                            }
                        }
                    }
                }
                finally {
                    if (Test-Path -LiteralPath $hashArgFile) {
                        Remove-Item -LiteralPath $hashArgFile -Force -ErrorAction SilentlyContinue
                    }
                    if (Test-Path -LiteralPath $hashTmpDir) {
                        Remove-Item -LiteralPath $hashTmpDir -Recurse -Force -ErrorAction SilentlyContinue
                    }
                }

                # Persist annotated metadata to batch JSON.
                try { [void](Write-BatchJson -BatchObject $batch -Path $instaBatchPath) }
                catch {
                    Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                        -Message "Batch persist after match ($sectionName) failed: $($_.Exception.Message)"
                    $stats['Errors']++
                }
                $__matchedCount = $allRecords.Count - $orphanCount
                Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function 'Repair-InstagramMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal -Action "Match-$sectionName" -Outcome 'success' `
                    -Message ("Match-{0}: {1} file(s) in, {2} matched, {3} orphan(s), {4} GPS point(s)." -f
                    $sectionName, $allRecords.Count, $__matchedCount, $orphanCount, $gpsPoints.Count)

                if (Test-ProcessingCancellationRequested) { $cancelled = $true }

                # -------------------------------------------------------------------
                # Chunk loop: pipeline → write-back → merge → cleanup
                # -------------------------------------------------------------------
                for ($ci = 0; $ci -lt $chunkCount; $ci++) {
                    $chunkRecords = $allChunks[$ci]
                    if ($null -eq $chunkRecords -or $chunkRecords.Count -eq 0) { continue }

                    if ($chunkCount -gt 1) {
                        Advance-ChunkProgressBar
                    }

                    $chunkBatchPath = $instaBatchPath
                    if ($tempWorkDir -or $srcOnRamDisk) {
                        try {
                            $effectiveTempDir = if ($srcOnRamDisk) { $srcDir } else { $tempWorkDir }
                            $newChunkArgs = [ordered]@{
                                SourceBatch   = $batch
                                ChunkFiles    = $chunkRecords.ToArray()
                                TempChunkPath = if (-not [string]::IsNullOrWhiteSpace($effectiveTempDir)) { $effectiveTempDir } else { $srcDir }
                            }
                            if ($DestDir) {
                                $__chunkBatchDir = script:Get-PipelineBatchDir -DestDir $DestDir -Pipeline 'Repair-InstagramMedia'
                                $newChunkArgs['ChunkBatchPath'] = Join-Path $__chunkBatchDir "$instaUsername-ChunkBatch.json"
                            }
                            $chunkBatchPath = New-ChunkBatch @newChunkArgs
                        }
                        catch {
                            Write-ProcessingLog -Level 'Warning' -EventType 'TempCopyFailed' `
                                -Function 'Repair-InstagramMetadata' `
                                -Message ("Chunk $($ci + 1)/$chunkCount batch build failed ({0}); skipping chunk." -f
                                $_.Exception.Message)
                            continue
                        }
                    }

                    $workDir = if ($srcOnRamDisk) { $srcDir } elseif ($tempWorkDir) { $tempWorkDir } else { $srcDir }

                    # Per-chunk pipeline step counters (must be initialized before AV step).
                    $ciStepIndex = [ref]$stepIndex
                    $ciStepTotal = $stepTotal
                    $siRef = $ciStepIndex
                    $cRef = [ref]$cancelled
                    $gpuSettings = $null
                    if ($null -ne $destCtx) { $gpuSettings = $destCtx.GpuSettings }

                    $chunkHasFiles = $false
                    foreach ($ckFile in $chunkRecords) {
                        if ($ckFile.resolvedPath -and (Test-Path -LiteralPath $ckFile.resolvedPath)) {
                            $chunkHasFiles = $true; break
                        }
                    }

                    # Virus scan the working directory before pipeline processing.
                    if ($defenderAvailable) {
                        $__scanSectionName  = $sectionName
                        $__scanChunkIndex   = $ci
                        $__scanChunkCount   = $chunkCount
                        $__scanFileCount    = $chunkRecords.Count
                        $scanContext = Invoke-OrchestratorStep -FunctionName 'Repair-InstagramMetadata' -StepIndex $siRef -StepTotal $ciStepTotal -Action 'Invoke-DefenderScan' -ScriptBlock {
                            $__ctx = Invoke-DefenderScanForBatch -Batch $batch -ChunkIndex $__scanChunkIndex -Files $__scanFileCount -ScanPath $workDir -ChunkFiles $chunkRecords
                            Write-ProcessingLog -Level 'Info' -EventType 'SecurityScanSummary' -Function 'Repair-InstagramMetadata' `
                                -Message ('[AV] {0} chunk {1}/{2}: scanned {3} file(s), threats={4}.' -f $__scanSectionName, ($__scanChunkIndex + 1), $__scanChunkCount, $__scanFileCount, $__ctx.ScanResult.Threats.Count)
                            $__ctx
                        }
                        $scanResult = $scanContext.ScanResult
                        $threatDetails = $scanContext.ThreatDetails
                        if (-not $scanResult.Clean) {
                            Write-ProcessingLog -Level 'Error' -EventType 'SecurityThreatDetected' -Function 'Repair-InstagramMetadata' `
                                -Message ("Defender detected {0} threat(s) in '{1}'. Aborting pipeline." -f $scanResult.Threats.Count, $workDir)
                            foreach ($__t in $scanResult.Threats) {
                                Write-ProcessingLog -Level 'Warning' -EventType 'SecurityThreat' -Function 'Repair-InstagramMetadata' `
                                    -Message ('  Threat: {0} | Resource: {1} | Action: {2}' -f $__t.ThreatName, $__t.TempFilePath, $__t.Action)
                            }
                            Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                                -StepNumber $ciStepIndex -StepDescription 'Invoke-DefenderScan' `
                                -SourcePath $workDir `
                                -ErrorDescription ('Defender detected {0} threat(s); pipeline aborted.' -f $scanResult.Threats.Count) `
                                -ErrorObject ($scanResult.Threats | ConvertTo-Json -Depth 5)
                            $cancelled = $true
                            break
                        }
                        if (-not $defenderExclusionAdded) {
                            $excPaths = @($workDir, $effectiveInstaDest) | Select-Object -Unique
                            foreach ($__excPath in $excPaths) {
                                Add-DefenderExclusion -Path $__excPath -ExclusionList $defenderExclusionPaths | Out-Null
                            }
                            $defenderExclusionAdded = $true
                        }
                    }

                    if ($chunkHasFiles) {
                        $chunkBatchPath = Invoke-MediaPipeline `
                            -BatchJsonPath $chunkBatchPath -WorkDir $workDir `
                            -SkipDedup ([bool]$SkipDedup) -SkipIntegrity ([bool]$SkipIntegrity) `
                            -CanConvertMov $canConvertMov -CanConvertStill $canConvertStill `
                            -DuplicatesFolder $DuplicatesFolder -CorruptFolder $CorruptFolder `
                            -ThrottleLimit $ThrottleLimit `
                            -SkipJpegReencode ([bool]$SkipJpegReencode) `
                            -SkipWebPReencode ([bool]$SkipWebPReencode) `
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
                            -WriteBackRoot $effectiveInstaDest `
                            -CallerName 'Repair-InstagramMedia' `
                            -ErrorReportHandle $errorHandle
                    }
                    else {
                        Write-ProcessingLog -Level 'Verbose' -EventType 'StepSkipped' `
                            -Function 'Repair-InstagramMetadata' `
                            -Message ("Chunk $($ci + 1)/$chunkCount ($sectionName): no files present on disk — pipeline skipped.")
                    }
                    $cancelled = $cRef.Value

                    if ($cancelled) { break }

                    # Write-Back: move processed files from temp to $effectiveInstaDest.
                    $stepIndex++
                    Advance-OrchestratorProgressBar
                    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-InstagramMetadata' `
                        -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Write-Back' `
                        -Message ('Step {0} of {1}: Write-Back ({2})' -f $stepIndex, $stepTotal, $sectionName)
                    Invoke-InstagramWriteBack -ChunkBatchPath $chunkBatchPath -InstaBatchPath $instaBatchPath -SrcDir $srcDir -TempWorkDir $tempWorkDir -SrcOnRamDisk:$srcOnRamDisk -EffectiveInstaDest $effectiveInstaDest -DestDirEnabled ([bool](-not [string]::IsNullOrWhiteSpace($DestDir))) -ChunkCount $chunkCount -ChunkIndex $ci -StepNumber $stepIndex -SectionName $sectionName -Stats $stats -ErrorReportHandle $errorHandle

                    if (Test-ProcessingCancellationRequested) { $cancelled = $true }
                    if ($cancelled) { break }
                }   # end chunk loop

            }   # end inner try
            finally {
                # Release inner-allocated temp; when reusing the outer RAM disk just
                # clean up the section subfolder — the outer finally handles the disk.
                if ($null -ne $innerTempAlloc) {
                    if ($DestDir -and $innerTempAlloc.TempPath -and -not $innerTempAlloc.InPlace) {
                        Save-TempFolderOnFailure -TempPath $innerTempAlloc.TempPath -DestDir $DestDir `
                            -Pipeline 'Repair-InstagramMedia' -ContextLabel $instaUsername `
                            -CallerName 'Repair-InstagramMetadata' | Out-Null
                    }
                    try { Remove-ProcessingTempFolder -TempResult $innerTempAlloc | Out-Null }
                    catch { Write-Verbose "Repair-InstagramMetadata: Remove-ProcessingTempFolder failed: $_" }
                    $innerTempAlloc = $null
                }
                elseif ($tempWorkDir -and (Test-Path -LiteralPath $tempWorkDir)) {
                    try {
                        Remove-Item -LiteralPath $tempWorkDir -Recurse -Force -ErrorAction SilentlyContinue
                    }
                    catch { Write-Verbose "Repair-InstagramMetadata: section temp cleanup failed: $_" }
                }
                $tempWorkDir = $null
            }

            # Copy non-media/non-batch files from the per-section source dir to dest/source/instagram.
            if ($DestDir) {
                $__srcDest = if ($effectiveSourceDest) { $effectiveSourceDest } else { $effectiveInstaDest }
                try {
                    $__srcResult = Copy-PipelineSourceFiles `
                        -SourcePath $srcDir `
                        -DestRoot $__srcDest `
                        -CallerName 'Repair-InstagramMetadata'
                    $stats['Errors'] += $__srcResult.Errors
                    if ($__srcResult.Errors -gt 0) {
                        Add-ErrorReportEntriesFromResult -ErrorReportHandle $errorHandle -Severity 'Hard' `
                            -StepNumber -1 -StepDescription 'Copy-PipelineSourceFiles' `
                            -SourcePath $srcDir -Result $__srcResult
                    }
                }
                catch {
                    Write-ProcessingLog -Level 'Warning' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                        -Message "CopySourceFiles for '$srcDir' failed: $($_.Exception.Message)"
                }
            }


            # Export accumulated GPS cache into the section batch.
            if (-not $cancelled -and (Test-Path -LiteralPath $instaBatchPath)) {
                try {
                    $gcBatch = Read-BatchJson -Path $instaBatchPath
                    Export-GeoCaches -BatchObject $gcBatch
                    [void](Write-BatchJson -BatchObject $gcBatch -Path $instaBatchPath)
                }
                catch {
                    Write-Verbose "Repair-InstagramMetadata: GPS cache export ($sectionName) failed — $($_.Exception.Message)"
                }
            }

            # --- Canonical renaming for all sections (images/videos) ---
            if (-not $cancelled -and (Test-Path -LiteralPath $instaBatchPath)) {
                try {
                    $renamePhotosResult = Rename-Photos -BatchJsonPath $instaBatchPath -BasePath $effectiveInstaDest
                    $renameVideosResult = Rename-Videos -BatchJsonPath $instaBatchPath -BasePath $effectiveInstaDest
                    Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function 'Repair-InstagramMetadata' `
                        -Message ('Canonical renaming: photos={0} videos={1} errors={2}' -f $renamePhotosResult.Renamed, $renameVideosResult.Renamed, ($renamePhotosResult.Errors + $renameVideosResult.Errors))
                }
                catch {
                    Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                        -Message "Canonical renaming failed ($sectionName): $($_.Exception.Message)"
                    $stats['Errors']++
                }
            }

            # Defer Sync-FileDates + OutputLayout until after section batch consolidation.
            if (-not $cancelled) {
                if (Test-ProcessingCancellationRequested) { $cancelled = $true }
            }
            if (-not $cancelled) {
                $stepIndex++
                Advance-OrchestratorProgressBar
                Write-ProcessingLog -Level 'Info' -EventType 'StepSkipped' -Function 'Repair-InstagramMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Sync-FileDates (deferred)' `
                    -Message ('Step {0} of {1}: Deferred Sync-FileDates/OutputLayout ({2}) until post-consolidation.' -f
                    $stepIndex, $stepTotal, $sectionName)
            }

            if ($instaBatchPath) {
                $stats['BatchJsonPath'] = $instaBatchPath
                $lastSectionBatchPath = $instaBatchPath
            }

            $modeFiles    = $stats[$statKey] - $snapBefore[$statKey]
            $modeOrphans  = $stats['OrphansRenamed'] - $snapBefore['OrphansRenamed']
            $modeErrors   = $stats['Errors'] - $snapBefore['Errors']
            $modeGPS      = $stats['GPSEmbedded'] - $snapBefore['GPSEmbedded']
            $modeConverted = $stats['Converted'] - $snapBefore['Converted']
            $modeNonMedia = $stats['NonMediaFiles'] - $snapBefore['NonMediaFiles']
            Write-InstagramSectionSummaryBlock -SectionName $sectionName -Stats ([PSCustomObject]@{
                FilesIn      = $modeFiles
                NonMediaFiles = $modeNonMedia
                Matched      = $modeFiles - $modeOrphans
                Orphans      = $modeOrphans
                GPSEmbedded  = $modeGPS
                ExifRepaired = $stats['ExifRepaired'] - $snapBefore['ExifRepaired']
                Converted    = $modeConverted
                StillConverted = $stats['StillConverted'] - $snapBefore['StillConverted']
                DatesSynced  = $stats['DatesSynced'] - $snapBefore['DatesSynced']
                Errors       = $modeErrors
            })
            Write-ProcessingLog -Level 'Info' -EventType 'BatchFinished' -Function 'Repair-InstagramMetadata' `
                -Message ("Finished ${sectionName}: {0} file(s), {1} orphan(s), {2} GPS, {3} converted, {4} error(s)." -f
                $modeFiles, $modeOrphans, $modeGPS, $modeConverted, $modeErrors)

        }   # end foreach section

        # No legacy pipeline batch index is written for Instagram step batches.

        # ===========================================================================
        # Final Sync-FileDates + OutputLayout (single pass after consolidation)
        # ===========================================================================
        if (-not $cancelled) {
            if (Test-ProcessingCancellationRequested) { $cancelled = $true }
        }
        if (-not $cancelled) {
            $finalBatchPath = if ($stats['BatchJsonPath']) { $stats['BatchJsonPath'] }
            else { $lastSectionBatchPath }
            if ($finalBatchPath -and (Test-Path -LiteralPath $finalBatchPath)) {
                Initialize-OrchestratorProgressBar -Label 'Repair-InstagramMedia (finalize)' -Total 2

                $stepIndex = 1
                $stepTotal = 2
                Advance-OrchestratorProgressBar
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-InstagramMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Sync-FileDates' `
                    -Message ('Step {0} of {1}: Sync-FileDates (final single pass)' -f $stepIndex, $stepTotal)
                try {
                    $syncResult = Sync-FileDates -BasePath $effectiveInstaDest -BatchJsonPath $finalBatchPath
                    $stats['DatesSynced'] += $syncResult.UpdatedFiles
                    $stats['Errors'] += $syncResult.Errors
                    if ($syncResult.Errors -gt 0) {
                        Add-ErrorReportEntriesFromResult -ErrorReportHandle $errorHandle -Severity 'Hard' `
                            -StepNumber 1 -StepDescription 'Sync-FileDates' `
                            -SourcePath $effectiveInstaDest -Result $syncResult
                    }
                }
                catch {
                    Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                        -Message "Final Sync-FileDates failed: $($_.Exception.Message)"
                    Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                        -StepNumber 1 -StepDescription 'Sync-FileDates' `
                        -SourcePath $finalBatchPath `
                        -ErrorDescription 'Final Sync-FileDates failed' -ErrorObject $_
                    $stats['Errors']++
                }

                $stepIndex = 2
                Advance-OrchestratorProgressBar
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-InstagramMetadata' `
                    -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Invoke-OutputLayout' `
                    -Message ('Step {0} of {1}: Invoke-OutputLayout (final single pass)' -f $stepIndex, $stepTotal)
                try {
                    $olResult = Invoke-OutputLayout -BatchJsonPath $finalBatchPath -DestDir $DestDir -Path $effectiveInstaDest
                    $stats['Errors'] += $olResult.Errors
                    if ($olResult.Errors -gt 0) {
                        Add-ErrorReportEntriesFromResult -ErrorReportHandle $errorHandle -Severity 'Hard' `
                            -StepNumber 2 -StepDescription 'Invoke-OutputLayout' `
                            -SourcePath $effectiveInstaDest -Result $olResult
                    }
                    Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function 'Repair-InstagramMetadata' `
                        -Message ('OutputLayout (final): layout={0} written={1} skipped={2}' -f
                        $olResult.OutputLayout, $olResult.SidecarsWritten, $olResult.Skipped)
                }
                catch {
                    Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                        -Message "Final Invoke-OutputLayout failed: $($_.Exception.Message)"
                    Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                        -StepNumber 2 -StepDescription 'Invoke-OutputLayout' `
                        -SourcePath $finalBatchPath `
                        -ErrorDescription 'Final output layout failed' -ErrorObject $_
                    $stats['Errors']++
                }
            }
            else {
                Write-ProcessingLog -Level 'Warning' -EventType 'StepSkipped' -Function 'Repair-InstagramMetadata' `
                    -Message 'Final Sync-FileDates/OutputLayout skipped: no batch JSON path available.'
            }
        }

        # ===========================================================================
        # Cross-section deduplication
        # ===========================================================================
        if (-not $SkipDedup -and $activeSections.Count -gt 1 -and -not $cancelled) {
            if (Test-ProcessingCancellationRequested) { $cancelled = $true }
        }
        if (-not $SkipDedup -and $activeSections.Count -gt 1 -and -not $cancelled) {
            Initialize-OrchestratorProgressBar -Label 'Repair-InstagramMedia (cross-dedup)' -Total 1
            $stepIndex = 1
            $stepTotal = 1
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-InstagramMetadata' `
                -StepIndex $stepIndex -StepTotal $stepTotal -Action 'CrossSection-Dedup' `
                -Message ("Step {0} of {1}: Cross-section dedup over '$effectiveInstaDest'." -f
                $stepIndex, $stepTotal)
            Invoke-InstagramCrossDedup `
                -EffectiveInstaDest $effectiveInstaDest `
                -DuplicatesFolder $DuplicatesFolder `
                -DestDir $DestDir `
                -Stats ([ref]$stats) `
                -ErrorHandle $errorHandle
        }

    }   # end outer try
    finally {
        # --- FINAL FLATTEN AND RENAME SWEEP ---
        try {
            $flatRoot = if (-not [string]::IsNullOrWhiteSpace($effectiveInstaDest)) { $effectiveInstaDest } elseif ($DestDir) { Get-OrchestratorEffectivePath -DestDir $DestDir -Pipeline 'Repair-InstagramMedia' -Username $instaUsername } else { $InstagramExportPath }
            Finalize-InstagramOutputRoot -FlatRoot $flatRoot -BatchJsonPath $stats['BatchJsonPath'] -DestDir $DestDir
        }
        catch {
            Write-Verbose "[FINAL FLATTEN/RENAME] sweep failed: $($_.Exception.Message)"
        }
        if ($script:MediaProcessingLoggingContext -and $script:MediaProcessingLoggingContext.filePath) {
            Add-LogErrorsToCollector -LogPath $script:MediaProcessingLoggingContext.filePath -ErrorReportHandle $errorHandle
        }
        Set-ErrorReportBatchPath -ErrorReportHandle $errorHandle -BatchJsonPath $stats['BatchJsonPath']
        Set-ErrorReportPipelineErrors -ErrorReportHandle $errorHandle -PipelineErrors $stats['Errors']
        $reportPath = Complete-ErrorReport -ErrorReportHandle $errorHandle
        if ($reportPath) {
            Write-ProcessingLog -Level 'Info' -EventType 'ErrorReportWritten' -Function 'Repair-InstagramMetadata' `
                -Message ("Error report written: '$reportPath'.")
            if ($DestDir) {
                try { [void]$errorReportRefs.Add((Get-RelativePath -BasePath $DestDir -TargetPath $reportPath) -replace '\\', '/') }
                catch { [void]$errorReportRefs.Add(($reportPath -replace '\\', '/')) }
            }
        }

        if ($cancelled) {
            Write-ProcessingLog -Level 'Warning' -EventType 'UserCancellation' `
                -Function 'Repair-InstagramMetadata' `
                -Signal (Get-ProcessingCancellationSignal) `
                -Message 'Pipeline execution cancelled by user.'
        }

        if ($orchContext) {
            Complete-OrchestratorRun -Context $orchContext -SkipErrorReport -Cancelled:$cancelled
        }

        if ($null -ne $destCtx) {
            $totalProcessed = $stats['PostsProcessed'] + $stats['StoriesProcessed'] +
            $stats['ReelsProcessed'] + $stats['ArchivedPostsProcessed'] +
            $stats['ProfilePhotosProcessed'] + $stats['OtherProcessed']
            $destStats = @{
                totalFiles             = $totalProcessed
                processedFiles         = [math]::Max($totalProcessed - $stats['Errors'], 0)
                skippedFiles           = $stats['OrphansRenamed']
                errorFiles             = $stats['Errors']
                durationSeconds        = if ($null -ne $script:MediaProcessingLoggingContext) {
                    [Math]::Round(
                        ((Get-Date) - $script:MediaProcessingLoggingContext.startedAt).TotalSeconds, 1)
                }
                else { 0 }
                postsProcessed         = $stats['PostsProcessed']
                storiesProcessed       = $stats['StoriesProcessed']
                reelsProcessed         = $stats['ReelsProcessed']
                archivedPostsProcessed = $stats['ArchivedPostsProcessed']
                profilePhotosProcessed = $stats['ProfilePhotosProcessed']
                otherProcessed         = $stats['OtherProcessed']
                orphansRenamed         = $stats['OrphansRenamed']
                gpsEmbedded            = $stats['GPSEmbedded']
                metadataEnriched       = $stats['MetadataEnriched']
                exifRepaired           = $stats['ExifRepaired']
                converted              = $stats['Converted']
                stillConverted         = $stats['StillConverted']
                thumbnailsEmbedded     = $stats['ThumbnailsEmbedded']
                screenshotsRenamed     = $stats['ScreenshotsRenamed']
                duplicatesFound        = $stats['DuplicatesFound']
                corruptDetected        = $stats['CorruptDetected']
                datesSynced            = $stats['DatesSynced']
                batchesConsolidated    = $stats['BatchesConsolidated']
            }
            if ($errorReportRefs.Count -gt 0) {
                $destStats['_errorReportPaths'] = @($errorReportRefs)
            }
            Complete-DestDir -DestDir $DestDir -Pipeline 'Repair-InstagramMedia' -Stats $destStats -Username $instaUsername
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' `
        -Function 'Repair-InstagramMedia' -Outcome 'success' `
        -Message (('Repair-InstagramMedia complete. posts={0} stories={1} reels={2} archived={3} ' +
        'profilePhotos={4} other={5} orphans={6} gps={7} dupes={8} corrupt={9} ' +
        'exifRepaired={10} converted={11} stillConverted={12} screenshots={13} ' +
        'datesSynced={14} batchesConsolidated={15} errors={16} strategyInPlaceSections={17} strategyStagedSections={18} lastStrategy={19}.') -f
        $stats['PostsProcessed'], $stats['StoriesProcessed'], $stats['ReelsProcessed'],
        $stats['ArchivedPostsProcessed'], $stats['ProfilePhotosProcessed'], $stats['OtherProcessed'],
        $stats['OrphansRenamed'], $stats['GPSEmbedded'],
        $stats['DuplicatesFound'], $stats['CorruptDetected'], $stats['ExifRepaired'],
        $stats['Converted'], $stats['StillConverted'],
        $stats['ScreenshotsRenamed'], $stats['DatesSynced'], $stats['BatchesConsolidated'],
        $stats['Errors'], $strategySectionInPlaceCount, $strategySectionStagedCount, $strategyLast.Strategy)

    $summaryRows = [ordered]@{
        'Posts'                = $stats['PostsProcessed']
        'Stories'              = $stats['StoriesProcessed']
        'Reels'                = $stats['ReelsProcessed']
        'Archived posts'       = $stats['ArchivedPostsProcessed']
        'Profile photos'       = $stats['ProfilePhotosProcessed']
        'Other'                = $stats['OtherProcessed']
        'Orphans renamed'      = $stats['OrphansRenamed']
        'GPS embedded'         = $stats['GPSEmbedded']
        'Metadata enriched'    = $stats['MetadataEnriched']
        'Duplicates found'     = $stats['DuplicatesFound']
        'Corrupt detected'     = $stats['CorruptDetected']
        'EXIF repaired'        = $stats['ExifRepaired']
        'MOV converted'        = $stats['Converted']
        'Still converted'      = $stats['StillConverted']
        'Screenshots renamed'  = $stats['ScreenshotsRenamed']
        'Dates synced'         = $stats['DatesSynced']
        'Batches consolidated' = $stats['BatchesConsolidated']
        'Errors'               = $stats['Errors']
    }
    Write-Output ''
    Write-Output '  Repair-InstagramMedia — results:'
    Write-Output ('  {0,-22}  {1,6}' -f 'Category', 'Count')
    Write-Output ('  {0}  {1}' -f ('-' * 22), ('-' * 6))
    foreach ($__row in $summaryRows.GetEnumerator()) {
        Write-Output ('  {0,-22}  {1,6}' -f $__row.Key, $__row.Value)
    }
    Write-Output ''

    return [PSCustomObject]@{
        PostsProcessed         = $stats['PostsProcessed']
        StoriesProcessed       = $stats['StoriesProcessed']
        ReelsProcessed         = $stats['ReelsProcessed']
        ArchivedPostsProcessed = $stats['ArchivedPostsProcessed']
        ProfilePhotosProcessed = $stats['ProfilePhotosProcessed']
        OtherProcessed         = $stats['OtherProcessed']
        OrphansRenamed         = $stats['OrphansRenamed']
        GPSEmbedded            = $stats['GPSEmbedded']
        MetadataEnriched       = $stats['MetadataEnriched']
        DuplicatesFound        = $stats['DuplicatesFound']
        CorruptDetected        = $stats['CorruptDetected']
        ExifRepaired           = $stats['ExifRepaired']
        Converted              = $stats['Converted']
        StillConverted         = $stats['StillConverted']
        ScreenshotsRenamed     = $stats['ScreenshotsRenamed']
        DatesSynced            = $stats['DatesSynced']
        BatchesConsolidated    = $stats['BatchesConsolidated']
        Errors                 = $stats['Errors']
        ProcessingStrategyInPlaceSections = $strategySectionInPlaceCount
        ProcessingStrategyStagedSections = $strategySectionStagedCount
        ProcessingStrategyLast = $strategyLast.Strategy
        ProcessingStrategyLastReason = $strategyLast.Reason
        BatchJsonPath          = $stats['BatchJsonPath']
    }
}

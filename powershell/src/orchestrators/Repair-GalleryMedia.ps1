# Public API: new canonical name
function Repair-GalleryMedia {
    <#
    .SYNOPSIS
    Orchestrates the media processing pipeline: EXIF repair, conversion, date sync, and renaming.
    .DESCRIPTION
    Uses a per-chunk pipeline: files are partitioned into size-bounded chunks, each chunk is
    optionally copied to a temp folder (RAM disk or SSD), processed through all pipeline steps,
    then moved back to the source. When no temp is available, files are processed in-place.
    .OUTPUTS
    PSCustomObject with aggregated statistics from all pipeline steps: TotalFiles, ExifRepaired,
    Converted, DatesSynced, Renamed, Errors. Includes a `BatchJsonPath` property pointing at
    the main JSON batch file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath = '.',
        # Processed files are written to <DestDir>/library instead of back to -Path.
        [Parameter(Mandatory = $false)][string]$DestDir,
        # When set, this run is treated as a named sub-gallery.
        [Parameter(Mandatory = $false)][string]$GalleryName,
        [Parameter(Mandatory = $false)][switch]$Perf
    )

    # Operational params resolved from global settings via ResolvedParams (Step 0).
    $BatchJsonPath        = $null
    $TempPath             = $null
    $SkipGeocoding        = $false
    $detectBlur           = $false
    $VideoEncoderPreference = @()
    $CorruptFolder        = 'Corrupt'
    $DuplicatesFolder     = 'Duplicates'

    # A run is a sub-gallery when GalleryName is explicitly supplied (single ZIP or uncompressed dir).
    # Multi-ZIP directories fan out automatically below — each recursive call passes its own GalleryName.
    $isSubGallery = -not [string]::IsNullOrWhiteSpace($GalleryName)
    $isMain       = -not $isSubGallery

    # Initialize pipeline statistics
    $pipelineStats = @{
        TotalFiles                 = 0
        ExtensionsFixed            = 0
        ExifRepaired               = 0
        MetadataEnriched           = 0
        CorruptDetected            = 0
        CorruptBytesSaved          = 0L
        DedupBytesSaved            = 0L
        Converted                  = 0
        MovBytesSaved              = 0L
        StillConverted             = 0
        StillBytesSaved            = 0L
        ThumbnailsEmbedded         = 0
        DatesSynced                = 0
        PhotosRenamed              = 0
        ScreenshotsRenamed         = 0
        VideosRenamed              = 0
        LivePhotosRenamed          = 0
        DuplicatesFound            = 0
        LibraryDuplicatesMoved     = 0
        LibraryMetadataTransferred = 0
        MetadataWritten            = 0
        Errors                     = 0
        Details                    = [System.Collections.ArrayList]::new()
    }
    $errorHandle = $null
    $errorReportRefs = [System.Collections.ArrayList]::new()

    # Prevent accidental modification of legacy TestData/TestDataCore folders
    $Path = $SourcePath

    $resolvedPath = Resolve-Path -Path $Path -ErrorAction SilentlyContinue
    if ($resolvedPath -and ($resolvedPath.Path -match 'TestDataCore' -or $resolvedPath.Path -match '\\TestData(\\|$)')) {
        Write-Error 'Refusing to run against legacy repository TestData/TestDataCore folders. Run against a working copy instead.'
        throw 'Refusing to run against legacy repository TestData/TestDataCore; use a working folder.'
    }

    # Operational flags — initialized to defaults, overridden by Step 0 (Invoke-PipelineSetup)
    # from global settings (ResolvedParams).
    $skipDedup        = $false
    $skipIntegrity    = $false
    $skipJpegReencode = $false
    $skipWebPReencode = $false
    $skipPngReencode  = $false
    $skipThumbnails   = $false

    # Caps, step total, and tool flags are resolved by Invoke-PipelineSetup (Step 0).
    $caps = $null
    $doConversion = $false; $doStillConversion = $false; $doRawDng = $false
    $doThumbnails = $false
    $canDetectArt = $false; $canClassifyScene = $false
    $skipNsfwDetection = $false; $canDetectOutfits = $false
    $pipelineStepTotal = 16  # placeholder; recomputed in Step 0

    # Validate folder path
    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }

    $absPath = (Resolve-Path -LiteralPath $Path).Path

    # Initialize DestDir settings and logging BEFORE any media extraction or copy operations.
    # This ensures the global batch exists before source files are modified.
    $errorOutputRoot = if ($DestDir) { Join-Path $DestDir 'error_reports' } else { Join-Path $absPath 'error_reports' }
    $loggingBasePath = if ($DestDir) { $DestDir } else { $absPath }
    # Bootstrap logging and error reporting only — temp alloc, model preflight,
    # indexing, and AV exclusion are handled by Invoke-PipelineSetup (Step 0).
    $orchContext = Start-OrchestratorRun `
        -Pipeline 'Repair-GalleryMedia' `
        -DestDir $DestDir `
        -FunctionName 'Repair-GalleryMedia' `
        -LoggingBasePath $loggingBasePath `
        -ErrorRoot $errorOutputRoot `
        -SkipTempAllocation `
        -SkipModelPreflight
    $destCtx = $orchContext.DestCtx
    $errorHandle = $orchContext.ErrorHandle

    if ($DestDir) {
        $effectiveWriteBackRoot = $destCtx.EffectivePath
        $effectiveSourceRoot = script:Get-PipelineSourceRoot -DestDir $DestDir -Pipeline 'Repair-GalleryMedia'
        $libraryRoot = Join-Path $DestDir 'library'
        if (-not (Test-Path -LiteralPath $libraryRoot)) {
            New-Item -Path $libraryRoot -ItemType Directory -Force | Out-Null
        }
    }
    else {
        $effectiveWriteBackRoot = $absPath
        $effectiveSourceRoot = $null
    }

    # Detect ZIP-based gallery inputs and extract them before pipeline execution.
    $extractRoot = $null          # set when ZIPs are extracted; used for non-media source copy
    $galleryZipPaths = @()
    $galleryZipTotalBytes = [long]0

    # Multi-ZIP fan-out: a directory of ZIPs with no GalleryName fans out one sub-gallery per ZIP.
    # When GalleryName is supplied, all ZIPs belong to that single named gallery — no fan-out.
    if ([string]::IsNullOrWhiteSpace($GalleryName) -and (Test-Path -LiteralPath $absPath -PathType Container)) {
        $zipFiles = @(Get-ChildItem -LiteralPath $absPath -File -Filter '*.zip' -ErrorAction SilentlyContinue)
        if ($zipFiles.Count -gt 1) {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-GalleryMedia' `
                -Message "Sub-gallery mode: processing $($zipFiles.Count) ZIP(s) individually from '$absPath'."
            $combinedResult = $null
            foreach ($zipFile in $zipFiles) {
                $zipGalleryName = [System.IO.Path]::GetFileNameWithoutExtension($zipFile.Name)
                Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-GalleryMedia' `
                    -Message "Sub-gallery: processing '$($zipFile.Name)' as gallery '$zipGalleryName'."
                $subArgs = @{ SourcePath = $zipFile.FullName; GalleryName = $zipGalleryName }
                if ($DestDir) { $subArgs.DestDir = $DestDir }
                $subResult = Repair-GalleryMedia @subArgs
                if ($null -eq $combinedResult) {
                    $combinedResult = $subResult
                } else {
                    $combinedResult.TotalFiles         += $subResult.TotalFiles
                    $combinedResult.ExifRepaired       += $subResult.ExifRepaired
                    $combinedResult.Converted          += $subResult.Converted
                    $combinedResult.StillConverted     += $subResult.StillConverted
                    $combinedResult.DatesSynced        += $subResult.DatesSynced
                    $combinedResult.PhotosRenamed      += $subResult.PhotosRenamed
                    $combinedResult.VideosRenamed      += $subResult.VideosRenamed
                    $combinedResult.LivePhotosRenamed  += $subResult.LivePhotosRenamed
                    $combinedResult.DuplicatesFound    += $subResult.DuplicatesFound
                    $combinedResult.Errors             += $subResult.Errors
                }
            }
            return $combinedResult
        }
    }

    # Detect ZIP inputs and estimate size — needed to size temp in Step 0.
    # Actual extraction happens in Copy-GalleryChunkToTemp.
    $extractRoot = $null
    $galleryZipPaths = @()
    $galleryZipTotalBytes = 0L
    $galleryZipMediaCount = 0
    if ((Test-Path -LiteralPath $absPath -PathType Leaf) -and $absPath.ToLower().EndsWith('.zip')) {
        $galleryZipPaths = @($absPath)
    }
    elseif (Test-Path -LiteralPath $absPath -PathType Container) {
        $galleryZipPaths = @(Get-ChildItem -LiteralPath $absPath -File -Filter '*.zip' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    }
    $mediaExtPattern = Get-ImageExtensionPattern
    $videoExtPattern = Get-VideoExtensionPattern
    foreach ($zipPath in $galleryZipPaths) {
        try { $galleryZipTotalBytes += Measure-ZipUncompressedBytes -ZipPath $zipPath }
        catch { Write-Verbose "ZIP size estimation failed for '$zipPath': $($_.Exception.Message)" }
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
            $zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                $galleryZipMediaCount += @($zip.Entries | Where-Object {
                    $ext = [System.IO.Path]::GetExtension($_.Name)
                    $ext -and ($ext -match $mediaExtPattern -or $ext -match $videoExtPattern)
                }).Count
            } finally { $zip.Dispose() }
        }
        catch { Write-Verbose "ZIP media count failed for '$zipPath': $($_.Exception.Message)" }
    }
    # Capture any existing library batch index BEFORE the current run's write-back so
    # the cross-library dedup step (post-chunk) can compare incoming files against the
    # prior library state. With -DestDir use the pipeline index; without it scan the
    # media dir directly (no-DestDir, in-place mode).
    $SnapchatBatchJsonPath = $null
    $prevLibBatchPath = $null
    if ($null -ne $destCtx) {
        try {
            $prevLibBatchPath = if ($DestDir) {
                script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline 'Repair-GalleryMedia'
            }
            else {
                Find-BatchJson -Path $effectiveWriteBackRoot
            }
            # Only treat as "previous run" if the index/batch actually exists on disk.
            if ($prevLibBatchPath -and -not (Test-Path -LiteralPath $prevLibBatchPath)) {
                $prevLibBatchPath = $null
            }
        }
        catch { Write-Verbose "Repair-GalleryMedia: could not locate existing library batch: $_" }
    }

    if ($DestDir) {
        try {
            $candidate = script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline 'Repair-SnapchatMedia'
            if ($candidate -and (Test-Path -LiteralPath $candidate)) {
                $SnapchatBatchJsonPath = $candidate
            }
        }
        catch { Write-Verbose "Repair-GalleryMedia: could not locate Snapchat pipeline batch: $_" }
    }

    $galleryName = Get-EffectiveGalleryName -Name $GalleryName -InputPath $Path
    $cfArg = if (-not [string]::IsNullOrWhiteSpace($CorruptFolder)) { $CorruptFolder } else { 'Corrupt' }
    $dfArg = if (-not [string]::IsNullOrWhiteSpace($DuplicatesFolder)) { $DuplicatesFolder } else { 'Duplicates' }
    $cancelled = $false
    $fatalOccurred = $false

    $script:_perfSetupSw = [System.Diagnostics.Stopwatch]::StartNew()

    $chunkIndex = 0
    $mainBatch = $null
    $allMainFiles = [System.Collections.ArrayList]::new()
    $estimatedProcessingBytes = 0L
    $sourceFileCount = 0
    Register-ProcessingCancellationHandler
    try {
        # Step 0: one-time pipeline setup (model preflight, temp alloc, indexing, AV exclusion)
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
            -StepIndex 0 -StepTotal 0 -Action 'Invoke-PipelineSetup' `
            -Message 'Step 0: Invoke-PipelineSetup'
        Invoke-PipelineSetup `
            -SourcePath $absPath `
            -OrchContext $orchContext `
            -BoundParameters $PSBoundParameters `
            -ZipEstimatedBytes $galleryZipTotalBytes `
            -ZipCount $galleryZipPaths.Count `
            -GalleryName $galleryName `
            -TempPath $TempPath `
            -EffectiveDestPath $effectiveWriteBackRoot
        $tempAlloc         = $orchContext.TempAlloc
        $modelReadyState   = $orchContext.ModelReadyState
        $modelReserveBytes = $orchContext.ModelReserveBytes
        $caps              = $orchContext.Caps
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
            $detectBlur             = $orchContext.ResolvedParams.DetectBlur
            $VideoEncoderPreference = $orchContext.ResolvedParams.VideoEncoderPreference
            $TempPath               = $orchContext.ResolvedParams.TempPath
        }
        # Re-probe tool availability directly — the Caps object may have been populated
        # before logging was initialized (Start-OrchestratorRun) and can carry stale False
        # values even after Invoke-PipelineSetup re-runs Get-PipelineCapabilities.
        $doConversion      = [bool](Test-FFmpegAvailable)
        $doStillConversion = [bool]((Test-ImageMagickAvailable) -or $doConversion)
        $doRawDng          = [bool](Invoke-OptionalFunction -FunctionName 'Test-RawTherapeeAvailable')
        $doThumbnails      = (-not $skipThumbnails) -and ($doStillConversion -or [bool](Test-LibVipsAvailable))
        $canDetectArt      = [bool](Test-ArtModelAvailable)
        $canClassifyScene  = [bool](Test-SceneModelAvailable)
        Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-GalleryMedia' `
            -Message "Tool flags: ffmpeg=$doConversion; still=$doStillConversion; raw=$doRawDng; thumbnails=$doThumbnails; art=$canDetectArt; scene=$canClassifyScene; nsfw=$(-not $skipNsfwDetection)"

        # Recompute step total now that all flags are resolved from Step 0.
        # BaseCount=16: Invoke-PipelineSetup, Copy-ToTemp, Invoke-DefenderScan (always),
        # Find-MediaDuplicates, Check-Integrity, Repair-ExifMetadata,
        # Rename-Photos, Rename-Screenshots, Rename-Videos, Rename-LivePhotos,
        # Find-NearDuplicates, Sync-StackMetadata, Invoke-AiEnrichment, Enrich-MediaMetadata,
        # Write-MediaMetadata, Invoke-SessionBackfill, Sync-FileDates.
        # +1 per optional: dedup, integrity, NSFW, converts.
        # Copy-Back + Invoke-OutputLayout + PipelineCleanup counted inline via stepIndex++.
        $pipelineStepTotal = Get-PipelineStepCount `
            -BaseCount 16 `
            -SkipDedup:([bool]$skipDedup) `
            -SkipIntegrity:([bool]$skipIntegrity) `
            -CanConvertMov:$doConversion `
            -CanConvertStill:$doStillConversion `
            -CanEmbedThumbnails:$doThumbnails `
            -CanDetectArt:$canDetectArt `
            -CanClassifyScene:$canClassifyScene `
            -CanConvertRaw:$doRawDng `
            -DetectBlur:([bool]$detectBlur) `
            -CanDetectOutfits:([bool]$canDetectOutfits) `
            -SkipNsfwDetection:([bool]$skipNsfwDetection) `
            -HasDestDir:([bool]$DestDir) `
            -HasPrevLibBatch:([bool]$prevLibBatchPath)

        $availableBytes = Get-TempCapacityBytes -TempResult $tempAlloc

        # Phase 1b: Inventory — extension repair, batch generation, file enumeration.
        # Runs after Step 0 so it appears in the log after pipeline setup.
        $preStepResult = Invoke-GalleryPreSteps `
            -AbsPath $absPath `
            -DestDir $DestDir `
            -EffectiveWriteBackRoot $effectiveWriteBackRoot `
            -IsMain:$isMain `
            -BatchJsonPath ([ref]$BatchJsonPath) `
            -PipelineStats ([ref]$pipelineStats)

        $mainBatch = $preStepResult.MainBatch
        $allMainFiles = $preStepResult.AllMainFiles
        $estimatedProcessingBytes = $preStepResult.EstimatedProcessingBytes
        Write-Verbose "[Inventory] Estimated processing bytes=$estimatedProcessingBytes (~$([math]::Round($estimatedProcessingBytes / 1MB, 2)) MB)"

        # Phase 2: Partition files into size-bounded chunks (Live Photo pairs always pinned together).
        Write-Verbose "`n[Chunk] Partitioning $($allMainFiles.Count) files..."
        $chunkBuildResult = Build-GalleryMediaChunks -AbsPath $absPath -BatchJsonPath $BatchJsonPath -AllMainFiles $allMainFiles -AvailableBytes $availableBytes
        $chunks = $chunkBuildResult.Chunks
        $preScanResult = $chunkBuildResult.PreScanResult
        Write-Verbose "[Chunk] $($chunks.Count) chunk(s) to process."

        # Chunk plan summary table
        $__isZip = $galleryZipPaths.Count -gt 0
        $__lw = 7; $__fw = 8; $__rw = 14
        $__sep = '  +' + ('-' * ($__lw + 2)) + '+' + ('-' * ($__fw + 2)) + '+' + ('-' * ($__rw + 2)) + '+'
        Write-Information '' -InformationAction Continue
        Write-Information ('  Batch Plan ({0} batch(es)):' -f $chunks.Count) -InformationAction Continue
        Write-Information $__sep -InformationAction Continue
        Write-Information ('  | {0} | {1} | {2} |' -f 'Batch'.PadRight($__lw), 'Files'.PadLeft($__fw), 'Reason'.PadRight($__rw)) -InformationAction Continue
        Write-Information $__sep -InformationAction Continue
        for ($__ci = 0; $__ci -lt $chunks.Count; $__ci++) {
            $__chunk = $chunks[$__ci]
            $__count = if ($__isZip -and $__chunk.Count -eq 0) { $galleryZipMediaCount } else { $__chunk.Count }
            $__reason = if ($__isZip) { 'zip' } elseif ($chunks.Count -eq 1) { 'single' } else { 'space' }
            Write-Information ('  | {0} | {1} | {2} |' -f ($__ci + 1).ToString().PadRight($__lw), $__count.ToString().PadLeft($__fw), $__reason.PadRight($__rw)) -InformationAction Continue
        }
        Write-Information $__sep -InformationAction Continue
        Write-Information '' -InformationAction Continue

        # For ZIP inputs the batch is built from the unextracted ZIP so TotalFiles = 0;
        # use the ZIP media entry count instead. For non-ZIP inputs use the batch count.
        $sourceFileCount = if ($galleryZipMediaCount -gt 0) { $galleryZipMediaCount } else { $pipelineStats.TotalFiles }
        if ($galleryZipMediaCount -gt 0 -and $pipelineStats.TotalFiles -eq 0) {
            $pipelineStats.TotalFiles = $galleryZipMediaCount
        }

        Initialize-OrchestratorProgressBar -Label 'Repair-GalleryMedia' -Total $pipelineStepTotal
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Repair-GalleryMedia' -Message "Starting pipeline for path: $absPath with $sourceFileCount file(s)."
        $globalHashMap = [ordered]@{}

        # Pre-seed hash map from a prior Snapchat batch so library files that are
        # byte-for-byte identical to a Snapchat file get quarantined as duplicates.
        if (-not [string]::IsNullOrWhiteSpace($SnapchatBatchJsonPath)) {
            if (-not (Test-Path -LiteralPath $SnapchatBatchJsonPath)) {
                Write-Warning "SnapchatBatchJsonPath '$SnapchatBatchJsonPath' does not exist — cross-library dedup skipped."
            }
            else {
                Write-Verbose "Repair-GalleryMedia: loading Snapchat content hashes from '$SnapchatBatchJsonPath'..."
                try {
                    $snapBatch = Read-BatchJson -Path $SnapchatBatchJsonPath
                    $snapLoaded = 0
                    foreach ($snapFolder in $snapBatch.folders) {
                        if (-not $snapFolder) { continue }
                        foreach ($snapFile in $snapFolder.files) {
                            if (-not $snapFile -or -not $snapFile.contentHash) { continue }
                            if (-not $globalHashMap.Contains($snapFile.contentHash)) {
                                $globalHashMap[$snapFile.contentHash] = $snapFile
                                $snapLoaded++
                            }
                        }
                    }
                    Write-Verbose "Repair-GalleryMedia: loaded $snapLoaded Snapchat content hash(es) as dedup reference."
                    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
                        -Message "Loaded $snapLoaded Snapchat content hash(es) from '$SnapchatBatchJsonPath' for cross-library dedup."
                }
                catch {
                    Write-Warning "Repair-GalleryMedia: failed to load Snapchat batch hashes — $_"
                }
            }
        }

        $geoPreCluster = $null
        $geoCacheData = $null

        # Start background geocoding job using GPS points from the pre-scan.
        # Launched before the chunk loop so it runs concurrently with copy-to-temp,
        # full metadata read, dedup, integrity, and EXIF repair — all steps that
        # previously had to complete before the geo job could even start.
        if ($null -ne $preScanResult -and $preScanResult.GpsCount -gt 0 -and $BatchJsonPath) {
            $geoModulePath = (Get-Module MediaProcessing -ErrorAction SilentlyContinue).Path
            if ($geoModulePath) {
                $preScanGpsPoints = Get-GpsPointsFromFileRecords -FileRecords @($allMainFiles)
                if ($preScanGpsPoints.Count -gt 0) {
                    try {
                        $geoPreCluster = Start-GeoPreClusterJob -BatchJsonPath $BatchJsonPath `
                            -ModulePath $geoModulePath -GpsPoints $preScanGpsPoints
                        Write-Verbose "[Pre-split] Geo pre-cluster job started: $(if ($geoPreCluster) { $geoPreCluster.Job.Id } else { 'skipped' })"
                    }
                    catch { Write-Verbose "[Pre-split] Geo pre-cluster failed to start (non-fatal): $_" }
                }
            }
        }

        if ($null -ne $geoPreCluster) {
            $geoResult = $null
            try {
                $geoResult = Wait-GeoPreClusterJob -Job $geoPreCluster.Job -ProgressState $geoPreCluster.ProgressState
            }
            catch {
                Write-Warning "Repair-GalleryMedia: Geo pre-cluster wait failed: $_"
            }

            if ($geoResult -and -not $geoResult.Success) {
                if ($geoResult.Error403) {
                    throw "Geo pre-cluster failed with 403: $($geoResult.ErrorMessage)"
                }
                Write-Warning "Geo pre-cluster failed non-fatally: $($geoResult.ErrorMessage)"
            }
            elseif ($geoResult -and $geoResult.Success) {
                $geoCacheData = $geoResult.CacheData
            }

            $geoPreCluster = $null
        }

        $script:_perfSetupSw.Stop()
        Write-ProcessingPerfStep -Label 'Repair-GalleryMedia/Setup' -Elapsed $script:_perfSetupSw.Elapsed
        $script:_perfSetupSw = $null

        try {
            Invoke-GalleryChunkLoop `
                -AbsPath $absPath `
                -Chunks $chunks `
                -MainBatch $mainBatch `
                -BatchJsonPath ([ref]$BatchJsonPath) `
                -TempAlloc $tempAlloc `
                -EffectiveWriteBackRoot $effectiveWriteBackRoot `
                -EffectiveSourceRoot $effectiveSourceRoot `
                -DestDir $DestDir `
                -PipelineStepTotal $pipelineStepTotal `
                -DoConversion $doConversion `
                -DoStillConversion $doStillConversion `
                -DoRawDng $doRawDng `
                -DoThumbnails $doThumbnails `
                -DetectBlur:([bool]$detectBlur) `
                -SkipDedup:$skipDedup `
                -SkipIntegrity:$skipIntegrity `
                -SkipJpegReencode:$skipJpegReencode `
                -SkipWebPReencode:$skipWebPReencode `
                -SkipPngReencode:$skipPngReencode `
                -SkipGeocoding:$skipGeocoding `
                -SkipNsfwDetection:$skipNsfwDetection `
                -CanDetectOutfits:$canDetectOutfits `
                -CanDetectArt:$canDetectArt `
                -CanClassifyScene:$canClassifyScene `
                -VideoEncoderPreference $VideoEncoderPreference `
                -CorruptFolder $cfArg `
                -DuplicatesFolder $dfArg `
                -PipelineStats ([ref]$pipelineStats) `
                -GlobalHashMap ([ref]$globalHashMap) `
                -ErrorHandle $errorHandle `
                -Cancelled ([ref]$cancelled) `
                -ModelReadyState $modelReadyState `
                -PreScanResult $preScanResult `
                -GeoPreCluster $geoPreCluster `
                -GeoCacheData $geoCacheData `
                -GpuSettings $destCtx.GpuSettings `
                -DefenderExclusionPaths $orchContext.DefenderExclusionPaths `
                -IndexStates $orchContext.IndexStates `
                -SourceZipPaths $galleryZipPaths
        }
        catch {
            Write-ProcessingLog -Level 'Error' -EventType 'FatalError' -Function 'Repair-GalleryMedia' `
                -Message "Gallery chunk loop aborted: $($_.Exception.Message)"
            $pipelineStats.Errors++
            $cancelled = $true
            $fatalOccurred = $true
        }

        try {
            Invoke-GalleryPostProcessing `
                -DestDir $DestDir `
                -EffectiveWriteBackRoot $effectiveWriteBackRoot `
                -EffectiveSourceRoot $effectiveSourceRoot `
                -ExtractRoot $extractRoot `
                -PrevLibBatchPath $prevLibBatchPath `
                -BatchJsonPath $BatchJsonPath `
                -PipelineStats ([ref]$pipelineStats) `
                -ErrorHandle $errorHandle `
                -Cancelled ([ref]$cancelled) `
                -DuplicatesFolder $dfArg `
                -CorruptFolder $cfArg `
                -IsSubGallery:$isSubGallery `
                -StepTotal $pipelineStepTotal `
                -ChunkCount $chunks.Count
        }
        catch {
            Write-Verbose "Repair-GalleryMedia: post-processing failed: $_"
            $pipelineStats.Errors++
        }

        # Note: the library snapshot (Repair-GalleryMedia-Batch.json) is NOT
        # refreshed here via Get-FileListBatch. The pipeline batch already contains the
        # full, EXIF-enriched state of all processed files after Merge-ChunkBatch and
        # Update-BatchResolvedPaths run below. Calling Get-FileListBatch with the same
        # DestDir + Pipeline would overwrite the pipeline batch with a skeleton
        # (file-system-only, no EXIF/steps/hashes) copy, destroying the accumulated
        # per-file metadata that the next run needs for cross-library dedup.

        # Copy non-media files from ZIP extract root to dest/source/library before temp is released.
        # These are JSON exports, text files, etc. that arrived in the ZIP alongside media.
        if ($extractRoot -and $effectiveSourceRoot) {
            try {
                $srcCopy = Copy-PipelineSourceFiles `
                    -SourcePath $extractRoot `
                    -DestRoot $effectiveSourceRoot `
                    -CallerName 'Repair-GalleryMedia'
                $pipelineStats.Errors += $srcCopy.Errors
            }
            catch { Write-Verbose "Repair-GalleryMedia: CopySourceFiles sweep failed: $($_.Exception.Message)" }
        }

    } # end try
    finally {
        if ($script:MediaProcessingLoggingContext -and $script:MediaProcessingLoggingContext.filePath) {
            Add-LogErrorsToCollector -LogPath $script:MediaProcessingLoggingContext.filePath -ErrorReportHandle $errorHandle
        }
        Set-ErrorReportBatchPath -ErrorReportHandle $errorHandle -BatchJsonPath $BatchJsonPath
        Set-ErrorReportPipelineErrors -ErrorReportHandle $errorHandle -PipelineErrors $pipelineStats.Errors
        $reportPath = Complete-ErrorReport -ErrorReportHandle $errorHandle
        if ($reportPath) {
            $reportHasErrors = $false
            try {
                $reportDoc = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
                $reportHasErrors = (
                    ([int]$reportDoc.pipelineErrorCount -gt 0) -or
                    ([int]$reportDoc.hardErrorCount -gt 0) -or
                    ([int]$reportDoc.softErrorCount -gt 0)
                )
            }
            catch {
                # If the report cannot be inspected, keep the existing conservative warning.
                $reportHasErrors = $true
            }

            if ($reportHasErrors) {
                Write-ProcessingLog -Level 'Info' -EventType 'ErrorReportWritten' -Function 'Repair-GalleryMedia' `
                    -Message ("Error report written: '$reportPath'.")
                if ($DestDir) {
                    try { [void]$errorReportRefs.Add((Get-RelativePath -BasePath $DestDir -TargetPath $reportPath) -replace '\\', '/') }
                    catch { [void]$errorReportRefs.Add(($reportPath -replace '\\', '/')) }
                }
            }
        }

        if ($null -ne $geoPreCluster) {
            try {
                Stop-Job -Job $geoPreCluster.Job -ErrorAction SilentlyContinue
                Remove-Job -Job $geoPreCluster.Job -Force -ErrorAction SilentlyContinue
            }
            catch { Write-Verbose "Geo pre-cluster job cleanup failed: $_" }
            $geoPreCluster = $null
        }
        if ($cancelled) {
            Write-ProcessingLog -Level 'Warning' -EventType 'UserCancellation' -Function 'Repair-GalleryMedia' -Signal (Get-ProcessingCancellationSignal) -Message 'Pipeline execution cancelled by user.'
        }

        if ($orchContext) {
            # Complete-OrchestratorRun handles indexing resume, AV exclusion removal,
            # temp preservation on failure, and temp release unconditionally.
            Complete-OrchestratorRun -Context $orchContext -SkipErrorReport -Cancelled:$cancelled
        }
        # Flush any pending async batch writes and release the in-memory cache.
        $script:BatchCacheEnabled = $false
        Clear-BatchCache
        # Persist GPS cache and run stats to global settings.
        if ($null -ne $destCtx) {
            $destStats = @{
                totalFiles             = $pipelineStats.TotalFiles
                processedFiles         = $pipelineStats.TotalFiles - $pipelineStats.Errors
                skippedFiles           = 0
                errorFiles             = $pipelineStats.Errors
                durationSeconds        = if ($null -ne $script:MediaProcessingLoggingContext) {
                    [Math]::Round(((Get-Date) - $script:MediaProcessingLoggingContext.startedAt).TotalSeconds, 1)
                }
                else { 0 }
                exifRepaired           = $pipelineStats.ExifRepaired
                metadataEnriched       = $pipelineStats.MetadataEnriched
                converted              = $pipelineStats.Converted
                duplicatesFound        = $pipelineStats.DuplicatesFound
                libraryDuplicatesMoved = $pipelineStats.LibraryDuplicatesMoved
                photosRenamed          = $pipelineStats.PhotosRenamed
                videosRenamed          = $pipelineStats.VideosRenamed
            }
            if ($errorReportRefs.Count -gt 0) {
                $destStats['_errorReportPaths'] = @($errorReportRefs)
            }
            if ($isMain) {
                $destStats['_isMain'] = $true
                if ($BatchJsonPath) { $destStats['_mainGalleryBatchPath'] = $BatchJsonPath }
            }
            if (-not [string]::IsNullOrWhiteSpace($galleryName)) {
                $destStats['_galleryName'] = $galleryName
            }
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
                -StepIndex $pipelineStepTotal -StepTotal $pipelineStepTotal `
                -Action 'FinalLayout' `
                -Message ('Step {0} of {1}: FinalLayout' -f $pipelineStepTotal, $pipelineStepTotal)
            $script:_perfFinalLayoutSw = [System.Diagnostics.Stopwatch]::StartNew()
            Complete-DestDir -DestDir $DestDir -Pipeline 'Repair-GalleryMedia' -Stats $destStats
            $script:_perfFinalLayoutSw.Stop()
            Write-ProcessingPerfStep -Label 'Repair-GalleryMedia/FinalLayout' -Elapsed $script:_perfFinalLayoutSw.Elapsed
            $script:_perfFinalLayoutSw = $null
        }
    }

    # After all chunk merges, update resolvedPath fields in the main batch (if present).
    Finalize-GalleryBatchResolvedPaths -BatchJsonPath $BatchJsonPath

    Write-Verbose '\n========================================'
    Write-Verbose 'Pipeline Complete!'
    Write-Verbose '========================================'
    Write-Verbose "Extensions Fixed: $($pipelineStats.ExtensionsFixed)"
    Write-Verbose "EXIF Repaired: $($pipelineStats.ExifRepaired)"
    Write-Verbose "Corrupt Detected: $($pipelineStats.CorruptDetected)"
    Write-Verbose "Converted: $($pipelineStats.Converted)"
    Write-Verbose "Still Converted: $($pipelineStats.StillConverted)"
    Write-Verbose "Dates Synced: $($pipelineStats.DatesSynced)"
    Write-Verbose "Photos Renamed: $($pipelineStats.PhotosRenamed)"
    Write-Verbose "Screenshots Renamed: $($pipelineStats.ScreenshotsRenamed)"
    Write-Verbose "Videos Renamed: $($pipelineStats.VideosRenamed)"
    Write-Verbose "Live Photos Renamed: $($pipelineStats.LivePhotosRenamed)"
    Write-Verbose "Duplicates Found: $($pipelineStats.DuplicatesFound)"
    Write-Verbose "Metadata Written: $($pipelineStats.MetadataWritten)"
    Write-Verbose "Errors: $($pipelineStats.Errors)"
    Write-Information '' -InformationAction Continue
    Write-CleanMediaSummaryBlock -Title 'Repair-GalleryMedia Complete: ' -Stats ([PSCustomObject]@{
            TotalFiles             = $pipelineStats.TotalFiles
            ExtensionsFixed        = $pipelineStats.ExtensionsFixed
            CorruptDetected        = $pipelineStats.CorruptDetected
            CorruptSpaceSaved      = $(Format-FileSize -Bytes ([Math]::Abs($pipelineStats.CorruptBytesSaved)))
            DuplicatesFound        = $pipelineStats.DuplicatesFound
            DedupSpaceSaved        = $(Format-FileSize -Bytes ([Math]::Abs($pipelineStats.DedupBytesSaved)))
            LibraryDuplicatesMoved = $pipelineStats.LibraryDuplicatesMoved
            ExifRepaired           = $pipelineStats.ExifRepaired
            MetadataEnriched       = $pipelineStats.MetadataEnriched
            Converted              = $pipelineStats.Converted
            MovSpaceSaved          = $(Format-FileSize -Bytes ([Math]::Abs($pipelineStats.MovBytesSaved)))
            StillConverted         = $pipelineStats.StillConverted
            StillSpaceSaved        = $(Format-FileSize -Bytes ([Math]::Abs($pipelineStats.StillBytesSaved)))
            TotalSpaceSaved        = $(Format-FileSize -Bytes ([Math]::Abs($pipelineStats.CorruptBytesSaved + $pipelineStats.DedupBytesSaved + $pipelineStats.MovBytesSaved + $pipelineStats.StillBytesSaved)))
            DatesSynced            = $pipelineStats.DatesSynced
            LivePhotosRenamed      = $pipelineStats.LivePhotosRenamed
            PhotosRenamed          = $pipelineStats.PhotosRenamed
            ScreenshotsRenamed     = $pipelineStats.ScreenshotsRenamed
            VideosRenamed          = $pipelineStats.VideosRenamed
            MetadataWritten        = $pipelineStats.MetadataWritten
            Errors                 = $pipelineStats.Errors
        })

    # Sanity check: batch enumeration must have found files if source has files.
    # A mismatch here means Get-FileListBatch or Read-BatchJson failed silently.
    if ($sourceFileCount -gt 0 -and $pipelineStats.TotalFiles -eq 0) {
        Write-ProcessingLog -Level 'Warning' -EventType 'SanityCheckWarning' -Function 'Repair-GalleryMedia' `
            -Message "Batch enumeration returned 0 files but source has $sourceFileCount file(s). Batch generation may have failed."
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Repair-GalleryMedia' `
        -Outcome 'success' `
        -Message ("Completed. strategy={0}; reason={1}; sourceIsSsd={2}; movShare={3:P2}; movCount={4}; total={5}; errors={6}" -f `
            $strategy.Strategy, $strategy.Reason, $strategy.SourceIsSsd, $strategy.MovShare, $strategy.MovCount, $strategy.TotalCount, $pipelineStats.Errors)

    if ($fatalOccurred) {
        $esc   = [char]27
        $red   = "${esc}[31m"
        $reset = "${esc}[0m"
        $bar   = '#' * 80
        Write-Information '' -InformationAction Continue
        Write-Information "${red}${bar}${reset}" -InformationAction Continue
        Write-Information "${red}${bar}${reset}" -InformationAction Continue
        Write-Information '' -InformationAction Continue
        Write-Information "${red}FATAL EXIT OCCURED!${reset}" -InformationAction Continue
        Write-Information "${red}WARNING POSSIBLE DATA LOSS!${reset}" -InformationAction Continue
        Write-Information '' -InformationAction Continue
        Write-Information "${red}${bar}${reset}" -InformationAction Continue
        Write-Information "${red}${bar}${reset}" -InformationAction Continue
        Write-Information '' -InformationAction Continue
    }

    return [PSCustomObject]@{
        TotalFiles                 = $pipelineStats.TotalFiles
        ExtensionsFixed            = $pipelineStats.ExtensionsFixed
        ExifRepaired               = $pipelineStats.ExifRepaired
        CorruptDetected            = $pipelineStats.CorruptDetected
        CorruptBytesSaved          = $pipelineStats.CorruptBytesSaved
        DuplicatesFound            = $pipelineStats.DuplicatesFound
        DedupBytesSaved            = $pipelineStats.DedupBytesSaved
        LibraryDuplicatesMoved     = $pipelineStats.LibraryDuplicatesMoved
        LibraryMetadataTransferred = $pipelineStats.LibraryMetadataTransferred
        Converted                  = $pipelineStats.Converted
        MovBytesSaved              = $pipelineStats.MovBytesSaved
        StillConverted             = $pipelineStats.StillConverted
        StillBytesSaved            = $pipelineStats.StillBytesSaved
        DatesSynced                = $pipelineStats.DatesSynced
        PhotosRenamed              = $pipelineStats.PhotosRenamed
        ScreenshotsRenamed         = $pipelineStats.ScreenshotsRenamed
        VideosRenamed              = $pipelineStats.VideosRenamed
        LivePhotosRenamed          = $pipelineStats.LivePhotosRenamed
        MetadataWritten            = $pipelineStats.MetadataWritten
        Errors                     = $pipelineStats.Errors
        ProcessingStrategy         = $strategy.Strategy
        ProcessingStrategyReason   = $strategy.Reason
        ProcessingMovShare         = $strategy.MovShare
        PipelineSteps              = $pipelineStats.Details.ToArray()
        BatchJsonPath              = $BatchJsonPath
    }
}

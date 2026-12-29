<#
.SYNOPSIS
    Downloads and processes a TikTok user data export, enriching each video
    with metadata from the export JSON and running the full media pipeline.

.DESCRIPTION
    Accepts a TikTok user_data_tiktok.json export file.  Downloads each
    video and its cover image from the CDN URLs in the JSON, applies metadata
    (AllDates, description, keywords), and runs the full media-processing
    pipeline (EXIF repair → rename → enrich → write → sync).

    Output is written flat to <DestDir>/media/tiktok/<userName>/.
    Profile photo and video (if present) are saved alongside the processed
    media as profilePhoto.<ext> and ProfileVideo.mp4.

    If more than 5 consecutive downloads fail at the very start of the download
    phase the function throws an "expired export" error — re-export your data
    from TikTok and retry.

.PARAMETER JsonPath
    Path to the user_data_tiktok.json file from a TikTok data export.

.PARAMETER DestDir
    Root destination directory.  Processed media lands at
    <DestDir>/media/tiktok/<userName>/.

.PARAMETER SkipGeocoding
    Skip GPS → location-name resolution.

.PARAMETER SkipDedup
    Skip duplicate-detection sweep.

.PARAMETER SkipIntegrity
    Skip file-integrity check.

.PARAMETER SkipThumbnails
    Skip embedded-thumbnail generation.

.OUTPUTS
    PSCustomObject with:
        VideosDownloaded       -- video files successfully downloaded
        CoverImagesDownloaded  -- cover images successfully downloaded
        MetadataEnriched       -- files that received TikTok metadata
        ExifRepaired           -- EXIF dates/timestamps repaired
        Converted              -- MOV → MP4 conversions
        DatesSynced            -- filesystem timestamps synced to EXIF
        DuplicatesFound        -- duplicate files quarantined
        CorruptDetected        -- corrupt files quarantined
        Errors                 -- count of non-fatal errors
        BatchJsonPath          -- path to canonical Global-Batch.json
#>

# ---------------------------------------------------------------------------
# Public: Repair-TikTokMedia
# ---------------------------------------------------------------------------
function Repair-TikTokMedia {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidEmptyCatchBlock', '')]
    param(
        [Parameter(Mandatory = $true)][string]$JsonPath,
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
        VideosDownloaded      = 0
        CoverImagesDownloaded = 0
        MetadataEnriched      = 0
        ExifRepaired          = 0
        Converted             = 0
        StillConverted        = 0
        ThumbnailsEmbedded    = 0
        DatesSynced           = 0
        DuplicatesFound       = 0
        CorruptDetected       = 0
        Errors                = 0
        BatchJsonPath         = $null
    }
    $errorHandle = $null
    $strategy = [PSCustomObject]@{
        Strategy = 'uninitialized'
        Reason = 'not evaluated'
        SourceIsSsd = $null
        MovShare = 0.0
        MovCount = 0
        TotalCount = 0
        TempPathOverride = $null
        ForceInPlace = $false
    }

    # ---- Path normalisation ----
    $JsonPath = [System.IO.Path]::GetFullPath($JsonPath.TrimEnd('/\\'))
    $DestDir  = [System.IO.Path]::GetFullPath($DestDir.TrimEnd('/\\'))
    . "$PSScriptRoot/../helpers/core/CommonFunctions.ps1"

    if (-not (Test-Path -LiteralPath $JsonPath)) {
        throw "Repair-TikTokMedia: JsonPath '$JsonPath' does not exist."
    }

    # ---- DestDir context and logging ----
    $tiktokErrorOutputRoot = if ($DestDir) { Join-Path $DestDir 'error_reports' } else { Join-Path ([System.IO.Path]::GetDirectoryName($JsonPath)) 'error_reports' }
    $loggingBasePath = if ($DestDir) { $DestDir } else { [System.IO.Path]::GetDirectoryName($JsonPath) }
    $orchContext = Start-OrchestratorRun `
        -Pipeline 'Repair-TikTokMedia' `
        -DestDir $DestDir `
        -EstimatedBytes $__estBytes `
        -IndexPaths @($DestDir) `
        -FunctionName 'Repair-TikTokMedia' `
        -LoggingBasePath $loggingBasePath `
        -ErrorRoot $tiktokErrorOutputRoot `
        -BoundParameters $PSBoundParameters `
        -SkipThumbnails:$SkipThumbnails `
        -SkipTempAllocation
    $destCtx = $orchContext.DestCtx
    $errorHandle = $orchContext.ErrorHandle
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

    # ---- Parse TikTok JSON ----
    $tikTokData = $null
    try {
        $tikTokData = Read-TikTokJson -JsonPath $JsonPath
    }
    catch {
        throw "Repair-TikTokMedia: Failed to parse '$JsonPath': $($_.Exception.Message)"
    }

    $userName  = $tikTokData.UserName
    $videoList = @($tikTokData.VideoList)

    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-TikTokMedia' `
        -Message ("Parsed TikTok JSON: user='$userName'  videos={0}." -f $videoList.Count)
    Write-Output ''
    Write-Output "  TikTok pipeline — user: $userName  videos: $($videoList.Count)"
    Write-Output ''

    # ---- Resolve user output folder ----
    $tikTokMediaRoot = if ($null -ne $destCtx -and -not [string]::IsNullOrWhiteSpace($destCtx.EffectivePath)) {
        $destCtx.EffectivePath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($DestDir)) {
        Get-OrchestratorEffectivePath -DestDir $DestDir -Pipeline 'Repair-TikTokMedia'
    }
    else { (Get-Location).Path }
    $userFolder = Join-Path $tikTokMediaRoot $userName
    if (-not (Test-Path -LiteralPath $userFolder)) {
        New-Item -Path $userFolder -ItemType Directory -Force | Out-Null
    }

    # ---- Pipeline capabilities ----
    $canConvertMov      = [bool]($caps.CanConvertMov)
    $canConvertStill    = [bool]($caps.CanConvertStill)
    $canEmbedThumbnails = [bool]($caps.CanEmbedThumbnails)
    $defenderAvailable  = [bool]($caps.DefenderAvailable)
    $gpuSettings        = if ($null -ne $destCtx) { $destCtx.GpuSettings } else { $null }

    # Thumbnails are handled via cover images in the write-back step, not by
    # Add-EmbeddedThumbnail frame extraction — so suppress the pipeline thumbnail step.
    $stepTotal = Get-PipelineStepCount -BaseCount 12 -SkipDedup ([bool]$SkipDedup) -SkipIntegrity ([bool]$SkipIntegrity) `
        -CanConvertMov $canConvertMov -CanConvertStill $canConvertStill -CanEmbedThumbnails $false -CanDetectOutfits ([bool]$canDetectOutfits) -DefenderAvailable $defenderAvailable `
        -SkipNsfwDetection ([bool]$skipNsfwDetection)
    $stepIndex = 0
    $cancelled = $false

    # ---- Pre-allocate temp / RAM disk ----
    # Budget 100 MB per video; pipeline I/O benefits from RAM disk even though
    # network download remains the bottleneck. Fallback: process in the userFolder
    # if no temp work dir is allocated.
    $__estBytes = [long]([math]::Max([long]($videoList.Count * 100MB), 512MB))
    $tempAlloc  = $null
    try {
        $strategyCandidates = [System.Collections.ArrayList]::new()
        foreach ($v in $videoList) {
            if (-not $v) { continue }
            $fileName = 'video.mp4'
            if ($v.PSObject.Properties.Name -contains 'VideoLink' -and $v.VideoLink) {
                $parsedUri = $null
                if ([uri]::TryCreate($v.VideoLink, [System.UriKind]::Absolute, [ref]$parsedUri)) {
                    $uriPath = $parsedUri.AbsolutePath
                    $name = [System.IO.Path]::GetFileName($uriPath)
                    if (-not [string]::IsNullOrWhiteSpace($name)) { $fileName = $name }
                }
                if (-not $parsedUri) {
                    Write-Verbose "Repair-TikTokMedia: could not parse video link '$($v.VideoLink)' — using default filename '$fileName'."
                }
            }
            [void]$strategyCandidates.Add([PSCustomObject]@{ originalFileName = $fileName })
        }

        $strategy = Get-GalleryProcessingStrategy -SourcePath $userFolder -TempPath $TempPath -ExistingTempAlloc $null -DoConversion:$canConvertMov -AllMainFiles $strategyCandidates -EstimatedProcessingBytes $__estBytes
        Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-TikTokMedia' `
            -Message ("Processing strategy: {0}; reason: {1}; sourceIsSsd={2}; movShare={3:P2}; movCount={4}; total={5}; tempOverride='{6}'" -f `
                $strategy.Strategy, $strategy.Reason, $strategy.SourceIsSsd, $strategy.MovShare, $strategy.MovCount, $strategy.TotalCount, $strategy.TempPathOverride)

        if ($strategy.ForceInPlace) {
            $tempAlloc = [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DiskType = 'in-place' }
            $alloc = [PSCustomObject]@{ TempWorkDir = $null; InnerTempAlloc = $null; SrcOnRamDisk = $false }
        }
        else {
            $effectiveTempPath = if ($strategy.TempPathOverride) { $strategy.TempPathOverride } else { $TempPath }
            $tempAlloc = Get-ProcessingTempAllocation -RequiredBytes $__estBytes -BaseTempPath $effectiveTempPath -AllowFallbackLocal -ModelReserveBytes $modelReserveBytes
            $alloc = Allocate-OrchestratorTempWorkDir -OuterTempAlloc $tempAlloc -SourcePath $userFolder -RequiredBytes $__estBytes -TempPath $effectiveTempPath -SectionName 'tiktok_work' -ModelReserveBytes $modelReserveBytes
        }

        if ($alloc.TempWorkDir) {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-TikTokMedia' `
                -Message "Using work dir '$($alloc.TempWorkDir)' for TikTok processing."
            Write-Output ("  Using temp work dir: {0}" -f $alloc.TempWorkDir)
        }
        elseif ($alloc.SrcOnRamDisk) {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-TikTokMedia' `
                -Message "Source folder is already on RAM disk; no temp copy required."
        }
        $tempAlloc = if ($alloc.InnerTempAlloc) { $alloc.InnerTempAlloc } else { $tempAlloc }
        if ($alloc.TempWorkDir) {
            $workDir = $alloc.TempWorkDir
        }
        elseif ($alloc.SrcOnRamDisk) {
            $workDir = $userFolder
        }
        elseif (-not [string]::IsNullOrWhiteSpace($DestDir)) {
            $workDir = Join-Path $DestDir (Join-Path 'source' (Join-Path 'tiktok' $userName))
        }
        else {
            $workDir = $userFolder
        }
    }
    catch {
        Write-Error "Repair-TikTokMedia: pre-allocation failed: $($_.Exception.Message)"
        Write-ProcessingLog -Level 'Warning' -EventType 'TempAllocFailed' -Function 'Repair-TikTokMedia' `
            -Message "Pre-allocation failed: $($_.Exception.Message) — local fallback."
        $workDir = Join-Path $DestDir (Join-Path 'source' (Join-Path 'tiktok' $userName))
    }

    if (-not (Test-Path -LiteralPath $workDir)) {
        New-Item -Path $workDir -ItemType Directory -Force | Out-Null
    }
    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-TikTokMedia' `
        -Message "Work directory: '$workDir'."

    # ---- Suspend Windows Search indexing ----
    # Index $workDir (all pipeline I/O happens there) + $DestDir (final output root).
    # $userFolder is under $DestDir so suspending the root covers it.
    $indexStates = [System.Collections.ArrayList]::new()
    foreach ($__idxPath in @($workDir, $DestDir) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique) {
        [void]$indexStates.Add((Suspend-FolderIndexing -Path $__idxPath))
    }

    # Suspend AV scanning on work and output paths before any file I/O begins.
    $defenderExclusionPaths = [System.Collections.ArrayList]::new()
    $defenderExclusionAdded = $false
    if ($defenderAvailable) {
        foreach ($__excPath in @($workDir, $DestDir) | Select-Object -Unique) {
            Add-DefenderExclusion -Path $__excPath -ExclusionList $defenderExclusionPaths | Out-Null
        }
        $defenderExclusionAdded = $true
    }

    Register-ProcessingCancellationHandler
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Repair-TikTokMedia' `
        -Message ("Starting TikTok import. user='$userName'  videos={0}  destDir='$DestDir'." -f $videoList.Count)

    try {
        Initialize-OrchestratorProgressBar -Label 'Repair-TikTokMedia' -Total $stepTotal
        Write-ProcessingLog -Level 'Info' -EventType 'BatchStart' -Function 'Repair-TikTokMedia' `
            -Message ("Beginning TikTok import: user='$userName'  {0} video(s), {1} step(s)." -f $videoList.Count, $stepTotal)

        $batchesDir = if ($DestDir) { Join-Path $DestDir 'batches' } else { $workDir }
        if (-not (Test-Path -LiteralPath $batchesDir)) {
            New-Item -Path $batchesDir -ItemType Directory -Force | Out-Null
        }

        # =======================================================================
        # STEP: Download profile assets
        # =======================================================================
        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-TikTokMedia' `
            -StepIndex $stepIndex -StepTotal $stepTotal -Action 'DownloadProfileAssets' `
            -Message ('Step {0} of {1}: DownloadProfileAssets' -f $stepIndex, $stepTotal)

        Download-TikTokProfileAssets -TikTokData $tikTokData -UserFolder $userFolder -FunctionName 'Repair-TikTokMedia'

        if (Test-ProcessingCancellationRequested) { $cancelled = $true }

        # =======================================================================
        # STEP: Download videos + cover images
        # =======================================================================
        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-TikTokMedia' `
            -StepIndex $stepIndex -StepTotal $stepTotal -Action 'DownloadVideos' `
            -Message ('Step {0} of {1}: DownloadVideos ({2} entries)' -f $stepIndex, $stepTotal, $videoList.Count)

        Set-StepProgress -Label 'Download' -Current 0 -Total $videoList.Count

        $downloadResult = Download-TikTokVideoEntries -VideoList $videoList -WorkDir $workDir -FunctionName 'Repair-TikTokMedia'
        $downloadedRecords = $downloadResult.DownloadedRecords
        $coverMap = $downloadResult.CoverMap
        $stats['VideosDownloaded'] += $downloadResult.VideosDownloaded
        $stats['CoverImagesDownloaded'] += $downloadResult.CoverImagesDownloaded

        Set-StepProgress -Label 'Download' -Current $videoList.Count -Total $videoList.Count

        Write-ProcessingLog -Level 'Info' -EventType 'StepComplete' -Function 'Repair-TikTokMedia' `
            -Message ("Downloaded {0} video(s) and {1} cover image(s)." -f $stats['VideosDownloaded'], $stats['CoverImagesDownloaded'])

        if ($downloadedRecords.Count -eq 0) {
            Write-ProcessingLog -Level 'Warning' -EventType 'NoFilesFound' -Function 'Repair-TikTokMedia' `
                -Message 'No files were downloaded — nothing to process.'
            return [PSCustomObject]$stats
        }

        if (Test-ProcessingCancellationRequested) { $cancelled = $true }
        if ($cancelled) { return [PSCustomObject]$stats }

        # =======================================================================
        # STEP: Build batch JSON + apply TikTok metadata
        # =======================================================================
        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-TikTokMedia' `
            -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Match' `
            -Message ('Step {0} of {1}: Match (apply TikTok metadata)' -f $stepIndex, $stepTotal)

        Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Repair-TikTokMedia' `
            -Message ("Starting match for {0} file(s)." -f $downloadedRecords.Count)

        $batch = Build-TikTokBatch -DownloadedRecords $downloadedRecords -WorkDir $workDir

        $tikTokBatchPath = if ($DestDir) {
            $subdir = script:Get-PipelineSubdir -Pipeline 'Repair-TikTokMedia'
            $tikTokDir = Join-Path $batchesDir $subdir
            if (-not (Test-Path -LiteralPath $tikTokDir)) {
                New-Item -Path $tikTokDir -ItemType Directory -Force | Out-Null
            }
            Join-Path $tikTokDir "${userName}-videos.json"
        }
        else {
            Join-Path $batchesDir "${userName}-videos.json"
        }
        try {
            [void](Write-BatchJson -BatchObject $batch -Path $tikTokBatchPath)
            $stats['BatchJsonPath'] = $tikTokBatchPath
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'Exception' -Function 'Repair-TikTokMedia' `
                -Message "Batch write failed: $($_.Exception.Message)"
            $stats['Errors']++
        }

        $__matchedCount = $downloadedRecords.Count
        Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function 'Repair-TikTokMedia' `
            -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Match' -Outcome 'success' `
            -Message ("Match: {0} file(s) in, {1} matched, metadata applied." -f $downloadedRecords.Count, $__matchedCount)

        if (Test-ProcessingCancellationRequested) { $cancelled = $true }
        if ($cancelled) { return [PSCustomObject]$stats }

        # =======================================================================
        # Pipeline: Repair → Rename → Enrich → Write-Metadata → Write-Back → Sync
        # =======================================================================
        $siRef = [ref]$stepIndex
        $cRef  = [ref]$cancelled

        if (-not $cancelled) {
            $tikTokBatchPath = Invoke-MediaPipeline `
                -BatchJsonPath $tikTokBatchPath -WorkDir $workDir `
                -SkipDedup ([bool]$SkipDedup) -SkipIntegrity ([bool]$SkipIntegrity) `
                -CanConvertMov $canConvertMov -CanConvertStill $canConvertStill `
                -DuplicatesFolder $DuplicatesFolder -CorruptFolder $CorruptFolder `
                -ThrottleLimit $ThrottleLimit `
                -SkipJpegReencode ([bool]$SkipJpegReencode) `
                -SkipWebPReencode ([bool]$SkipWebPReencode) `
                -SkipPngReencode ([bool]$SkipPngReencode) `
                -SkipGeocoding ([bool]$SkipGeocoding) `
                -CanEmbedThumbnails $false `
                -CanDetectOutfits ([bool]$canDetectOutfits) `
                -SkipNsfwDetection ([bool]$skipNsfwDetection) `
                -Stats $stats -StepIndex $siRef -StepTotal $stepTotal `
                -Cancelled $cRef `
                -ModelReadyState $modelReadyState `
                -GpuSettings $gpuSettings `
                -WriteBackRoot $userFolder `
                -CallerName 'Repair-TikTokMedia' `
                -ErrorReportHandle $errorHandle
            $stepIndex = $siRef.Value
            $cancelled = $cRef.Value
        }

        if ($cancelled) { return [PSCustomObject]$stats }

        # =======================================================================
        # STEP: Sync-FileDates — filesystem timestamps → EXIF (on workDir)
        # =======================================================================
        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-TikTokMedia' `
            -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Sync-FileDates' `
            -Message ('Step {0} of {1}: Sync-FileDates' -f $stepIndex, $stepTotal)

        try {
            $syncResult = Sync-FileDates -BasePath $workDir -BatchJsonPath $tikTokBatchPath
            $stats['DatesSynced'] += $syncResult.UpdatedFiles
        }
        catch {            Write-Error "Repair-TikTokMedia: batch write failed: $($_.Exception.Message)"            Write-Error "Repair-TikTokMedia: Sync-FileDates failed — $($_.Exception.Message)"
            Write-Verbose "Repair-TikTokMedia: Sync-FileDates failed — $($_.Exception.Message)"
            $stats['Errors']++
        }

        # =======================================================================
        # STEP: Invoke-OutputLayout — sidecars / layout (on workDir)
        # =======================================================================
        if (-not $cancelled -and $tikTokBatchPath -and $DestDir) {
            $stepIndex++
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-TikTokMedia' `
                -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Invoke-OutputLayout' `
                -Message ('Step {0} of {1}: Invoke-OutputLayout' -f $stepIndex, $stepTotal)
            try {
                Invoke-OutputLayout -BatchJsonPath $tikTokBatchPath -DestDir $DestDir -Path $workDir | Out-Null
            }
            catch {
                Write-Error "Repair-TikTokMedia: Invoke-OutputLayout failed — $($_.Exception.Message)"
                Write-Verbose "Repair-TikTokMedia: Invoke-OutputLayout failed — $($_.Exception.Message)"
                $stats['Errors']++
            }
        }

        # =======================================================================
        # STEP: Defender scan — quarantine threats before write-back
        #       Infected files are moved to <DestDir>\Quarantine\tiktok\<user>\
        #       using their intended final names so the user can identify them.
        #       Clean files proceed to write-back normally.
        # =======================================================================
        if ($defenderAvailable -and -not $cancelled) {
            $__tikTokScanFileCount = $downloadedRecords.Count
            $scanResult = Invoke-OrchestratorStep -FunctionName 'Repair-TikTokMedia' -StepIndex ([ref]$stepIndex) -StepTotal $stepTotal -Action 'Invoke-DefenderScan' -ScriptBlock {
                $__sr = Invoke-DefenderScan -ScanPath $workDir
                Write-ProcessingLog -Level 'Info' -EventType 'SecurityScanSummary' -Function 'Repair-TikTokMedia' `
                    -Message ('[AV] scanned {0} file(s), threats={1}.' -f $__tikTokScanFileCount, $__sr.Threats.Count)
                $__sr
            }
            if (-not $scanResult.Clean) {
                # Build temp-path → batch-record map to resolve intended final names.
                $scanBatch    = $null
                $tempToRecord = @{}
                try {
                    $scanBatch = Read-BatchJson -Path $tikTokBatchPath
                    foreach ($__sf in $scanBatch.folders) {
                        if (-not $__sf) { continue }
                        foreach ($__f in $__sf.files) {
                            if ($__f.resolvedPath) { $tempToRecord[$__f.resolvedPath] = $__f }
                        }
                    }
                }
                catch { Write-Error 'Repair-TikTokMedia: could not read batch for quarantine lookup.' }

                $quarantineDir = Join-Path $DestDir (Join-Path 'Quarantine' (Join-Path 'tiktok' $userName))
                if (-not (Test-Path -LiteralPath $quarantineDir)) {
                    New-Item -Path $quarantineDir -ItemType Directory -Force | Out-Null
                }

                foreach ($__threat in $scanResult.Threats) {
                    $threatPath = $__threat.TempFilePath
                    if (-not $threatPath -or -not [System.IO.File]::Exists($threatPath)) { continue }

                    $rec          = $tempToRecord[$threatPath]
                    $intendedName = if ($rec) {
                        if ($rec.updatedFileName) { $rec.updatedFileName } else { $rec.originalFileName }
                    } else { [System.IO.Path]::GetFileName($threatPath) }

                    $qDest = Join-Path $quarantineDir $intendedName
                    try {
                        [System.IO.File]::Move($threatPath, $qDest)
                        if ($rec) { $rec | Add-Member -NotePropertyName 'quarantined' -NotePropertyValue $true -Force }
                        Write-ProcessingLog -Level 'Warning' -EventType 'SecurityThreatQuarantined' `
                            -Function 'Repair-TikTokMedia' `
                            -Message ("Threat '{0}' quarantined as '{1}' → '{2}'." -f
                                $__threat.ThreatName, $intendedName, $quarantineDir)
                    }
                    catch {
                        Write-ProcessingLog -Level 'Error' -EventType 'SecurityThreatDetected' `
                            -Function 'Repair-TikTokMedia' `
                            -Message ("Failed to quarantine '{0}': {1}" -f $threatPath, $_.Exception.Message)
                        $stats['Errors']++
                    }
                }

                if ($scanBatch) {
                    try { [void](Write-BatchJson -BatchObject $scanBatch -Path $tikTokBatchPath) }
                    catch { Write-Error "Repair-TikTokMedia: quarantine batch write failed — $($_.Exception.Message)" }
                }

                Write-ProcessingLog -Level 'Warning' -EventType 'SecurityThreatDetected' `
                    -Function 'Repair-TikTokMedia' `
                    -Message ("{0} threat(s) quarantined to '{1}'. Review files there — delete to discard or move to release." -f
                        $scanResult.Threats.Count, $quarantineDir)
            }
        }

        if ($cancelled) { return [PSCustomObject]$stats }

        # =======================================================================
        # STEP: Write-Back — move clean files from workDir to userFolder
        #       + embed cover images as thumbnails into MP4s
        # =======================================================================
        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-TikTokMedia' `
            -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Write-Back' `
            -Message ('Step {0} of {1}: Write-Back to user folder' -f $stepIndex, $stepTotal)

        if (-not [System.IO.Directory]::Exists($userFolder)) {
            [System.IO.Directory]::CreateDirectory($userFolder) | Out-Null
        }

        Invoke-TikTokWriteBack -BatchJsonPath $tikTokBatchPath -UserFolder $userFolder -Stats $stats -CoverMap $coverMap

        $stats['BatchJsonPath'] = $tikTokBatchPath

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Repair-TikTokMedia' `
            -Outcome 'success' `
            -Message ("Completed. strategy={0}; reason={1}; movShare={2:P2}; videos={3}  covers={4}  enriched={5}  repaired={6}  synced={7}  dupes={8}  corrupt={9}  errors={10}." -f
            $strategy.Strategy, $strategy.Reason, $strategy.MovShare,
            [int]$stats['VideosDownloaded'], [int]$stats['CoverImagesDownloaded'],
            [int]$stats['MetadataEnriched'], [int]$stats['ExifRepaired'],
            [int]$stats['DatesSynced'], [int]$stats['DuplicatesFound'],
            [int]$stats['CorruptDetected'], [int]$stats['Errors'])

        Write-TikTokSummaryBlock -Title 'Repair-TikTokMedia Complete' -Stats ([PSCustomObject]@{
            VideosDownloaded      = [int]$stats['VideosDownloaded']
            CoverImagesDownloaded = [int]$stats['CoverImagesDownloaded']
            MetadataEnriched      = [int]$stats['MetadataEnriched']
            ExifRepaired          = [int]$stats['ExifRepaired']
            Converted             = [int]$stats['Converted']
            StillConverted        = [int]$stats['StillConverted']
            ThumbnailsEmbedded    = [int]$stats['ThumbnailsEmbedded']
            DuplicatesFound       = [int]$stats['DuplicatesFound']
            CorruptDetected       = [int]$stats['CorruptDetected']
            DatesSynced           = [int]$stats['DatesSynced']
            Errors                = [int]$stats['Errors']
        })

        $stats['ProcessingStrategy'] = $strategy.Strategy
        $stats['ProcessingStrategyReason'] = $strategy.Reason
        $stats['ProcessingMovShare'] = $strategy.MovShare

        return [PSCustomObject]$stats
    }
    finally {
        foreach ($__excPath in $defenderExclusionPaths) {
            Remove-DefenderExclusion -Path $__excPath | Out-Null
        }

        if ($script:MediaProcessingLoggingContext -and $script:MediaProcessingLoggingContext.filePath) {
            Add-LogErrorsToCollector -LogPath $script:MediaProcessingLoggingContext.filePath -ErrorReportHandle $errorHandle
        }
        Set-ErrorReportBatchPath -ErrorReportHandle $errorHandle -BatchJsonPath $stats['BatchJsonPath']
        Set-ErrorReportPipelineErrors -ErrorReportHandle $errorHandle -PipelineErrors $stats['Errors']
        $reportPath = Complete-ErrorReport -ErrorReportHandle $errorHandle
        if ($reportPath) {
            Write-ProcessingLog -Level 'Info' -EventType 'ErrorReportWritten' -Function 'Repair-TikTokMedia' `
                -Message ("Error report written: '$reportPath'.")
        }

        if ($cancelled) {
            Write-ProcessingLog -Level 'Warning' -EventType 'UserCancellation' -Function 'Repair-TikTokMedia' `
                -Signal (Get-ProcessingCancellationSignal) `
                -Message 'Pipeline execution cancelled by user.'
        }

        if ($orchContext) {
            Complete-OrchestratorRun -Context $orchContext -SkipErrorReport -Cancelled:$cancelled
        }

        $destStats = @{
            VideosDownloaded      = $stats['VideosDownloaded']
            CoverImagesDownloaded = $stats['CoverImagesDownloaded']
            MetadataEnriched      = $stats['MetadataEnriched']
            ExifRepaired          = $stats['ExifRepaired']
            DatesSynced           = $stats['DatesSynced']
            Errors                = $stats['Errors']
        }
        if ($null -ne $destCtx) {
            Complete-DestDir -DestDir $DestDir -Pipeline 'Repair-TikTokMedia' -Stats $destStats
        }

        foreach ($__state in $indexStates) { Resume-FolderIndexing -State $__state }
    }
}

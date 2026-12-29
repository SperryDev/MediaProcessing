# GalleryMediaProcessing.ps1
# Helper functions for Repair-GalleryMedia orchestration logic.

function script:Get-ChunkFileBreakdown {
    <#
    .SYNOPSIS
        Returns an ordered hashtable of extension -> count for a chunk file list,
        plus image/video/other subtotals.  Used for per-batch summary logging and
        cleanup sanity checks.
    #>
    param([Parameter(Mandatory = $true)][object[]]$ChunkFiles)

    $extCounts = [ordered]@{}
    $images = 0; $videos = 0; $other = 0
    $imgPat = Get-ImageExtensionPattern
    $vidPat = Get-VideoExtensionPattern

    foreach ($f in $ChunkFiles) {
        $name = if ($f.PSObject.Properties.Name -contains 'originalFileName') { $f.originalFileName } else { [string]$f }
        $ext = [System.IO.Path]::GetExtension($name).TrimStart('.').ToLower()
        if (-not $ext) { $ext = '(none)' }
        if ($extCounts.Contains($ext)) { $extCounts[$ext]++ } else { $extCounts[$ext] = 1 }
        if ($ext -imatch $imgPat) { $images++ }
        elseif ($ext -imatch $vidPat) { $videos++ }
        else { $other++ }
    }

    return [PSCustomObject]@{
        ByExtension = $extCounts
        Images      = $images
        Videos      = $videos
        Other       = $other
        Total       = $ChunkFiles.Count
    }
}

function Resolve-GalleryBatchJsonPath {
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$AbsPath,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) { $BatchJsonPath = $null }
    if ($BatchJsonPath) { return $BatchJsonPath }

    try {
        if ($DestDir) {
            return Get-OrCreate-PipelineBatchFilePath -SourceFolder $AbsPath -DestDir $DestDir -Pipeline 'Repair-GalleryMedia' -CreateIfMissing:$true
        }

        $existing = Find-BatchJson -Path $AbsPath
        if ($existing) { return $existing }

        return Get-FileListBatch -Path $AbsPath
    }
    catch {
        Write-Verbose "Resolve-GalleryBatchJsonPath: failed to resolve batch JSON path: $($_.Exception.Message)"
        return $null
    }
}

function Enable-GalleryBatchCacheAndLogging {
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$LoggingBasePath
    )

    if ($BatchJsonPath) { $script:BatchCacheEnabled = $true }
    Initialize-ProcessingLogging -BatchJsonPath $BatchJsonPath -BasePath $LoggingBasePath | Out-Null
}

function Get-GalleryProcessingStrategy {
    <#
    .SYNOPSIS
        Selects in-place vs staged processing strategy for full gallery pipeline runs.
    .DESCRIPTION
        Heuristic policy:
          - User-specified TempPath always wins.
          - Existing temp allocation (ZIP/extract reuse) is preserved.
          - SSD/NVMe source -> in-place (staging overhead usually dominates).
          - HDD source + low MOV share (<6%) or conversion disabled -> in-place.
          - HDD source + MOV share >=6% -> prefer staging to a non-source SSD/NVMe drive.

        Returns a strategy object consumed by Repair-GalleryMedia before temp allocation.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][pscustomobject]$ExistingTempAlloc,
        [Parameter(Mandatory = $true)][bool]$DoConversion,
        [Parameter(Mandatory = $false)][System.Collections.ArrayList]$AllMainFiles = [System.Collections.ArrayList]::new(),
        [Parameter(Mandatory = $true)][int64]$EstimatedProcessingBytes
    )

    $result = [pscustomobject]@{
        ForceInPlace = $false
        TempPathOverride = $null
        Strategy = 'default'
        Reason = 'default allocator path'
        SourceIsSsd = $null
        MovShare = 0.0
        MovCount = 0
        TotalCount = 0
    }

    if ($ExistingTempAlloc -and $ExistingTempAlloc.Success -and $ExistingTempAlloc.TempPath) {
        $result.Strategy = 'reuse-existing-temp'
        $result.Reason = 'existing temp allocation detected (ZIP/extract pre-step)'
        return $result
    }

    if (-not [string]::IsNullOrWhiteSpace($TempPath)) {
        $result.Strategy = 'user-temp-override'
        $result.Reason = 'TempPath explicitly provided by caller/settings'
        $result.TempPathOverride = $TempPath
        return $result
    }

    $total = if ($AllMainFiles) { $AllMainFiles.Count } else { 0 }
    $movCount = 0
    if ($total -gt 0) {
        foreach ($f in $AllMainFiles) {
            if (-not $f) { continue }
            $name = if ($f.PSObject.Properties.Name -contains 'originalFileName' -and $f.originalFileName) { [string]$f.originalFileName }
            elseif ($f.PSObject.Properties.Name -contains 'resolvedPath' -and $f.resolvedPath) { [System.IO.Path]::GetFileName([string]$f.resolvedPath) }
            else { '' }
            if (-not [string]::IsNullOrWhiteSpace($name) -and [System.IO.Path]::GetExtension($name).ToLowerInvariant() -eq '.mov') {
                $movCount++
            }
        }
    }

    $movShare = if ($total -gt 0) { [double]$movCount / [double]$total } else { 0.0 }
    $result.TotalCount = $total
    $result.MovCount = $movCount
    $result.MovShare = [math]::Round($movShare, 4)

    $sourceIsSsd = $null
    try { $sourceIsSsd = Test-IsSSD -Path $SourcePath } catch { $sourceIsSsd = $null }
    $result.SourceIsSsd = $sourceIsSsd

    # SSD/NVMe source: full pipeline generally benefits from avoiding extra copy phases.
    if ($sourceIsSsd -eq $true) {
        $result.ForceInPlace = $true
        $result.Strategy = 'in-place'
        $result.Reason = 'source drive is SSD/NVMe; avoid staging overhead'
        return $result
    }

    # HDD source but conversion disabled or tiny MOV share: in-place is usually better.
    if ((-not $DoConversion) -or $movShare -lt 0.06) {
        $result.ForceInPlace = $true
        $result.Strategy = 'in-place'
        $result.Reason = if (-not $DoConversion) {
            'conversion disabled/unavailable; full-pipeline staging not justified'
        }
        else {
            ('MOV share below threshold (share={0:P2}, threshold=6.00%)' -f $movShare)
        }
        return $result
    }

    # HDD + conversion-heavy: prefer non-source SSD/NVMe staging destination.
    $requiredBytes = [int64][math]::Ceiling([math]::Max([double]1GB, [double]$EstimatedProcessingBytes * 1.2))
    $srcQualifier = ''
    try { $srcQualifier = (Split-Path $SourcePath -Qualifier) } catch { $srcQualifier = '' }

    $candidate = $null
    try {
        foreach ($d in [System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady }) {
            $root = $d.RootDirectory.FullName
            $qual = try { Split-Path $root -Qualifier } catch { $null }
            if (-not $qual) { continue }
            if ($srcQualifier -and $qual.Equals($srcQualifier, [System.StringComparison]::OrdinalIgnoreCase)) { continue }

            $isSsd = $null
            try { $isSsd = Test-IsSSD -Path $root } catch { $isSsd = $null }
            if ($isSsd -eq $false) { continue }

            $free = $null
            try { $free = Get-AvailableSpace -Path $root } catch { $free = $null }
            if ($null -eq $free -or $free -lt $requiredBytes) { continue }

            if (-not $candidate -or $free -gt $candidate.FreeBytes) {
                $candidate = [pscustomobject]@{ Root = $root; Qualifier = $qual; FreeBytes = $free }
            }
        }
    }
    catch { Write-Verbose "Get-GalleryProcessingStrategy: drive enumeration failed: $($_.Exception.Message)" }

    if ($candidate) {
        $result.TempPathOverride = Join-Path $candidate.Qualifier 'MediaProcessingTemp'
        $result.Strategy = 'stage-to-fast-local'
        $result.Reason = ('HDD source + conversion-heavy workload (MOV share={0:P2}); selected {1}' -f $movShare, $candidate.Qualifier)
        return $result
    }

    # No suitable SSD/NVMe staging target found; keep allocator default (RAM/local/in-place fallback).
    $result.Strategy = 'default'
    $result.Reason = ('HDD source + conversion-heavy workload (MOV share={0:P2}); no non-source SSD/NVMe with enough space found' -f $movShare)
    return $result
}

function Invoke-GalleryPreSteps {
    <#
    .SYNOPSIS
        Runs gallery pre-processing before batch generation.
    .PARAMETER AbsPath
        Absolute path to the gallery source folder.
    .PARAMETER DestDir
        Optional destination root for processed output.
    .PARAMETER EffectiveWriteBackRoot
        The effective write-back root for this run.
    .PARAMETER IsMain
        When set, marks the batch as the main gallery batch.
    .PARAMETER BatchJsonPath
        [ref] to the batch JSON path. May be invalidated and rewritten.
    .PARAMETER PipelineStats
        [ref] to the pipeline statistics hashtable.
    .PARAMETER ErrorHandle
        Error report handle for structured error capture.
    .OUTPUTS
        PSCustomObject { MainBatch, AllMainFiles, EstimatedProcessingBytes }.
    .NOTES
        This helper preserves the original batch invalidation semantics when
        Snapchat enrichment or extension repair changes file names.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$AbsPath,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$EffectiveWriteBackRoot,
        [Parameter(Mandatory = $false)][switch]$IsMain,
        [Parameter(Mandatory = $true)][ref]$BatchJsonPath,
        [Parameter(Mandatory = $true)][ref]$PipelineStats
    )

    if (-not $BatchJsonPath.Value) {
        $BatchJsonPath.Value = Resolve-GalleryBatchJsonPath -AbsPath $AbsPath -DestDir $DestDir -BatchJsonPath $BatchJsonPath.Value
        if (-not $BatchJsonPath.Value) {
            Write-Warning 'Failed to generate batch JSON; continuing with per-step discovery...'
        }
    }

    $loggingBasePath = if ($DestDir) { $EffectiveWriteBackRoot } else { $AbsPath }
    Enable-GalleryBatchCacheAndLogging -BatchJsonPath $BatchJsonPath.Value -LoggingBasePath $loggingBasePath

    $mainBatch = $null
    $allMainFiles = [System.Collections.ArrayList]::new()
    if ($BatchJsonPath.Value) {
        try {
            $mainBatch = Read-BatchJson -Path $BatchJsonPath.Value
            if ($IsMain -and $mainBatch) {
                $mainBatch | Add-Member -NotePropertyName 'isMain' -NotePropertyValue $true -Force
                if ($BatchJsonPath.Value) {
                    $mainBatch | Add-Member -NotePropertyName 'mainGalleryBatchPath' -NotePropertyValue $BatchJsonPath.Value -Force
                }
            }
            foreach ($folder in $mainBatch.folders) { foreach ($f in $folder.files) { [void]$allMainFiles.Add($f) } }
            $PipelineStats.Value.TotalFiles = $allMainFiles.Count
        }
        catch {
            $allMainFiles = [System.Collections.ArrayList]::new()
        }
    }

    $estimatedProcessingBytes = if ($allMainFiles.Count -gt 0) { Get-EstimatedProcessingBytes -FileRecords @($allMainFiles) } else { 0 }

    return [PSCustomObject]@{
        MainBatch = $mainBatch
        AllMainFiles = $allMainFiles
        EstimatedProcessingBytes = $estimatedProcessingBytes
    }
}

function Invoke-GalleryChunkLoop {
    <#
    .SYNOPSIS
        Processes gallery file chunks through the per-chunk pipeline.
    .PARAMETER AbsPath
        Source root path for gallery files.
    .PARAMETER Chunks
        ArrayList of chunk file record arrays.
    .PARAMETER MainBatch
        The root batch object loaded from the main batch JSON.
    .PARAMETER BatchJsonPath
        [ref] path to the current batch JSON file.
    .PARAMETER TempAlloc
        Temp allocation result used for per-chunk temp directories.
    .PARAMETER EffectiveWriteBackRoot
        The root path where processed output is written.
    .PARAMETER EffectiveSourceRoot
        The effective source root used when writing to DestDir.
    .PARAMETER DestDir
        Optional destination root.
    .PARAMETER PipelineStepTotal
        Total pipeline step count used for progress reporting.
    .PARAMETER DoConversion
        When $true, enables MOV conversion.
    .PARAMETER DoStillConversion
        When $true, enables still media conversion.
    .PARAMETER DoRawDng
        When $true, enables RAW-to-DNG conversion.
    .PARAMETER DoThumbnails
        When $true, enables thumbnail embedding.
    .PARAMETER DetectBlur
        When $true, enables blur detection.
    .PARAMETER SkipDedup
        When $true, skips duplicate detection.
    .PARAMETER SkipIntegrity
        When $true, skips integrity checking.
    .PARAMETER SkipJpegReencode
        When $true, disables JPEG re-encode.
    .PARAMETER SkipWebPReencode
        When $true, disables WebP re-encode.
    .PARAMETER SkipPngReencode
        When $true, disables PNG re-encode.
    .PARAMETER SkipGeocoding
        When $true, disables geocoding.
    .PARAMETER CanDetectArt
        When $true, enables art detection.
    .PARAMETER CanClassifyScene
        When $true, enables scene classification.
    .PARAMETER VideoEncoderPreference
        Optional preferred video encoders.
    .PARAMETER CorruptFolder
        Name of the corrupt file quarantine folder.
    .PARAMETER DuplicatesFolder
        Name of the duplicate file quarantine folder.
    .PARAMETER PipelineStats
        [ref] the cumulative pipeline statistics hashtable.
    .PARAMETER GlobalHashMap
        [ref] hash map used for cross-batch duplicate detection.
    .PARAMETER ErrorHandle
        Error report handle.
    .PARAMETER Cancelled
        [ref] boolean set to $true when the user cancels.
    .OUTPUTS
        Nothing. Mutates BatchJsonPath, PipelineStats, GlobalHashMap, and Cancelled refs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$AbsPath,
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$Chunks,
        [Parameter(Mandatory = $false)][pscustomobject]$MainBatch,
        [Parameter(Mandatory = $true)][ref]$BatchJsonPath,
        [Parameter(Mandatory = $true)][pscustomobject]$TempAlloc,
        [Parameter(Mandatory = $true)][string]$EffectiveWriteBackRoot,
        [Parameter(Mandatory = $false)][string]$EffectiveSourceRoot,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $true)][int]$PipelineStepTotal,
        [Parameter(Mandatory = $true)][bool]$DoConversion,
        [Parameter(Mandatory = $true)][bool]$DoStillConversion,
        [Parameter(Mandatory = $true)][bool]$DoRawDng,
        [Parameter(Mandatory = $true)][bool]$DoThumbnails,
        [Parameter(Mandatory = $true)][bool]$DetectBlur,
        [Parameter(Mandatory = $true)][bool]$SkipDedup,
        [Parameter(Mandatory = $true)][bool]$SkipIntegrity,
        [Parameter(Mandatory = $true)][bool]$SkipJpegReencode,
        [Parameter(Mandatory = $true)][bool]$SkipWebPReencode,
        [Parameter(Mandatory = $true)][bool]$SkipPngReencode,
        [Parameter(Mandatory = $true)][bool]$SkipGeocoding,
        [Parameter(Mandatory = $true)][bool]$SkipNsfwDetection,
        [Parameter(Mandatory = $true)][bool]$CanDetectArt,
        [Parameter(Mandatory = $true)][bool]$CanClassifyScene,
        [Parameter(Mandatory = $false)][bool]$CanDetectOutfits = $false,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$SceneProvider = 'auto',
        [Parameter(Mandatory = $false)][int]$SceneThrottleLimit = 0,
        [Parameter(Mandatory = $false)][string[]]$VideoEncoderPreference,
        [Parameter(Mandatory = $true)][string]$CorruptFolder,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $true)][ref]$PipelineStats,
        [Parameter(Mandatory = $true)][ref]$GlobalHashMap,
        [Parameter(Mandatory = $true)][pscustomobject]$ErrorHandle,
        [Parameter(Mandatory = $true)][ref]$Cancelled,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState,
        [Parameter(Mandatory = $false)][pscustomobject]$PreScanResult,
        [Parameter(Mandatory = $false)][pscustomobject]$GeoPreCluster,
        [Parameter(Mandatory = $false)][pscustomobject]$GeoCacheData,
        [Parameter(Mandatory = $false)][pscustomobject]$GpuSettings,
        [Parameter(Mandatory = $false)][System.Collections.ArrayList]$DefenderExclusionPaths = $null,
        [Parameter(Mandatory = $false)][System.Collections.ArrayList]$IndexStates = $null,
        [Parameter(Mandatory = $false)][string[]]$SourceZipPaths = @()
    )

    $dfArg = $DuplicatesFolder
    $cfArg = $CorruptFolder
    $chunkIndex = 0

    if ($Chunks.Count -gt 1) {
        Initialize-ChunkProgressBar -Label 'Overall' -Total $Chunks.Count
    }

    foreach ($chunk in $Chunks) {
        if ($Cancelled.Value) { break }
        $chunkIndex++
        $chunkFiles = @($chunk)
        Write-Verbose "`n[Chunk $chunkIndex/$($Chunks.Count)] Processing $($chunkFiles.Count) file(s)..."
        Write-ProcessingLog -Level 'Info' -EventType 'BatchStart' -Function 'Repair-GalleryMedia' -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -Message "Beginning batch $chunkIndex of $($Chunks.Count) with $($chunkFiles.Count) file(s)."

        $chunkStats = [ordered]@{
            TotalFiles         = $chunkFiles.Count
            FileBreakdown      = $null   # populated after chunkFiles is finalized
            ExtensionsFixed    = if ($chunkIndex -eq 1) { $PipelineStats.Value.ExtensionsFixed } else { 0 }
            CorruptDetected    = 0
            ExifRepaired       = 0
            MetadataEnriched   = 0
            Converted          = 0
            StillConverted     = 0
            DatesSynced        = 0
            LivePhotosRenamed  = 0
            PhotosRenamed      = 0
            ScreenshotsRenamed = 0
            VideosRenamed      = 0
            Errors             = 0
        }

        $stepIndex = 0
        $stepTotal = $PipelineStepTotal
        $isZipInput = $SourceZipPaths.Count -gt 0
        $useTemp = (-not $TempAlloc.InPlace) -and ($null -ne $TempAlloc.TempPath) -and ($chunkFiles.Count -gt 0 -or $isZipInput)

        Populate-GalleryChunkMetadataBeforeCopy -BatchJsonPath $BatchJsonPath.Value -ChunkFiles $chunkFiles

        $copyResult = Invoke-OrchestratorStep -FunctionName 'Repair-GalleryMedia' -StepIndex ([ref]$stepIndex) -StepTotal $stepTotal -Action 'Copy-ToTemp' -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -ScriptBlock {
            return Copy-GalleryChunkToTemp -SourcePath $AbsPath -ChunkFiles $chunkFiles -TempAlloc $TempAlloc -ChunkIndex $chunkIndex -SourceZipPaths $SourceZipPaths
        }
        $chunkWorkDir = $copyResult.ChunkWorkDir
        $useTemp = $copyResult.UseTemp

        # ZIP input: enumerate files from extracted temp dir before the Defender scan so the
        # scan gets the correct file count and the batch log appears under Copy-ToTemp.
        $isZipChunk = $useTemp -and ($SourceZipPaths.Count -gt 0) -and ($chunkFiles.Count -eq 0)
        if ($isZipChunk -and $chunkWorkDir -and (Test-Path -LiteralPath $chunkWorkDir)) {
            try {
                $chunkBatchPath = Get-FileListBatch -Path $chunkWorkDir -DestDir $EffectiveWriteBackRoot -Pipeline 'Repair-GalleryMedia'
                $zipBatch = Read-BatchJson -Path $chunkBatchPath
                $zipFiles = [System.Collections.ArrayList]::new()
                foreach ($zf in $zipBatch.folders) { foreach ($ff in $zf.files) { [void]$zipFiles.Add($ff) } }
                $chunkFiles = $zipFiles
                $PipelineStats.Value.TotalFiles = $chunkFiles.Count
                Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function 'Repair-GalleryMedia' `
                    -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -StepIndex $stepIndex -StepTotal $stepTotal `
                    -Action 'Copy-ToTemp' -Message "ZIP batch generated: $($chunkFiles.Count) file(s) from '$chunkWorkDir'."
                Clear-BatchCache -Path $chunkBatchPath
            }
            catch {
                $errMsg = "[Chunk $chunkIndex] ZIP batch generation failed: $_ — aborting pipeline."
                Write-ProcessingLog -Level 'Error' -EventType 'FatalError' -Function 'Repair-GalleryMedia' -BatchIndex $chunkIndex -Message $errMsg
                throw
            }
        }

        # File-type breakdown — computed once after chunkFiles is final (post-ZIP expansion).
        # Stored in chunkStats for the per-batch summary table and used by Invoke-BatchCleanup
        # as a sanity check: expected counts vs files actually present in dest.
        if ($chunkFiles.Count -gt 0) {
            $chunkStats['FileBreakdown'] = script:Get-ChunkFileBreakdown -ChunkFiles $chunkFiles
            $chunkStats['TotalFiles']    = $chunkFiles.Count
            $breakdown = $chunkStats['FileBreakdown']
            $extSummary = ($breakdown.ByExtension.Keys | ForEach-Object { "$_=$($breakdown.ByExtension[$_])" }) -join ', '
            Write-ProcessingLog -Level 'Info' -EventType 'BatchStart' -Function 'Repair-GalleryMedia' `
                -BatchIndex $chunkIndex -BatchTotal $Chunks.Count `
                -Message ("Batch $chunkIndex file breakdown: images=$($breakdown.Images) videos=$($breakdown.Videos) other=$($breakdown.Other) — $extSummary")
        }

        # Defender scan — always announced. Skipping after exclusions were added is fatal
        # because real-time protection is disabled but unscanned files would enter the pipeline.
        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
            -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -StepIndex $stepIndex -StepTotal $stepTotal `
            -Action 'Invoke-DefenderScan' -Message ('Step {0} of {1}: Invoke-DefenderScan ({2} file(s))' -f $stepIndex, $stepTotal, $chunkFiles.Count)
        if ($Cancelled.Value) {
            Write-ProcessingLog -Level 'Info' -EventType 'SecurityNotice' -Function 'Repair-GalleryMedia' `
                -Message '[AV] Scan skipped — pipeline cancelled.'
        }
        elseif (-not (Test-DefenderAvailable)) {
            # Real-time protection was never disabled (Add-DefenderExclusion skips when Defender is
            # unavailable), so unscanned files are still covered by the OS default protection.
            $exclusionsAdded = $null -ne $DefenderExclusionPaths -and $DefenderExclusionPaths.Count -gt 0
            if ($exclusionsAdded) {
                Write-ProcessingLog -Level 'Error' -EventType 'SecurityScanFailed' -Function 'Repair-GalleryMedia' `
                    -Message '[AV] FATAL: real-time protection was disabled but Defender scan cannot run — aborting pipeline.'
                throw '[AV] Defender exclusions were added but Defender is unavailable for scanning. Aborting to avoid processing unscanned files.'
            }
            Write-ProcessingLog -Level 'Warning' -EventType 'SecurityNotice' -Function 'Repair-GalleryMedia' `
                -Message '[AV] Scan skipped — Windows Defender not available on this host.'
        }
        else {
            try {
                $__scanPath = $chunkWorkDir
                $__scanChunkIndex = $chunkIndex
                $__scanFileCount = $chunkFiles.Count
                Invoke-DefenderScanForBatch -Batch $null -ChunkIndex $__scanChunkIndex `
                    -Files $__scanFileCount -ScanPath $__scanPath -ChunkFiles $chunkFiles | Out-Null
                if ($null -ne $DefenderExclusionPaths -and $DefenderExclusionPaths -contains $__scanPath) {
                    Remove-DefenderExclusion -Path $__scanPath | Out-Null
                    [void]$DefenderExclusionPaths.Remove($__scanPath)
                }
            }
            catch {
                Write-ProcessingLog -Level 'Error' -EventType 'SecurityScanFailed' -Function 'Repair-GalleryMedia' `
                    -Message ("[AV] Scan failed for chunk $chunkIndex : $($_.Exception.Message)")
                $PipelineStats.Value.Errors++
                throw
            }
        }
        if (-not $isZipChunk -and $BatchJsonPath.Value -and ($chunkFiles.Count -gt 0)) {
            try {
                $tempChunkPath = if (-not [string]::IsNullOrWhiteSpace($chunkWorkDir)) { $chunkWorkDir } else { $AbsPath }
                $chunkBatchPath = New-ChunkBatch `
                    -SourceBatch $MainBatch `
                    -ChunkFiles $chunkFiles `
                    -TempChunkPath $tempChunkPath `
                    -BatchStorePath $EffectiveWriteBackRoot
                if ($useTemp -and $chunkBatchPath -and ($chunkBatchPath -ne $BatchJsonPath.Value)) {
                    Clear-BatchCache -Path $chunkBatchPath
                }
            }
            catch {
                $errMsg = "[Chunk $chunkIndex] New-ChunkBatch failed: $_ — aborting pipeline."
                Write-ProcessingLog -Level 'Error' -EventType 'FatalError' -Function 'Repair-GalleryMedia' -BatchIndex $chunkIndex -Message $errMsg
                Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                    -StepNumber $stepIndex -StepDescription 'New-ChunkBatch' `
                    -SourcePath ($chunkWorkDir ?? $AbsPath) `
                    -ErrorDescription 'Chunk batch creation failed — temp drive may be unavailable' -ErrorObject $_
                throw
            }
        }
        elseif (-not $isZipChunk) {
            $chunkBatchPath = $BatchJsonPath.Value
            $chunkWorkDir = $AbsPath
        }

        if ($DetectBlur) {
            # placeholder: blur detection step is invoked by Invoke-MediaPipeline as needed
        }

        if ($useTemp -and $chunkBatchPath) {
            Populate-GalleryChunkMetadataFromChunk -ChunkBatchPath $chunkBatchPath
        }

        if ($Cancelled.Value) { break }

        if ($DoRawDng) {
            if ($Cancelled.Value) { break }
            $stepIndex++
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
                -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -StepIndex $stepIndex -StepTotal $stepTotal `
                -Action 'Convert-RawToDng' -Message ('Step {0} of {1}: Convert-RawToDng' -f $stepIndex, $stepTotal)
            $rawDngArgs = @{ Path = $chunkWorkDir; DeleteOriginal = $true }
            if ($chunkBatchPath) { $rawDngArgs.BatchJsonPath = $chunkBatchPath }
            if ($useTemp) { $rawDngArgs.SkipPassthrough = $true }
            try {
                $rawDngResult = Convert-RawToDng @rawDngArgs
                if ($rawDngResult) {
                    $PipelineStats.Value.Errors += $rawDngResult.Failed
                    if ($rawDngResult.BatchJsonPath) { $chunkBatchPath = $rawDngResult.BatchJsonPath }
                }
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'StepError' -Function 'Repair-GalleryMedia' `
                    -Action 'Convert-RawToDng' `
                    -Message "Convert-RawToDng failed: $($_.Exception.Message)"
                $PipelineStats.Value.Errors++
            }
        }

        Write-Verbose "[Chunk $chunkIndex] Running shared media pipeline..."
        # Pre-allocate a frame temp subdirectory inside the chunk work dir so that
        # Detect-NsfwImages writes video frames there instead of calling
        # New-ProcessingTempFolder, which would reuse and then tear down the shared
        # RAM disk on exit — deleting the chunk work dir mid-pipeline.
        $nsfwFrameTemp = if ($chunkWorkDir -and -not $SkipNsfwDetection) {
            $fp = Join-Path $chunkWorkDir '.nsfw-frames'
            try { [System.IO.Directory]::CreateDirectory($fp) | Out-Null; $fp } catch { $null }
        } else { $null }
        try {
            $pipeResult = Invoke-MediaPipeline `
                -BatchJsonPath $chunkBatchPath `
                -WorkDir $chunkWorkDir `
                -SkipDedup:$SkipDedup `
                -SkipIntegrity:$SkipIntegrity `
                -CanConvertMov:([bool]$DoConversion) `
                -CanConvertStill:([bool]$DoStillConversion) `
                -DuplicatesFolder $dfArg `
                -CorruptFolder $cfArg `
                -ThrottleLimit 16 `
                -SkipJpegReencode:$SkipJpegReencode `
                -SkipWebPReencode:$SkipWebPReencode `
                -SkipPngReencode:$SkipPngReencode `
                -SkipGeocoding:$SkipGeocoding `
                -SkipNsfwDetection:$SkipNsfwDetection `
                -CanEmbedThumbnails:([bool]$DoThumbnails) `
                -DetectBlur:([bool]$DetectBlur) `
                -VideoEncoderPreference $VideoEncoderPreference `
                -CanDetectArt:$CanDetectArt `
                -CanClassifyScene:$CanClassifyScene `
                -CanDetectOutfits:$CanDetectOutfits `
                -SceneProvider $SceneProvider `
                -SceneThrottleLimit $SceneThrottleLimit `
                -Pipeline 'gallery' `
                -FrameTempPath $nsfwFrameTemp `
                -Stats $PipelineStats.Value `
                -ExistingHashes $GlobalHashMap.Value `
                -StepIndex ([ref]$stepIndex) `
                -StepTotal $stepTotal `
                -Cancelled $Cancelled `
                -GpuSettings $GpuSettings `
                -ModelReadyState $ModelReadyState `
                -ErrorReportHandle $ErrorHandle
            if ($pipeResult) { $chunkBatchPath = $pipeResult }
        }
        catch {
            Write-Verbose "[Chunk $chunkIndex] Invoke-MediaPipeline failed: $_"
            $PipelineStats.Value.Errors++
        }

        if ($Cancelled.Value) { break }

        if (-not $Cancelled.Value -and $chunkBatchPath) {
            $stepIndex++
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Sync-FileDates' -Message ('Step {0} of {1}: Sync-FileDates ({2} file(s))' -f $stepIndex, $stepTotal, $chunkFiles.Count)
            try {
                $syncResult = Sync-FileDates -BasePath $chunkWorkDir -BatchJsonPath $chunkBatchPath
                $PipelineStats.Value.DatesSynced += $syncResult.UpdatedFiles
                $PipelineStats.Value.Errors += $syncResult.Errors
                if ($syncResult.Errors -gt 0 -and $ErrorHandle) {
                    Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                        -StepNumber $stepIndex -StepDescription 'Sync-FileDates' `
                        -SourcePath $chunkWorkDir -Result $syncResult
                }
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'StepFailed' -Function 'Repair-GalleryMedia' `
                    -Message "Sync-FileDates failed for chunk $chunkIndex`: $($_.Exception.Message)"
                Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                    -StepNumber $stepIndex -StepDescription 'Sync-FileDates' `
                    -SourcePath $chunkWorkDir -ErrorDescription 'Date sync failed' -ErrorObject $_
            }
        }

        if ($Chunks.Count -gt 1) {
            Write-Information '' -InformationAction Continue
            Write-CleanMediaSummaryBlock -Title ('Repair-GalleryMedia Batch {0} of {1}: ' -f $chunkIndex, $Chunks.Count) -Stats ([PSCustomObject]$chunkStats)
            Write-Information '' -InformationAction Continue
        }

        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Copy-Back' -Message ('Step {0} of {1}: Copy-Back' -f $stepIndex, $stepTotal)
        Invoke-CopyBackStep -UseTemp:$useTemp -ChunkBatchPath $chunkBatchPath -ChunkWorkDir $chunkWorkDir -SourcePath $AbsPath -EffectiveSourceRoot $EffectiveSourceRoot -EffectiveWriteBackRoot $EffectiveWriteBackRoot -CorruptFolder $cfArg -DuplicatesFolder $dfArg -ChunkFileCount $chunkFiles.Count -ErrorReportHandle $ErrorHandle -StepNumber $stepIndex

        if (-not $Cancelled.Value -and $chunkBatchPath) {
            $stepIndex++
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -StepIndex $stepIndex -StepTotal $stepTotal -Action 'Invoke-OutputLayout' -Message ('Step {0} of {1}: Invoke-OutputLayout' -f $stepIndex, $stepTotal)
            try {
                $olResult = Invoke-OutputLayout -BatchJsonPath $chunkBatchPath -DestDir $DestDir -Path $EffectiveWriteBackRoot
                $PipelineStats.Value.Errors += $olResult.Errors
                Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function 'Repair-GalleryMedia' `
                    -Action 'Invoke-OutputLayout' `
                    -Message ('OutputLayout: layout={0} written={1} skipped={2}' -f $olResult.OutputLayout, $olResult.SidecarsWritten, $olResult.Skipped)
            }
            catch {
                Write-Verbose "[Chunk $chunkIndex] Invoke-OutputLayout failed: $_"
                Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                    -StepNumber $stepIndex -StepDescription 'Invoke-OutputLayout' `
                    -SourcePath $chunkBatchPath -ErrorDescription 'Output layout generation failed' -ErrorObject $_
            }
        }

        if ($BatchJsonPath.Value -and $chunkBatchPath -and ($chunkBatchPath -ne $BatchJsonPath.Value)) {
            try { script:Merge-ChunkBatch -MainBatchPath $BatchJsonPath.Value -MiniBatchPath $chunkBatchPath }
            catch {
                Write-Verbose "[Chunk $chunkIndex] Merge-ChunkBatch failed: $_"
                Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                    -StepNumber $stepIndex -StepDescription 'Merge-ChunkBatch' `
                    -SourcePath $chunkBatchPath -ErrorDescription 'Chunk merge failed' -ErrorObject $_
            }
        }

        Write-ProcessingLog -Level 'Info' -EventType 'BatchFinished' -Function 'Repair-GalleryMedia' -BatchIndex $chunkIndex -BatchTotal $Chunks.Count -Message "Finished batch $chunkIndex of $($Chunks.Count) with $($chunkFiles.Count) file(s)."
        Advance-ChunkProgressBar

        if ($useTemp -and $chunkWorkDir -and ($chunkWorkDir -ne $AbsPath)) {
            $stepIndex++
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
                -BatchIndex $chunkIndex -BatchTotal $Chunks.Count `
                -StepIndex $stepIndex -StepTotal $stepTotal `
                -Action 'Invoke-PipelineCleanup' `
                -Message ('Step {0} of {1}: Invoke-PipelineCleanup' -f $stepIndex, $stepTotal)
            try {
                $cleanResult = Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkWorkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $EffectiveWriteBackRoot `
                    -TempAlloc $TempAlloc `
                    -ErrorReportHandle $ErrorHandle
                $PipelineStats.Value.Errors += $cleanResult.Unrecoverable
            } catch {
                Write-Verbose "[Chunk $chunkIndex] Invoke-PipelineCleanup failed: $_"
                Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                    -StepNumber $stepIndex -StepDescription 'Invoke-PipelineCleanup' `
                    -SourcePath $chunkWorkDir -ErrorDescription 'Cleanup step failed' -ErrorObject $_
            }
        }

        # Batch cleanup: move remaining non-media files to dest/source, then release
        # Defender exclusions and indexing suspensions for paths not reused next batch.
        $nextChunkWorkDir = $null
        if ($chunkIndex -lt $Chunks.Count) {
            # Peek at what the next chunk's work dir would be — it will be inside TempPath if temp is used.
            $nextChunkWorkDir = if ($TempAlloc -and $TempAlloc.TempPath) { $TempAlloc.TempPath } else { $null }
        }
        $stepIndex++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
            -BatchIndex $chunkIndex -BatchTotal $Chunks.Count `
            -StepIndex $stepIndex -StepTotal $stepTotal `
            -Action 'Invoke-BatchCleanup' `
            -Message ('Step {0} of {1}: Invoke-BatchCleanup' -f $stepIndex, $stepTotal)
        try {
            Invoke-BatchCleanup `
                -ChunkWorkDir $chunkWorkDir `
                -AbsPath $AbsPath `
                -EffectiveWriteBackRoot $EffectiveWriteBackRoot `
                -EffectiveSourceRoot $EffectiveSourceRoot `
                -SpecialFolders @($CorruptFolder, $DuplicatesFolder) `
                -NextChunkWorkDir $nextChunkWorkDir `
                -DefenderExclusionPaths $DefenderExclusionPaths `
                -IndexStates $IndexStates `
                -FileBreakdown $chunkStats['FileBreakdown'] `
                -ErrorReportHandle $ErrorHandle | Out-Null
        } catch {
            Write-Verbose "[Chunk $chunkIndex] Invoke-BatchCleanup failed: $_"
            Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                -StepNumber $stepIndex -StepDescription 'Invoke-BatchCleanup' `
                -SourcePath $chunkWorkDir -ErrorDescription 'Batch cleanup step failed' -ErrorObject $_
        }
    }
}

function Invoke-GalleryPostProcessing {
    <#
    .SYNOPSIS
        Runs post-chunk gallery steps such as cross-library dedup and ZIP source cleanup.
    .PARAMETER DestDir
        Optional destination root for processed files.
    .PARAMETER EffectiveWriteBackRoot
        Root path where processed files were written.
    .PARAMETER EffectiveSourceRoot
        The effective source root used for destination-mode copy operations.
    .PARAMETER ExtractRoot
        ZIP extraction root path containing non-media source files.
    .PARAMETER PrevLibBatchPath
        Path to the prior library batch used for cross-library dedup.
    .PARAMETER BatchJsonPath
        Current gallery batch JSON path.
    .PARAMETER PipelineStats
        [ref] cumulative pipeline statistics.
    .PARAMETER ErrorHandle
        Error report handle.
    .PARAMETER Cancelled
        [ref] boolean set by cancellation.
    .PARAMETER DuplicatesFolder
        Name of the duplicates quarantine folder.
    .PARAMETER CorruptFolder
        Name of the corrupt quarantine folder.
    .PARAMETER IsSubGallery
        When $true, sub-gallery files win duplicate conflicts.
    .OUTPUTS
        Nothing. Mutates PipelineStats and Cancelled refs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$EffectiveWriteBackRoot,
        [Parameter(Mandatory = $false)][string]$EffectiveSourceRoot,
        [Parameter(Mandatory = $false)][string]$ExtractRoot,
        [Parameter(Mandatory = $false)][string]$PrevLibBatchPath,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][ref]$PipelineStats,
        [Parameter(Mandatory = $true)][pscustomobject]$ErrorHandle,
        [Parameter(Mandatory = $true)][ref]$Cancelled,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $true)][string]$CorruptFolder,
        [Parameter(Mandatory = $true)][bool]$IsSubGallery,
        [Parameter(Mandatory = $false)][int]$StepTotal = 0,
        [Parameter(Mandatory = $false)][int]$ChunkCount = 1
    )

    $null = $EffectiveWriteBackRoot
    $null = $CorruptFolder

    # CrossLibraryDedup is the second-to-last step when PrevLibBatch is present;
    # FinalLayout is the last step. Compute step indices from the tail of StepTotal.
    $hasPrevLib = [bool]$PrevLibBatchPath
    $crossDedupStepIndex = if ($hasPrevLib) { $StepTotal - 1 } else { 0 }

    if (-not $Cancelled.Value -and $null -ne $DestDir -and $PrevLibBatchPath -and $BatchJsonPath) {
        if ($Cancelled.Value) {
            $Cancelled.Value = $true
        }
        else {
            Advance-OrchestratorProgressBar
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-GalleryMedia' `
                -StepIndex $crossDedupStepIndex -StepTotal $StepTotal `
                -BatchIndex $ChunkCount -BatchTotal $ChunkCount `
                -Action 'CrossLibraryDedup' `
                -Message ('Step {0} of {1}: CrossLibraryDedup' -f $crossDedupStepIndex, $StepTotal)
            try {
                Invoke-CrossLibraryDedup -PrevLibBatchPath $PrevLibBatchPath -BatchJsonPath $BatchJsonPath -DuplicatesFolder $DuplicatesFolder -IsSubGallery:$IsSubGallery -PipelineStats ([ref]$PipelineStats.Value) -ErrorHandle $ErrorHandle -FunctionName 'Repair-GalleryMedia' | Out-Null
            }
            catch {
                Write-Warning "Repair-GalleryMedia: cross-library dedup failed: $_"
                $PipelineStats.Value.Errors++
                Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
                    -StepNumber $crossDedupStepIndex -StepDescription 'CrossLibraryDedup' `
                    -SourcePath $PrevLibBatchPath -ErrorDescription 'Cross-library dedup failed' -ErrorObject $_
            }
        }
    }

    if ($ExtractRoot -and $EffectiveSourceRoot) {
        try {
            $srcCopy = Copy-PipelineSourceFiles -SourcePath $ExtractRoot -DestRoot $EffectiveSourceRoot -CallerName 'Repair-GalleryMedia'
            $PipelineStats.Value.Errors += $srcCopy.Errors
        }
        catch {
            Write-Verbose "Repair-GalleryMedia: CopySourceFiles sweep failed: $($_.Exception.Message)"
        }
    }
}

function Build-GalleryMediaChunks {
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$AbsPath,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.ArrayList]$AllMainFiles,
        [Parameter(Mandatory = $true)][int64]$AvailableBytes
    )

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) { $BatchJsonPath = $null }
    $preScanResult = $null
    if ($AllMainFiles.Count -gt 0 -and $BatchJsonPath) {
        try {
            $preScanResult = Read-MediaPreScan -SourcePath $AbsPath -FileRecords @($AllMainFiles)
        }
        catch { Write-Verbose "Build-GalleryMediaChunks: Media pre-scan failed: $($_.Exception.Message)" }
    }

    $chunks = [System.Collections.ArrayList]::new()
    if ($AllMainFiles.Count -gt 0 -and $BatchJsonPath) {
        try {
            $chunks = Split-BatchFileRecords -FileRecords @($AllMainFiles) -AvailableWorkingBytes $AvailableBytes
        }
        catch {
            Write-Verbose "Build-GalleryMediaChunks: Split-BatchFileRecords failed: $($_.Exception.Message)"
            $single = [System.Collections.ArrayList]::new()
            $AllMainFiles | ForEach-Object { [void]$single.Add($_) }
            [void]$chunks.Add($single)
        }
    }

    if ($chunks.Count -eq 0) {
        $emptyChunk = [System.Collections.ArrayList]::new()
        [void]$chunks.Add($emptyChunk)
    }

    # Invariant: a single empty chunk with no ZIP input means the source folder had no media files.
    # The chunk loop handles this via the isZipChunk path (scans after extraction) for ZIP inputs.
    # For non-ZIP inputs this is a genuine empty-folder case — warn so it's visible in logs.
    if ($chunks.Count -eq 1 -and $chunks[0].Count -eq 0 -and [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        Write-Verbose "Build-GalleryMediaChunks: no files found in '$AbsPath' — all pipeline steps will no-op."
    }

    return [pscustomobject]@{ Chunks = $chunks; PreScanResult = $preScanResult }
}

function Populate-GalleryChunkMetadataBeforeCopy {
    param(
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$ChunkFiles = [System.Collections.ArrayList]::new()
    )

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath) -or $ChunkFiles.Count -eq 0) { return }

    $preNeedsMeta = @($ChunkFiles | Where-Object { $_ -and $null -eq $_.originalMeta })
    if ($preNeedsMeta.Count -gt 0) {
        Write-Verbose ("Populating metadata from source files before copy ($($preNeedsMeta.Count) file(s))...")
        try {
            Read-BatchChunkMetadata -BatchJsonPath $BatchJsonPath -Files $preNeedsMeta | Out-Null
            if ($script:BatchCacheEnabled) { Wait-PendingBatchWrite -Path $BatchJsonPath }
        }
        catch { Write-Verbose "Populate-GalleryChunkMetadataBeforeCopy: $($_.Exception.Message)" }
    }
}

function Populate-GalleryChunkMetadataFromChunk {
    param(
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$ChunkBatchPath
    )

    if ([string]::IsNullOrWhiteSpace($ChunkBatchPath)) { return }

    try {
        $chunkMini = Read-BatchJson -Path $ChunkBatchPath
        $chunkAllFiles = [System.Collections.ArrayList]::new()
        foreach ($folder in $chunkMini.folders) { foreach ($f in $folder.files) { [void]$chunkAllFiles.Add($f) } }
        $needsMeta = @($chunkAllFiles | Where-Object { $null -eq $_.originalMeta })
        if ($needsMeta.Count -gt 0) {
            Read-BatchChunkMetadata -BatchJsonPath $ChunkBatchPath -Files $needsMeta | Out-Null
        }
    }
    catch { Write-Verbose "Populate-GalleryChunkMetadataFromChunk: $($_.Exception.Message)" }
}

function Merge-GalleryGeoCacheIntoChunk {
    param(
        [Parameter(Mandatory = $true)][string]$ChunkBatchPath,
        [Parameter(Mandatory = $false)][pscustomobject]$CacheData
    )

    if (-not $CacheData -or -not $ChunkBatchPath) { return }

    try {
        $liveBatch = Read-BatchJson -Path $ChunkBatchPath
        if ($CacheData.PSObject.Properties.Name -contains 'locationCache') {
            $liveBatch | Add-Member -NotePropertyName 'locationCache' -NotePropertyValue $CacheData.locationCache -Force
        }
        if ($CacheData.PSObject.Properties.Name -contains 'cityRegistry') {
            $liveBatch | Add-Member -NotePropertyName 'cityRegistry' -NotePropertyValue $CacheData.cityRegistry -Force
        }
        Write-BatchJson -BatchObject $liveBatch -Path $ChunkBatchPath | Out-Null
        Clear-BatchCache -Path $ChunkBatchPath
    }
    catch { Write-Verbose "Merge-GalleryGeoCacheIntoChunk: $($_.Exception.Message)" }
}

function Copy-GalleryChunkSpecialFilesToSource {
    param(
        [Parameter(Mandatory = $true)][string]$ChunkWorkDir,
        [Parameter(Mandatory = $true)][string]$AbsPath,
        [Parameter(Mandatory = $false)][string]$EffectiveSourceRoot,
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$EffectiveWriteBackRoot,
        [Parameter(Mandatory = $false)][string]$CorruptFolder,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder
    )

    if ($ChunkWorkDir -eq $AbsPath) { return }
    if ([string]::IsNullOrWhiteSpace($EffectiveWriteBackRoot)) { return }
    $specialFolders = @($CorruptFolder, $DuplicatesFolder) | Where-Object { $_ }

    $__files = @(Get-ChildItem -LiteralPath $ChunkWorkDir -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($__f in $__files) {
        $rel = Get-RelativePath -BasePath $ChunkWorkDir -TargetPath $__f.FullName
        $topSegment = ($rel -split '[/\\]')[0]
        $rootDest = if ($EffectiveSourceRoot -and ($topSegment -in $specialFolders)) { $EffectiveSourceRoot } else { $EffectiveWriteBackRoot }
        $destFile = Join-Path $rootDest $rel
        $destParent = [System.IO.Path]::GetDirectoryName($destFile)
        if (-not (Test-Path -LiteralPath $destParent)) {
            New-Item -Path $destParent -ItemType Directory -Force | Out-Null
        }
        if (-not (Test-Path -LiteralPath $destFile)) {
            Move-Item -LiteralPath $__f.FullName -Destination $destFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Finalize-GalleryBatchResolvedPaths {
    param(
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$BatchJsonPath
    )

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) { return }

    try {
        $mainBatch = Read-BatchJson -Path $BatchJsonPath
        Update-BatchResolvedPaths -BatchObject $mainBatch
        Write-BatchJson -BatchObject $mainBatch -Path $BatchJsonPath | Out-Null
    }
    catch { Write-Verbose "Finalize-GalleryBatchResolvedPaths: $($_.Exception.Message)" }
}

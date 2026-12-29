<#
.SYNOPSIS
    Orchestrator runtime helpers for temp allocation, error handling, and file preservation.
.DESCRIPTION
    Defines Start-OrchestratorRun, Complete-OrchestratorRun, and helpers for
    preserving temporary files and moving processed outputs back to source.
#>

function Start-OrchestratorRun {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][long]$EstimatedBytes = 536870912,
        [Parameter(Mandatory = $false)][long]$ModelReserveBytes = 0,
        [Parameter(Mandatory = $false)][string[]]$IndexPaths,
        [Parameter(Mandatory = $false)][string]$FunctionName,
        [Parameter(Mandatory = $false)][string]$LoggingBasePath,
        [Parameter(Mandatory = $false)][string]$ErrorRoot,
        [Parameter(Mandatory = $false)][switch]$SkipTempAllocation,
        [Parameter(Mandatory = $false)][hashtable]$BoundParameters,
        [Parameter(Mandatory = $false)][switch]$SkipThumbnails,
        [Parameter(Mandatory = $false)][switch]$SkipModelPreflight
    )

    $functionName = if ([string]::IsNullOrWhiteSpace($FunctionName)) { $Pipeline } else { $FunctionName }
    $destCtx = $null
    if (-not [string]::IsNullOrWhiteSpace($DestDir)) {
        try { $destCtx = Initialize-DestDir -DestDir $DestDir -Pipeline $Pipeline } catch { Write-Verbose "${functionName}: Initialize-DestDir failed: $($_.Exception.Message)" }
    }

    $errorRoot = if (-not [string]::IsNullOrWhiteSpace($ErrorRoot)) {
        $ErrorRoot
    }
    elseif ($destCtx -and $destCtx.Settings -and $destCtx.Settings.logging -and -not [string]::IsNullOrWhiteSpace([string]$destCtx.Settings.logging.errorJsonPath)) {
        $destCtx.Settings.logging.errorJsonPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($DestDir)) {
        Join-Path $DestDir 'error_reports'
    }
    else { Join-Path (Get-Location).Path 'error_reports' }

    if (-not (Test-Path -LiteralPath $errorRoot)) {
        try { New-Item -Path $errorRoot -ItemType Directory -Force | Out-Null } catch { Write-Verbose "${functionName}: failed to create error output root '$errorRoot': $($_.Exception.Message)" }
    }

    $errorHandle = $null
    try { $errorHandle = Initialize-ErrorReport -OutputRoot $errorRoot -Pipeline $Pipeline -ContextLabel 'run' -FunctionName $functionName } catch { Write-Verbose "${functionName}: Initialize-ErrorReport failed: $($_.Exception.Message)" }

    $pipelineBatchResult = $null
    if ($destCtx -and $destCtx.Settings -and $destCtx.Settings.logging -and $errorHandle) {
        try {
            $pipelineBatchResult = New-PipelineBatch -DestDir $DestDir -Pipeline $Pipeline -RunAt (Get-Date) -PipelineSettings ([ordered]@{ subMediaPath = script:Get-PipelineSubdir -Pipeline $Pipeline }) -LogFilePath $destCtx.Settings.logging.filePath -ErrorJsonPath $errorHandle.FilePath
            $destCtx | Add-Member -NotePropertyName 'PipelineBatchResult' -NotePropertyValue $pipelineBatchResult -Force
        }
        catch {
            Write-Verbose "${functionName}: New-PipelineBatch failed: $($_.Exception.Message)"
        }
    }

    $loggingBasePath = if (-not [string]::IsNullOrWhiteSpace($LoggingBasePath)) { $LoggingBasePath } elseif ($destCtx -and $destCtx.EffectivePath) { $destCtx.EffectivePath } elseif (-not [string]::IsNullOrWhiteSpace($DestDir)) { $DestDir } else { (Get-Location).Path }
    # Reset any stale logging context before initializing processing logging.
    $script:MediaProcessingLoggingContext = $null
    try {
        $batchJsonPathForLogging = if ($pipelineBatchResult -and $pipelineBatchResult.BatchPath) { $pipelineBatchResult.BatchPath } else { $null }
        Initialize-ProcessingLogging -BatchJsonPath $batchJsonPathForLogging -BasePath $loggingBasePath | Out-Null
    } catch { Write-Verbose "${functionName}: Initialize-ProcessingLogging failed: $($_.Exception.Message)" }

    $tempAlloc = $null
    if (-not $SkipTempAllocation.IsPresent) {
        try { $tempAlloc = Get-ProcessingTempAllocation -RequiredBytes $EstimatedBytes -AllowFallbackLocal -ModelReserveBytes $ModelReserveBytes } catch { Write-Verbose "${functionName}: Get-ProcessingTempAllocation failed: $($_.Exception.Message)" }
    }

    $resolvedParams = $null
    if ($BoundParameters) {
        $globalProcessing = if ($destCtx -and $destCtx.Settings -and $destCtx.Settings.processing) { $destCtx.Settings.processing } else { $null }
        $globalSettings   = if ($destCtx -and $destCtx.Settings) { $destCtx.Settings } else { $null }
        try {
            $resolvedParams = Resolve-PipelineParameters -BoundParameters $BoundParameters -GlobalProcessing $globalProcessing -GlobalSettings $globalSettings
        }
        catch {
            Write-Verbose "${functionName}: Resolve-PipelineParameters failed: $($_.Exception.Message)"
        }
    }

    $modelReadyState = $null
    [int64]$modelReserveBytesResolved = 0
    if (-not $SkipModelPreflight.IsPresent) {
        try {
            $modelReadyState = Invoke-ModelPreflight
        }
        catch {
            Write-Verbose "${functionName}: Invoke-ModelPreflight failed: $($_.Exception.Message)"
        }

        try {
            $modelReserveBytesResolved = Get-ModelMemoryReserveBytes
        }
        catch {
            Write-Verbose "${functionName}: Get-ModelMemoryReserveBytes failed: $($_.Exception.Message)"
        }
    }

    $caps = $null
    try {
        $caps = Get-PipelineCapabilities -FunctionName $functionName -SkipThumbnails:([bool]$SkipThumbnails)
    }
    catch {
        Write-Warning "${functionName}: Get-PipelineCapabilities failed — converts/thumbnails will be skipped: $($_.Exception.Message)"
    }

    $indexStates = [System.Collections.ArrayList]::new()
    if ($IndexPaths) {
        foreach ($path in $IndexPaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique) {
            try { [void]$indexStates.Add((Suspend-FolderIndexing -Path $path)) } catch { Write-Verbose "${functionName}: Suspend-FolderIndexing failed for '$path': $($_.Exception.Message)" }
        }
    }

    $defenderExclusionPaths = [System.Collections.ArrayList]::new()

    return [PSCustomObject]@{
        Pipeline               = $Pipeline
        FunctionName           = $functionName
        DestCtx                = $destCtx
        TempAlloc              = $tempAlloc
        ErrorHandle            = $errorHandle
        IndexStates            = $indexStates
        DefenderExclusionPaths = $defenderExclusionPaths
        Cancelled              = $false
        ResolvedParams         = $resolvedParams
        ModelReadyState        = $modelReadyState
        ModelReserveBytes      = $modelReserveBytesResolved
        Caps                   = $caps
    }
}

function Complete-OrchestratorRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$Context,
        [Parameter(Mandatory = $false)][hashtable]$Stats,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$Cancelled,
        [Parameter(Mandatory = $false)][switch]$SkipErrorReport
    )

    if (-not $Context) { return }

    if ($Cancelled.IsPresent) {
        $Context.Cancelled = $true
        Write-ProcessingLog -Level 'Warning' -EventType 'UserCancellation' -Function $Context.FunctionName -Message 'Pipeline execution cancelled by user.'
    }

    if (-not $SkipErrorReport.IsPresent -and $Context.ErrorHandle) {
        try {
            if (-not $BatchJsonPath -and $Context.DestCtx -and $Context.DestCtx.PipelineBatchResult -and $Context.DestCtx.PipelineBatchResult.BatchPath) {
                $BatchJsonPath = $Context.DestCtx.PipelineBatchResult.BatchPath
            }
            if ($BatchJsonPath) { Set-ErrorReportBatchPath -ErrorReportHandle $Context.ErrorHandle -BatchJsonPath $BatchJsonPath }
            if ($Stats -and $Stats.ContainsKey('Errors')) { Set-ErrorReportPipelineErrors -ErrorReportHandle $Context.ErrorHandle -PipelineErrors $Stats.Errors }
            Complete-ErrorReport -ErrorReportHandle $Context.ErrorHandle | Out-Null
        }
        catch { Write-Verbose "Complete-OrchestratorRun: Complete-ErrorReport failed: $($_.Exception.Message)" }
    }

    if ($Context.DestCtx -and $Context.DestCtx.PipelineBatchResult) {
        try {
            $pipelineStats = if ($Stats) { $Stats } else { [ordered]@{} }
            Complete-PipelineBatch -PipelineBatchResult $Context.DestCtx.PipelineBatchResult -FinishedAt (Get-Date) -FinalStats $pipelineStats
        }
        catch { Write-Verbose "Complete-OrchestratorRun: Complete-PipelineBatch failed: $($_.Exception.Message)" }
    }

    foreach ($state in $Context.IndexStates) {
        try { Resume-FolderIndexing -State $state } catch { Write-Verbose "Complete-OrchestratorRun: Resume-FolderIndexing failed: $($_.Exception.Message)" }
    }

    foreach ($path in $Context.DefenderExclusionPaths) {
        try { Remove-DefenderExclusion -Path $path | Out-Null } catch { Write-Verbose "Complete-OrchestratorRun: Remove-DefenderExclusion failed for '$path': $($_.Exception.Message)" }
    }

    if ($Context.TempAlloc -and -not $Context.TempAlloc.InPlace -and $Context.TempAlloc.TempPath) {
        if ($Context.DestCtx -and $Context.DestCtx.EffectivePath) {
            try { Save-TempFolderOnFailure -TempPath $Context.TempAlloc.TempPath -DestDir $Context.DestCtx.EffectivePath -Pipeline $Context.Pipeline -CallerName $Context.FunctionName | Out-Null } catch { Write-Verbose "Complete-OrchestratorRun: Save-TempFolderOnFailure failed: $($_.Exception.Message)" }
        }
        try { Remove-ProcessingTempFolder -TempResult $Context.TempAlloc | Out-Null } catch { Write-Verbose "Complete-OrchestratorRun: Remove-ProcessingTempFolder failed: $($_.Exception.Message)" }
    }

    Clear-AllProgressBars
    Unregister-ProcessingCancellationHandler
}

function Test-GeneratedPipelineSidecar {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.IO.FileInfo]$File,
        # Pre-built index of "DirectoryName||BaseName" keys for all media files in
        # the set being filtered.  When supplied, avoids a Get-ChildItem call per
        # sidecar file — callers that enumerate all files up-front should always pass
        # this to keep the filter O(1) per file instead of O(dir-size) per sidecar.
        [Parameter(Mandatory = $false)][System.Collections.Generic.HashSet[string]]$MediaIndex = $null
    )

    if (-not $File -or -not $File.DirectoryName) {
        return $false
    }

    $ext = $File.Extension.ToLower()

    if ($ext -eq '.xmp') {
        if ($null -ne $MediaIndex) {
            return $MediaIndex.Contains("$($File.DirectoryName)||$($File.BaseName)")
        }
        $imgPat = Get-ImageExtensionPattern
        $vidPat = Get-VideoExtensionPattern
        $mediaFiles = @(Get-ChildItem -LiteralPath $File.DirectoryName -File -ErrorAction SilentlyContinue |
            Where-Object {
                $_.BaseName -eq $File.BaseName -and (
                    ($_.Extension.ToLower() -imatch $imgPat) -or
                    ($_.Extension.ToLower() -imatch $vidPat)
                )
            })
        return ($mediaFiles.Count -gt 0)
    }

    if ($ext -ne '.json') {
        return $false
    }

    if ($File.Name -imatch '\.(jpg|jpeg|png|heic|dng|webp|mp4|mov)\.json$') {
        return $true
    }

    if ($null -ne $MediaIndex) {
        return $MediaIndex.Contains("$($File.DirectoryName)||$($File.BaseName)")
    }
    $imgPat = Get-ImageExtensionPattern
    $vidPat = Get-VideoExtensionPattern
    $mediaFiles = @(Get-ChildItem -LiteralPath $File.DirectoryName -File -ErrorAction SilentlyContinue |
        Where-Object {
            $_.BaseName -eq $File.BaseName -and (
                ($_.Extension.ToLower() -imatch $imgPat) -or
                ($_.Extension.ToLower() -imatch $vidPat)
            )
        })
    return ($mediaFiles.Count -gt 0)
}

# ---------------------------------------------------------------------------
# Save-TempFolderOnFailure
#   Copies any files that remain in a temp/RAM-disk folder to
#   <DestDir>/source/<pipeline-subdir>[/<ContextLabel>] before the temp
#   folder is removed.  Called by every orchestrator immediately before
#   Remove-ProcessingTempFolder so that files that failed write-back are not
#   silently lost — they land in source/<subdir> for diagnosis.
#
#   Batch/chunk JSON files (internal processing metadata) are excluded.
#   Relative sub-folder structure inside $TempPath is preserved.
#   Returns immediately with Copied=0 when the temp folder has no files.
#
#   Returns: PSCustomObject { Copied; Errors }
# ---------------------------------------------------------------------------
function Save-TempFolderOnFailure {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][string]$TempPath,
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $false)][string]$ContextLabel = '',
        [Parameter(Mandatory = $false)][string]$CallerName = 'Pipeline'
    )

    if ([string]::IsNullOrWhiteSpace($TempPath) -or -not (Test-Path -LiteralPath $TempPath)) {
        return [PSCustomObject]@{ Copied = 0; Errors = 0 }
    }

    $imgPat = Get-ImageExtensionPattern
    $vidPat = Get-VideoExtensionPattern
    $allTempFiles = @(Get-ChildItem -LiteralPath $TempPath -Recurse -File -ErrorAction SilentlyContinue)
    $mediaIndex = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $allTempFiles) {
        $fExt = $f.Extension.ToLower()
        if (($fExt -imatch $imgPat) -or ($fExt -imatch $vidPat)) {
            [void]$mediaIndex.Add("$($f.DirectoryName)||$($f.BaseName)")
        }
    }
    $remaining = @($allTempFiles | Where-Object {
        ($_.Name -notmatch '(?i)^MediaProcessing-(Batch|Chunk).*\.json$') -and
        (-not (Test-GeneratedPipelineSidecar -File $_ -MediaIndex $mediaIndex))
    })

    if ($remaining.Count -eq 0) {
        return [PSCustomObject]@{ Copied = 0; Errors = 0 }
    }

    $sourceRoot = script:Get-PipelineSourceRoot -DestDir $DestDir -Pipeline $Pipeline
    $destRoot = if (-not [string]::IsNullOrWhiteSpace($ContextLabel)) {
        Join-Path $sourceRoot $ContextLabel
    }
    else { $sourceRoot }

    if (-not (Test-Path -LiteralPath $destRoot)) {
        New-Item -Path $destRoot -ItemType Directory -Force | Out-Null
    }

    Write-ProcessingLog -Level 'Info' -EventType 'TempPreserve' -Function $CallerName `
        -Message ("Preserving $($remaining.Count) unprocessed file(s) from temp '$TempPath' → '$destRoot'.")

    $copied = 0
    $errors = 0
    foreach ($f in $remaining) {
        $rel = Get-RelativePath -BasePath $TempPath -TargetPath $f.FullName
        $dest = Join-Path $destRoot $rel
        $destParent = [System.IO.Path]::GetDirectoryName($dest)
        if (-not (Test-Path -LiteralPath $destParent)) {
            New-Item -Path $destParent -ItemType Directory -Force | Out-Null
        }
        try {
            Copy-Item -LiteralPath $f.FullName -Destination $dest -Force -ErrorAction Stop
            $copied++
        }
        catch {
            Write-Verbose "${CallerName}: Save-TempFolderOnFailure could not copy '$($f.FullName)': $($_.Exception.Message)"
            $errors++
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'TempPreserve' -Function $CallerName `
        -Message ("Temp preservation complete: copied=$copied errors=$errors → '$destRoot'.")

    return [PSCustomObject]@{ Copied = $copied; Errors = $errors }
}

# ---------------------------------------------------------------------------
# Copy-PipelineSourceFiles
#   Copies all non-media, non-batch files from $SourcePath (recursively) to
#   $DestRoot (flat).  Called by every orchestrator after media processing is
#   complete so that original metadata exports, text files, and other source
#   files that were present in the export are preserved in dest/source/<subdir>.
#   Generated pipeline sidecars (XMP / JSON sidecars created by the pipeline)
#   are explicitly excluded from preservation.
#
#   Collision rule: if a file with the same name already exists in $DestRoot a
#   numeric suffix is appended — "file (1).txt", "file (2).txt", etc.
#
#   Returns: PSCustomObject { Copied; Errors }
# ---------------------------------------------------------------------------
function Copy-PipelineSourceFiles {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestRoot,
        [Parameter(Mandatory = $false)][string]$CallerName = 'Pipeline'
    )

    if (-not (Test-Path -LiteralPath $SourcePath)) {
        return [PSCustomObject]@{ Copied = 0; Errors = 0 }
    }

    $imgPat = Get-ImageExtensionPattern
    $vidPat = Get-VideoExtensionPattern

    $allSourceFiles = @(Get-ChildItem -LiteralPath $SourcePath -Recurse -File -ErrorAction SilentlyContinue)
    $mediaIndex = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $allSourceFiles) {
        $fExt = $f.Extension.ToLower()
        if (($fExt -imatch $imgPat) -or ($fExt -imatch $vidPat)) {
            [void]$mediaIndex.Add("$($f.DirectoryName)||$($f.BaseName)")
        }
    }
    $sourceFiles = @($allSourceFiles | Where-Object {
        $ext = $_.Extension.ToLower()
        (-not ($ext -imatch $imgPat)) -and
        (-not ($ext -imatch $vidPat)) -and
        ($_.Name -notmatch '(?i)^MediaProcessing-(Batch|Chunk).*\.json$') -and
        (-not (Test-GeneratedPipelineSidecar -File $_ -MediaIndex $mediaIndex))
    })

    if ($sourceFiles.Count -eq 0) {
        return [PSCustomObject]@{ Copied = 0; Errors = 0 }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FileAction' -Function $CallerName `
        -Action 'CopySourceFiles' `
        -Message ("Copying {0} non-media file(s) from '{1}' to '{2}'." -f
        $sourceFiles.Count, $SourcePath, $DestRoot)

    if (-not (Test-Path -LiteralPath $DestRoot)) {
        New-Item -Path $DestRoot -ItemType Directory -Force | Out-Null
    }

    $copied = 0
    $errors = 0
    foreach ($sf in $sourceFiles) {
        $destCandidate = Join-Path $DestRoot $sf.Name
        if (Test-Path -LiteralPath $destCandidate) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($sf.Name)
            $ext = [System.IO.Path]::GetExtension($sf.Name)
            $suffix = 1
            do {
                $destCandidate = Join-Path $DestRoot ("$base ($suffix)$ext")
                $suffix++
            } while (Test-Path -LiteralPath $destCandidate)
        }
        try {
            Copy-Item -LiteralPath $sf.FullName -Destination $destCandidate -Force -ErrorAction Stop
            $copied++
        }
        catch {
            Write-Verbose ("${CallerName}: CopySourceFiles failed for '$($sf.FullName)': $($_.Exception.Message)")
            $errors++
        }
    }

    return [PSCustomObject]@{ Copied = $copied; Errors = $errors }
}

# ---------------------------------------------------------------------------
# Move-ChunkFilesToSource
#   Moves processed chunk files back to source path after per-chunk pipeline
#   completes when a temp copy was used. Handles corrupt quarantine routing,
#   cross-chunk sequence de-collision, sidecar movement, and original cleanup.
#   Moved here from Repair-GalleryMedia.ps1.
# ---------------------------------------------------------------------------
function Move-ChunkFilesToSource {
    param(
        [Parameter(Mandatory = $true)][string]$MiniBatchPath,
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string]$CorruptFolder = 'Corrupt',
        [Parameter(Mandatory = $false)][string]$DuplicateRoot = '',
        [Parameter(Mandatory = $false)][string]$CorruptRoot = '',
        # When set, processed files are written here instead of back to SourcePath.
        # SourcePath is still used to locate and delete the original copies.
        [Parameter(Mandatory = $false)][string]$DestPath = '',
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle = $null,
        [Parameter(Mandatory = $false)][int]$StepNumber = 0,
        [Parameter(Mandatory = $false)][string]$StepDescription = 'Copy-Back'
    )
    $effectiveDest = if ($DestPath) { $DestPath } else { $SourcePath }
    $mini = Read-BatchJson -Path $MiniBatchPath -IncludeCorrupt
    $corruptRoot = if (-not [string]::IsNullOrWhiteSpace($CorruptRoot)) { $CorruptRoot } else { Join-Path $effectiveDest $CorruptFolder }

    # Precompile rename-pattern regex for cross-chunk sequence de-collision.
    $renameSeqPat = [regex]'^(.+?)_(\d{4}-\d{2}-\d{2})_(\d+)(\.\w+)$'
    # Cache max sequence per "destDir|prefix|date|ext" so each group is scanned at most once,
    # regardless of how many files from the same date/prefix land in the same destination.
    $seqCache = @{}
    # Track directories already created so we skip the existence check after the first file.
    $createdDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    # Queue timestamp writes for a post-move phase so copy-back I/O remains hot.
    $timestampTargets = [System.Collections.ArrayList]::new()
    $batchChanged = $false

    # Pre-populate destination directory cache to avoid repeated Test-Path and Get-ChildItem calls.
    # Maps directory path → HashSet[filename] for O(1) existence checks.
    $destDirCache = @{}
    foreach ($rootPath in @($effectiveDest, $DuplicateRoot, $corruptRoot) | Where-Object { $_ }) {
        if ([System.IO.Directory]::Exists($rootPath)) {
            Get-ChildItem -LiteralPath $rootPath -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
                $dir = $_.DirectoryName
                if (-not $destDirCache.ContainsKey($dir)) {
                    $destDirCache[$dir] = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                }
                [void]$destDirCache[$dir].Add($_.Name)
            }
        }
    }

    foreach ($folder in $mini.folders) {
        if (-not $folder) { continue }
        foreach ($f in $folder.files) {
            if (-not $f) { continue }

            # Determine source path of the file inside the chunk temp dir.

            $destName = if ($f.updatedFileName) { $f.updatedFileName } else { $f.originalFileName }

            $isCorrupt = $f.corrupt

            if ($isCorrupt) {
                # Move corrupt file to CorruptFolder preserving relative structure.
                $relFolder = if ($f.originalFolder) { $f.originalFolder } else { '.' }
                $destDir = if ($relFolder -eq '.') { $corruptRoot } else { Join-Path $corruptRoot $relFolder }
                $dest = Join-Path $destDir $destName
            }
            else {
                $relFolder = if ($f.updatedFolder) { $f.updatedFolder }
                elseif ($f.originalFolder) { $f.originalFolder }
                else { '.' }

                $rootDest = $effectiveDest
                if (($f.PSObject.Properties.Name -contains 'duplicate') -and $f.duplicate -and -not [string]::IsNullOrWhiteSpace($DuplicateRoot)) {
                    $rootDest = $DuplicateRoot
                }
                $destDir = if ($relFolder -eq '.') { $rootDest } else { Join-Path $rootDest $relFolder }

                # Cross-chunk sequence de-collision: if name matches rename pattern, find max
                # existing sequence in destination folder and bump if there is a conflict.
                $seqMatch = $renameSeqPat.Match($destName)
                if ($seqMatch.Success) {
                    $prefix = $seqMatch.Groups[1].Value
                    $date = $seqMatch.Groups[2].Value
                    $seq = [int]$seqMatch.Groups[3].Value
                    $ext = $seqMatch.Groups[4].Value
                    $seqLen = $seqMatch.Groups[3].Value.Length

                    $destPath = Join-Path $destDir $destName
                    if ($destDirCache.ContainsKey($destDir) -and $destDirCache[$destDir].Contains($destName)) {
                        # Scan once per group; subsequent collisions reuse the cached max.
                        $cacheKey = "${destDir}|${prefix}|${date}|${ext}"
                        if (-not $seqCache.ContainsKey($cacheKey)) {
                            $maxFound = $seq
                            # Scan cache instead of disk
                            $escapedPrefix = [regex]::Escape($prefix)
                            $escapedDate = [regex]::Escape($date)
                            $escapedExt = [regex]::Escape($ext)
                            $pattern = [regex]"^${escapedPrefix}_${escapedDate}_(\d+)${escapedExt}$"
                            if ($destDirCache.ContainsKey($destDir)) {
                                foreach ($name in $destDirCache[$destDir]) {
                                    $m = $pattern.Match($name)
                                    if ($m.Success) {
                                        $s = [int]$m.Groups[1].Value
                                        if ($s -gt $maxFound) { $maxFound = $s }
                                    }
                                }
                            }
                            $seqCache[$cacheKey] = $maxFound
                        }
                        $newSeqInt = $seqCache[$cacheKey] + 1
                        $seqCache[$cacheKey] = $newSeqInt
                        $newSeq = $newSeqInt.ToString().PadLeft($seqLen, '0')
                        $destName = "${prefix}_${date}_${newSeq}${ext}"
                        $f | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue $destName -Force
                        $batchChanged = $true
                    }
                }

                $dest = Join-Path $destDir $destName
            }

            # Skip files already moved out of the temp dir by a conversion step (e.g. Convert-MovToMp4
            # writes directly to the final destination with -DeleteOriginal; resolvedPath is updated
            # to that final location). Attempting to move them again would be a FileNotFoundException.
            $stepsValue = if ($f.PSObject.Properties.Name -contains 'steps') { $f.steps } else { '' }
            $isConverted = $stepsValue -and ($stepsValue -split ',' | Where-Object { $_ -eq 'converted' })
            if ($isConverted -and -not [System.IO.File]::Exists($f.resolvedPath)) {
                continue
            }

            $destParent = Split-Path $dest -Parent
            if ($createdDirs.Add($destParent)) {
                try { [System.IO.Directory]::CreateDirectory($destParent) | Out-Null }
                catch { Write-Verbose "Move-ChunkFilesToSource: failed to create destination directory '$destParent': $($_.Exception.Message)" }
            }
            $moveSucceeded = $false
            try {
                [System.IO.File]::Move($f.resolvedPath, $dest)
                $moveSucceeded = $true
            }
            catch {
                Write-Verbose "Move-ChunkFilesToSource: move failed for '$($f.resolvedPath)' — $($_.Exception.Message)"
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepNumber -StepDescription $StepDescription `
                    -SourcePath $f.resolvedPath -ErrorDescription 'Copy-Back move failed' -ErrorObject $_
            }

            # Re-apply metadata-derived timestamps after move. On cross-volume moves,
            # Windows may materialize a new file and reset creation/write times.
            # Use updatedMeta (post-repair/enrich) first, falling back to originalMeta,
            # consistent with the Sync-FileDates tier order.
            $targetDate = $null
            $extLower = [System.IO.Path]::GetExtension($dest).TrimStart('.').ToLower()
            $metaToUse = if ($f.PSObject.Properties.Name -contains 'updatedMeta' -and $f.updatedMeta) { $f.updatedMeta }
            elseif ($f.PSObject.Properties.Name -contains 'originalMeta' -and $f.originalMeta) { $f.originalMeta }
            else { $null }
            if ($metaToUse) {
                $targetDate = Get-BestExifDate -Rec $metaToUse -ExtLower $extLower
            }
            if (-not $targetDate -and $f.PSObject.Properties.Name -contains 'metaDate' -and $f.metaDate) {
                $targetDate = ConvertFrom-ExifDateString -DateString $f.metaDate -Fallback $null
            }
            if ($moveSucceeded -and $targetDate) {
                $targetDate = script:Ensure-DateLocal $targetDate
                [void]$timestampTargets.Add([PSCustomObject]@{
                    DestinationPath = $dest
                    TargetDateLocal = $targetDate
                    SourcePath      = $f.resolvedPath
                })
            }

            # Move XMP and JSON sidecar companions alongside the written media file.
            $sidecarSrcDir = Split-Path $f.resolvedPath -Parent
            $srcFileName = Split-Path $f.resolvedPath -Leaf
            $srcStem = [System.IO.Path]::GetFileNameWithoutExtension($srcFileName)
            $dstStem = [System.IO.Path]::GetFileNameWithoutExtension($destName)
            $xmpSrc = [System.IO.Path]::Combine($sidecarSrcDir, "${srcStem}.xmp")
            if ([System.IO.File]::Exists($xmpSrc)) {
                try { [System.IO.File]::Move($xmpSrc, [System.IO.Path]::Combine($destDir, "${dstStem}.xmp")) }
                catch {
                    Write-Verbose "Move-ChunkFilesToSource: XMP sidecar move failed — $($_.Exception.Message)"
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                        -StepNumber $StepNumber -StepDescription $StepDescription `
                        -SourcePath $xmpSrc -ErrorDescription 'XMP sidecar move failed' -ErrorObject $_
                }
            }
            $jsonSrc = [System.IO.Path]::Combine($sidecarSrcDir, "${srcFileName}.json")
            if ([System.IO.File]::Exists($jsonSrc)) {
                try { [System.IO.File]::Move($jsonSrc, [System.IO.Path]::Combine($destDir, "${destName}.json")) }
                catch {
                    Write-Verbose "Move-ChunkFilesToSource: JSON sidecar move failed — $($_.Exception.Message)"
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                        -StepNumber $StepNumber -StepDescription $StepDescription `
                        -SourcePath $jsonSrc -ErrorDescription 'JSON sidecar move failed' -ErrorObject $_
                }
            }

            # Remove the original source file when the file was renamed or quarantined.
            # Copy-FilesToTemp copies (not moves) to temp, so the original is still in source.
            # After the renamed copy has been successfully moved back, the original must be deleted.
            $origRelFolder = if ($f.PSObject.Properties.Name -contains 'originalFolder' -and $f.originalFolder) { $f.originalFolder } else { '.' }
            $origSrcDir = if ($origRelFolder -eq '.') { $SourcePath } else { [System.IO.Path]::Combine($SourcePath, $origRelFolder) }
            $origSourcePath = if ($f.PSObject.Properties.Name -contains 'originalFileName' -and $f.originalFileName) {
                [System.IO.Path]::Combine($origSrcDir, $f.originalFileName)
            }
            else { $null }
            if ($origSourcePath -and ($origSourcePath -ne $dest) -and (Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath $origSourcePath)) {
                Remove-Item -LiteralPath $origSourcePath -Force -ErrorAction SilentlyContinue
            }
        }
    }

    if ($batchChanged) {
        try {
            [void](Write-BatchJson -BatchObject $mini -Path $MiniBatchPath)
        }
        catch {
            Write-Verbose "Move-ChunkFilesToSource: failed to persist batch updates: $($_.Exception.Message)"
        }
    }

    # Re-apply metadata-derived timestamps after all moves. This keeps the move loop
    # focused on file transfer and allows controlled parallel timestamp updates.
    if ($timestampTargets.Count -gt 0) {
        $useParallelTimestampWrites = ($timestampTargets.Count -ge 64) -and (-not ($effectiveDest -like '\\*'))
        if ($useParallelTimestampWrites) {
            $timestampFailures = @($timestampTargets | ForEach-Object -ThrottleLimit 16 -Parallel {
                    $entry = $_
                    $destPath = [string]$entry.DestinationPath
                    $targetDateLocal = [DateTime]$entry.TargetDateLocal
                    $sourcePath = [string]$entry.SourcePath
                    try {
                        [System.IO.File]::SetCreationTime($destPath, $targetDateLocal)
                        [System.IO.File]::SetLastWriteTime($destPath, $targetDateLocal)
                        [System.IO.File]::SetLastAccessTime($destPath, $targetDateLocal)
                    }
                    catch {
                        [PSCustomObject]@{
                            DestinationPath = $destPath
                            SourcePath      = $sourcePath
                            ErrorMessage    = $_.Exception.Message
                        }
                    }
                })

            foreach ($failure in $timestampFailures) {
                if (-not $failure) { continue }
                Write-Verbose "Failed to re-apply timestamps for '$($failure.DestinationPath)': $($failure.ErrorMessage)"
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepNumber -StepDescription $StepDescription `
                    -SourcePath $failure.SourcePath -ErrorDescription 'Timestamp re-apply failed'
            }
        }
        else {
            foreach ($entry in $timestampTargets) {
                try {
                    [System.IO.File]::SetCreationTime($entry.DestinationPath, $entry.TargetDateLocal)
                    [System.IO.File]::SetLastWriteTime($entry.DestinationPath, $entry.TargetDateLocal)
                    [System.IO.File]::SetLastAccessTime($entry.DestinationPath, $entry.TargetDateLocal)
                }
                catch {
                    Write-Verbose "Failed to re-apply timestamps for '$($entry.DestinationPath)': $($_.Exception.Message)"
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                        -StepNumber $StepNumber -StepDescription $StepDescription `
                        -SourcePath $entry.SourcePath -ErrorDescription 'Timestamp re-apply failed' -ErrorObject $_
                }
            }
        }
    }
}

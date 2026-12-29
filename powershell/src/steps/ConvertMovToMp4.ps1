<#
.SYNOPSIS
    Converts .mov files referenced by a MediaProcessing JSON batch (or discovered in a folder) to .mp4 using ffmpeg.
.PARAMETER Path
    Folder to scan when CsvPath is not provided.
.PARAMETER BatchJsonPath
    Pre-generated MediaProcessing JSON batch to read file list from.
.PARAMETER TempPath
    Optional temp path to use for intermediate conversion files.
.PARAMETER ForceRamDisk
    Force attempt to allocate a RAM disk for faster conversion.
.PARAMETER DeleteOriginal
    When set, delete the original .mov after successful conversion.
.PARAMETER ThrottleLimit
    Parallelism limit for conversion tasks.
.EXAMPLE
    Convert-MovToMp4 -Path 'C:\Photos' -DeleteOriginal
.OUTPUTS
    PSCustomObject summary with Converted, Failed, Deleted counts and Details.
    The returned object also includes a `BatchJsonPath` property pointing at the
    MediaProcessing JSON batch file that was used (or generated). The batch file
    is preserved in the source folder rather than deleted.
#>
# Get-FFmpegFailureReason moved to src/helpers/FfmpegWrapper.ps1

function Move-ConversionOutput {
    <#
    .SYNOPSIS
        Moves a successfully converted temp file to its final destination, resolving
        collisions and returning a result object for counter / batch updates.
    .OUTPUTS
        PSCustomObject { Success; ActualOutput; BytesSaved; Action; Message }
    #>
    param(
        [Parameter(Mandatory = $true)][string]$TempDest,
        [Parameter(Mandatory = $true)][string]$FinalDest,
        [Parameter(Mandatory = $true)][string]$OrigDir,
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Strategy,
        [Parameter(Mandatory = $false)][switch]$DeleteOriginal
    )

    # When the file is already in its final location (in-place conversion with no DestDir),
    # skip the move entirely.
    if ($TempDest -eq $FinalDest) {
        $finalPath = $TempDest
    }
    else {
        $finalPath = $FinalDest
        $counter = 1
        while (Test-Path -LiteralPath $finalPath) {
            $baseName  = [System.IO.Path]::GetFileNameWithoutExtension($FinalDest)
            $ext       = [System.IO.Path]::GetExtension($FinalDest)
            $finalPath = Join-Path $OrigDir "$baseName ($counter)$ext"
            $counter++
        }

        $finalDir = Split-Path $finalPath -Parent
        if (-not (Test-Path -LiteralPath $finalDir)) { New-Item -Path $finalDir -ItemType Directory -Force | Out-Null }

        try {
            Move-Item -LiteralPath $TempDest -Destination $finalPath -Force
        }
        catch {
            return [PSCustomObject]@{ Success = $false; ActualOutput = $null; BytesSaved = 0L; Action = 'MoveFailed'; Message = $_.Exception.Message }
        }
    }

    $srcSize = try { (Get-Item -LiteralPath $Source -ErrorAction Stop).Length } catch { 0L }
    $outSize = try { (Get-Item -LiteralPath $finalPath -ErrorAction Stop).Length } catch { 0L }

    if ($DeleteOriginal) {
        try { Remove-Item -LiteralPath $Source -Force -ErrorAction Stop }
        catch { Write-Verbose "Move-ConversionOutput: delete original failed for '$Source': $($_.Exception.Message)" }
    }

    $actionLabel = if ($Strategy -eq 'Original') { 'Converted' } else { "Converted ($Strategy)" }
    return [PSCustomObject]@{
        Success     = $true
        ActualOutput = $finalPath
        BytesSaved  = $srcSize - $outSize
        Action      = $actionLabel
        Message     = $null
    }
}

function Convert-MovToMp4 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][switch]$ForceRamDisk,
        [Parameter(Mandatory = $false)][switch]$DeleteOriginal,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 4,
        [Parameter(Mandatory = $false)][string[]]$VideoEncoderPreference,
        [Parameter(Mandatory = $false)][switch]$SkipInternalCopy,
        # When set, converted .mp4 files are placed under this directory (preserving relative
        # folder structure from -Path) instead of alongside the source .mov.
        [Parameter(Mandatory = $false)][string]$DestDir,
        # Pre-detected GPU/encoder settings from Initialize-DestDir. When provided,
        # skips the per-run ffmpeg -encoders probe entirely.
        [Parameter(Mandatory = $false)][object]$GpuSettings,
        # When set with -DestDir, suppresses the passthrough copy of non-converted files
        # to DestDir. Use when calling internally so Write-Back owns non-converted placement.
        [Parameter(Mandatory = $false)][switch]$SkipPassthrough,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-FFmpegAvailable)) { throw 'FFmpeg is not available. Install ffmpeg to enable conversion.' }
    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $Path = (Resolve-Path -LiteralPath $Path).Path
    $exiftoolAvailable = Test-ExifToolAvailable

    $tempBatch = $null
    $tempResult = $null
    $working = $null
    try {
        if ($BatchJsonPath -and -not ([string]::IsNullOrWhiteSpace($BatchJsonPath))) {
            # Drain any in-flight async Write-BatchJson before checking file existence.
            Wait-PendingBatchWrite -Path $BatchJsonPath
            if (-not (Test-Path -LiteralPath $BatchJsonPath)) {
                throw "Batch JSON path '$BatchJsonPath' does not exist."
            }
            else {
                $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
            }
        }
        if (-not $BatchJsonPath) {
            $existing = Find-BatchJson -Path (Resolve-Path -LiteralPath $Path).Path
            $tempBatch = if ($existing) { $existing } else { Get-FileListBatch -Path $Path }
            if ($tempBatch -and -not ([string]::IsNullOrWhiteSpace($tempBatch))) {
                # tempBatch is a secondary path — always read from disk
                $batch = Read-BatchJson -Path $tempBatch
            }
            else {
                # fallback to an empty batch object when no JSON could be generated
                $batch = [PSCustomObject]@{ folders = @() }
            }
        }

        $movRows = [System.Collections.ArrayList]::new()
        foreach ($folder in $batch.folders) {
            foreach ($r in $folder.files) {
                $full = $r.resolvedPath
                if (-not $full) { continue }
                # Skip Live Photo MOVs (renamed with LIVE_ prefix by Rename-LivePhotos which runs first).
                $movFileName = [System.IO.Path]::GetFileName($full)
                if ($full -and ($full -match '(?i)\.mov$') -and ($movFileName -notmatch '(?i)^LIVE_') -and (Test-Path -LiteralPath $full)) { [void]$movRows.Add([PSCustomObject]@{ Source = $full; Row = $r }) }
            }
        }

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Convert-MovToMp4' -Message "Found $($movRows.Count) MOV file(s) to convert."
        if ($movRows.Count -eq 0) {
            # when there are no MOV rows we still want to return the batch file that
            # was used (or generated). previously the function returned early with a
            # minimal object lacking `BatchJsonPath`, which broke callers and
            # tests that expect the property to always be present per the cmdlet
            # documentation.
            $effectiveBatch = if ($BatchJsonPath) { $BatchJsonPath } else { $tempBatch }
            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Convert-MovToMp4' -Outcome 'success' -Message 'MOVMP4 conversion complete. converted=0; failed=0; deleted=0'
            # No MOV files to convert — copy every source file to DestDir when specified,
            # unless -SkipPassthrough is set (internal callers; Write-Back owns placement).
            if ($DestDir -and -not $SkipPassthrough) {
                foreach ($file in (Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)) {
                    $rel = Get-RelativePath -BasePath $Path -TargetPath $file.FullName
                    $destTarget = Join-Path $DestDir $rel
                    if (Test-Path -LiteralPath $destTarget) { continue }
                    $destParent = Split-Path $destTarget -Parent
                    if (-not (Test-Path -LiteralPath $destParent)) { New-Item -Path $destParent -ItemType Directory -Force | Out-Null }
                    try {
                        # Always copy the batch JSON — it must remain at its original path so BatchJsonPath in the return value stays valid.
                        $isBatchJson = $effectiveBatch -and ($file.FullName -ieq $effectiveBatch)
                        if ($DeleteOriginal -and -not $isBatchJson) { Move-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                        else { Copy-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                    }
                    catch {
                        Write-ProcessingLog -Level 'Warning' -EventType 'CopyFailed' -Function 'Convert-MovToMp4' -Message "DestDir copy failed for '$($file.FullName)': $($_.Exception.Message)"
                    }
                }
            }
            return [PSCustomObject]@{
                Converted     = 0
                Failed        = 0
                Deleted       = 0
                BytesSaved    = 0L
                Details       = @()
                BatchJsonPath = if ($effectiveBatch) { (Resolve-Path -LiteralPath $effectiveBatch).Path } else { $null }
            }
        }

        if (-not $SkipInternalCopy) {
            $totalMovBytes = [long]($movRows | ForEach-Object { try { [System.IO.FileInfo]::new($_.Source).Length } catch { 0L } } | Measure-Object -Sum).Sum
            $tempResult = Get-ProcessingTempAllocation -BaseTempPath $TempPath -AllowFallbackLocal -RequiredBytes $totalMovBytes -ModelReserveBytes $ModelReserveBytes
            if (-not $tempResult.Success) {
                if ($ForceRamDisk) { throw "Failed to allocate RAM disk: $($tempResult.Error)" }
                throw "Failed to allocate temp folder: $($tempResult.Error)"
            }
            if ($tempResult.RamDiskCreated) { Set-Item -Path Env:ConvertMovTempPath -Value $tempResult.TempPath }
            $working = $tempResult.TempPath

            $copySourcePath = if ($batch -and $batch.PSObject.Properties.Name -contains 'sourcePath' -and -not [string]::IsNullOrWhiteSpace($batch.sourcePath)) { $batch.sourcePath } else { $Path }
            $copyRes = Copy-FilesToTemp -SourcePath $copySourcePath -TempPath $working -FolderName 'convert' -Files ($movRows | ForEach-Object { $_.Source }) -SpaceMultiplier 1.2
            if (-not $copyRes.Success) { throw "Failed to copy files to temp: $($copyRes.Error)" }
            $workingRoot = $copyRes.DestinationPath
        }

        $converted = 0; $failed = 0; $deleted = 0; $details = [System.Collections.ArrayList]::new(); $batchModified = $false
        $total = $movRows.Count

        # Detect encoder once for the entire run — avoids an ffmpeg -encoders probe per file.
        $runEnc = if ($GpuSettings -and $GpuSettings.videoEncoder) {
            [pscustomobject]@{ Encoder = $GpuSettings.videoEncoder; Args = $GpuSettings.videoEncoderArgs }
        }
        elseif ($PSBoundParameters.ContainsKey('VideoEncoderPreference') -and $VideoEncoderPreference) {
            Get-PreferredVideoEncoder -PreferenceList $VideoEncoderPreference -Fallback 'libx264'
        }
        else {
            Get-PreferredVideoEncoder -Fallback 'libx264'
        }

        # ---- Phase 1: Pre-compute work items (sequential — needs module functions) ----
        $rowById = @{}
        $workItems = [System.Collections.ArrayList]::new()
        foreach ($mr in $movRows) {
            $src = $mr.Source
            $rel = Get-RelativePath -BasePath $Path -TargetPath $src
            if ($SkipInternalCopy) {
                # In-place: convert directly in $Path without copying to an internal temp.
                $tempSrc = $src
                $tempDest = [System.IO.Path]::ChangeExtension($src, '.mp4')
                if ($DestDir) {
                    $finalDest = Join-Path $DestDir ([System.IO.Path]::ChangeExtension($rel, '.mp4'))
                }
                else {
                    $finalDest = $tempDest
                }
            }
            else {
                $tempSrc = Join-Path $workingRoot $rel
                $tempDest = [System.IO.Path]::ChangeExtension($tempSrc, '.mp4')
                if ($DestDir) {
                    $finalDest = Join-Path $DestDir ([System.IO.Path]::ChangeExtension($rel, '.mp4'))
                }
                else {
                    $finalDest = [System.IO.Path]::ChangeExtension($src, '.mp4')
                }
            }
            # Collision resolution targets the same directory as the final destination.
            $origDir = Split-Path $finalDest -Parent

            $td = Split-Path -Path $tempDest -Parent
            if (-not (Test-Path -LiteralPath $td)) { New-Item -Path $td -ItemType Directory -Force | Out-Null }

            $ffmpegArgs = @('-hide_banner', '-loglevel', 'error', '-i', $tempSrc) + $runEnc.Args + @('-c:a', 'aac', '-map_metadata', '0', '-movflags', '+faststart', '-y', $tempDest)

            $rowId = if ($mr.Row.id) { $mr.Row.id } else { $src }
            $rowById[$rowId] = $mr.Row
            [void]$workItems.Add([PSCustomObject]@{
                    RowId      = $rowId
                    Source     = $src
                    TempSrc    = $tempSrc
                    TempDest   = $tempDest
                    FinalDest  = $finalDest
                    OrigDir    = $origDir
                    FfmpegArgs = $ffmpegArgs
                })
        }

        # ---- Phase 2: Parallel conversion ----
        $__commonPath  = Join-Path $PSScriptRoot '..\helpers\core\CommonFunctions.ps1'
        $__ffmpegPath  = Join-Path $PSScriptRoot '..\helpers\system\FfmpegWrapper.ps1'
        $convResults = if ($workItems.Count -gt 1) {
            Write-Verbose "Converting $($workItems.Count) files in parallel (ThrottleLimit=$ThrottleLimit)"
            $workItems.ToArray() | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                . $using:__commonPath
                . $using:__ffmpegPath
                $item = $_

                $invokeRes = Invoke-FFmpegWithFallback -Args $item.FfmpegArgs -InputPath $item.TempSrc -OutputPath $item.TempDest
                [PSCustomObject]@{
                    RowId     = $item.RowId
                    Source    = $item.Source
                    TempDest  = $item.TempDest
                    FinalDest = $item.FinalDest
                    OrigDir   = $item.OrigDir
                    ExitCode  = $invokeRes.ExitCode
                    Output    = $invokeRes.Output
                    Strategy  = $invokeRes.Strategy
                    Recovered = $invokeRes.Recovered
                }
            }
        }
        else {
            $workItems.ToArray() | ForEach-Object {
                $item = $_
                Write-Verbose "Converting: $($item.Source) -> $($item.TempDest)"
                $invokeRes = script:Invoke-FFmpegWithFallback -Args $item.FfmpegArgs -InputPath $item.TempSrc -OutputPath $item.TempDest
                [PSCustomObject]@{
                    RowId     = $item.RowId
                    Source    = $item.Source
                    TempDest  = $item.TempDest
                    FinalDest = $item.FinalDest
                    OrigDir   = $item.OrigDir
                    ExitCode  = $invokeRes.ExitCode
                    Output    = $invokeRes.Output
                    Strategy  = $invokeRes.Strategy
                    Recovered = $invokeRes.Recovered
                }
            }
        }

        # ---- Phase 3a: Batch exiftool Artwork copy (one process for all successes) ----
        if ($exiftoolAvailable) {
            $artArgLines = [System.Collections.Generic.List[string]]::new()
            foreach ($cr in $convResults) {
                if ($cr.ExitCode -ne 0 -or -not [System.IO.File]::Exists($cr.TempDest)) { continue }
                $artArgLines.Add('-tagsFromFile')
                $artArgLines.Add($cr.TempSrc)
                $artArgLines.Add('-Artwork')
                $artArgLines.Add('-overwrite_original')
                $artArgLines.Add($cr.TempDest)
                $artArgLines.Add('-execute')
            }
            if ($artArgLines.Count -gt 0) {
                $artArgFile = Join-Path $env:TEMP ("mp_artwork_${PID}.txt")
                try {
                    [System.IO.File]::WriteAllLines($artArgFile, $artArgLines, [System.Text.UTF8Encoding]::new($false))
                    Invoke-ExifTool -quiet '-@' $artArgFile 2>&1 | Out-Null
                }
                finally {
                    if (Test-Path -LiteralPath $artArgFile) { Remove-Item -LiteralPath $artArgFile -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        # ---- Phase 3b: Commit files and update batch records ----
        $bytesSaved = 0L
        $i = 0
        Set-StepProgress -Label 'Convert-MovToMp4' -Current 0 -Total $total
        foreach ($cr in $convResults) {
            $i++
            $row = $rowById[$cr.RowId]

            if ($cr.ExitCode -ne 0 -or -not [System.IO.File]::Exists($cr.TempDest)) {
                $failed++
                $reason = Get-FFmpegFailureReason -Output $cr.Output
                $failMsg = "conversion failed: $reason (strategy: $($cr.Strategy))"
                [void]$details.Add([PSCustomObject]@{ Source = $cr.Source; Action = 'Failed'; Reason = $reason; Strategy = $cr.Strategy; Message = ($cr.Output -join "`n") })
                if ($row) {
                    $row | Add-Member -NotePropertyName 'corrupt' -NotePropertyValue $true -Force
                    $row | Add-Member -NotePropertyName 'corruptReason' -NotePropertyValue $failMsg -Force
                    $batchModified = $true
                }
                continue
            }

            $moveResult = Move-ConversionOutput -TempDest $cr.TempDest -FinalDest $cr.FinalDest `
                -OrigDir $cr.OrigDir -Source $cr.Source -Strategy $cr.Strategy -DeleteOriginal:$DeleteOriginal
            if (-not $moveResult.Success) {
                $failed++
                [void]$details.Add([PSCustomObject]@{ Source = $cr.Source; Action = $moveResult.Action; Message = $moveResult.Message })
                continue
            }
            $converted++
            $bytesSaved += $moveResult.BytesSaved
            [void]$details.Add([PSCustomObject]@{ Source = $cr.Source; Action = $moveResult.Action; Output = $moveResult.ActualOutput; Strategy = $cr.Strategy })
            if ($DeleteOriginal -and -not (Test-Path -LiteralPath $cr.Source)) { $deleted++ }
            if ($row) {
                $row | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue ([System.IO.Path]::GetFileName($moveResult.ActualOutput)) -Force
                $row | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $moveResult.ActualOutput -Force
                $existingSteps = if ($row.PSObject.Properties.Name -contains 'steps' -and $row.steps) { @($row.steps -split ',' | Where-Object { $_ }) } else { @() }
                if ($existingSteps -notcontains 'converted') { $row | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($existingSteps + 'converted') -join ',') -Force }
                $batchModified = $true
            }

            if ($i % 50 -eq 0 -or $i -eq $total) { Set-StepProgress -Label 'Convert-MovToMp4' -Current $i -Total $total }
        }

        # Persist any batch changes (corrupt flags or updatedFileName from successful conversions).
        $effectiveBatchPath = if ($BatchJsonPath) { $BatchJsonPath } else { $tempBatch }
        if ($batchModified -and $effectiveBatchPath) {
            # Drain any prior async write before starting our own so we don't overlap.
            Wait-PendingBatchWrite -Path $effectiveBatchPath
            try { [void](Write-BatchJson -BatchObject $batch -Path $effectiveBatchPath) } catch { Write-Verbose "Failed to update batch JSON: $($_.Exception.Message)" }
        }
        $effectiveBatch = if ($BatchJsonPath) { $BatchJsonPath } else { $tempBatch }
        $failureDetails = @($details | Where-Object { $_.Action -eq 'Failed' } | Select-Object Source, Reason, Strategy)

        # Copy remaining source files (batch JSON, corrupt originals, non-MOV files, Duplicates folder, etc.)
        # that were not already routed to DestDir by the conversion step.
        # Skip when called internally (-SkipPassthrough): the pipeline's Copy-Back step owns final placement.
        if ($DestDir -and -not $SkipPassthrough) {
            foreach ($file in (Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)) {
                $rel = Get-RelativePath -BasePath $Path -TargetPath $file.FullName
                $destTarget = Join-Path $DestDir $rel
                if (Test-Path -LiteralPath $destTarget) { continue }
                $destParent = Split-Path $destTarget -Parent
                if (-not (Test-Path -LiteralPath $destParent)) { New-Item -Path $destParent -ItemType Directory -Force | Out-Null }
                try {
                    # Always copy the batch JSON — it must remain at its original path so BatchJsonPath in the return value stays valid.
                    $isBatchJson = $effectiveBatch -and ($file.FullName -ieq $effectiveBatch)
                    if ($DeleteOriginal -and -not $isBatchJson) { Move-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                    else { Copy-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                }
                catch {
                    Write-ProcessingLog -Level 'Warning' -EventType 'CopyFailed' -Function 'Convert-MovToMp4' -Message "DestDir copy failed for '$($file.FullName)': $($_.Exception.Message)"
                }
            }
        }

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Convert-MovToMp4' -Outcome 'success' `
            -Message ("MOV→MP4 conversion complete. converted=$converted; failed=$failed; deleted=$deleted")
        return [PSCustomObject]@{ Converted = $converted; Failed = $failed; Deleted = $deleted; BytesSaved = $bytesSaved; Details = $details.ToArray(); Failures = $failureDetails; TempPath = $working; RamDiskCreated = if ($tempResult) { $tempResult.RamDiskCreated } else { $false }; BatchJsonPath = if ($effectiveBatch) { (Resolve-Path -LiteralPath $effectiveBatch).Path } else { $null } }
    }
    finally {
        # Ensure the batch write is on disk before tearing down the temp directory.
        $effectiveBatchPath = if ($BatchJsonPath) { $BatchJsonPath } else { $tempBatch }
        if ($effectiveBatchPath) { Wait-PendingBatchWrite -Path $effectiveBatchPath }
        # Always release the RAM disk / temp folder even if an exception was thrown mid-conversion.
        if ($tempResult -and $tempResult.Success -and -not $tempResult.InPlace -and $tempResult.TempPath) {
            try { Remove-ProcessingTempFolder -TempResult $tempResult -ClearEnvVarName 'ConvertMovTempPath' | Out-Null }
            catch { Write-Verbose "Remove-ProcessingTempFolder (finally) failed: $($_.Exception.Message)" }
        }
    }
}

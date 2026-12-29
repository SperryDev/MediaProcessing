<#
.SYNOPSIS
    Converts camera RAW files (CR2, CR3, NEF, ARW, RAF, ORF, RW2, PEF, SRW) to DNG
    using RawTherapee CLI with per-camera pp3 processing profiles.
.DESCRIPTION
    Slots into the media pipeline after Convert-MovToMp4 and before Convert-StillMedia.

    Per-camera profiles are stored in $env:APPDATA\MediaProcessing\camera-profiles\.
    When a camera has ≥3 RAW files in the batch a named profile is created (e.g.
    Canon-EOS_R5.pp3) and reused on subsequent runs.  Cameras with fewer files use a
    generic neutral profile (_generic.pp3).  Existing profile files are never overwritten
    so users can customise them in RawTherapee and those edits survive future runs.

    Native DNG files (Leica, Hasselblad, DJI) are skipped — only proprietary RAW
    formats are converted.  Files already marked with the "converted-dng" step are also
    skipped, making the function safe to call multiple times.

    Requires RawTherapee CLI (rawtherapee-cli) to be installed.  Throws a clear error
    when it is not found.  Convert-StillMedia should be called with -SkipRawConvert when
    this function runs so RAW files are not double-processed.

.PARAMETER Path
    Folder to scan when BatchJsonPath is not provided.

.PARAMETER BatchJsonPath
    Pre-generated MediaProcessing JSON batch to read file list from.

.PARAMETER DeleteOriginal
    Delete the original RAW file after successful DNG conversion.

.PARAMETER ThrottleLimit
    Parallelism limit for RawTherapee conversions (PS7+ only).
    Defaults to ProcessorCount - 2 (minimum 1).

.PARAMETER DestDir
    When set, converted DNG files are placed under this directory (preserving
    relative folder structure from -Path) instead of alongside their source files.

.PARAMETER SkipPassthrough
    When set with -DestDir, suppresses the passthrough copy of non-converted files
    to DestDir.  Use when calling internally so Write-Back owns non-converted placement.

.OUTPUTS
    PSCustomObject { Converted, Skipped, Failed, BytesSaved, SpaceSaved, Failures, BatchJsonPath }
#>
function Convert-RawToDng {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$DeleteOriginal,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = ([Math]::Max([System.Environment]::ProcessorCount - 2, 1)),
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$SkipPassthrough,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-RawTherapeeAvailable)) {
        throw 'RawTherapee CLI (rawtherapee-cli) is not available. Install RawTherapee and ensure it is on PATH to use Convert-RawToDng.'
    }
    if (-not $ThrottleLimit -or $ThrottleLimit -le 0) {
        $ThrottleLimit = [Math]::Max([System.Environment]::ProcessorCount - 2, 1)
    }

    # ------------------------------------------------------------------
    # Phase 0: Load batch
    # ------------------------------------------------------------------
    $tempBatch = $null
    try {
        if ($BatchJsonPath -and -not ([string]::IsNullOrWhiteSpace($BatchJsonPath))) {
            Wait-PendingBatchWrite -Path $BatchJsonPath
            if (-not (Test-Path -LiteralPath $BatchJsonPath)) {
                Write-Verbose "Convert-RawToDng: Batch JSON path '$BatchJsonPath' not found; falling back to scanning Path='$Path'."
                $BatchJsonPath = $null
            }
            else {
                $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
            }
        }
        if (-not $BatchJsonPath) {
            $existing = Find-BatchJson -Path (Resolve-Path -LiteralPath $Path).Path
            $tempBatch = if ($existing) { $existing } else { Get-FileListBatch -Path $Path }
            $batch = if ($tempBatch -and -not ([string]::IsNullOrWhiteSpace($tempBatch))) {
                # tempBatch is a secondary path — always read from disk
                Read-BatchJson -Path $tempBatch
            }
            else {
                [PSCustomObject]@{ folders = @() }
            }
        }

        $effectiveBatchPath = if ($BatchJsonPath) { $BatchJsonPath } else { $tempBatch }

        # Pattern for proprietary RAW formats — excludes .dng (native DNG stays as-is).
        $proprietaryRawPattern = [regex]'(?i)\.(cr2|cr3|nef|arw|raf|orf|rw2|pef|srw)$'

        # ------------------------------------------------------------------
        # Phase 1: Collect RAW file records
        # ------------------------------------------------------------------
        $rawRecords = [System.Collections.ArrayList]::new()
        foreach ($folder in $batch.folders) {
            foreach ($r in $folder.files) {
                $full = $r.resolvedPath
                if (-not $full) { continue }
                if (-not (Test-Path -LiteralPath $full)) { continue }
                $ext = [System.IO.Path]::GetExtension($full)
                if (-not $proprietaryRawPattern.IsMatch($ext)) { continue }
                $alreadyDone = $r.PSObject.Properties['steps'] -and $r.steps -and
                    (($r.steps -split ',') -contains 'converted-dng')
                if ($alreadyDone) { continue }
                if ($r.PSObject.Properties['corrupt'] -and $r.corrupt) { continue }
                [void]$rawRecords.Add($r)
            }
        }

        $skipped = 0

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Convert-RawToDng' `
            -Message "Found $($rawRecords.Count) proprietary RAW file(s) to convert to DNG."

        if ($rawRecords.Count -eq 0) {
            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Convert-RawToDng' -Outcome 'success' `
                -Message 'RAW to DNG conversion complete. converted=0; skipped=0; failed=0; bytesSaved=0'
            if ($DestDir -and -not $SkipPassthrough) {
                foreach ($file in (Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)) {
                    $rel = Get-RelativePath -BasePath $Path -TargetPath $file.FullName
                    $destTarget = Join-Path $DestDir $rel
                    if (Test-Path -LiteralPath $destTarget) { continue }
                    $destParent = Split-Path $destTarget -Parent
                    if (-not (Test-Path -LiteralPath $destParent)) { $null = New-Item -Path $destParent -ItemType Directory -Force }
                    try {
                        $isBatchJson = $effectiveBatchPath -and ($file.FullName -ieq $effectiveBatchPath)
                        if ($DeleteOriginal -and -not $isBatchJson) { Move-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                        else { Copy-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                    }
                    catch {
                        Write-ProcessingLog -Level 'Warning' -EventType 'CopyFailed' -Function 'Convert-RawToDng' `
                            -Message "DestDir passthrough copy failed for '$($file.FullName)': $($_.Exception.Message)"
                    }
                }
            }
            return [PSCustomObject]@{
                Converted     = 0
                Skipped       = 0
                Failed        = 0
                BytesSaved    = 0L
                SpaceSaved    = '0 B'
                Failures      = @()
                BatchJsonPath = if ($effectiveBatchPath -and (Test-Path -LiteralPath $effectiveBatchPath)) {
                    (Resolve-Path -LiteralPath $effectiveBatchPath).Path
                }
                else { $effectiveBatchPath }
            }
        }

        # ------------------------------------------------------------------
        # Phase 2: Resolve per-camera pp3 profiles
        # ------------------------------------------------------------------
        $profileMap = script:Resolve-BatchCameraProfiles -FileRecords $rawRecords.ToArray()

        # ------------------------------------------------------------------
        # Phase 3: Build work items
        # ------------------------------------------------------------------
        $rowById    = @{}
        $workItems  = [System.Collections.ArrayList]::new()

        foreach ($rec in $rawRecords) {
            $src      = $rec.resolvedPath
            $dir      = Split-Path -Path $src -Parent
            $baseName = [System.IO.Path]::GetFileNameWithoutExtension($src)
            $outName  = $baseName + '.dng'
            $outPath  = Join-Path $dir $outName

            # Determine which pp3 to use for this file's camera.
            $rawMake  = if ($null -ne $rec.originalMeta -and $rec.originalMeta.PSObject.Properties['Make'])  { [string]$rec.originalMeta.Make  } else { '' }
            $rawModel = if ($null -ne $rec.originalMeta -and $rec.originalMeta.PSObject.Properties['Model']) { [string]$rec.originalMeta.Model } else { '' }

            $canonMake = if (-not [string]::IsNullOrWhiteSpace($rawMake)) {
                $norm = script:Normalize-CameraMake -Make $rawMake
                if ($null -ne $norm) { $norm } else { $rawMake.Trim() }
            }
            else { '' }
            $canonModel = if (-not [string]::IsNullOrWhiteSpace($rawModel) -and -not [string]::IsNullOrWhiteSpace($canonMake)) {
                $norm = script:Normalize-CameraModel -Model $rawModel -Make $canonMake
                if ($null -ne $norm) { $norm } else { $rawModel.Trim() }
            }
            elseif (-not [string]::IsNullOrWhiteSpace($rawModel)) { $rawModel.Trim() }
            else { '' }

            $cameraKey = "$canonMake|$canonModel"
            $pp3Path   = if ($profileMap.ContainsKey($cameraKey)) {
                $profileMap[$cameraKey]
            }
            else {
                script:Get-GenericCameraProfile
            }

            $originalSizeBytes = try { (Get-Item -LiteralPath $src -ErrorAction Stop).Length } catch { 0L }

            $rowId = if ($rec.id) { $rec.id } else { $src }
            $rowById[$rowId] = $rec

            [void]$workItems.Add([PSCustomObject]@{
                RowId             = $rowId
                Source            = $src
                OutputPath        = $outPath
                OutputName        = $outName
                Pp3Path           = $pp3Path
                OriginalSizeBytes = $originalSizeBytes
            })
        }

        # ------------------------------------------------------------------
        # Phase 4: Parallel conversion
        # ------------------------------------------------------------------
        $__commonPath      = Join-Path $PSScriptRoot '..\helpers\core\CommonFunctions.ps1'
        $__rawTherapeePath = Join-Path $PSScriptRoot '..\helpers\system\RawTherapeeWrapper.ps1'

        Set-StepProgress -Label 'Convert-RawToDng' -Current 0 -Total $workItems.Count

        $convResults = if ($ThrottleLimit -gt 1 -and $workItems.Count -gt 1) {
            Write-Verbose "Converting $($workItems.Count) RAW file(s) to DNG in parallel (ThrottleLimit=$ThrottleLimit)"
            $workItems.ToArray() | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                . $using:__commonPath
                . $using:__rawTherapeePath
                $item = $_
                # rawtherapee-cli -d → DNG output; -p → pp3 profile; -c → input file; -o → output path
                $invokeRes = Invoke-RawTherapee -Args @('-d', '-p', $item.Pp3Path, '-c', $item.Source, '-o', $item.OutputPath) -ThreadCount 1
                [PSCustomObject]@{
                    RowId             = $item.RowId
                    Source            = $item.Source
                    OutputPath        = $item.OutputPath
                    OutputName        = $item.OutputName
                    OriginalSizeBytes = $item.OriginalSizeBytes
                    ExitCode          = $invokeRes.ExitCode
                    Output            = $invokeRes.Output
                }
            }
        }
        else {
            Write-Verbose "Converting $($workItems.Count) RAW file(s) to DNG sequentially."
            $seqResults = [System.Collections.ArrayList]::new()
            $fileIdx = 0
            foreach ($item in $workItems) {
                $fileIdx++
                if ($fileIdx % 50 -eq 0) { Set-StepProgress -Label 'Convert-RawToDng' -Current $fileIdx -Total $workItems.Count }
                $invokeRes = Invoke-RawTherapee -Args @('-d', '-p', $item.Pp3Path, '-c', $item.Source, '-o', $item.OutputPath) -ThreadCount 1
                [void]$seqResults.Add([PSCustomObject]@{
                    RowId             = $item.RowId
                    Source            = $item.Source
                    OutputPath        = $item.OutputPath
                    OutputName        = $item.OutputName
                    OriginalSizeBytes = $item.OriginalSizeBytes
                    ExitCode          = $invokeRes.ExitCode
                    Output            = $invokeRes.Output
                })
            }
            $seqResults.ToArray()
        }

        Set-StepProgress -Label 'Convert-RawToDng' -Current $workItems.Count -Total $workItems.Count

        # ------------------------------------------------------------------
        # Phase 5: Commit results and update batch records
        # ------------------------------------------------------------------
        $converted      = 0
        $failed         = 0
        $totalBytesSaved = 0L
        $failures       = [System.Collections.ArrayList]::new()
        $batchModified  = $false

        $resultIdx = 0
        foreach ($cr in $convResults) {
            $resultIdx++
            if ($resultIdx % 50 -eq 0) {
                Write-Verbose "Committing RAW DNG conversion results: $resultIdx of $($convResults.Count)"
            }

            $rec = $rowById[$cr.RowId]
            $outputExists = Test-Path -LiteralPath $cr.OutputPath

            if ($cr.ExitCode -eq 0 -and $outputExists) {
                # Success — calculate space delta, update record.
                $newSize = try { (Get-Item -LiteralPath $cr.OutputPath -ErrorAction Stop).Length } catch { 0L }
                $bytesDelta = [Math]::Max(0L, $cr.OriginalSizeBytes - $newSize)
                $totalBytesSaved += $bytesDelta

                if ($DeleteOriginal -and (Test-Path -LiteralPath $cr.Source)) {
                    try { Remove-Item -LiteralPath $cr.Source -Force -ErrorAction Stop }
                    catch {
                        Write-ProcessingLog -Level 'Warning' -EventType 'DeleteFailed' -Function 'Convert-RawToDng' `
                            -FileName (Split-Path $cr.Source -Leaf) `
                            -Message "Could not delete original RAW file: $($_.Exception.Message)"
                    }
                }

                if ($DestDir) {
                    $rel = Get-RelativePath -BasePath $Path -TargetPath $cr.OutputPath
                    $destTarget = Join-Path $DestDir $rel
                    $destParent = Split-Path $destTarget -Parent
                    if (-not (Test-Path -LiteralPath $destParent)) { $null = New-Item -Path $destParent -ItemType Directory -Force }
                    try { Move-Item -LiteralPath $cr.OutputPath -Destination $destTarget -Force }
                    catch {
                        Write-ProcessingLog -Level 'Warning' -EventType 'MoveFailed' -Function 'Convert-RawToDng' `
                            -FileName $cr.OutputName -Message "DestDir move failed: $($_.Exception.Message)"
                    }
                }

                if (-not $rec.PSObject.Properties['updatedFileName']) {
                    $rec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue '' -Force
                }
                $rec.updatedFileName = $cr.OutputName
                $existingSteps = if ($rec.PSObject.Properties['steps'] -and $rec.steps) { $rec.steps } else { '' }
                if (-not $rec.PSObject.Properties['steps']) {
                    $rec | Add-Member -NotePropertyName 'steps' -NotePropertyValue '' -Force
                }
                $rec.steps = if ($existingSteps) { "$existingSteps,converted-dng" } else { 'converted-dng' }
                $converted++
                $batchModified = $true

                Write-ProcessingLog -Level 'Info' -EventType 'StepComplete' -Function 'Convert-RawToDng' `
                    -FileName $cr.OutputName `
                    -Message "Converted: $(Split-Path $cr.Source -Leaf) → $($cr.OutputName)"
            }
            else {
                # Failure — mark record corrupt.
                $reason = if ($cr.Output) { ($cr.Output | Select-Object -Last 3) -join ' ' } else { "ExitCode=$($cr.ExitCode)" }
                if (-not $rec.PSObject.Properties['corrupt']) { $rec | Add-Member -NotePropertyName 'corrupt' -NotePropertyValue $false }
                if (-not $rec.PSObject.Properties['corruptReason']) { $rec | Add-Member -NotePropertyName 'corruptReason' -NotePropertyValue '' }
                $rec.corrupt = $true
                $rec.corruptReason = "RawTherapee DNG conversion failed: $reason"
                $failed++
                $batchModified = $true

                [void]$failures.Add([PSCustomObject]@{ Source = $cr.Source; Reason = $reason })
                Write-ProcessingLog -Level 'Warning' -EventType 'ConversionFailed' -Function 'Convert-RawToDng' `
                    -FileName (Split-Path $cr.Source -Leaf) `
                    -Message "RAW DNG conversion failed (ExitCode=$($cr.ExitCode)): $reason"
            }
        }

        if ($batchModified -and $effectiveBatchPath) {
            Write-BatchJson -BatchObject $batch -Path $effectiveBatchPath
            # Flush any async write so callers can safely read back immediately after this function returns.
            Wait-PendingBatchWrite -Path $effectiveBatchPath
        }

        $spaceSaved = Format-FileSize -Bytes $totalBytesSaved
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Convert-RawToDng' -Outcome 'success' `
            -Message "RAW to DNG conversion complete. converted=$converted; skipped=$skipped; failed=$failed; bytesSaved=$totalBytesSaved ($spaceSaved)"

        return [PSCustomObject]@{
            Converted     = $converted
            Skipped       = $skipped
            Failed        = $failed
            BytesSaved    = $totalBytesSaved
            SpaceSaved    = $spaceSaved
            Failures      = $failures.ToArray()
            BatchJsonPath = if ($effectiveBatchPath -and (Test-Path -LiteralPath $effectiveBatchPath)) {
                (Resolve-Path -LiteralPath $effectiveBatchPath).Path
            }
            else { $effectiveBatchPath }
        }
    }
    finally {
        if ($tempBatch -and (Test-Path -LiteralPath $tempBatch)) {
            Remove-Item -LiteralPath $tempBatch -Force -ErrorAction SilentlyContinue
        }
    }
}

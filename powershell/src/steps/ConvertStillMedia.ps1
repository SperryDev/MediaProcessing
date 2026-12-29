# Invoke-ImageMagick implementation lives in helpers/CommonFunctions.ps1 so the function is resolvable and mockable in tests.
# See module-scoped `Invoke-ImageMagick` for the canonical implementation.

<#
.SYNOPSIS
    Re-encodes JPEG/WebP/PNG/BMP/TIFF to sRGB via ImageMagick.
.DESCRIPTION
    Slots into the media pipeline after Convert-MovToMp4 and before rename steps.
    - JPEG  → JPEG  (ImageMagick re-encode to sRGB; always committed)
    - WebP  → WebP  (ImageMagick re-encode to sRGB; always committed)
    - PNG   → PNG   (ImageMagick re-encode to sRGB; always committed)
    - BMP   → PNG   (ImageMagick format-change to lossless PNG)
    - TIFF  → TIFF  (ImageMagick re-encode to sRGB; always committed)
    - DNG           skipped (raw format)
    - HEIC/HEIF → JPEG (ImageMagick; skip with -SkipHeicConvert)
    Space savings (bytes saved per file and in aggregate) are reported in the return object.
.PARAMETER Path
    Folder to scan when BatchJsonPath is not provided.
.PARAMETER BatchJsonPath
    Pre-generated MediaProcessing JSON batch to read file list from.
.PARAMETER DeleteOriginal
    Delete the original file after successful conversion. For in-place re-encodes this is
    implicit (the original is replaced). For HEIC this controls whether the source .heic is removed.
.PARAMETER ThrottleLimit
    Parallelism limit for conversion tasks (PS7+ only).
.PARAMETER JpegQuality
    ImageMagick quality for JPEG re-encoding (default 90).
.PARAMETER SkipJpegReencode
    Skip JPEG re-encoding step.
.PARAMETER SkipWebPReencode
    Skip WebP re-encoding.
.PARAMETER SkipPngReencode
    Skip PNG re-encoding.
.PARAMETER SkipBmpReencode
    Skip BMP re-encoding.
.PARAMETER SkipTiffReencode
    Skip TIFF re-encoding.
.PARAMETER SkipHeicConvert
    Skip HEIC/HEIF → JPEG conversion.
.OUTPUTS
    PSCustomObject { Converted, Skipped, Failed, BytesSaved, SpaceSaved, Details, Failures, BatchJsonPath }
#>
# Get-MagickFailureReason, Get-RawTherapeeFailureReason, Get-StillMediaConversionTarget
# moved to src/helpers/ImageConversionUtilities.ps1

function Convert-StillMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$DeleteOriginal,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = ([Math]::Max([System.Environment]::ProcessorCount - 2, 1)),
        [Parameter(Mandatory = $false)][int]$JpegQuality = 90,
        [Parameter(Mandatory = $false)][switch]$SkipJpegReencode,
        [Parameter(Mandatory = $false)][switch]$SkipWebPReencode,
        [Parameter(Mandatory = $false)][switch]$SkipPngReencode,
        [Parameter(Mandatory = $false)][switch]$SkipBmpReencode,
        [Parameter(Mandatory = $false)][switch]$SkipTiffReencode,
        [Parameter(Mandatory = $false)][switch]$SkipRawConvert,
        [Parameter(Mandatory = $false)][switch]$SkipHeicConvert,
        [Parameter(Mandatory = $false)][int]$RawJpegQuality = 90,
        # When set, converted files are placed under this directory (preserving relative
        # folder structure from -Path) instead of alongside their source files.
        [Parameter(Mandatory = $false)][string]$DestDir,
        # When set with -DestDir, suppresses the passthrough copy of non-converted files
        # to DestDir. Use when calling internally so Write-Back owns non-converted placement.
        [Parameter(Mandatory = $false)][switch]$SkipPassthrough,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    $magickAvailable = Test-ImageMagickAvailable
    $ffmpegAvailable = Test-FFmpegAvailable
    $exiftoolAvailable = Test-ExifToolAvailable
    $rawTherapeeAvailable = Test-RawTherapeeAvailable
    $cjxlAvailable = Test-CjxlAvailable
    $defaultThreads = [Math]::Max([System.Environment]::ProcessorCount - 2, 1)
    if (-not $ThrottleLimit -or $ThrottleLimit -le 0) { $ThrottleLimit = $defaultThreads }

    if (-not $magickAvailable -and -not $ffmpegAvailable) {
        throw 'Neither ImageMagick nor ffmpeg is available. Install at least one to enable still image conversion.'
    }
    if (-not $magickAvailable) {
        Write-Warning 'ImageMagick not available. JPEG, WebP, PNG, BMP, TIFF, and HEIC/HEIF conversion will be skipped.'
    }
    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $Path = (Resolve-Path -LiteralPath $Path).Path

    $tempBatch = $null
    try {
        if ($BatchJsonPath -and -not ([string]::IsNullOrWhiteSpace($BatchJsonPath))) {
            # Drain any in-flight async Write-BatchJson before checking file existence.
            Wait-PendingBatchWrite -Path $BatchJsonPath
            if (-not (Test-Path -LiteralPath $BatchJsonPath)) {
                Write-Verbose "Convert-StillMedia: Batch JSON path '$BatchJsonPath' not found; falling back to scanning Path='$Path'."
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

        $convertiblePattern = Get-StillMediaConvertiblePattern
        $rawPattern = Get-RawImageExtensionPattern
        $effectiveBatchPath = if ($BatchJsonPath) { $BatchJsonPath } else { $tempBatch }

        $imageRows = [System.Collections.ArrayList]::new()
        $converted = 0; $skipped = 0; $failed = 0
        $metadataOnly = 0
        $totalBytesSaved = 0L
        $details = [System.Collections.ArrayList]::new()
        $failures = [System.Collections.ArrayList]::new()
        $batchModified = $false
        foreach ($folder in $batch.folders) {
            foreach ($r in $folder.files) {
                $full = $r.resolvedPath
                if (-not $full) { continue }
                if (-not (Test-Path -LiteralPath $full)) { continue }
                $ext = [System.IO.Path]::GetExtension($full)
                if (-not $convertiblePattern.IsMatch($ext) -and -not $rawPattern.IsMatch($ext)) { continue }
                $alreadyDone = $r.PSObject.Properties['steps'] -and $r.steps -and (($r.steps -split ',') -contains 'converted-image')
                if ($alreadyDone) { continue }
                $captureMode = if ($r.PSObject.Properties['captureMode'] -and $r.captureMode) { [string]$r.captureMode } else { 'standard' }
                $extLower = $ext.TrimStart('.').ToLowerInvariant()
                if ($extLower -in @('heic', 'heif') -and $captureMode -in @('hdr', 'proraw')) {
                    $reason = "protected $($captureMode.ToUpperInvariant()) HEIC image data; metadata-only processing"
                    $protectedSizeBytes = try { (Get-Item -LiteralPath $full -ErrorAction Stop).Length } catch { 0L }
                    $r | Add-Member -NotePropertyName 'imageProcessingMode' -NotePropertyValue 'metadata-only' -Force
                    $r | Add-Member -NotePropertyName 'imageProcessingReason' -NotePropertyValue $reason -Force
                    [void]$details.Add([PSCustomObject]@{
                            Source            = $full
                            Action            = 'MetadataOnly'
                            OutputPath        = $full
                            Tool              = $null
                            FormatGroup       = 'heic'
                            OriginalSizeBytes = $protectedSizeBytes
                            NewSizeBytes      = $protectedSizeBytes
                            BytesSaved        = 0L
                            OriginalEncoding  = [PSCustomObject]@{ Format = $extLower.ToUpperInvariant(); Extension = ".$extLower"; Lossless = $false }
                            NewEncoding       = $null
                            Reason            = $reason
                        })
                    $skipped++
                    $metadataOnly++
                    $batchModified = $true
                    continue
                }
                $target = Get-StillMediaConversionTarget -Extension $ext `
                    -SkipJpegReencode:([bool]$SkipJpegReencode) `
                    -SkipWebPReencode:([bool]$SkipWebPReencode) `
                    -SkipPngReencode:([bool]$SkipPngReencode) `
                    -SkipBmpReencode:([bool]$SkipBmpReencode) `
                    -SkipTiffReencode:([bool]$SkipTiffReencode) `
                    -SkipRawConvert:([bool]$SkipRawConvert) `
                    -SkipHeicConvert:([bool]$SkipHeicConvert) `
                    -MagickAvailable:$magickAvailable `
                    -FFmpegAvailable:$ffmpegAvailable `
                    -RawTherapeeAvailable:([bool]$rawTherapeeAvailable) `
                    -CjxlAvailable:([bool]$cjxlAvailable) `
                    -RawJpegQuality:$RawJpegQuality `
                    -CaptureMode:$captureMode
                if (-not $target) { continue }
                [void]$imageRows.Add([PSCustomObject]@{ Source = $full; Row = $r; Target = $target })
            }
        }

        # Warn about missing RawTherapee only when there are actually RAW files to convert.
        if (-not $rawTherapeeAvailable -and ($imageRows | Where-Object { $rawPattern.IsMatch([System.IO.Path]::GetExtension($_.Source)) })) {
            Write-Warning 'RawTherapee CLI not available. RAW camera file conversion will be skipped.'
        }

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Convert-StillMedia' `
            -Message "Found $($imageRows.Count) still image file(s) to process; metadataOnly=$metadataOnly."

        if ($imageRows.Count -eq 0) {
            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Convert-StillMedia' -Outcome 'success' `
                -Message "Still image conversion complete. converted=0; skipped=$skipped; metadataOnly=$metadataOnly; failed=0; bytesSaved=0"
            # No convertible images — copy every source file to DestDir when specified,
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
                        $isBatchJson = $effectiveBatchPath -and ($file.FullName -ieq $effectiveBatchPath)
                        if ($DeleteOriginal -and -not $isBatchJson) { Move-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                        else { Copy-Item -LiteralPath $file.FullName -Destination $destTarget -Force }
                    }
                    catch {
                        Write-ProcessingLog -Level 'Warning' -EventType 'CopyFailed' -Function 'Convert-StillMedia' -Message "DestDir copy failed for '$($file.FullName)': $($_.Exception.Message)"
                    }
                }
            }
            if ($batchModified -and $effectiveBatchPath) {
                Wait-PendingBatchWrite -Path $effectiveBatchPath
                try { [void](Write-BatchJson -BatchObject $batch -Path $effectiveBatchPath) } catch { Write-Verbose "Failed to update batch JSON: $($_.Exception.Message)" }
            }
            return [PSCustomObject]@{
                Converted     = 0
                Skipped       = $skipped
                MetadataOnly  = $metadataOnly
                Failed        = 0
                Errors        = 0
                BytesSaved    = 0L
                SpaceSaved    = '0 B'
                Details       = $details.ToArray()
                Failures      = $failures.ToArray()
                BatchJsonPath = if ($effectiveBatchPath -and (Test-Path -LiteralPath $effectiveBatchPath)) { (Resolve-Path -LiteralPath $effectiveBatchPath).Path } else { $effectiveBatchPath }
            }
        }

        $total = $imageRows.Count

        # ---- Phase 1: Pre-compute work items (sequential) ----
        $rowById = @{}
        $workItems = [System.Collections.ArrayList]::new()

        foreach ($ir in $imageRows) {
            $src = $ir.Source
            $tgt = $ir.Target
            $dir = Split-Path -Path $src -Parent
            $baseName = [System.IO.Path]::GetFileNameWithoutExtension($src)

            $outputPath = if ($tgt.IsFormatChange) {
                Join-Path $dir ($baseName + '.' + $tgt.OutputExtension)
            }
            else {
                # Same-extension re-encode: write to a deterministic temp name, commit only if smaller
                Join-Path $dir ($baseName + '.converting.tmp.' + $tgt.OutputExtension)
            }

            $originalSizeBytes = try { (Get-Item -LiteralPath $src -ErrorAction Stop).Length } catch { 0L }

            # Build tool args
            $isDisplayP3 = $tgt.Tool -eq 'magick' -and
            $ir.Row.PSObject.Properties['enrichedMeta'] -and
            $null -ne $ir.Row.enrichedMeta -and
            (script:Test-IsDisplayP3 -ProfileHex ([string]$ir.Row.enrichedMeta.ColorProfile))

            $toolArgs = if ($tgt.Tool -eq 'magick') {
                $baseArgs = if ($tgt.FormatGroup -in 'heic', 'jpeg') {
                    @($src, '-quality', [string]$JpegQuality, $outputPath)
                }
                else {
                    @($src, $outputPath)
                }
                if ($isDisplayP3 -or $tgt.FormatGroup -in 'jpeg', 'webp', 'png', 'bmp', 'tiff') { script:Get-P3ToSrgbMagickArgs -ToolArgs $baseArgs } else { $baseArgs }
            }
            elseif ($tgt.Tool -eq 'rawtherapee-cli') {
                @('-o', $outputPath, "-j$($tgt.RawJpegQuality)", '-c', $src)
            }
            elseif ($tgt.Tool -eq 'cjxl') {
                @($src, $outputPath, '--quality', '90', '--effort', '7')
            }
            else {
                @('-hide_banner', '-loglevel', 'error', '-i', $src, '-map_metadata', '0', '-y', $outputPath)
            }

            $rowId = if ($ir.Row.id) { $ir.Row.id } else { $src }
            $rowById[$rowId] = $ir.Row

            [void]$workItems.Add([PSCustomObject]@{
                    RowId             = $rowId
                    Source            = $src
                    OutputPath        = $outputPath
                    OriginalSizeBytes = $originalSizeBytes
                    Tool              = $tgt.Tool
                    ToolArgs          = $toolArgs
                    IsDisplayP3       = $isDisplayP3
                    FormatGroup       = $tgt.FormatGroup
                    IsFormatChange    = $tgt.IsFormatChange
                    OutputExtension   = $tgt.OutputExtension
                    OriginalEncoding  = $tgt.OriginalEncoding
                    NewEncoding       = $tgt.NewEncoding
                })
        }

        # ---- Phase 2: Parallel conversion ----
        $__commonPath      = Join-Path $PSScriptRoot '..\helpers\core\CommonFunctions.ps1'
        $__magickPath      = Join-Path $PSScriptRoot '..\helpers\system\ImageMagickWrapper.ps1'
        $__rawTherapeePath = Join-Path $PSScriptRoot '..\helpers\system\RawTherapeeWrapper.ps1'
        $__cjxlPath        = Join-Path $PSScriptRoot '..\helpers\system\CjxlWrapper.ps1'
        $__ffmpegPath      = Join-Path $PSScriptRoot '..\helpers\system\FfmpegWrapper.ps1'
        $convResults = if ($ThrottleLimit -gt 1 -and $workItems.Count -gt 1) {
            Write-Verbose "Converting $($workItems.Count) still image(s) in parallel (ThrottleLimit=$ThrottleLimit)"
            $workItems.ToArray() | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                . $using:__commonPath
                . $using:__magickPath
                . $using:__rawTherapeePath
                . $using:__cjxlPath
                . $using:__ffmpegPath
                $item = $_
                $invokeRes = if ($item.Tool -eq 'magick') {
                    Invoke-ImageMagick -Args $item.ToolArgs
                }
                elseif ($item.Tool -eq 'rawtherapee-cli') {
                    Invoke-RawTherapee -Args $item.ToolArgs
                }
                elseif ($item.Tool -eq 'cjxl') {
                    Invoke-Cjxl -Args $item.ToolArgs
                }
                else {
                    Invoke-FFmpeg -Args $item.ToolArgs
                }
                [PSCustomObject]@{
                    RowId             = $item.RowId
                    Source            = $item.Source
                    OutputPath        = $item.OutputPath
                    OriginalSizeBytes = $item.OriginalSizeBytes
                    IsFormatChange    = $item.IsFormatChange
                    IsDisplayP3       = $item.IsDisplayP3
                    FormatGroup       = $item.FormatGroup
                    OutputExtension   = $item.OutputExtension
                    Tool              = $item.Tool
                    OriginalEncoding  = $item.OriginalEncoding
                    NewEncoding       = $item.NewEncoding
                    ExitCode          = $invokeRes.ExitCode
                    ToolOutput        = $invokeRes.Output
                }
            }
        }
        else {
            $workItems.ToArray() | ForEach-Object {
                $item = $_
                Write-Verbose "Converting: $($item.Source) -> $($item.OutputPath)"
                $invokeRes = if ($item.Tool -eq 'magick') {
                    Invoke-ImageMagick -Args $item.ToolArgs
                }
                elseif ($item.Tool -eq 'rawtherapee-cli') {
                    Invoke-RawTherapee -Args $item.ToolArgs
                }
                elseif ($item.Tool -eq 'cjxl') {
                    Invoke-Cjxl -Args $item.ToolArgs
                }
                else {
                    Invoke-FFmpeg -Args $item.ToolArgs
                }
                [PSCustomObject]@{
                    RowId             = $item.RowId
                    Source            = $item.Source
                    OutputPath        = $item.OutputPath
                    OriginalSizeBytes = $item.OriginalSizeBytes
                    IsFormatChange    = $item.IsFormatChange
                    IsDisplayP3       = $item.IsDisplayP3
                    FormatGroup       = $item.FormatGroup
                    OutputExtension   = $item.OutputExtension
                    Tool              = $item.Tool
                    OriginalEncoding  = $item.OriginalEncoding
                    NewEncoding       = $item.NewEncoding
                    ExitCode          = $invokeRes.ExitCode
                    ToolOutput        = $invokeRes.Output
                }
            }
        }

        # ---- Phase 3: Post-process results (sequential) ----
        if (-not (Get-Command -Name Write-ProgressBatch -ErrorAction SilentlyContinue)) {
            $batchHelper = Join-Path -Path $PSScriptRoot -ChildPath '..\helpers\core\BatchJson.ps1'
            if (Test-Path -LiteralPath $batchHelper) { . $batchHelper }
        }

        # ---- Phase 3a: Batch exiftool metadata copy (one process for all successes) ----
        # Build a single argfile with -execute-separated blocks instead of one process per file.
        if ($exiftoolAvailable) {
            $metaArgLines = [System.Collections.Generic.List[string]]::new()
            foreach ($cr in $convResults) {
                if ([int]$cr.ExitCode -ne 0 -or -not [System.IO.File]::Exists($cr.OutputPath)) { continue }
                $metaArgLines.Add('-tagsFromFile')
                $metaArgLines.Add($cr.Source)
                $metaArgLines.Add('-all:all')
                if ($cr.Tool -eq 'magick') {
                    $metaArgLines.Add("-XMP-photoshop:ICCProfile=$($script:CP_SrgbProfileName)")
                }
                $metaArgLines.Add('-overwrite_original')
                $metaArgLines.Add($cr.OutputPath)
                $metaArgLines.Add('-execute')
            }
            if ($metaArgLines.Count -gt 0) {
                $metaArgFile = Join-Path $env:TEMP ("mp_stillmeta_${PID}.txt")
                try {
                    [System.IO.File]::WriteAllLines($metaArgFile, $metaArgLines, [System.Text.UTF8Encoding]::new($false))
                    Invoke-ExifTool '-@' $metaArgFile 2>&1 | Out-Null
                }
                finally {
                    if (Test-Path -LiteralPath $metaArgFile) { Remove-Item -LiteralPath $metaArgFile -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        # ---- Phase 3b: Commit files and update batch records ----
        $i = 0
        foreach ($cr in $convResults) {
            $i++
            $row = $rowById[$cr.RowId]
            $toolOutputExists = [System.IO.File]::Exists($cr.OutputPath)

            if ([int]$cr.ExitCode -ne 0 -or -not $toolOutputExists) {
                $failed++
                $reason = if ($cr.Tool -eq 'magick') {
                    Get-MagickFailureReason -Output $cr.ToolOutput
                }
                elseif ($cr.Tool -eq 'rawtherapee-cli') {
                    Get-RawTherapeeFailureReason -Output $cr.ToolOutput
                }
                elseif ($cr.Tool -eq 'cjxl') {
                    ($cr.ToolOutput | Where-Object { $_ -ne '' } | Select-Object -Last 1)?.Trim() ?? 'unknown cjxl error'
                }
                else {
                    Get-FFmpegFailureReason -Output $cr.ToolOutput
                }
                [void]$details.Add([PSCustomObject]@{
                        Source            = $cr.Source
                        Action            = 'Failed'
                        OutputPath        = $cr.OutputPath
                        Tool              = $cr.Tool
                        FormatGroup       = $cr.FormatGroup
                        OriginalSizeBytes = $cr.OriginalSizeBytes
                        NewSizeBytes      = 0L
                        BytesSaved        = 0L
                        Reason            = $reason
                    })
                [void]$failures.Add([PSCustomObject]@{ Source = $cr.Source; Reason = $reason })
                if ($row) {
                    $row | Add-Member -NotePropertyName 'corrupt' -NotePropertyValue $true -Force
                    $row | Add-Member -NotePropertyName 'corruptReason' -NotePropertyValue "still image conversion failed: $reason" -Force
                    $batchModified = $true
                }
                # Clean up any partial output
                if ($toolOutputExists) {
                    try { Remove-Item -LiteralPath $cr.OutputPath -Force -ErrorAction SilentlyContinue } catch { Write-Verbose "Could not remove partial output '$($cr.OutputPath)': $($_.Exception.Message)" }
                }
                Write-ProgressBatch -Current $i -Total $total -Message 'Converting still images' -BatchSize 50
                continue
            }

            $newSizeBytes = try { [System.IO.FileInfo]::new($cr.OutputPath).Length } catch { $cr.OriginalSizeBytes }
            $fileByteSaved = $cr.OriginalSizeBytes - $newSizeBytes

            # Commit the conversion
            $finalPath = $cr.Source  # default: in-place (same-extension re-encode)
            if ($cr.IsFormatChange) {
                # Extension changed: final destination = outputPath; handle collision with pre-existing files
                # only (skip $cr.OutputPath itself — the tool just created it).
                $finalPath = $cr.OutputPath
                $fnNoExt = [System.IO.Path]::GetFileNameWithoutExtension($finalPath)
                $fnExt = [System.IO.Path]::GetExtension($finalPath)
                $fnDir = Split-Path -Path $finalPath -Parent
                # Check for a *different* pre-existing file with the same name by looking for collision suffixes
                $collisionPath = Join-Path $fnDir ($fnNoExt + $fnExt)
                $counter = 1
                while ((Test-Path -LiteralPath $collisionPath) -and $collisionPath -ne $cr.OutputPath -and $collisionPath -ne $cr.Source) {
                    $collisionPath = Join-Path $fnDir ($fnNoExt + " ($counter)" + $fnExt)
                    $counter++
                }
                # Only rename if there was a genuine collision (collisionPath diverged from OutputPath)
                if ($collisionPath -ne $cr.OutputPath) {
                    $finalPath = $collisionPath
                }
                if ($finalPath -ne $cr.OutputPath) {
                    try { Rename-Item -LiteralPath $cr.OutputPath -NewName ([System.IO.Path]::GetFileName($finalPath)) -ErrorAction Stop } catch {
                        $failed++
                        try { Remove-Item -LiteralPath $cr.OutputPath -Force -ErrorAction SilentlyContinue } catch { Write-Verbose "Could not remove output after rename failure '$($cr.OutputPath)': $($_.Exception.Message)" }
                        $renameFailReason = "rename failed: $($_.Exception.Message)"
                        [void]$details.Add([PSCustomObject]@{
                                Source            = $cr.Source
                                Action            = 'Failed'
                                OutputPath        = $cr.OutputPath
                                Tool              = $cr.Tool
                                FormatGroup       = $cr.FormatGroup
                                OriginalSizeBytes = $cr.OriginalSizeBytes
                                NewSizeBytes      = 0L
                                BytesSaved        = 0L
                                Reason            = $renameFailReason
                            })
                        [void]$failures.Add([PSCustomObject]@{ Source = $cr.Source; Reason = $renameFailReason })
                        Write-ProgressBatch -Current $i -Total $total -Message 'Converting still images' -BatchSize 50
                        continue
                    }
                }
            }
            else {
                # Same-extension: replace original with tmp (tmp is already in the same dir)
                try {
                    Remove-Item -LiteralPath $cr.Source -Force -ErrorAction Stop
                    Rename-Item -LiteralPath $cr.OutputPath -NewName ([System.IO.Path]::GetFileName($cr.Source)) -ErrorAction Stop
                }
                catch {
                    $failed++
                    try { Remove-Item -LiteralPath $cr.OutputPath -Force -ErrorAction SilentlyContinue } catch { Write-Verbose "Could not remove output after commit failure '$($cr.OutputPath)': $($_.Exception.Message)" }
                    $commitFailReason = "commit failed: $($_.Exception.Message)"
                    [void]$details.Add([PSCustomObject]@{
                            Source            = $cr.Source
                            Action            = 'Failed'
                            OutputPath        = $cr.Source
                            Tool              = $cr.Tool
                            FormatGroup       = $cr.FormatGroup
                            OriginalSizeBytes = $cr.OriginalSizeBytes
                            NewSizeBytes      = 0L
                            BytesSaved        = 0L
                            Reason            = $commitFailReason
                        })
                    [void]$failures.Add([PSCustomObject]@{ Source = $cr.Source; Reason = $commitFailReason })
                    Write-ProgressBatch -Current $i -Total $total -Message 'Converting still images' -BatchSize 50
                    continue
                }
            }

            # Remove original for format-change conversions when -DeleteOriginal is set
            if ($cr.IsFormatChange -and $DeleteOriginal -and (Test-Path -LiteralPath $cr.Source)) {
                try { Remove-Item -LiteralPath $cr.Source -Force -ErrorAction Stop }
                catch { [void]$details.Add([PSCustomObject]@{ Source = $cr.Source; Action = 'DeleteFailed'; Reason = $_.Exception.Message }) }
            }

            # Redirect committed file to DestDir, preserving folder structure relative to -Path.
            if ($DestDir) {
                $relSrc = Get-RelativePath -BasePath $Path -TargetPath $cr.Source
                if ($cr.IsFormatChange) {
                    $relDest = [System.IO.Path]::ChangeExtension($relSrc, '.' + $cr.OutputExtension)
                }
                else {
                    $relDest = $relSrc
                }
                $destTarget = Join-Path $DestDir $relDest
                $destParent = Split-Path $destTarget -Parent
                if (-not (Test-Path -LiteralPath $destParent)) { New-Item -Path $destParent -ItemType Directory -Force | Out-Null }
                if ($destTarget -ne $finalPath) {
                    try {
                        Move-Item -LiteralPath $finalPath -Destination $destTarget -Force -ErrorAction Stop
                        $finalPath = $destTarget
                    }
                    catch {
                        $failed++
                        [void]$failures.Add([PSCustomObject]@{ Source = $cr.Source; Reason = "DestDir move failed: $($_.Exception.Message)" })
                        [void]$details.Add([PSCustomObject]@{
                                Source = $cr.Source; Action = 'Failed'; OutputPath = $finalPath
                                Tool = $cr.Tool; FormatGroup = $cr.FormatGroup
                                OriginalSizeBytes = $cr.OriginalSizeBytes; NewSizeBytes = 0L; BytesSaved = 0L
                                Reason = "DestDir move failed: $($_.Exception.Message)"
                            })
                        Write-ProgressBatch -Current $i -Total $total -Message 'Converting still images' -BatchSize 50
                        continue
                    }
                }
            }

            $converted++
            $totalBytesSaved += $fileByteSaved

            [void]$details.Add([PSCustomObject]@{
                    Source            = $cr.Source
                    Action            = 'Converted'
                    OutputPath        = $finalPath
                    Tool              = $cr.Tool
                    FormatGroup       = $cr.FormatGroup
                    OriginalSizeBytes = $cr.OriginalSizeBytes
                    NewSizeBytes      = $newSizeBytes
                    BytesSaved        = $fileByteSaved
                    OriginalEncoding  = $cr.OriginalEncoding
                    NewEncoding       = $cr.NewEncoding
                    Reason            = $null
                })

            if ($row) {
                if ($cr.IsFormatChange) {
                    $row | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue ([System.IO.Path]::GetFileName($finalPath)) -Force
                    $row | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $finalPath -Force
                }
                $newSizeKb = [Math]::Max(1, [Math]::Ceiling($newSizeBytes / 1024))
                $row | Add-Member -NotePropertyName 'fileSizeInKb' -NotePropertyValue $newSizeKb -Force
                $row | Add-Member -NotePropertyName 'originalEncoding' -NotePropertyValue $cr.OriginalEncoding -Force
                $row | Add-Member -NotePropertyName 'newEncoding' -NotePropertyValue $cr.NewEncoding -Force
                $existingSteps = if ($row.PSObject.Properties['steps'] -and $row.steps) { @($row.steps -split ',' | Where-Object { $_ }) } else { @() }
                if ($existingSteps -notcontains 'converted-image') {
                    $row | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($existingSteps + 'converted-image') -join ',') -Force
                }
                $batchModified = $true
            }

            Write-ProgressBatch -Current $i -Total $total -Message 'Converting still images' -BatchSize 50
        }

        Write-Progress -Activity 'Converting still images' -Completed

        if ($batchModified -and $effectiveBatchPath) {
            Wait-PendingBatchWrite -Path $effectiveBatchPath
            try { [void](Write-BatchJson -BatchObject $batch -Path $effectiveBatchPath) } catch { Write-Verbose "Failed to update batch JSON: $($_.Exception.Message)" }
        }

        $spaceSavedStr = if ($totalBytesSaved -ge 0) { Format-FileSize -Bytes $totalBytesSaved }
        else { "-$(Format-FileSize -Bytes ([Math]::Abs($totalBytesSaved)))" }

        # Copy remaining source files (batch JSON, non-convertible files, failed originals, Duplicates folder, etc.)
        # that were not already routed to DestDir by the conversion step.
        if ($DestDir) {
            foreach ($file in (Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)) {
                $rel = Get-RelativePath -BasePath $Path -TargetPath $file.FullName
                $destTarget = Join-Path $DestDir $rel
                if (Test-Path -LiteralPath $destTarget) { continue }
                $destParent = Split-Path $destTarget -Parent
                if (-not (Test-Path -LiteralPath $destParent)) { New-Item -Path $destParent -ItemType Directory -Force | Out-Null }
                try {
                    # Keep the active batch JSON at its original path so downstream
                    # Write-Back / cleanup steps can still read it.
                    $isBatchJson = $effectiveBatchPath -and ($file.FullName -ieq $effectiveBatchPath)
                    if ($DeleteOriginal -and -not $isBatchJson) {
                        Move-Item -LiteralPath $file.FullName -Destination $destTarget -Force
                    }
                    else {
                        Copy-Item -LiteralPath $file.FullName -Destination $destTarget -Force
                    }
                }
                catch {
                    Write-ProcessingLog -Level 'Warning' -EventType 'CopyFailed' -Function 'Convert-StillMedia' -Message "DestDir copy failed for '$($file.FullName)': $($_.Exception.Message)"
                }
            }
        }

        # Per-type summary table — build as a bordered table string for ConversionSummaryTable event
        $typeGroups = $details | Where-Object { $_.FormatGroup } | Group-Object FormatGroup
        if ($typeGroups) {
            $tableRows = @(foreach ($g in ($typeGroups | Sort-Object Name)) {
                $conv  = @($g.Group | Where-Object { $_.Action -eq 'Converted' }).Count
                $fail  = @($g.Group | Where-Object { $_.Action -eq 'Failed' }).Count
                $meta  = @($g.Group | Where-Object { $_.Action -eq 'MetadataOnly' }).Count
                $saved = ($g.Group | Measure-Object -Property BytesSaved -Sum).Sum
                $savedStr = if ($saved -gt 0) { Format-FileSize -Bytes $saved } elseif ($saved -lt 0) { "-$(Format-FileSize -Bytes ([Math]::Abs($saved)))" } else { '0 B' }
                [string[]]@($g.Name, [string]$conv, [string]$fail, [string]$meta, $savedStr)
            })
            $totalSavedStr = if ($totalBytesSaved -gt 0) { Format-FileSize -Bytes $totalBytesSaved } elseif ($totalBytesSaved -lt 0) { "-$(Format-FileSize -Bytes ([Math]::Abs($totalBytesSaved)))" } else { '0 B' }
            $tableFooter = @([string[]]@('TOTAL', [string]$converted, [string]$failed, [string]$metadataOnly, $totalSavedStr))

            $allVals = @($tableRows + $tableFooter)
            $wT = ([string[]]($allVals | ForEach-Object { $_[0] }) + @('Type')      | Measure-Object Length -Maximum).Maximum
            $wC = ([string[]]($allVals | ForEach-Object { $_[1] }) + @('Count')     | Measure-Object Length -Maximum).Maximum
            $wF = ([string[]]($allVals | ForEach-Object { $_[2] }) + @('Failed')    | Measure-Object Length -Maximum).Maximum
            $wM = ([string[]]($allVals | ForEach-Object { $_[3] }) + @('MetaOnly')  | Measure-Object Length -Maximum).Maximum
            $wS = ([string[]]($allVals | ForEach-Object { $_[4] }) + @('BytesSaved')| Measure-Object Length -Maximum).Maximum

            $sep = '+' + ('-' * ($wT+2)) + '+' + ('-' * ($wC+2)) + '+' + ('-' * ($wF+2)) + '+' + ('-' * ($wM+2)) + '+' + ('-' * ($wS+2)) + '+'
            $fmtRow = { param($r) '| {0} | {1} | {2} | {3} | {4} |' -f $r[0].PadRight($wT), $r[1].PadLeft($wC), $r[2].PadLeft($wF), $r[3].PadLeft($wM), $r[4].PadLeft($wS) }
            $hdr = & $fmtRow @('Type','Count','Failed','MetaOnly','BytesSaved')
            $lines = [System.Collections.ArrayList]::new()
            [void]$lines.Add($sep); [void]$lines.Add($hdr); [void]$lines.Add($sep)
            foreach ($r in $tableRows) { [void]$lines.Add((& $fmtRow $r)) }
            [void]$lines.Add($sep)
            foreach ($r in $tableFooter) { [void]$lines.Add((& $fmtRow $r)) }
            [void]$lines.Add($sep)
            Write-ProcessingLog -Level 'Info' -EventType 'ConversionSummaryTable' -Function 'Convert-StillMedia' -Message ($lines -join "`n")
        }

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Convert-StillMedia' -Outcome 'success' `
            -Message "Still image conversion complete. converted=$converted; skipped=$skipped; metadataOnly=$metadataOnly; failed=$failed; bytesSaved=$totalBytesSaved"

        return [PSCustomObject]@{
            Converted     = $converted
            Skipped       = $skipped
            MetadataOnly  = $metadataOnly
            Failed        = $failed
            Errors        = $failed
            BytesSaved    = $totalBytesSaved
            SpaceSaved    = $spaceSavedStr
            Details       = $details.ToArray()
            Failures      = $failures.ToArray()
            BatchJsonPath = if ($effectiveBatchPath -and (Test-Path -LiteralPath $effectiveBatchPath)) { (Resolve-Path -LiteralPath $effectiveBatchPath).Path } else { $effectiveBatchPath }
        }
    }
    finally {
        if ($effectiveBatchPath) { Wait-PendingBatchWrite -Path $effectiveBatchPath }
    }
}

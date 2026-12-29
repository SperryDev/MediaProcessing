<#
.SYNOPSIS
    Embeds a scaled thumbnail image into media files for fast preview rendering.
.DESCRIPTION
    Generates and embeds JPEG thumbnails (500x500 by default, fits-within preserving aspect
    ratio) into JPEG and WebP images via libvips (vipsthumbnail) -> exiftool ThumbnailImage
    (falls back to ImageMagick when libvips is unavailable), and poster-frame cover art into
    MP4 videos via FFmpeg frame extraction -> exiftool CoverArt. Intended consumers:
    Windows Explorer/Photos fast preview, PhotoPrism initial indexing/color-detection pass.

    Slots into the media pipeline after all conversion and rename steps so that the embedded
    thumbnail reflects the final output image (not a format that was subsequently converted).

    All thumbnail generation and embedding is batched: libvips generates thumbnails in
    directory-grouped batches (one vipsthumbnail call per source directory), FFmpeg generates
    video poster frames per-file, then a single exiftool argfile run embeds all results.
    Temp files are removed in a finally block.
.PARAMETER Path
    Folder to scan when BatchJsonPath is not provided.
.PARAMETER BatchJsonPath
    Pre-generated MediaProcessing JSON batch to read file list from.
.PARAMETER MaxSize
    Maximum width and height of the embedded thumbnail (fits-within, aspect preserved).
    Default: 500. PhotoPrism's Cards View uses tile_500 (500x500) for grid rendering.
.PARAMETER JpegQuality
    JPEG quality for the generated thumbnail. Default: 80.
.PARAMETER Force
    Re-embed thumbnails in files already stamped with the 'thumbnailed' step token.
.PARAMETER ThrottleLimit
    Maximum number of concurrent thumbnail generation tasks. Used to parallelize
    directory-batched libvips image generation.
.OUTPUTS
    PSCustomObject { Total, EmbeddedImages, EmbeddedVideos, Skipped, Failed, Details, BatchJsonPath }
#>

function Resolve-AddEmbeddedThumbnailBatch {
    param(
        [Parameter(Mandatory = $true)][string]$BasePath,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    $resolvedBatchPath = $null
    $batch = $null
    if ($BatchJsonPath -and -not [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        Wait-PendingBatchWrite -Path $BatchJsonPath
        if (-not (Test-Path -LiteralPath $BatchJsonPath)) {
            throw "Batch JSON path '$BatchJsonPath' not found."
        }

        $resolvedBatchPath = $BatchJsonPath
        $batch = Read-BatchJson -Path $resolvedBatchPath
    }
    else {
        $existing = Find-BatchJson -Path $BasePath
        $resolvedBatchPath = if ($existing) { $existing } else { Get-FileListBatch -Path $BasePath }
        $batch = if ($resolvedBatchPath -and -not [string]::IsNullOrWhiteSpace($resolvedBatchPath)) {
            Read-BatchJson -Path $resolvedBatchPath
        }
        else {
            [PSCustomObject]@{ folders = @() }
        }
    }

    return [PSCustomObject]@{
        Batch = $batch
        ResolvedBatchPath = $resolvedBatchPath
    }
}

function Get-AddEmbeddedThumbnailWork {
    param(
        [Parameter(Mandatory = $true)][psobject]$Batch,
        [Parameter(Mandatory = $false)][switch]$Force,
        [Parameter(Mandatory = $false)][bool]$CanProcessImages,
        [Parameter(Mandatory = $false)][bool]$CanProcessVideos,
        [Parameter(Mandatory = $true)][string[]]$ThumbableImgExts,
        [Parameter(Mandatory = $true)][string[]]$ThumbableVidExts,
        [Parameter(Mandatory = $true)][bool]$VipsAvailable,
        [Parameter(Mandatory = $true)][bool]$MagickAvailable
    )

    $imageWork = [System.Collections.ArrayList]::new()
    $imageMagickOnly = [System.Collections.ArrayList]::new()
    $videoWork = [System.Collections.ArrayList]::new()
    $rawWork = [System.Collections.ArrayList]::new()
    $invalidWork = [System.Collections.ArrayList]::new()

    foreach ($folder in $Batch.folders) {
        if (-not $folder) { continue }
        foreach ($rec in $folder.files) {
            if (-not $rec) { continue }

            $existingSteps = if ($rec.PSObject.Properties.Name -contains 'steps' -and $rec.steps) {
                @($rec.steps -split ',' | Where-Object { $_ })
            }
            else { @() }
            if ((-not $Force) -and ($existingSteps -contains 'thumbnailed')) { continue }

            $currentName = if ($rec.updatedFileName) { $rec.updatedFileName } else { $rec.originalFileName }
            $currentPath = $null
            if ($rec.sourcePath) {
                $candidate = Join-Path $rec.sourcePath $currentName
                if (Test-Path -LiteralPath $candidate) { $currentPath = $candidate }
            }
            if (-not $currentPath -and $rec.resolvedPath -and (Test-Path -LiteralPath $rec.resolvedPath)) {
                $currentPath = $rec.resolvedPath
            }
            if (-not $currentPath) { continue }

            $extLower = [System.IO.Path]::GetExtension($currentPath).ToLowerInvariant()

            if ($CanProcessImages -and ($extLower -in $ThumbableImgExts)) {
                $fileInfo = Get-Item -LiteralPath $currentPath -ErrorAction SilentlyContinue
                if (-not $fileInfo -or ((($extLower -in @('.jpg', '.jpeg') -and $fileInfo.Length -le 0)) -or (($extLower -in @('.png', '.dng') -and $fileInfo.Length -le 0)))) {
                    [void]$invalidWork.Add([PSCustomObject]@{ Path = $currentPath; Rec = $rec; Type = 'image' })
                    continue
                }
                if ($extLower -eq '.heic' -and $VipsAvailable -and $MagickAvailable) {
                    [void]$imageMagickOnly.Add([PSCustomObject]@{ Path = $currentPath; Rec = $rec })
                }
                else {
                    [void]$imageWork.Add([PSCustomObject]@{ Path = $currentPath; Rec = $rec })
                }
            }
            elseif ($CanProcessVideos -and ($extLower -in $ThumbableVidExts)) {
                $fileInfo = Get-Item -LiteralPath $currentPath -ErrorAction SilentlyContinue
                if (-not $fileInfo) {
                    [void]$invalidWork.Add([PSCustomObject]@{ Path = $currentPath; Rec = $rec; Type = 'video' })
                    continue
                }

                $duration = $null
                if ($rec.originalMeta -and $rec.originalMeta.Duration) {
                    try {
                        $ts = [TimeSpan]::Parse($rec.originalMeta.Duration)
                        $duration = $ts.TotalSeconds
                    }
                    catch { $duration = $null }
                }
                elseif ($rec.PSObject.Properties.Name -contains 'duration' -and $null -ne $rec.duration) {
                    try { $duration = [double]$rec.duration } catch { $duration = $null }
                }
                [void]$videoWork.Add([PSCustomObject]@{ Path = $currentPath; Rec = $rec; Duration = $duration })
            }
            elseif ((Get-RawImageExtensionPattern).IsMatch($extLower)) {
                $fileInfo = Get-Item -LiteralPath $currentPath -ErrorAction SilentlyContinue
                if (-not $fileInfo) {
                    [void]$invalidWork.Add([PSCustomObject]@{ Path = $currentPath; Rec = $rec; Type = 'raw' })
                    continue
                }
                [void]$rawWork.Add([PSCustomObject]@{ Path = $currentPath; Rec = $rec })
            }
        }
    }

    return [PSCustomObject]@{
        ImageWork = $imageWork
        ImageMagickOnly = $imageMagickOnly
        VideoWork = $videoWork
        RawWork = $rawWork
        InvalidWork = $invalidWork
        TotalWork = $imageWork.Count + $imageMagickOnly.Count + $videoWork.Count + $rawWork.Count + $invalidWork.Count
    }
}

function Write-AddEmbeddedThumbnailInvalidWork {
    param(
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$InvalidWork = [System.Collections.ArrayList]::new(),
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$Details = [System.Collections.ArrayList]::new()
    )

    foreach ($item in $InvalidWork) {
        $reason = 'Zero-byte or unreadable file'
        [void]$Details.Add([PSCustomObject]@{
            File = $item.Path
            Type = $item.Type
            Outcome = 'skipped-invalid'
            Reason = $reason
        })
        Write-ProcessingLog -Level 'Warning' -EventType 'FileAction' -Function 'Add-EmbeddedThumbnail' `
            -FileName ([System.IO.Path]::GetFileName($item.Path)) `
            -Action 'GenerateThumbnail' -Outcome 'skipped' -Reason $reason `
            -Message "Skipping invalid thumbnail source '$([System.IO.Path]::GetFileName($item.Path))'."
    }
}

function Stamp-AddEmbeddedThumbnailStep {
    param(
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$Pairs = [System.Collections.ArrayList]::new(),
        [Parameter(Mandatory = $true)][int]$StampCount
    )

    $stamped = 0
    foreach ($pair in $Pairs) {
        if ($stamped -ge $StampCount) { break }

        $steps = if ($pair.Rec.PSObject.Properties.Name -contains 'steps' -and $pair.Rec.steps) {
            @($pair.Rec.steps -split ',' | Where-Object { $_ })
        }
        else { @() }

        if ($steps -notcontains 'thumbnailed') {
            $pair.Rec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($steps + 'thumbnailed') -join ',') -Force
        }

        $stamped++
    }

    return $stamped
}

function Embed-AddEmbeddedThumbnailPairs {
    param(
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$ImagePairs = [System.Collections.ArrayList]::new(),
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$VideoPairs = [System.Collections.ArrayList]::new(),
        [Parameter(Mandatory = $true)][string]$TempDir,
        [Parameter(Mandatory = $true)][psobject]$Batch,
        [Parameter(Mandatory = $true)][string]$ResolvedBatchPath,
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$TempFiles = [System.Collections.ArrayList]::new(),
        [Parameter(Mandatory = $true)][ref]$EmbeddedImages,
        [Parameter(Mandatory = $true)][ref]$EmbeddedVideos,
        [Parameter(Mandatory = $true)][ref]$Failed,
        [Parameter(Mandatory = $true)][scriptblock]$ReportError
    )
    if ($ImagePairs -isnot [System.Collections.ArrayList]) { $ImagePairs = [System.Collections.ArrayList]$ImagePairs }
    if ($VideoPairs -isnot [System.Collections.ArrayList]) { $VideoPairs = [System.Collections.ArrayList]$VideoPairs }
    if ($TempFiles -isnot [System.Collections.ArrayList]) { $TempFiles = [System.Collections.ArrayList]$TempFiles }

    $allPairs = $ImagePairs.Count + $VideoPairs.Count
    if ($allPairs -eq 0) { return }

    $argFile = Join-Path $TempDir "mp_thumb_args_${PID}.txt"
    [void]$TempFiles.Add($argFile)
    $argLines = [System.Collections.ArrayList]::new()

    foreach ($pair in $ImagePairs) {
        $argLines.Add("-ThumbnailImage<=$($pair.TempPath)")
        $argLines.Add('-overwrite_original')
        $argLines.Add($pair.SourcePath)
        $argLines.Add('-execute')
    }
    foreach ($pair in $VideoPairs) {
        $argLines.Add("-CoverArt<=$($pair.TempPath)")
        $argLines.Add('-overwrite_original')
        $argLines.Add($pair.SourcePath)
        $argLines.Add('-execute')
    }

    [System.IO.File]::WriteAllLines($argFile, $argLines, [System.Text.Encoding]::UTF8)

    $exifOut = Invoke-ExifTool '-@' $argFile 2>&1
    $exitCode = $LASTEXITCODE
    $exitIsSuccess = ($null -eq $exitCode) -or ($exitCode -eq 0)

    $successCount = 0
    foreach ($line in $exifOut) {
        if ($line -match '(\d+)\s+image files? updated') {
            $successCount += [int]$Matches[1]
        }
    }

    if ($exitIsSuccess -or $successCount -gt 0) {
        $stampCount = if ($exitIsSuccess) { $allPairs } else { $successCount }
        $stampImages = [math]::Min($ImagePairs.Count, $stampCount)
        $stampVideos = [math]::Min($VideoPairs.Count, [math]::Max(0, $stampCount - $ImagePairs.Count))

        $EmbeddedImages.Value = Stamp-AddEmbeddedThumbnailStep -Pairs $ImagePairs -StampCount $stampImages
        $EmbeddedVideos.Value = Stamp-AddEmbeddedThumbnailStep -Pairs $VideoPairs -StampCount $stampVideos

        $embedFailed = if ($exitIsSuccess) { 0 } else { $allPairs - $successCount }
        if ($embedFailed -gt 0) {
            $Failed.Value += $embedFailed
            $errorLines = @($exifOut | Where-Object { $_ -match '(?i)error' })
            $sourcePath = if ($ImagePairs.Count -gt 0) { $ImagePairs[0].SourcePath } elseif ($VideoPairs.Count -gt 0) { $VideoPairs[0].SourcePath } else { '(batch)' }
            foreach ($errLine in $errorLines) {
                & $ReportError -SourcePath $sourcePath -Action 'EmbedThumbnail' -Reason $errLine.Trim() `
                    -Message "exiftool embed partial failure: $($errLine.Trim())"
            }
        }
    }
    else {
        $Failed.Value += $allPairs
        $reason = ($exifOut -join ' ').Trim()
        $sourcePath = if ($ImagePairs.Count -gt 0) { $ImagePairs[0].SourcePath } elseif ($VideoPairs.Count -gt 0) { $VideoPairs[0].SourcePath } else { '(batch)' }
        & $ReportError -SourcePath $sourcePath -Action 'EmbedThumbnail' -Reason "exit $exitCode" `
            -Message "exiftool embed run failed (exit $exitCode). Output: $reason"
    }

    Write-BatchJson -BatchObject $Batch -Path $ResolvedBatchPath | Out-Null
}

function Add-EmbeddedThumbnail {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][int]$MaxSize = 500,
        [Parameter(Mandatory = $false)][int]$JpegQuality = 80,
        [Parameter(Mandatory = $false)][switch]$Force,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 4,
        # Pre-detected GPU settings from Initialize-DestDir. When hwaccelDecode is set,
        # enables hardware-accelerated decode for video poster-frame extraction.
        [Parameter(Mandatory = $false)][object]$GpuSettings,
        [Parameter(Mandatory = $false)][object]$ErrorReportHandle = $null,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    $vipsAvailable = Test-LibVipsAvailable
    $magickAvailable = Test-ImageMagickAvailable
    $canProcessImages = $vipsAvailable -or $magickAvailable
    $canProcessVideos = Test-FFmpegAvailable
    $rtAvailable = Test-RawTherapeeAvailable
    $rtThreadCount = if ($GpuSettings -and $GpuSettings.rawTherapeeThreads) { $GpuSettings.rawTherapeeThreads } else { 0 }
    $exifAvailable = Test-ExifToolAvailable

    if (-not $exifAvailable) {
        throw 'ExifTool is not available. Install it via Install-MediaProcessing before calling Add-EmbeddedThumbnail.'
    }
    if (-not $canProcessImages) {
        Write-Warning 'Neither libvips nor ImageMagick is available. Image thumbnail embedding will be skipped.'
    }
    elseif (-not $vipsAvailable) {
        Write-Warning 'libvips (vipsthumbnail) not found; using ImageMagick for image thumbnails (slower at scale).'
    }
    if (-not $canProcessVideos) {
        Write-Warning 'FFmpeg not available. Video poster-frame embedding will be skipped.'
    }
    if (-not $canProcessImages -and -not $canProcessVideos) {
        throw 'Neither libvips/ImageMagick nor FFmpeg is available. Add-EmbeddedThumbnail requires at least one thumbnail engine to be installed.'
    }

    # ─── Resolve base path ─────────────────────────────────────────────────────
    $resolvedBase = Resolve-Path -LiteralPath $Path -ErrorAction SilentlyContinue
    $basePath = if ($resolvedBase) { $resolvedBase.Path } else { $Path }

    # ─── Batch load (mirrors Convert-StillMedia pattern) ──────────────────────
    if ($Batch -is [ref] -and $null -ne $Batch.Value) {
        $batch = $Batch.Value
        $resolvedBatchPath = $BatchJsonPath
    } else {
        $batchLoad = Resolve-AddEmbeddedThumbnailBatch -BasePath $basePath -BatchJsonPath $BatchJsonPath
        $batch = $batchLoad.Batch
        $resolvedBatchPath = $batchLoad.ResolvedBatchPath
    }

    # ─── Target extensions ────────────────────────────────────────────────────
    # JPEG + WebP + HEIC: embed EXIF ThumbnailImage (IFD1 for JPEG; EXIF segment for WebP Extended;
    # HEIC uses EXIF IFD1 like JPEG).
    # MP4: embed QuickTime CoverArt (poster frame).
    # PNG/DNG/BMP: excluded — PNG EXIF thumbnails are not reliably read by Explorer or PhotoPrism.
    $thumbableImgExts = @('.jpg', '.jpeg', '.webp', '.heic')
    $thumbableVidExts = @('.mp4')

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Add-EmbeddedThumbnail' `
        -Message "Starting thumbnail embedding (MaxSize=${MaxSize})."

    # ─── Collect processable records ──────────────────────────────────────────
    $details = [System.Collections.ArrayList]::new()
    $workset = Get-AddEmbeddedThumbnailWork -Batch $batch -Force:$Force -CanProcessImages:$canProcessImages `
        -CanProcessVideos:$canProcessVideos -ThumbableImgExts $thumbableImgExts -ThumbableVidExts $thumbableVidExts `
        -VipsAvailable:$vipsAvailable -MagickAvailable:$magickAvailable

    $imageWork = $workset.ImageWork
    $imageMagickOnly = $workset.ImageMagickOnly
    $videoWork = $workset.VideoWork
    $rawWork = $workset.RawWork
    $invalidWork = $workset.InvalidWork
    $totalWork = $workset.TotalWork

    if ($invalidWork.Count -gt 0) {
        Write-AddEmbeddedThumbnailInvalidWork -InvalidWork $invalidWork -Details $details
    }

    $summaryMessage = "Found $($imageWork.Count + $imageMagickOnly.Count) image(s), $($videoWork.Count) video(s), and $($rawWork.Count) RAW file(s) to thumbnail (MaxSize=${MaxSize})."
    if ($invalidWork.Count -gt 0) {
        $summaryMessage = ("{0} Skipped {1} invalid file(s)." -f $summaryMessage, $invalidWork.Count)
    }

    $embeddedImages = 0
    $embeddedVideos = 0
    $failed = 0

    if ($totalWork -eq 0) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Add-EmbeddedThumbnail' `
            -Outcome 'success' -Message 'Thumbnail embedding complete. images=0; videos=0; skipped=0; failed=0.'
        return [PSCustomObject]@{
            Total = 0; EmbeddedImages = 0; EmbeddedVideos = 0
            Skipped = 0; Failed = 0
            Details = $details
            BatchJsonPath = $resolvedBatchPath
        }
    }

    Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current 0 -Total $totalWork -Unit 'files'

    $procId = $PID
    $tempDir = [System.IO.Path]::GetFullPath($env:TEMP)
    $thumbCounter = 0
    $tempFiles = [System.Collections.ArrayList]::new()
    $tempDirs = [System.Collections.ArrayList]::new()

    $reportError = {
        param([string]$SourcePath, [string]$Action, [string]$Reason, [string]$Message)
        Write-ProcessingLog -Level 'Error' -EventType 'FileAction' -Function 'Add-EmbeddedThumbnail' `
            -FileName ([System.IO.Path]::GetFileName($SourcePath)) `
            -Action $Action -Outcome 'failed' -Reason $Reason -Message $Message
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepDescription 'Add-EmbeddedThumbnail' -SourcePath $SourcePath `
                -ErrorDescription $Message
        }
    }

    try {
        # ── Phase 1: Generate thumbnail temp JPEG files ────────────────────────

        # Image thumbnails via libvips (batched per directory) — faster than per-file ImageMagick at scale.
        # HEIC files are routed to ImageMagick when both libvips and ImageMagick are available,
        # because vipsthumbnail HEIC decoding is notoriously brittle on some builds.
        $imagePairs = [System.Collections.ArrayList]::new()
        $processedCount = 0
        $libVipsWrapperPath = Join-Path $PSScriptRoot '..\helpers\system\LibVipsWrapper.ps1'
        $imageMagickWrapperPath = Join-Path $PSScriptRoot '..\helpers\system\ImageMagickWrapper.ps1'
        $commonFunctionsPath = Join-Path $PSScriptRoot '..\helpers\core\CommonFunctions.ps1'

        $getSourcePath = {
            param($item)
            if ($item -and $item.Path -and -not [string]::IsNullOrWhiteSpace($item.Path)) {
                return $item.Path
            }
            if ($item -and $item.Rec -and $item.Rec.resolvedPath -and -not [string]::IsNullOrWhiteSpace($item.Rec.resolvedPath)) {
                return $item.Rec.resolvedPath
            }
            if ($item -and $item.Rec -and $item.Rec.sourcePath -and $item.Rec.originalFileName) {
                $candidate = Join-Path $item.Rec.sourcePath $item.Rec.originalFileName
                if ($candidate -and -not [string]::IsNullOrWhiteSpace($candidate)) {
                    return $candidate
                }
            }
            return '(unknown)'
        }

        if ($imageMagickOnly.Count -gt 0) {
            $magickOnlyByPath = @{}
            foreach ($item in $imageMagickOnly) {
                $magickOnlyByPath[$item.Path] = $item
            }

            $magickOnlyResults = @()
            if ($ThrottleLimit -gt 1 -and $imageMagickOnly.Count -gt 1) {
                Write-Verbose "Generating HEIC/ImageMagick-only thumbnails in parallel (ThrottleLimit=$ThrottleLimit)"
                $magickOnlyResults = $imageMagickOnly.ToArray() | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                    . $using:imageMagickWrapperPath

                    $item = $_
                    $tempPath = Join-Path $using:tempDir "mp_thumb_${using:procId}_$([guid]::NewGuid().ToString('N')).jpg"

                    $magickResult = Invoke-ImageMagick -Args @(
                        $item.Path,
                        '-thumbnail', "${using:MaxSize}x${using:MaxSize}>",
                        '-quality', "${using:JpegQuality}",
                        '-colorspace', 'sRGB',
                        $tempPath
                    )

                    [PSCustomObject]@{
                        SourcePath = $item.Path
                        TempPath   = $tempPath
                        ExitCode   = $magickResult.ExitCode
                        Output     = $magickResult.Output
                    }
                }
            }
            else {
                foreach ($item in $imageMagickOnly) {
                    $thumbCounter++
                    $tempPath = Join-Path $tempDir "mp_thumb_${procId}_${thumbCounter}.jpg"

                    $magickResult = Invoke-ImageMagick -Args @(
                        $item.Path,
                        '-thumbnail', "${MaxSize}x${MaxSize}>",
                        '-quality', "${JpegQuality}",
                        '-colorspace', 'sRGB',
                        $tempPath
                    )

                    $magickOnlyResults += [PSCustomObject]@{
                        SourcePath = $item.Path
                        TempPath   = $tempPath
                        ExitCode   = $magickResult.ExitCode
                        Output     = $magickResult.Output
                    }
                }
            }

            foreach ($result in $magickOnlyResults) {
                [void]$tempFiles.Add($result.TempPath)
                $item = if ($magickOnlyByPath.ContainsKey($result.SourcePath)) { $magickOnlyByPath[$result.SourcePath] } else { $null }
                $resolvedSource = if ($null -ne $item) { (& $getSourcePath $item) } else { $result.SourcePath }

                if ($result.ExitCode -eq 0 -and (Test-Path -LiteralPath $result.TempPath) -and $null -ne $item) {
                    [void]$imagePairs.Add([PSCustomObject]@{
                            SourcePath = $resolvedSource
                            TempPath   = $result.TempPath
                            Rec        = $item.Rec
                        })
                }
                else {
                    $failed++
                    $reason = if ($result.Output) { ($result.Output -join ' ').Trim() } else { 'ImageMagick returned non-zero exit code' }
                    [void]$details.Add([PSCustomObject]@{
                            File    = $result.SourcePath
                            Type    = 'image'
                            Outcome = 'failed-generate'
                            Reason  = $reason
                        })
                    & $reportError -SourcePath $resolvedSource -Action 'GenerateThumbnail' -Reason $reason `
                        -Message "Failed to generate thumbnail for '$([System.IO.Path]::GetFileName($result.SourcePath))' (path: $($result.SourcePath)). Reason: $reason"
                }

                $processedCount++
                if ($processedCount % 50 -eq 0) { Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $processedCount -Total $totalWork -Unit 'files' }
            }
        }

        if ($vipsAvailable) {
            # Group by source directory: vipsthumbnail outputs thumb_<basename>.jpg so basenames
            # within each batch must be unique. Files in the same directory always have unique names.
            $imageWorkByDir = @{}
            foreach ($item in $imageWork) {
                $dir = [System.IO.Path]::GetDirectoryName($item.Path)
                if (-not $imageWorkByDir.ContainsKey($dir)) { $imageWorkByDir[$dir] = [System.Collections.ArrayList]::new() }
                [void]$imageWorkByDir[$dir].Add($item)
            }

            $dirGroups = [System.Collections.ArrayList]::new()
            foreach ($dirEntry in $imageWorkByDir.GetEnumerator()) {
                [void]$dirGroups.Add([PSCustomObject]@{
                        Dir   = $dirEntry.Key
                        Items = $dirEntry.Value
                    })
            }

            $dirResults = [System.Collections.ArrayList]::new()
            if ($ThrottleLimit -gt 1 -and $dirGroups.Count -gt 1) {
                Write-Verbose "Generating thumbnails for $($dirGroups.Count) directories in parallel (ThrottleLimit=$ThrottleLimit)"
                $dirResults = $dirGroups.ToArray() | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                    . $using:libVipsWrapperPath
                    $task = $_
                    $batchTempSubdir = Join-Path $using:tempDir "mp_vips_${using:procId}_$(Get-Random)"
                    [System.IO.Directory]::CreateDirectory($batchTempSubdir) | Out-Null
                    $inputPaths = @($task.Items | ForEach-Object { $_.Path })
                    $vipsResult = Invoke-LibVipsThumbnail -InputPaths $inputPaths -OutputDir $batchTempSubdir -MaxDimension $using:MaxSize
                    [PSCustomObject]@{
                        Dir            = $task.Dir
                        Items          = $task.Items
                        BatchTempSubdir = $batchTempSubdir
                        VipsResult     = $vipsResult
                    }
                }
            }
            else {
                foreach ($dirEntry in $dirGroups) {
                    $batchTempSubdir = Join-Path $tempDir "mp_vips_${procId}_$(Get-Random)"
                    [System.IO.Directory]::CreateDirectory($batchTempSubdir) | Out-Null
                    $inputPaths = @($dirEntry.Items | ForEach-Object { $_.Path })
                    $vipsResult = Invoke-LibVipsThumbnail -InputPaths $inputPaths -OutputDir $batchTempSubdir -MaxDimension $MaxSize
                    [void]$dirResults.Add([PSCustomObject]@{
                        Dir            = $dirEntry.Dir
                        Items          = $dirEntry.Items
                        BatchTempSubdir = $batchTempSubdir
                        VipsResult     = $vipsResult
                    })
                }
            }

            foreach ($result in $dirResults) {
                [void]$tempDirs.Add($result.BatchTempSubdir)
                if ($result.VipsResult.ExitCode -ne 0) {
                    $vipsBatchReason = "vipsthumbnail batch failed (exit $($result.VipsResult.ExitCode))"
                    $vipsBatchMsg    = "vipsthumbnail failed for directory '$($result.Dir)': $(($result.VipsResult.Output -join ' ').Trim())"
                    & $reportError -SourcePath $result.Dir -Action 'GenerateThumbnail' -Reason $vipsBatchReason -Message $vipsBatchMsg
                }

                foreach ($item in $result.Items) {
                    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($item.Path)
                    $thumbPath = Join-Path $result.BatchTempSubdir "thumb_${baseName}.jpg"
                    if (Test-Path -LiteralPath $thumbPath) {
                        [void]$imagePairs.Add([PSCustomObject]@{
                                SourcePath = & $getSourcePath $item
                                TempPath   = $thumbPath
                                Rec        = $item.Rec
                            })
                    }
                    else {
                        $fallbackUsed = $false
                        $fallbackReason = $null
                        if ($magickAvailable) {
                            $fallbackPath = Join-Path $result.BatchTempSubdir "fallback_thumb_${baseName}.jpg"
                            [void]$tempFiles.Add($fallbackPath)
                            $magickResult = Invoke-ImageMagick -Args @(
                                $item.Path,
                                '-thumbnail', "${MaxSize}x${MaxSize}>",
                                '-quality', "$JpegQuality",
                                '-colorspace', 'sRGB',
                                $fallbackPath
                            )
                            if ($magickResult.ExitCode -eq 0 -and (Test-Path -LiteralPath $fallbackPath)) {
                                [void]$imagePairs.Add([PSCustomObject]@{
                                        SourcePath = & $getSourcePath $item
                                        TempPath   = $fallbackPath
                                        Rec        = $item.Rec
                                    })
                                $fallbackUsed = $true
                            }
                            else {
                                $fallbackReason = if ($magickResult.Output) { ($magickResult.Output -join ' ').Trim() } else { 'ImageMagick returned non-zero exit code' }
                            }
                        }

                        if (-not $fallbackUsed) {
                            $failed++
                            $vipsReason = if ($result.VipsResult.ExitCode -ne 0) {
                                ($result.VipsResult.Output -join ' ').Trim()
                            }
                            else { 'vipsthumbnail produced no output for this file' }
                            $reason = if ($fallbackReason) {
                                "${vipsReason}; ImageMagick fallback failed: ${fallbackReason}"
                            }
                            else { $vipsReason }
                            [void]$details.Add([PSCustomObject]@{
                                    File    = $item.Path
                                    Type    = 'image'
                                    Outcome = 'failed-generate'
                                    Reason  = $reason
                                })
                            & $reportError -SourcePath (& $getSourcePath $item) -Action 'GenerateThumbnail' -Reason $reason `
                                -Message "Failed to generate thumbnail for '$([System.IO.Path]::GetFileName($item.Path))' (path: $($item.Path)). Reason: $reason"
                        }
                    }
                }

                $processedCount += $result.Items.Count
                if ($processedCount % 50 -eq 0) { Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $processedCount -Total $totalWork -Unit 'files' }
            }
        }
        else {
            # Fallback: per-file ImageMagick when libvips unavailable
            foreach ($item in $imageWork) {
                $thumbCounter++
                $tempPath = Join-Path $tempDir "mp_thumb_${procId}_${thumbCounter}.jpg"
                [void]$tempFiles.Add($tempPath)

                $magickResult = Invoke-ImageMagick -Args @(
                    $item.Path,
                    '-thumbnail', "${MaxSize}x${MaxSize}>",
                    '-quality', "$JpegQuality",
                    '-colorspace', 'sRGB',
                    $tempPath
                )

                if ($magickResult.ExitCode -eq 0 -and (Test-Path -LiteralPath $tempPath)) {
                    [void]$imagePairs.Add([PSCustomObject]@{
                            SourcePath = & $getSourcePath $item
                            TempPath   = $tempPath
                            Rec        = $item.Rec
                        })
                }
                else {
                    $failed++
                    $reason = if ($magickResult.Output) { ($magickResult.Output -join ' ').Trim() } else { 'ImageMagick returned non-zero exit code' }
                    [void]$details.Add([PSCustomObject]@{
                            File    = $item.Path
                            Type    = 'image'
                            Outcome = 'failed-generate'
                            Reason  = $reason
                        })
                    & $reportError -SourcePath (& $getSourcePath $item) -Action 'GenerateThumbnail' -Reason $reason `
                        -Message "Failed to generate thumbnail for '$([System.IO.Path]::GetFileName($item.Path))' (path: $($item.Path)). Reason: $reason"
                }

                $processedCount++
                if ($processedCount % 50 -eq 0) { Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $processedCount -Total $totalWork -Unit 'files' }
            }
        }

        # RAW file thumbnails via RawTherapee develop → resize
        # RawTherapee develops each RAW file to a full-quality JPEG, which is then resized
        # to the configured MaxSize using libvips or ImageMagick. When RT is unavailable the
        # raw files are counted as skipped (not failed) in the summary.
        if ($rawWork.Count -gt 0 -and -not $rtAvailable) {
            Write-ProcessingLog -Level 'Warning' -EventType 'FileAction' -Function 'Add-EmbeddedThumbnail' `
                -Action 'GenerateThumbnail' -Outcome 'skipped' `
                -Message "$($rawWork.Count) RAW file(s) skipped — RawTherapee CLI is not available."
        }
        else {
            foreach ($item in $rawWork) {
                $thumbCounter++
                $tempDevJpg = Join-Path $tempDir "mp_rt_dev_${procId}_${thumbCounter}.jpg"
                [void]$tempFiles.Add($tempDevJpg)

                $rtResult = Invoke-RawTherapee -Args @('-o', $tempDevJpg, "-j$JpegQuality", '-c', $item.Path) -ThreadCount $rtThreadCount

                if ($rtResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $tempDevJpg)) {
                    $failed++
                    $reason = if ($rtResult.Output) { ($rtResult.Output -join ' ').Trim() } else { 'RawTherapee returned non-zero exit code' }
                    [void]$details.Add([PSCustomObject]@{
                            File    = $item.Path
                            Type    = 'raw'
                            Outcome = 'failed-generate'
                            Reason  = $reason
                        })
                    & $reportError -SourcePath (& $getSourcePath $item) -Action 'DevelopRaw' -Reason $reason `
                        -Message "RawTherapee failed for '$([System.IO.Path]::GetFileName($item.Path))' (path: $($item.Path)). Reason: $reason"
                    $processedCount++
                    if ($processedCount % 50 -eq 0) { Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $processedCount -Total $totalWork -Unit 'files' }
                    continue
                }

                # Resize the developed JPEG to thumbnail size via libvips or ImageMagick.
                $thumbPath = $null
                $resizeOk = $false
                if ($vipsAvailable) {
                    $rtVipsDir = Join-Path $tempDir "mp_rt_vips_${procId}_$(Get-Random)"
                    [System.IO.Directory]::CreateDirectory($rtVipsDir) | Out-Null
                    [void]$tempDirs.Add($rtVipsDir)
                    $vipsRes = Invoke-LibVipsThumbnail -InputPaths @($tempDevJpg) -OutputDir $rtVipsDir -MaxDimension $MaxSize
                    $devBaseName = [System.IO.Path]::GetFileNameWithoutExtension($tempDevJpg)
                    $thumbPath = Join-Path $rtVipsDir "thumb_${devBaseName}.jpg"
                    $resizeOk = $vipsRes.ExitCode -eq 0 -and (Test-Path -LiteralPath $thumbPath)
                }
                if (-not $resizeOk -and $magickAvailable) {
                    $thumbCounter++
                    $thumbPath = Join-Path $tempDir "mp_rt_thumb_${procId}_${thumbCounter}.jpg"
                    [void]$tempFiles.Add($thumbPath)
                    $magickRes = Invoke-ImageMagick -Args @($tempDevJpg, '-thumbnail', "${MaxSize}x${MaxSize}>", '-quality', "$JpegQuality", '-colorspace', 'sRGB', $thumbPath)
                    $resizeOk = $magickRes.ExitCode -eq 0 -and (Test-Path -LiteralPath $thumbPath)
                }

                if ($resizeOk) {
                    [void]$imagePairs.Add([PSCustomObject]@{
                            SourcePath = & $getSourcePath $item
                            TempPath   = $thumbPath
                            Rec        = $item.Rec
                        })
                }
                else {
                    $failed++
                    [void]$details.Add([PSCustomObject]@{
                            File    = $item.Path
                            Type    = 'raw'
                            Outcome = 'failed-resize'
                            Reason  = 'Thumbnail resize failed after RawTherapee develop'
                        })
                    & $reportError -SourcePath (& $getSourcePath $item) -Action 'ResizeDeveloped' -Reason 'Thumbnail resize failed after RawTherapee develop' `
                        -Message "Failed to resize developed RAW image for '$([System.IO.Path]::GetFileName($item.Path))' (path: $($item.Path))."
                }

                $processedCount++
                if ($processedCount % 50 -eq 0) { Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $processedCount -Total $totalWork -Unit 'files' }
            }
        }

        # Video poster frames via FFmpeg (extract frame at midpoint)
        $videoPairs = [System.Collections.ArrayList]::new()
        $videoResults = [System.Collections.ArrayList]::new()

        $ffmpegWrapperPath = Join-Path $PSScriptRoot '..\helpers\system\FfmpegWrapper.ps1'
        if ($videoWork.Count -gt 0) {
            if ($ThrottleLimit -gt 1 -and $videoWork.Count -gt 1) {
                Write-Verbose "Extracting video poster frames in parallel (ThrottleLimit=$ThrottleLimit)"
                $videoResults = $videoWork.ToArray() | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                    . $using:commonFunctionsPath
                    . $using:ffmpegWrapperPath

                    $item = $_
                    $thumbPath = Join-Path $using:tempDir "mp_thumb_${using:procId}_$([guid]::NewGuid()).jpg"

                    # Guard: parallel runspaces may not inherit PSDrive mappings.
                    # Verify the source file is reachable before spawning ffmpeg.
                    if (-not $item.Path -or -not [System.IO.File]::Exists($item.Path)) {
                        $spSrc = if ($item -and $item.Path) { $item.Path } else { '(unknown)' }
                        [PSCustomObject]@{
                            Item             = $item
                            SourcePath       = $spSrc
                            TempPath         = $thumbPath
                            Success          = $false
                            SoftRecovery     = $false
                            SoftReason       = $null
                            ExitCode         = 1
                            Output           = @('No such file or directory')
                            FatalPacketError = $false
                        }
                        return
                    }

                    $usePostInputSeek = $false
                    if ($item.Duration -and $item.Duration -gt 0) {
                        $seekSec = if ($item.Duration -gt 2.0) {
                            [math]::Round($item.Duration / 2.0, 3)
                        }
                        else {
                            [math]::Round($item.Duration * 0.4, 3)
                        }
                    }
                    else {
                        $seekSec = 0.0
                        $usePostInputSeek = $true
                    }

                    $hwArgs = if ($using:GpuSettings -and -not [string]::IsNullOrWhiteSpace([string]$using:GpuSettings.hwaccelDecode)) {
                        @('-hwaccel', [string]$using:GpuSettings.hwaccelDecode)
                    }
                    else { @() }

                    $ffBaseArgs = @(
                        '-frames:v', '1',
                        '-vsync', '0',
                        '-an',
                        '-vf', "scale=${using:MaxSize}:${using:MaxSize}:force_original_aspect_ratio=decrease,colorspace=bt709",
                        '-q:v', '2',
                        '-y', $thumbPath
                    )
                    $ffScaleOnlyArgs = @(
                        '-frames:v', '1',
                        '-vsync', '0',
                        '-an',
                        '-vf', "scale=${using:MaxSize}:${using:MaxSize}:force_original_aspect_ratio=decrease,format=yuv420p",
                        '-q:v', '2',
                        '-y', $thumbPath
                    )
                    $ffBareArgs = @(
                        '-frames:v', '1',
                        '-vsync', '0',
                        '-an',
                        '-pix_fmt', 'yuv420p',
                        '-q:v', '2',
                        '-y', $thumbPath
                    )

                    $ffResult = $null
                    $attempts = [System.Collections.ArrayList]::new()
                    [void]$attempts.Add(@{ HwArgs = $hwArgs; UsePostInputSeek = $usePostInputSeek; Fflags = @(); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    if (-not $usePostInputSeek) {
                        [void]$attempts.Add(@{ HwArgs = $hwArgs; UsePostInputSeek = $true; Fflags = @(); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                        [void]$attempts.Add(@{ HwArgs = $hwArgs; UsePostInputSeek = $false; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    }
                    if ($hwArgs.Count -gt 0) {
                        [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @(); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    }
                    [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffScaleOnlyArgs })
                    [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBareArgs })

                    foreach ($attempt in $attempts) {
                        if (Test-Path -LiteralPath $thumbPath) {
                            Remove-Item -LiteralPath $thumbPath -Force -ErrorAction SilentlyContinue
                        }

                        $activeBaseArgs = $attempt.BaseArgs
                        if ($attempt.UsePostInputSeek) {
                            $ffArgs = $attempt.HwArgs + @('-i', $item.Path) + $attempt.MapArgs + @('-ss', '0') + $attempt.Fflags + $activeBaseArgs
                        }
                        else {
                            $ffArgs = $attempt.HwArgs + @('-ss', "$seekSec", '-i', $item.Path) + $attempt.MapArgs + $attempt.Fflags + $activeBaseArgs
                        }

                        $ffResult = Invoke-FFmpeg -Args $ffArgs
                        $tempExists = Test-Path -LiteralPath $thumbPath
                        $tempSize = 0
                        if ($tempExists) {
                            try { $tempSize = (Get-Item -LiteralPath $thumbPath -ErrorAction Stop).Length } catch { $tempSize = 0 }
                        }

                        $exitSuccess = ($ffResult.ExitCode -eq 0)
                        $hasOutput = ($tempSize -gt 0)
                        $fatalPacketError = $false
                        if ($ffResult.Output) {
                            $fatalPacketError = ($ffResult.Output -match '(?i)Nothing was written into output file|Conversion failed!')
                        }

                        if ($hasOutput -and ($exitSuccess -or -not $fatalPacketError)) {
                            break
                        }
                    }

                    $tempExists = Test-Path -LiteralPath $thumbPath
                    $tempSize = 0
                    if ($tempExists) {
                        try { $tempSize = (Get-Item -LiteralPath $thumbPath -ErrorAction Stop).Length } catch { $tempSize = 0 }
                    }

                    $softRecovery = $false
                    $softReason = $null
                    if ($tempExists -and $tempSize -gt 0 -and $ffResult.ExitCode -ne 0 -and -not $fatalPacketError) {
                        $softRecovery = $true
                        $softReason = if ($ffResult.Output) { Get-FFmpegFailureReason -Output $ffResult.Output } else { "nonzero exit code $($ffResult.ExitCode)" }
                    }

                    [PSCustomObject]@{
                        Item             = $item
                        SourcePath       = if ($item -and $item.Path -and -not [string]::IsNullOrWhiteSpace($item.Path)) {
                                              $item.Path
                                          }
                                          elseif ($item -and $item.Rec -and $item.Rec.resolvedPath -and -not [string]::IsNullOrWhiteSpace($item.Rec.resolvedPath)) {
                                              $item.Rec.resolvedPath
                                          }
                                          elseif ($item -and $item.Rec -and $item.Rec.sourcePath -and $item.Rec.originalFileName) {
                                              $candidate = Join-Path $item.Rec.sourcePath $item.Rec.originalFileName
                                              if ($candidate -and -not [string]::IsNullOrWhiteSpace($candidate)) { $candidate } else { '(unknown)' }
                                          }
                                          else { '(unknown)' }
                        TempPath         = $thumbPath
                        Success          = ($tempExists -and $tempSize -gt 0)
                        SoftRecovery     = $softRecovery
                        SoftReason       = $softReason
                        ExitCode         = $ffResult.ExitCode
                        Output           = $ffResult.Output
                        FatalPacketError = $fatalPacketError
                    }
                }
            }
            else {
                foreach ($item in $videoWork) {
                    $sourceName = if (-not [string]::IsNullOrWhiteSpace($item.Path)) { [System.IO.Path]::GetFileName($item.Path) } else { '(unknown)' }
                    if ([string]::IsNullOrWhiteSpace($item.Path) -or -not (Test-Path -LiteralPath $item.Path)) {
                        $reason = 'Missing or unreadable video source path'
                        [void]$details.Add([PSCustomObject]@{
                                File    = $item.Path
                                Type    = 'video'
                                Outcome = 'skipped-invalid'
                                Reason  = $reason
                            })
                        Write-ProcessingLog -Level 'Warning' -EventType 'FileAction' -Function 'Add-EmbeddedThumbnail' `
                            -FileName $sourceName `
                            -Action 'GenerateThumbnail' -Outcome 'skipped' -Reason $reason `
                            -Message "Skipping invalid thumbnail source '$sourceName'."
                        $processedCount++
                        if ($processedCount % 50 -eq 0) { Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $processedCount -Total $totalWork -Unit 'files' }
                        continue
                    }

                    $thumbCounter++
                    $tempPath = Join-Path $tempDir "mp_thumb_${procId}_${thumbCounter}.jpg"
                    [void]$tempFiles.Add($tempPath)

                    $usePostInputSeek = $false
                    if ($item.Duration -and $item.Duration -gt 0) {
                        $seekSec = if ($item.Duration -gt 2.0) {
                            [math]::Round($item.Duration / 2.0, 3)
                        }
                        else {
                            [math]::Round($item.Duration * 0.4, 3)
                        }
                    }
                    else {
                        $seekSec = 0.0
                        $usePostInputSeek = $true
                    }

                    $hwArgs = if ($GpuSettings -and -not [string]::IsNullOrWhiteSpace([string]$GpuSettings.hwaccelDecode)) {
                        @('-hwaccel', [string]$GpuSettings.hwaccelDecode)
                    }
                    else { @() }

                    $ffBaseArgs = @(
                        '-frames:v', '1',
                        '-vsync', '0',
                        '-an',
                        '-vf', "scale=${MaxSize}:${MaxSize}:force_original_aspect_ratio=decrease,colorspace=bt709",
                        '-q:v', '2',
                        '-y', $tempPath
                    )
                    $ffScaleOnlyArgs = @(
                        '-frames:v', '1',
                        '-vsync', '0',
                        '-an',
                        '-vf', "scale=${MaxSize}:${MaxSize}:force_original_aspect_ratio=decrease,format=yuv420p",
                        '-q:v', '2',
                        '-y', $tempPath
                    )
                    $ffBareArgs = @(
                        '-frames:v', '1',
                        '-vsync', '0',
                        '-an',
                        '-pix_fmt', 'yuv420p',
                        '-q:v', '2',
                        '-y', $tempPath
                    )

                    $ffResult = $null
                    $attempts = [System.Collections.ArrayList]::new()
                    [void]$attempts.Add(@{ HwArgs = $hwArgs; UsePostInputSeek = $usePostInputSeek; Fflags = @(); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    if (-not $usePostInputSeek) {
                        [void]$attempts.Add(@{ HwArgs = $hwArgs; UsePostInputSeek = $true; Fflags = @(); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                        [void]$attempts.Add(@{ HwArgs = $hwArgs; UsePostInputSeek = $false; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    }
                    if ($hwArgs.Count -gt 0) {
                        [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @(); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    }
                    [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBaseArgs })
                    [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffScaleOnlyArgs })
                    [void]$attempts.Add(@{ HwArgs = @(); UsePostInputSeek = $true; Fflags = @('-fflags', '+genpts'); MapArgs = @('-map', '0:v?'); BaseArgs = $ffBareArgs })

                    foreach ($attempt in $attempts) {
                        if (Test-Path -LiteralPath $tempPath) {
                            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
                        }

                        $activeBaseArgs = $attempt.BaseArgs
                        if ($attempt.UsePostInputSeek) {
                            $ffArgs = $attempt.HwArgs + @('-i', $item.Path) + $attempt.MapArgs + @('-ss', '0') + $attempt.Fflags + $activeBaseArgs
                        }
                        else {
                            $ffArgs = $attempt.HwArgs + @('-ss', "$seekSec", '-i', $item.Path) + $attempt.MapArgs + $attempt.Fflags + $activeBaseArgs
                        }

                        $ffResult = Invoke-FFmpeg -Args $ffArgs
                        $tempExists = Test-Path -LiteralPath $tempPath
                        $tempSize = 0
                        if ($tempExists) {
                            try { $tempSize = (Get-Item -LiteralPath $tempPath -ErrorAction Stop).Length } catch { $tempSize = 0 }
                        }

                        $exitSuccess = ($ffResult.ExitCode -eq 0)
                        $hasOutput = ($tempSize -gt 0)
                        $fatalPacketError = $false
                        if ($ffResult.Output) {
                            $fatalPacketError = ($ffResult.Output -match '(?i)Nothing was written into output file|Conversion failed!')
                        }

                        if ($hasOutput -and ($exitSuccess -or -not $fatalPacketError)) {
                            break
                        }
                    }

                    $tempExists = Test-Path -LiteralPath $tempPath
                    $tempSize = 0
                    if ($tempExists) {
                        try { $tempSize = (Get-Item -LiteralPath $tempPath -ErrorAction Stop).Length } catch { $tempSize = 0 }
                    }

                    $softRecovery = $false
                    $softReason = $null
                    if ($tempExists -and $tempSize -gt 0 -and $ffResult.ExitCode -ne 0 -and -not $fatalPacketError) {
                        $softRecovery = $true
                        $softReason = if ($ffResult.Output) { Get-FFmpegFailureReason -Output $ffResult.Output } else { "nonzero exit code $($ffResult.ExitCode)" }
                    }

                    [void]$videoResults.Add([PSCustomObject]@{
                            Item             = $item
                            SourcePath       = if ($item -and $item.Path -and -not [string]::IsNullOrWhiteSpace($item.Path)) {
                                                  $item.Path
                                              }
                                              elseif ($item -and $item.Rec -and $item.Rec.resolvedPath -and -not [string]::IsNullOrWhiteSpace($item.Rec.resolvedPath)) {
                                                  $item.Rec.resolvedPath
                                              }
                                              elseif ($item -and $item.Rec -and $item.Rec.sourcePath -and $item.Rec.originalFileName) {
                                                  $candidate = Join-Path $item.Rec.sourcePath $item.Rec.originalFileName
                                                  if ($candidate -and -not [string]::IsNullOrWhiteSpace($candidate)) { $candidate } else { '(unknown)' }
                                              }
                                              else { '(unknown)' }
                            TempPath         = $tempPath
                            Success          = ($tempExists -and $tempSize -gt 0)
                            SoftRecovery     = $softRecovery
                            SoftReason       = $softReason
                            ExitCode         = $ffResult.ExitCode
                            Output           = $ffResult.Output
                            FatalPacketError = $fatalPacketError
                        })
                }
            }

            foreach ($result in $videoResults) {
                [void]$tempFiles.Add($result.TempPath)
                $sourceFullPath = if (-not [string]::IsNullOrWhiteSpace($result.SourcePath)) { $result.SourcePath } else { '(unknown)' }
                $sourceName = if ($sourceFullPath -ne '(unknown)') { [System.IO.Path]::GetFileName($sourceFullPath) } else { '(unknown)' }

                if ($result.Success) {
                    if ($result.SoftRecovery) {
                        [void]$details.Add([PSCustomObject]@{
                                File    = $sourceFullPath
                                Type    = 'video'
                                Outcome = 'recovered'
                                Reason  = $result.SoftReason
                            })
                        Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Add-EmbeddedThumbnail' `
                            -FileName $sourceName `
                            -Action 'ExtractPosterFrame' -Outcome 'recovered' -Reason $result.SoftReason `
                            -Message "Poster frame extraction completed with nonzero ffmpeg exit code for '$sourceName' (path: $sourceFullPath)."
                    }

                    [void]$videoPairs.Add([PSCustomObject]@{
                            SourcePath = $sourceFullPath
                            TempPath   = $result.TempPath
                            Rec        = $result.Item.Rec
                        })
                }
                else {
                    $reason = if ($result.Output) { Get-FFmpegFailureReason -Output $result.Output } else { 'FFmpeg returned non-zero exit code' }
                    if ($result.FatalPacketError) {
                        [void]$details.Add([PSCustomObject]@{
                                File    = $sourceFullPath
                                Type    = 'video'
                                Outcome = 'skipped-empty-video'
                                Reason  = $reason
                            })
                        Write-ProcessingLog -Level 'Warning' -EventType 'FileAction' -Function 'Add-EmbeddedThumbnail' `
                            -FileName $sourceName `
                            -Action 'ExtractPosterFrame' -Outcome 'skipped' -Reason $reason `
                            -Message "Skipping poster frame extraction for '$sourceName' (path: $sourceFullPath). Reason: $reason"
                    }
                    else {
                        $failed++
                        [void]$details.Add([PSCustomObject]@{
                                File    = $sourceFullPath
                                Type    = 'video'
                                Outcome = 'failed-generate'
                                Reason  = $reason
                            })
                        & $reportError -SourcePath $sourceFullPath -Action 'ExtractPosterFrame' -Reason $reason `
                            -Message "Failed to extract poster frame for '$sourceName' (path: $sourceFullPath). Reason: $reason"
                    }
                    $processedCount++
                    if ($processedCount % 50 -eq 0) { Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $processedCount -Total $totalWork -Unit 'files' }
                }
            }
        }

        Set-StepProgress -Label 'Add-EmbeddedThumbnail' -Current $totalWork -Total $totalWork -Unit 'files'

        # ── Phase 2: Batch-embed via single exiftool argfile run ───────────────
        Embed-AddEmbeddedThumbnailPairs -ImagePairs $imagePairs -VideoPairs $videoPairs -TempDir $tempDir -Batch $batch `
            -ResolvedBatchPath $resolvedBatchPath -TempFiles $tempFiles -EmbeddedImages ([ref]$embeddedImages) -EmbeddedVideos ([ref]$embeddedVideos) `
            -Failed ([ref]$failed) -ReportError $reportError

    }
    finally {
        foreach ($tf in $tempFiles) {
            if ($tf -and (Test-Path -LiteralPath $tf)) {
                Remove-Item -LiteralPath $tf -Force -ErrorAction SilentlyContinue
            }
        }
        foreach ($td in $tempDirs) {
            if ($td -and (Test-Path -LiteralPath $td)) {
                Remove-Item -LiteralPath $td -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    $skipped = $totalWork - $embeddedImages - $embeddedVideos - $failed
    if ($skipped -lt 0) { $skipped = 0 }

    $summaryLevel = if ($failed -gt 0) { 'Error' } else { 'Info' }
    $summaryOutcome = if ($failed -gt 0) { 'partial' } else { 'success' }
    Write-ProcessingLog -Level $summaryLevel -EventType 'FunctionSummary' -Function 'Add-EmbeddedThumbnail' `
        -Outcome $summaryOutcome `
        -Message ('Thumbnail embedding complete. images={0}; videos={1}; skipped={2}; failed={3}.' -f
        $embeddedImages, $embeddedVideos, $skipped, $failed)

    return [PSCustomObject]@{
        Total          = $totalWork
        EmbeddedImages = $embeddedImages
        EmbeddedVideos = $embeddedVideos
        Skipped        = $skipped
        Failed         = $failed
        Details        = $details
        BatchJsonPath  = $resolvedBatchPath
    }
}

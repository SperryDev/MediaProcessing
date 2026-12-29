<#
.SYNOPSIS
    Scan a folder for potentially corrupted media files and quarantine them.

.DESCRIPTION
    Builds a JSON batch using the same schema as Get-FileListBatch, then exercises
    each file to verify that it can be opened/parsed. Video files are validated
    with ffmpeg, image files are opened via .NET APIs; other file types are
    assumed healthy. An additional boolean field `corrupt` is added to each batch
    record.  Live Photo pairs are evaluated together: if either half fails then
    both are marked corrupt.

    After scanning the contents the function moves every corrupted file from the
    original folder tree into a new `Corrupt` folder at the root of the path,
    preserving relative structure. The batch file is updated accordingly so
    downstream steps (which already filter out the `Corrupt` folder) will ignore
    the quarantined items.

.PARAMETER Path
    Root folder to scan. Defaults to current directory.

.PARAMETER BatchJsonPath
    Optional path to an existing batch JSON.  When provided the batch will be
    annotated in place; otherwise one will be generated (and overwritten) under
    $Path with Get-FileListBatch.

.OUTPUTS
    PSCustomObject with statistics: TotalFiles, CorruptFiles, CleanFiles, MovedFiles, Details, and BatchJsonPath
#>
# Test-VideoIntegrity and Test-ImageIntegrity moved to src/helpers/MediaValidation.ps1

function Check-Integrity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = ".",
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$CorruptFolder = 'Corrupt',
        [Parameter(Mandatory = $false)]$Batch = $null,
        # Number of file extensions repaired by the pre-step; included in FunctionStart/Summary.
        [Parameter(Mandatory = $false)][int]$ExtensionsFixed = 0
    )

    # log invocation parameters for debugging
    Write-Verbose "Check-Integrity called with Path='$Path' BatchJsonPath='$BatchJsonPath' CorruptFolder='$CorruptFolder'"

    # ensure the folder exists
    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }

    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path (Resolve-Path -LiteralPath $Path).Path
        if ($existing) { $BatchJsonPath = $existing }
        else {
            $BatchJsonPath = Get-FileListBatch -Path $Path
        }
    }
    elseif (-not (Test-Path -LiteralPath $BatchJsonPath)) {
        throw "Batch JSON path '$BatchJsonPath' does not exist."
    }

    # Include corrupt records so Check-Integrity can re-test or quarantine already-flagged files.
    $batch = $null
    if ($BatchJsonPath -and -not ([string]::IsNullOrWhiteSpace($BatchJsonPath))) {
        $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath -IncludeCorrupt }
        Validate-BatchSchema -BatchObject $batch | Out-Null
    }
    else {
        Write-Verbose "Check-Integrity: batch path empty after generation; using empty batch"
        $batch = [PSCustomObject]@{ schemaVersion = '1.0'; sourcePath = $Path; folders = @() }
        # do not validate empty batch since validation treats empty folders as missing
    }

    # Build a flat list of all files from the folders[] structure.
    $allFiles = [System.Collections.ArrayList]::new()
    foreach ($folder in $batch.folders) { foreach ($f in $folder.files) { [void]$allFiles.Add($f) } }

    # Lazy guard: hydrate originalMeta for any file that is missing it.
    # This handles batches created externally or passed in without Phase 2 metadata.
    # NOTE: Write-BatchJson (called inside Read-BatchChunkMetadata) strips runtime fields
    # like resolvedPath from all in-memory records via Format-BatchObject. Re-read the
    # batch afterward to restore those fields so the integrity loop can access resolvedPath.
    if ((Test-ExifToolAvailable) -and $BatchJsonPath -and (Test-Path -LiteralPath $BatchJsonPath)) {
        $needsMeta = @($allFiles | Where-Object { $null -eq $_.originalMeta })
        if ($needsMeta.Count -gt 0) {
            try {
                Read-BatchChunkMetadata -BatchJsonPath $BatchJsonPath -Files $needsMeta | Out-Null
            }
            catch { Write-Verbose "Check-Integrity: Read-BatchChunkMetadata failed — $_" }
            # Re-read the batch to restore resolvedPath (stripped by Format-BatchObject during write).
            $batch = Read-BatchJson -Path $BatchJsonPath -IncludeCorrupt
            $allFiles = [System.Collections.ArrayList]::new()
            foreach ($folder in $batch.folders) { foreach ($f in $folder.files) { [void]$allFiles.Add($f) } }
        }
    }

    # Initialize statistics tracking
    $stats = @{
        TotalFiles   = $allFiles.Count
        CorruptFiles = 0
        CleanFiles   = 0
        MovedFiles   = 0
        BytesSaved   = 0L
        Details      = [System.Collections.ArrayList]::new()
    }

    # build lookup tables for live pair detection
    $videoExtPattern = Get-VideoExtensionPattern
    $imageExtPattern = Get-ImageExtensionPattern

    # determine where to place corrupt files
    $corruptRoot = Join-Path -Path $Path -ChildPath $CorruptFolder

    # first pass: validate files in parallel, grouped by check type.
    # Files are bucketed by extension first; extension-less files are sniffed via magic bytes
    # and promoted to the appropriate bucket rather than assumed clean.
    # Results collected into a path→result map, then applied sequentially to $allFiles.
    $count = $allFiles.Count
    $extMsg = if ($ExtensionsFixed -gt 0) { " (extensionsFixed=$ExtensionsFixed)" } else { '' }
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Check-Integrity' -Message "Checking integrity of $count file(s).$extMsg"
    Set-StepProgress -Label 'Check-Integrity' -Current 0 -Total $count

    $videoPaths  = [System.Collections.ArrayList]::new()
    $imagePaths  = [System.Collections.ArrayList]::new()
    $resultMap   = @{}

    foreach ($f in $allFiles) {
        if (-not $f.resolvedPath -or -not (Test-Path -LiteralPath $f.resolvedPath)) { continue }

        $info = Get-Item -LiteralPath $f.resolvedPath -ErrorAction SilentlyContinue
        if ($null -eq $info -or $info.Length -eq 0) {
            $resultMap[$f.resolvedPath] = [PSCustomObject]@{ OK = $false; Reason = 'zero-byte file' }
            continue
        }

        if ($videoExtPattern.IsMatch($f.resolvedPath)) {
            [void]$videoPaths.Add($f.resolvedPath)
        } elseif ($imageExtPattern.IsMatch($f.resolvedPath)) {
            [void]$imagePaths.Add($f.resolvedPath)
        } else {
            # No recognized extension — sniff first 12 bytes to determine actual type.
            $bucket = 'unknown'
            try {
                $sniffBuf = [byte[]]::new(12)
                $sniffStream = [System.IO.File]::OpenRead($f.resolvedPath)
                try {
                    $sniffRead = $sniffStream.Read($sniffBuf, 0, 12)
                } finally { $sniffStream.Dispose() }

                if ($sniffRead -ge 8) {
                    # ftyp box at offset 4 → MP4/MOV container
                    $ftyp = [System.Text.Encoding]::ASCII.GetString($sniffBuf, 4, 4)
                    if ($ftyp -eq 'ftyp') { $bucket = 'video' }
                }
                if ($bucket -eq 'unknown' -and $sniffRead -ge 4) {
                    # EBML → MKV/WebM
                    if ($sniffBuf[0] -eq 0x1A -and $sniffBuf[1] -eq 0x45 -and $sniffBuf[2] -eq 0xDF -and $sniffBuf[3] -eq 0xA3) { $bucket = 'video' }
                }
                if ($bucket -eq 'unknown' -and $sniffRead -ge 12) {
                    $riff = [System.Text.Encoding]::ASCII.GetString($sniffBuf, 0, 4)
                    $subtype = [System.Text.Encoding]::ASCII.GetString($sniffBuf, 8, 4)
                    if ($riff -eq 'RIFF' -and $subtype -eq 'AVI ') { $bucket = 'video' }
                    # RIFF WEBP → image
                    if ($riff -eq 'RIFF' -and $subtype -eq 'WEBP') { $bucket = 'image' }
                }
                if ($bucket -eq 'unknown' -and $sniffRead -ge 3) {
                    # JPEG SOI marker
                    if ($sniffBuf[0] -eq 0xFF -and $sniffBuf[1] -eq 0xD8 -and $sniffBuf[2] -eq 0xFF) { $bucket = 'image' }
                }
                if ($bucket -eq 'unknown' -and $sniffRead -ge 8) {
                    # PNG signature
                    if ($sniffBuf[0] -eq 0x89 -and $sniffBuf[1] -eq 0x50 -and $sniffBuf[2] -eq 0x4E -and $sniffBuf[3] -eq 0x47 -and
                        $sniffBuf[4] -eq 0x0D -and $sniffBuf[5] -eq 0x0A -and $sniffBuf[6] -eq 0x1A -and $sniffBuf[7] -eq 0x0A) { $bucket = 'image' }
                }
                if ($bucket -eq 'unknown' -and $sniffRead -ge 2) {
                    # TIFF (DNG/TIFF)
                    if (($sniffBuf[0] -eq 0x49 -and $sniffBuf[1] -eq 0x49) -or ($sniffBuf[0] -eq 0x4D -and $sniffBuf[1] -eq 0x4D)) { $bucket = 'image' }
                }
            } catch { Write-Verbose "Check-Integrity: magic-byte sniff failed for '$($f.resolvedPath)' — $_" }

            switch ($bucket) {
                'video' { [void]$videoPaths.Add($f.resolvedPath) }
                'image' { [void]$imagePaths.Add($f.resolvedPath) }
                default { $resultMap[$f.resolvedPath] = [PSCustomObject]@{ OK = $true; Reason = $null } }
            }
        }
    }

    # Parallel video validation — each file gets its own ffmpeg process.
    if ($videoPaths.Count -gt 0) {
        $videoResults = $videoPaths | ForEach-Object -ThrottleLimit 8 -Parallel {
            $path = $_
            try {
                $null = & ffmpeg -v error -i $path -f null - 2>&1
                $ok   = $LASTEXITCODE -eq 0
            } catch { $ok = $false }
            [PSCustomObject]@{ Path = $path; OK = $ok; Reason = if ($ok) { $null } else { 'video integrity check failed' } }
        }
        foreach ($r in @($videoResults)) { $resultMap[$r.Path] = $r }
    }

    # Parallel image validation — header bytes for known types, System.Drawing for the rest.
    if ($imagePaths.Count -gt 0) {
        $imageResults = $imagePaths | ForEach-Object -ThrottleLimit 8 -Parallel {
            $path = $_
            $ext  = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
            $ok   = $false
            try {
                if ($ext -in @('.heic', '.dng', '.webp', '.png')) {
                    $stream = [System.IO.File]::OpenRead($path)
                    try {
                        if ($ext -eq '.heic') {
                            if ($stream.Length -ge 12) {
                                $buf = [byte[]]::new(4); $stream.Position = 4
                                $null = $stream.Read($buf, 0, 4)
                                $ok = ([System.Text.Encoding]::ASCII.GetString($buf, 0, 4) -eq 'ftyp')
                            }
                        } elseif ($ext -eq '.dng') {
                            if ($stream.Length -ge 4) {
                                $buf = [byte[]]::new(4)
                                $null = $stream.Read($buf, 0, 4)
                                $isLE = ($buf[0] -eq 0x49 -and $buf[1] -eq 0x49)
                                $isBE = ($buf[0] -eq 0x4D -and $buf[1] -eq 0x4D)
                                if ($isLE -or $isBE) {
                                    $magic = if ($isLE) { $buf[2] -bor ($buf[3] -shl 8) } else { ($buf[2] -shl 8) -bor $buf[3] }
                                    $ok = ($magic -eq 42)
                                }
                            }
                        } elseif ($ext -eq '.webp') {
                            if ($stream.Length -ge 12) {
                                $buf = [byte[]]::new(12)
                                $null = $stream.Read($buf, 0, 12)
                                $ok = ([System.Text.Encoding]::ASCII.GetString($buf, 0, 4) -eq 'RIFF' -and
                                       [System.Text.Encoding]::ASCII.GetString($buf, 8, 4) -eq 'WEBP')
                            }
                        } elseif ($ext -eq '.png') {
                            if ($stream.Length -ge 12) {
                                $buf = [byte[]]::new(12)
                                $null = $stream.Read($buf, 0, 12)
                                $isPng = ($buf[0] -eq 0x89 -and $buf[1] -eq 0x50 -and $buf[2] -eq 0x4E -and $buf[3] -eq 0x47 -and
                                          $buf[4] -eq 0x0D -and $buf[5] -eq 0x0A -and $buf[6] -eq 0x1A -and $buf[7] -eq 0x0A)
                                $isWebp = ([System.Text.Encoding]::ASCII.GetString($buf, 0, 4) -eq 'RIFF' -and
                                           [System.Text.Encoding]::ASCII.GetString($buf, 8, 4) -eq 'WEBP')
                                $ok = ($isPng -or $isWebp)
                            }
                        }
                    } finally { $stream.Dispose() }
                } else {
                    Add-Type -AssemblyName System.Drawing
                    $img = [System.Drawing.Image]::FromFile($path)
                    $img.Dispose()
                    $ok = $true
                }
            } catch { $ok = $false }
            [PSCustomObject]@{ Path = $path; OK = $ok; Reason = if ($ok) { $null } else { 'image integrity check failed' } }
        }
        foreach ($r in @($imageResults)) { $resultMap[$r.Path] = $r }
    }

    # Apply results sequentially to mutate $allFiles records and accumulate stats.
    $done = 0
    foreach ($f in $allFiles) {
        if (-not $f.resolvedPath -or -not (Test-Path -LiteralPath $f.resolvedPath)) { continue }

        $done++
        if ($done % 50 -eq 0 -or $done -eq $count) { Set-StepProgress -Label 'Check-Integrity' -Current $done -Total $count }

        $r = $resultMap[$f.resolvedPath]
        if ($null -eq $r) { continue }

        if (-not $r.OK) {
            $f | Add-Member -NotePropertyName 'corrupt'       -NotePropertyValue $true    -Force
            $f | Add-Member -NotePropertyName 'corruptReason' -NotePropertyValue $r.Reason -Force
            $stats.CorruptFiles++
            [void]$stats.Details.Add([PSCustomObject]@{ File = $f.resolvedPath; Status = 'Corrupt'; Reason = $r.Reason })
        } else {
            $stats.CleanFiles++
        }

        $existingSteps = if ($f.PSObject.Properties.Name -contains 'steps' -and $f.steps) { @($f.steps -split ',' | Where-Object { $_ }) } else { @() }
        if ($existingSteps -notcontains 'checked') {
            $f | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($existingSteps + 'checked') -join ',') -Force
        }
    }

    # second pass: mark both halves of any live-photo pair
    $livePairResult = Get-LivePhotoPairs -FileRecords @($allFiles)
    foreach ($pair in $livePairResult.Pairs) {
        $img = $pair.Image
        $vid = $pair.Video
        $eitherCorrupt = ($img.PSObject.Properties.Name -contains 'corrupt' -and $img.corrupt) -or
        ($vid.PSObject.Properties.Name -contains 'corrupt' -and $vid.corrupt)
        if ($eitherCorrupt) {
            foreach ($member in @($img, $vid)) {
                $existingReason = if ($member.PSObject.Properties.Name -contains 'corruptReason') { $member.corruptReason } else { $null }
                $pairedReason = if ($existingReason) { "paired with corrupted file ($existingReason)" } else { 'paired with corrupted file' }
                $member | Add-Member -NotePropertyName 'corrupt'       -NotePropertyValue $true        -Force
                $member | Add-Member -NotePropertyName 'corruptReason' -NotePropertyValue $pairedReason -Force
            }
        }
    }

    # move corrupted items into chosen folder
    # $corruptRoot already computed earlier
    foreach ($f in $allFiles | Where-Object { $_.corrupt }) {
        if (-not (Test-Path -LiteralPath $f.resolvedPath)) { continue }
        $rel = Get-RelativePath -BasePath (Resolve-Path -LiteralPath $Path).Path -TargetPath $f.resolvedPath
        if (-not $rel -or $rel -eq '.' -or $rel -eq '..' -or [System.IO.Path]::IsPathRooted($rel)) {
            $rel = [System.IO.Path]::GetFileName($f.resolvedPath)
        }
        $dest = Join-Path -Path $corruptRoot -ChildPath $rel
        $destDir = Split-Path -Path $dest -Parent
        if (-not (Test-Path -LiteralPath $destDir)) { New-Item -Path $destDir -ItemType Directory -Force | Out-Null }
        $stats.BytesSaved += try { (Get-Item -LiteralPath $f.resolvedPath -ErrorAction Stop).Length } catch { 0L }
        Move-Item -LiteralPath $f.resolvedPath -Destination $dest -Force
        # Track the move with a relative updatedFolder so the batch stays portable.
        # resolvedPath and folder are runtime-computed from these fields by Read-BatchJson.
        $updatedFolder = Get-RelativePath -BasePath (Resolve-Path -LiteralPath $Path).Path -TargetPath (Split-Path -Path $dest -Parent)
        if (-not $updatedFolder -or $updatedFolder -eq '.' -or $updatedFolder -eq '..' -or [System.IO.Path]::IsPathRooted($updatedFolder)) {
            $updatedFolder = [System.IO.Path]::GetFileName((Split-Path -Path $dest -Parent))
        }
        $f | Add-Member -NotePropertyName 'updatedFolder' -NotePropertyValue $updatedFolder -Force
        # Store corruptFolder as a relative path (consistent with updatedFolder portability).
        $relCorrupt = Get-RelativePath -BasePath (Resolve-Path -LiteralPath $Path).Path -TargetPath $corruptRoot
        # prefer Add-Member so we don't error when the property is missing
        if (-not $relCorrupt -or $relCorrupt -eq '.' -or $relCorrupt -eq '..' -or [System.IO.Path]::IsPathRooted($relCorrupt)) {
            $relCorrupt = $CorruptFolder
        }
        $cfValue = if ($relCorrupt -and $relCorrupt -ne '.') { $relCorrupt } else { $CorruptFolder }
        $f | Add-Member -NotePropertyName 'corruptFolder' -NotePropertyValue $cfValue -Force
        $stats.MovedFiles++
        [void]$stats.Details.Add([PSCustomObject]@{ File = $dest; Status = 'Moved'; Reason = $f.corruptReason })
    }

    # rewrite batch JSON if we actually have a path
    if ($BatchJsonPath -and -not ([string]::IsNullOrWhiteSpace($BatchJsonPath))) {
        # Record the corrupt folder name as a top-level batch setting so downstream functions
        # (e.g. Find-MediaDuplicates, Get-FileListBatch) know which directory to skip.
        $batch | Add-Member -NotePropertyName 'corruptFolder' -NotePropertyValue $CorruptFolder -Force
        [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)
        $resolvedBatchPath = (Resolve-Path -LiteralPath $BatchJsonPath).Path
    }
    else {
        Write-Verbose 'Check-Integrity: no batch path to write or return'
        $resolvedBatchPath = $null
    }
    $extSuffix = if ($ExtensionsFixed -gt 0) { "; extensionsFixed=$ExtensionsFixed" } else { '' }
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Check-Integrity' -Outcome 'success' `
        -Message ("Integrity check complete. total=$($stats.TotalFiles); corrupt=$($stats.CorruptFiles); clean=$($stats.CleanFiles); moved=$($stats.MovedFiles)$extSuffix")
    return [PSCustomObject]@{
        TotalFiles    = $stats.TotalFiles
        CorruptFiles  = $stats.CorruptFiles
        CleanFiles    = $stats.CleanFiles
        MovedFiles    = $stats.MovedFiles
        BytesSaved    = $stats.BytesSaved
        Details       = $stats.Details.ToArray()
        BatchJsonPath = $resolvedBatchPath
    }
}

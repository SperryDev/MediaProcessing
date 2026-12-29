# Helper Function Reference

> Canonical helpers in this project. Use these — do not re-implement. Check here before writing any new logic.

## Date parsing & EXIF (`src/helpers/CommonFunctions.ps1`)

- `Get-BestExifDate -Rec $meta -ExtLower $ext` — picks the best date from a metadata record using the full priority chain (subsec+offset → MOV TrackCreateDate → DateTimeOriginal → MediaCreateDate → CreateDate). Use this everywhere a "best date" is needed — do NOT reimplement priority logic inline.
- `ConvertFrom-ExifDateString -DateString $s -Fallback $null` — parses an EXIF-style date string (handles all known EXIF quirks). Use instead of `[DateTime]::Parse` or ad-hoc regex.
- `Test-ValidExifDate -DateString $s` — rejects all-zero, null, and placeholder dates. Use as the guard before trusting any EXIF date string.
- `Get-FallbackDate` — returns the repo sentinel fallback date (2003-07-04). Use instead of hard-coding it.
- `script:Ensure-DateLocal -Value $dt` — converts UTC DateTime to local time for file-timestamp APIs. Use before calling `[System.IO.File]::SetCreationTime` etc.

## Filename & media source (`src/helpers/CommonFunctions.ps1`)

- `Get-BaseNameWithoutNumberSuffix -FileName $name` — strips `(n)` and collision suffixes (e.g. `IMG_123 (1)` → `IMG_123`). Required for Live Photo pair detection — do not strip suffixes with custom regex.
- `Get-MediaSource -OriginalMeta $meta -FileName $name` — identifies media origin (Apple, Instagram, CapCut, TikTok, Facebook, Snapchat, Ring, Chime, ScreenRecording, Screenshot, etc.). Use this for all source detection — never add ad-hoc `if ($meta.Software -eq '...')` checks outside this function.
- `Get-MediaFilePrefix -Record $rec -OriginalMeta $meta` — returns the correct filename prefix (`LIVE_`, `SCREEN_`, `BURST_`, etc.). Use instead of computing prefixes inline.
- `New-MediaFileName -OriginalMeta $meta -Source $src -DateTaken $dt -Extension $ext ...` — generates a canonical media filename. Use instead of string-formatting filenames ad-hoc.
- `Get-LivePhotoPairs -FileRecords $recs` — detects Live Photo image/video pairs via UUID matching and filename fallback. Use instead of writing pair-detection logic.
- `Get-ImageExtensionPattern` / `Get-VideoExtensionPattern` / `Get-StillMediaConvertiblePattern` — return the canonical regex extension patterns. Use these instead of hardcoding extension lists.

## File system utilities (`src/helpers/CommonFunctions.ps1`)

- `Get-RelativePath -BasePath $base -TargetPath $target` — computes relative path with .NET fallback. Use instead of string-slicing paths.
- `Get-FolderSize -Path $p -Recurse` — returns total bytes. Use instead of `(Get-ChildItem ... | Measure-Object -Sum Length).Sum`.
- `Get-AvailableSpace -Path $p` — returns free bytes on a drive. Use before large copy operations.
- `Test-IsSSD -Path $p` — determines SSD vs HDD. Use to tune concurrency or buffer sizes.
- `Validate-ProcessingPath -Path $p` — validates a path for media processing (exists, readable, not UNC). Use at function entry points.
- `Format-FileSize -Bytes $n` — human-readable size string. Use in Verbose/log output.

## Content hashing (`src/helpers/ContentHash.ps1`)

- `Get-PreferredHashAlgorithm` — returns SHA256 or SHA1 based on available RAM. Call **once per function**, not per file.
- `Get-ContentHash -FilePath $f -Algorithm $algo` — metadata-stripped content hash via exiftool. Use for all duplicate detection — do not hash raw file bytes directly (metadata differences would cause false non-matches).

## Batch JSON workflow (`src/helpers/BatchJson.ps1`)

- `Get-FileListBatch -Path $p` — scans a folder and produces a batch JSON (Phase 1, no EXIF). Use as the entry point for any new pipeline step that needs a file list.
- `Read-BatchJson -Path $p` — reads and migrates a batch JSON from disk. Always use this instead of `ConvertFrom-Json` on a batch file directly.
- `Write-BatchJson -BatchObject $b -Path $p` — persists a batch atomically. Always use instead of `ConvertTo-Json | Set-Content`.
- `Find-BatchJson -Path $p` — locates the canonical batch JSON in a folder (handles GUID-named vs canonical name). Use at function start before accepting a path.
- `Read-BatchChunkMetadata -BatchJsonPath $p -Files $f -Batch $b` — populates EXIF metadata via MetadataExtractor + exiftool fallback. Use for all metadata population — do not call exiftool per-file.
- After every pipeline step that mutates batch state or metadata, persist the batch immediately with `Write-BatchJson -BatchObject $batch -Path $BatchJsonPath` before returning.
- `Set-PendingMeta` / `Write-PendingMeta` — queue and flush metadata writes. Never write `updatedMeta` directly.
- `Split-BatchFileRecords -Batch $b` — splits records into memory-safe chunks. Use before processing large batches.

## Temp / RAM disk (`src/helpers/ProcessingTemp.ps1`)

- `New-ProcessingTempFolder -RequiredBytes $n` — allocates a temp folder, preferring RAM disk. Always use instead of `[System.IO.Path]::GetTempPath()` or inline ImDisk calls.
- `Remove-ProcessingTempFolder -TempResult $r` — tears down the temp folder. Always pair with `New-ProcessingTempFolder` in a `try/finally`.
- RAM disk sizing must reserve enough free RAM for the largest model loaded into memory, not just the working temp bytes.
- Models should be loaded into RAM as active in-memory objects and not repeatedly streamed from disk.

## Geocoding (`src/helpers/GeocodingCache.ps1`)

- `Get-LocationFromGPS -Latitude $lat -Longitude $lon` — reverse-geocodes via L1/L2 cache + Nominatim with 5-mile radius matching. Use instead of calling Nominatim directly.
- `Initialize-GeoCaches -Batch $b` / `Export-GeoCaches -Batch $b` — load/persist geocoding caches. Call at pipeline start/end.
- `Get-HaversineDistance -Lat1 $a -Lon1 $b -Lat2 $c -Lon2 $d` — great-circle distance in metres. Use instead of inline Haversine math.

## Logging & progress (`src/helpers/Logging.ps1`)

- `Write-ProcessingLog -Level $l -EventType $e -Function $f -Message $m ...` — structured + human-readable dual output. Use for all logging — do not use `Write-Host` or ad-hoc `Write-Verbose` prefixes.
- `Initialize-StepProgressBar -Label $l -Total $n` / `Update-StepProgressBar -Current $i` / `Complete-StepProgressBar` — per-file progress (bottom bar).
- `Initialize-OrchestratorProgressBar -Label $l -Total $n` / `Advance-OrchestratorProgressBar` — pipeline-step progress (middle bar).
- `Initialize-ChunkProgressBar -Label $l -Total $n` / `Advance-ChunkProgressBar` — batch-count progress (top bar). Use only when processing multiple batches.
- `Register-ProcessingCancellationHandler` / `Test-ProcessingCancellationRequested` — graceful Ctrl+C. Register at the start of long-running functions.

## FFmpeg / external tools (`src/helpers/CommonFunctions.ps1`)

- `Invoke-FFmpeg -Args $a` — thin CLI wrapper returning `{ExitCode, Output}`. Use instead of calling `ffmpeg` directly.
- `Invoke-FFmpegWithFallback -Args $a -InputPath $i -OutputPath $o` — ffmpeg with automatic re-encode, strip-audio, and libx264 fallback strategies.
- `Get-PreferredVideoEncoder` — detects NVENC/QSV hardware encoders with libx264 fallback.
- `Test-FFmpegAvailable` / `Test-ExifToolAvailable` / `Test-ImageMagickAvailable` — tool availability checks. Gate tool usage on these.
- `Invoke-ImageMagick -Args $a` — ImageMagick wrapper.

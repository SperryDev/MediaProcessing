# CLAUDE.md Context Reduction Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reduce CLAUDE.md from ~488 lines to ~250-260 lines by extracting pure reference sections into on-demand files under `docs/claude/`, keeping behavioral/constraint sections inline.

**Architecture:** Four reference sections (helper signatures, metadata fields, DestDir convention, MediaSource detection) are moved verbatim to `docs/claude/*.md` files. Each extracted section is replaced in CLAUDE.md with a 1-2 line pointer. No code changes — documentation restructure only.

**Tech Stack:** Markdown, PowerShell (line count verification only)

---

## File Map

| Action | File | Purpose |
|---|---|---|
| Create | `docs/claude/helper-reference.md` | Full helper function signatures by category |
| Create | `docs/claude/metadata-fields.md` | All exiftool field names, formats, write rules |
| Create | `docs/claude/dest-dir-convention.md` | -DestDir routing rules for converters + orchestrators |
| Create | `docs/claude/media-source-detection.md` | Get-MediaSource covered sources + detection notes |
| Modify | `CLAUDE.md` | Replace 4 sections with short pointers |

---

### Task 1: Create `docs/claude/helper-reference.md`

**Files:**
- Create: `docs/claude/helper-reference.md`

- [ ] **Step 1: Create the helper reference file**

Create `docs/claude/helper-reference.md` with the following content (extracted verbatim from CLAUDE.md's "Shared helper functions" section):

```markdown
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
```

- [ ] **Step 2: Commit**

```powershell
git add docs/claude/helper-reference.md
git commit -m "docs: extract helper function reference to docs/claude/helper-reference.md"
```

---

### Task 2: Create `docs/claude/metadata-fields.md`

**Files:**
- Create: `docs/claude/metadata-fields.md`

- [ ] **Step 1: Create the metadata fields reference file**

Create `docs/claude/metadata-fields.md` with the following content (extracted verbatim from CLAUDE.md's metadata field list):

```markdown
# Metadata Field Reference

> Authoritative field definitions live in `src/helpers/MetadataSchema.ps1` (`Get-MetadataFieldSchema`). Only pass field names from that schema to `Set-PendingMeta`. Field names are case-sensitive.

## Date fields (images + videos unless noted)

- `AllDates` — pseudo-tag: sets `DateTimeOriginal` + `CreateDate` + `MediaCreateDate` in one call
- `DateTimeOriginal` — primary capture date (images)
- `CreateDate` — fallback capture date
- `MediaCreateDate` — video creation date (videos only)
- `XMP:CreateDate`, `XMP:DateCreated`, `XMP-photoshop:DateCreated`
- `IPTC:DateCreated`, `IPTC:TimeCreated` — must be written as a pair
- `OffsetTime`, `OffsetTimeOriginal`, `OffsetTimeDigitized` — images only; never write to video files
- `SubSecDateTimeOriginal` — subsecond precision; images only
- `FileModifyDate`, `FileCreateDate`, `FileAccessDate` — filesystem timestamps

## Location fields

- `XMP-photoshop:City`, `XMP-iptcCore:City`, `IPTC:City`
- `XMP-photoshop:State`, `XMP-iptcCore:ProvinceState`, `IPTC:Province-State`
- `XMP-photoshop:Country`, `XMP-iptcCore:CountryName`, `IPTC:Country-PrimaryLocationName`
- `XMP-iptcCore:CountryCode`, `IPTC:Country-PrimaryLocationCode`

## Attribution fields

- `XMP:Creator`, `IPTC:By-line`, `EXIF:Artist`
- `XMP:Description`, `IPTC:Caption-Abstract`, `XMP-dc:Description`, `EXIF:ImageDescription`
- `XMP:Source`, `IPTC:Source`
- `XMP:Rights`, `EXIF:Copyright`
- `XMP:ImageUniqueID`, `XMP-dc:Identifier`

## Keywords & people (append-only via `-AppendKeywords` / `-AppendPeopleInImage`; never as raw Fields)

- `IPTC:Keywords`, `XMP:Subject` — keywords
- `XMP-iptcExt:PersonInImage` — people tags

## Rights / licensing (written by `Add-RightsFields`, not inline)

- `XMP-plus:DataMining#`, `XMP-xmpRights:Marked`, `XMP-plus:ImageFileConstraints`, `XMP-xmpRights:UsageTerms`

## Other

- `IPTC:CodedCharacterSet` — always `\x1b%G` (UTF-8)
- `XMP-crs:Temperature` — color temperature (integer Kelvin)
- `IPTCDigest=new` — set automatically by `Write-PendingMeta`; do not set manually

## Required value formats

- EXIF date: `YYYY:MM:DD HH:MM:SS` (colons in date part, space separator) — not ISO 8601, not dashes
- Timezone offset: `+HH:MM` or `-HH:MM` (must match `^[+-]\d{2}:\d{2}$`)
- IPTC date: `YYYYMMDD`; IPTC time: `HHMMSS+HHMM` or `HHMMSS-HHMM`

## Downstream consumer field requirements

### PhotoPrism
- `DateTimeOriginal` (EXIF) and `MediaCreateDate` (video) for timeline placement
- `GPSLatitude`/`GPSLongitude` for geo-clustering
- `XMP:Subject` / `IPTC:Keywords` for face and label tags
- Sidecar `.xmp` files must remain co-located with source files

### Microsoft Photos
- `DateTaken` (maps from `DateTimeOriginal`) for album grouping
- `FileModifyDate` / `FileCreateDate` for sort-order fallback
- `XMP-iptcExt:PersonInImage` for People tagging
- Filesystem timestamps must match EXIF dates (`Sync-FileDates` satisfies this)

### Adobe Lightroom
- `DateTimeOriginal` + `OffsetTimeOriginal` for capture time and timezone
- XMP sidecars (`.xmp`) for edits and ratings
- `IPTC:Keywords` / `XMP:Subject` for keyword panels
- `XMP:Rating` for star ratings
- `XMP:CreateDate` and `IPTC:DateCreated`+`IPTC:TimeCreated` must be consistent

## Guiding write rules

- Always write `DateTimeOriginal`, `CreateDate`, and `MediaCreateDate` together — use `AllDates` where applicable.
- Always write `OffsetTimeOriginal` alongside `DateTimeOriginal` when a timezone is known (images only).
- Always keep `FileModifyDate` in sync with `DateTimeOriginal` via `Sync-FileDates`.
- Never strip or overwrite existing XMP sidecar files unless explicitly replacing them.
- When writing GPS coordinates, always write `GPSLatitude`, `GPSLongitude`, `GPSLatitudeRef`, and `GPSLongitudeRef` together.
```

- [ ] **Step 2: Commit**

```powershell
git add docs/claude/metadata-fields.md
git commit -m "docs: extract metadata field reference to docs/claude/metadata-fields.md"
```

---

### Task 3: Create `docs/claude/dest-dir-convention.md`

**Files:**
- Create: `docs/claude/dest-dir-convention.md`

- [ ] **Step 1: Create the DestDir convention file**

Create `docs/claude/dest-dir-convention.md` with the following content:

```markdown
# `-DestDir` Output-Routing Convention

All pipeline converters and orchestrators support an optional (existing) or required (new) `-DestDir` parameter that redirects processed output to a different directory tree instead of writing back in-place.

## Converters (`Convert-MovToMp4`, `Convert-StillMedia`)

`-DestDir` is optional. When set, converted files are placed under `$DestDir` preserving their relative folder structure from `-Path`. Without it, files land alongside their sources (existing behaviour).

## `Repair-GalleryMedia` (library orchestrator)

`-DestDir` is optional. Processed files are written to `$DestDir/library`. Original source files are removed after successful write-back by the existing `Move-ChunkFilesToSource` cleanup logic.

## `Repair-SnapchatMedia` (special-purpose orchestrator)

`-DestDir` is **mandatory**. Processed files are written to `$DestDir/snapchat`. Original source files are explicitly removed after write-back. When called internally by `Repair-GalleryMedia`, pass the **root `$DestDir`** (not `$effectiveWriteBackRoot`) so Snapchat resolves its own subdir correctly via `Get-OrchestratorEffectivePath`.

## New orchestrators (required rule)

Every new orchestrator MUST declare `-DestDir` as a **mandatory** parameter (`[Parameter(Mandatory = $true)][string]$DestDir`). The orchestrator resolves its write-back root via `Get-OrchestratorEffectivePath -DestDir $DestDir -Pipeline '<PipelineName>'` (backed by `$script:PipelineSubdirMap` in `GlobalSettings.ps1`) — never inline `Join-Path $DestDir '<hardcoded-subdir>'`. Add the new pipeline name → subdir mapping to `$script:PipelineSubdirMap` first. Original files in source are removed after successful write-back. Gallery-type orchestrators that receive an external folder path use the leaf folder name as the subdir: e.g. `$DestDir/<Split-Path $GalleryPath -Leaf>`.

## Wire-through rule

When an orchestrator calls a converter step internally (in temp/RAM), do NOT pass `-DestDir` to the converter — the converter is processing the temp working copy and the orchestrator's own write-back handles final placement. `-DestDir` is only meaningful when a converter is called standalone by the user.
```

- [ ] **Step 2: Commit**

```powershell
git add docs/claude/dest-dir-convention.md
git commit -m "docs: extract DestDir convention to docs/claude/dest-dir-convention.md"
```

---

### Task 4: Create `docs/claude/media-source-detection.md`

**Files:**
- Create: `docs/claude/media-source-detection.md`

- [ ] **Step 1: Create the media source detection file**

Create `docs/claude/media-source-detection.md` with the following content:

```markdown
# `Get-MediaSource` Detection Patterns

Always check both the object-form and string-form of the `Software` field — CapCut/TikTok JSON arrives as either a parsed hashtable or a raw JSON string depending on whether `Expand-MetadataJsonStrings` has run.

## Covered sources

| Source | Detection method |
|---|---|
| Apple | Standard EXIF Software/Make fields |
| Instagram | Software field |
| CapCut | Software field (object or raw JSON string) |
| TikTok | Software field (including `transType`-only exports with no `TEEditor`/`publicMode`) |
| Facebook | `Software == 'Facebook'` |
| Chime | Filename prefix `cm-chat-media-` |
| Snapchat | Protobuf base64, match `Snapchat/` anywhere in decoded string — newer versions 13.50+ use a length-prefix wrapper |
| Ring | Software field |
| ScreenRecording | Detected via filename/metadata pattern |
| Screenshot | Detected via filename/metadata pattern |

## Notes

- Validate new detections against the SampleSet batch before committing.
- Never add ad-hoc `if ($meta.Software -eq '...')` checks outside `Get-MediaSource`.
- New sources go in `Get-MediaSource`; new filename prefixes go in `Get-MediaFilePrefix`.
```

- [ ] **Step 2: Commit**

```powershell
git add docs/claude/media-source-detection.md
git commit -m "docs: extract Get-MediaSource detection patterns to docs/claude/media-source-detection.md"
```

---

### Task 5: Trim CLAUDE.md — replace extracted sections with pointers

**Files:**
- Modify: `CLAUDE.md`

- [ ] **Step 1: Replace the "Shared helper functions" section**

In `CLAUDE.md`, find the section starting with:
```
## Shared helper functions — use these, do not re-implement
```
...through to the end of the FFmpeg/external tools subsection (ends just before `**JSON-batch workflow:**`).

Replace the entire block (approximately lines 121-242) with:

```markdown
## Shared helper functions — see [docs/claude/helper-reference.md](docs/claude/helper-reference.md)

Read that file before writing any new logic. Do not re-implement helpers that already exist. Categories: date parsing & EXIF, filename & media source, file system utilities, content hashing, batch JSON workflow, temp/RAM disk, geocoding, logging & progress, FFmpeg/external tools.
```

- [ ] **Step 2: Replace the downstream consumers + metadata fields sections**

In `CLAUDE.md`, find the "Downstream consumers" section (PhotoPrism, Microsoft Photos, Adobe Lightroom) and the "Metadata field compliance" + full field list that follows in "Required conventions".

Replace the downstream consumers section (approximately lines 18-31) with:

```markdown
## Downstream consumers

Files produced by this pipeline are consumed by **PhotoPrism**, **Microsoft Photos**, and **Adobe Lightroom**. See [docs/claude/metadata-fields.md](docs/claude/metadata-fields.md) for per-app field requirements and guiding write rules.
```

Replace the metadata field list block inside "Required conventions" (the long list of date fields, location fields, attribution fields, etc. — approximately lines 269-316) with:

```markdown
**Metadata field compliance:** The authoritative field definitions live in `src/helpers/MetadataSchema.ps1` (`Get-MetadataFieldSchema`). Only pass field names from that schema to `Set-PendingMeta`. Field names are case-sensitive. See [docs/claude/metadata-fields.md](docs/claude/metadata-fields.md) for the full field list and required value formats.

`Test-MetadataFieldCompliance -FieldName $n -Value $v -Schema $s` validates a value and returns `{Valid, Correctable, CorrectedValue, Reason}`. `Repair-ExifMetadata` calls this for every canonical field present in each batch record, auto-corrects what it can, and logs a `Warning` (EventType `MetadataViolation`) for anything non-compliant that requires manual review.
```

- [ ] **Step 3: Replace the `-DestDir` convention section**

In `CLAUDE.md`, find the `**\`-DestDir\` output-routing convention:**` block (approximately lines 453-459) and replace it with:

```markdown
**`-DestDir` output-routing convention:** See [docs/claude/dest-dir-convention.md](docs/claude/dest-dir-convention.md) for full routing rules for converters, `Repair-GalleryMedia`, `Repair-SnapchatMedia`, new orchestrators, and the wire-through rule.
```

- [ ] **Step 4: Replace the `Get-MediaSource` detection patterns section**

In `CLAUDE.md`, find the `**\`Get-MediaSource\` detection patterns:**` block (approximately lines 487-488) and replace it with:

```markdown
**`Get-MediaSource` detection patterns:** See [docs/claude/media-source-detection.md](docs/claude/media-source-detection.md) for the full source list and detection notes. Never add ad-hoc source checks outside `Get-MediaSource`.
```

- [ ] **Step 5: Verify line count reduction**

```powershell
(Get-Content "f:\PsScripts\CLAUDE.md" | Measure-Object -Line).Lines
```

Expected: ~250-270 lines (down from 488).

- [ ] **Step 6: Commit**

```powershell
git add CLAUDE.md
git commit -m "docs: slim CLAUDE.md — replace 4 reference sections with pointers to docs/claude/"
```

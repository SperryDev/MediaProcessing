# Core steps: behaviour reference

Source of truth for the C# port. Paths are relative to the worktree root. Tags: `[keep]` preserve, `[change]` intentionally differ in C#, `[bug]` defect in the PowerShell version that C# must not copy. Line numbers refer to the files on this branch.

## Rename-Files.ps1

### Shared record mapping
- [change] `Get-RenameRecord` maps `resolvedPath` to `SourceFile` and copies EXIF date fields (`DateTimeOriginal`, `CreateDate`, `MediaCreateDate`, `AllDates`, `ModifyDate`, `XMP:CreateDate`, `XMP:DateCreated`, `FileModifyDate`), `UserComment`, `Make`, `instagramBatch`, `pHashRole`, `pHashGroup`, `metaDate`, `originalFileDate`, `captureMode`, `artStatus` — `src/steps/Rename-Files.ps1:27-62` C#: the library store replaces the batch JSON.
- [change] `Source` falls back to `Get-MediaSource(originalMeta, originalFileName)` only when `AllowSourceFallback` is set; Videos and Photos pass true, Screenshots does not — `src/steps/Rename-Files.ps1:37`, `:130`, `:305`, `:473` C#: implementation detail, not behaviour.
- [change] Each rename function resolves relative `resolvedPath` against `BasePath`, drops files that do not exist, and rewrites `resolvedPath` to the absolute path — `src/steps/Rename-Files.ps1:121-131`, `:297-306`, `:465-474` C#: the library store replaces the batch JSON.

### pHash suffix
- [keep] Role `original` → `-original` — `src/steps/Rename-Files.ps1:72`
- [keep] Role `edit` in a group with more than one edit → `-edit-N` (N counts per group from 1); otherwise `-edit` — `src/steps/Rename-Files.ps1:74-81`
- [keep] Any other role → no suffix — `src/steps/Rename-Files.ps1:84`

### Rename-Videos
- Inputs: batch JSON or folder scan. Outputs: `Renamed`, `Skipped`, `Errors`, `Details`, `BatchJsonPath`.
- [change] Only video extensions; Live Photo pairs skipped — `src/steps/Rename-Files.ps1:140-152` C#: one pass or one planner replaces several.
- [keep] Date = EXIF date via `Get-ExifDateFromRow`, else `Get-FallbackDate` — `src/steps/Rename-Files.ps1:154-155`
- [keep] Prefix from `Get-MediaFilePrefix('video', ...)`; pipeline hint is the source only when `artStatus = art` and source is Snapchat/TikTok/Instagram, else `gallery` — `src/steps/Rename-Files.ps1:201-203`
- [keep] Instagram with a batch name → prefix `<batch>_VID` — `src/steps/Rename-Files.ps1:204-206`
- [keep] Name = `<prefix>_<yyyy-MM-dd>_<seq:D2>` + pHash suffix + upper-case extension; default `VideoSeqDigits` 2 — `src/steps/Rename-Files.ps1:207-210`, `:96`
- [keep] Sequence is shared across prefixes for one date, ordered by `DateTaken` — `src/steps/Rename-Files.ps1:179-193`, `:242`
- [keep] Target equal to current path → Skipped (`AlreadyNamed`); sequence still advances — `src/steps/Rename-Files.ps1:213-219`
- [keep] On-disk collision → ` (n)` before the extension — `src/steps/Rename-Files.ps1:223-227`
- [change] Only the batch is updated: `updatedFileName`, step `renamed`. No file is moved in this function — `src/steps/Rename-Files.ps1:233-240` C#: the library store replaces the batch JSON.
- [keep] Empty input → zero counts, returns batch path — `src/steps/Rename-Files.ps1:163-166`
- [change] Batch write failure is swallowed into Verbose output; C# should surface it — `src/steps/Rename-Files.ps1:254`

### Rename-Photos
- [change] Only image extensions; Live Photo pairs skipped; `UserComment = 'Screenshot'` skipped (Rename-Screenshots owns them) — `src/steps/Rename-Files.ps1:321-327` C#: one pass or one planner replaces several.
- [keep] Prefix from `Get-MediaFilePrefix('image', Extension, Source, Make, CaptureMode, ArtStatus, Pipeline)`; Instagram with batch name → `<batch>_IMG` — `src/steps/Rename-Files.ps1:332-338`
- [keep] Name = `<prefix>_<date>_<seq:D3>` + pHash suffix + upper-case extension; default `ImageSeqDigits` 3 — `src/steps/Rename-Files.ps1:378-380`, `:273`
- [keep] Groups by `DateString, Prefix`; sequence restarts per group — `src/steps/Rename-Files.ps1:358`, `:369-370`
- [keep] Collision → ` (n)` suffix — `src/steps/Rename-Files.ps1:391-397`

### Rename-Screenshots
- [keep] Only images with `UserComment = 'Screenshot'` — `src/steps/Rename-Files.ps1:479-480`
- [keep] Name = `SCREEN_SHOT_<yyyy-MM-dd>_<seq:D3>` + upper-case extension; sequence per date — `src/steps/Rename-Files.ps1:507-516`
- [change] Action recorded `BatchOnly` / `DeferredToCopyBack`; file renamed later at write-back — `src/steps/Rename-Files.ps1:536` C#: the library store replaces the batch JSON.
- [change] `Renamed` is incremented at queue time, not at commit — `src/steps/Rename-Files.ps1:535`

### Rename-LivePhotos
- [keep] Pairs from `Get-LivePhotoPairs` (UUID plus filename match) — `src/steps/Rename-Files.ps1:598-612`
- [keep] Pairs whose image already starts with `LIVE_` are skipped — `src/steps/Rename-Files.ps1:609`
- [change] Date = video `metaDate` via `ConvertFrom-ExifDateString`, fallback `Get-FallbackDate` — `src/steps/Rename-Files.ps1:619-622` C#: one pass or one planner replaces several.
- [keep] Name = `LIVE_<date>_<seq:D2>`; image and video share the base name and keep their own extensions — `src/steps/Rename-Files.ps1:632-634`
- [keep] Sequence advances while either target exists on disk — `src/steps/Rename-Files.ps1:635-640`
- [change] Orphan pass (`Find-OrphanedLivePhotoPairsByMeta`); date from image `metaDate`, then video `metaDate`, then fallback — `src/steps/Rename-Files.ps1:676-688` C#: one pass or one planner replaces several.
- [bug] Main pass and orphan pass each start `$seq` at 1 per date and check only the disk. Nothing is renamed on disk during the run, so the orphan pass can assign names the main pass already planned (`LIVE_<date>_01` and so on). C# needs a shared planned-name registry — `src/steps/Rename-Files.ps1:632-640` vs `:694-706`
- [keep] Planned pairs recorded in `PairedPaths` so the orphan pass skips them — `src/steps/Rename-Files.ps1:662-663`
- [keep] Orphan pairing: ContentIdentifier match (Pass A), or capture times within 5 seconds in the same directory (Pass B) — `src/helpers/core/CommonFunctions.ps1:1877`
- [keep] MOV without `StillImageTime` is not paired (test `tests/local/local.steps.rename-files.tests.ps1:900`); times more than 5 s apart not paired (`:875`); LIVE_ files not renamed twice (`:925`)

### Prefix rules (rename-files tests)
- [keep] Snapchat photo → `SNAP_IMG_` (`tests/local/local.steps.rename-files.tests.ps1:522`)
- [keep] Instagram photo → `INSTA_IMG_` (`:570`); posts batch → `INSTA_POSTS_IMG_` (`:614`)
- [change] Camera image → `CAM_IMG_` (`:196`); non-camera → `IMG_` (`:233`); screenshot skipped by Photos (`:270`); `SCREEN_SHOT_` (`:304`) C#: one pass or one planner replaces several.

## ConvertMovToMp4.ps1

- Inputs: batch JSON or folder; `DeleteOriginal`, `ThrottleLimit` (default 4), `DestDir`, `SkipInternalCopy`, `SkipPassthrough`, `GpuSettings`. Outputs: `Converted`, `Failed`, `Deleted`, `BytesSaved`, `Details`, `Failures`, `TempPath`, `RamDiskCreated`, `BatchJsonPath`.
- [change] Candidates: `resolvedPath` ends `.mov` (case-insensitive), not `LIVE_`-prefixed, exists — `src/steps/ConvertMovToMp4.ps1:142-151` C#: one pass or one planner replaces several.
- [change] No candidates: zero counts; copy every file to `DestDir` unless `SkipPassthrough`; batch JSON copied but stays at its path — `src/steps/ConvertMovToMp4.ps1:154-190` C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [keep] Staging: unless `SkipInternalCopy`, sources copied to a temp allocation sized from total MOV bytes, multiplier 1.2 — `src/steps/ConvertMovToMp4.ps1:192-206`
- [keep] Encoder: `GpuSettings.videoEncoder` first, else `VideoEncoderPreference`, else `libx264` — `src/steps/ConvertMovToMp4.ps1:212-220`
- [keep] ffmpeg args: encoder args, `-c:a aac`, `-map_metadata 0`, `-movflags +faststart`, `-y` — `src/steps/ConvertMovToMp4.ps1:255`
- [change] Output = same base with `.mp4`; with `DestDir`, relative folder structure kept — `src/steps/ConvertMovToMp4.ps1:231-247` C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [keep] Parallel when more than one item (`ForEach-Object -ThrottleLimit`) — `src/steps/ConvertMovToMp4.ps1:273-311`
- [keep] Artwork copied source → output in one exiftool run (`-tagsFromFile ... -Artwork`) — `src/steps/ConvertMovToMp4.ps1:313-335`
- [change] Artwork argfile written to `$env:TEMP`, not the scratch location rule — `src/steps/ConvertMovToMp4.ps1:326`
- [change] Failure: `corrupt = true`, `corruptReason = "conversion failed: <reason> (strategy: ...)"` — `src/steps/ConvertMovToMp4.ps1:345-356` C#: a failure delivers or keeps the source and records an error.
- [keep] Success: `updatedFileName`, `resolvedPath` = output, step `converted` — `src/steps/ConvertMovToMp4.ps1:369-375`
- [change] Output name collision → ` (n)` in the same folder — `src/steps/ConvertMovToMp4.ps1:45-56` C#: quarantine and duplicates live under the destination, with _001 collisions.
- [change] `BytesSaved` = source size minus output size — `src/steps/ConvertMovToMp4.ps1:81`, `:366` C#: the library store replaces the batch JSON.
- [keep] `DeleteOriginal`: source removed after move; delete failure only logged to Verbose and not counted — `src/steps/ConvertMovToMp4.ps1:72-75`, `:368`
- [bug] `$ModelReserveBytes` is passed to the temp allocation but is not a parameter or variable here, so it is always `$null` — `src/steps/ConvertMovToMp4.ps1:194`
- [change] Batch write only when records changed; write failure swallowed to Verbose — `src/steps/ConvertMovToMp4.ps1:382-386`
- Tests (`tests/local/local.steps.video-conversion.tests.ps1`): batch input converts MOVs (`:70`); ffmpeg failure marks row corrupt (`:132`); `SkipInternalCopy` converts in place without temp (`:266`); NVENC auto-selected (`:326`); `VideoEncoderPreference` overrides (`:336`)

## ConvertRawToDng.ps1

- Inputs: batch JSON or folder; `DeleteOriginal`, `ThrottleLimit` (default `max(ProcessorCount-2, 1)`), `DestDir`, `SkipPassthrough`. Outputs: `Converted`, `Skipped`, `Failed`, `BytesSaved`, `SpaceSaved`, `Failures`, `BatchJsonPath`.
- [keep] Proprietary RAW only: `cr2 cr3 nef arw raf orf rw2 pef srw`; native DNG untouched — `src/steps/ConvertRawToDng.ps1:95`
- [change] Skips records with step `converted-dng` and records flagged `corrupt` — `src/steps/ConvertRawToDng.ps1:108-111` C#: the library store replaces the batch JSON.
- [keep] Output = source base name + `.dng` in the same folder — `src/steps/ConvertRawToDng.ps1:170-172`
- [keep] Camera key = `"<make>|<model>"` after `Normalize-CameraMake` / `Normalize-CameraModel`; trimmed raw values if no match — `src/steps/ConvertRawToDng.ps1:175-190`
- [keep] Per-camera pp3 from `Resolve-BatchCameraProfiles`; generic profile when none — `src/steps/ConvertRawToDng.ps1:159`, `:191-196`. The three-file threshold is stated in the header (`:9`) and was not verified (helper not read).
- [change] RawTherapee call: `-d -p <pp3> -c <src> -o <out>`, one thread per call — `src/steps/ConvertRawToDng.ps1:228`, `:247` C#: implementation detail, not behaviour.
- [change] Success: `BytesSaved += max(0, originalSize - newSize)`; `updatedFileName` set; step `converted-dng` — `src/steps/ConvertRawToDng.ps1:282-318` C#: the library store replaces the batch JSON.
- [change] Failure: `corrupt = true`, `corruptReason = "RawTherapee DNG conversion failed: <last 3 output lines>"` — `src/steps/ConvertRawToDng.ps1:325-333` C#: a failure delivers or keeps the source and records an error.
- [keep] `DeleteOriginal` removes the RAW after success; failure logged as Warning — `src/steps/ConvertRawToDng.ps1:288-295`
- [bug] With `DestDir`, the DNG is moved but `resolvedPath` is not updated, so later steps still point at the old location — `src/steps/ConvertRawToDng.ps1:297-312`
- [change] Final batch write is not in `try`; a write error ends the step — `src/steps/ConvertRawToDng.ps1:342-346`
- Tests: `tests/local/local.steps.convert-raw-to-dng.tests.ps1` (14 tests; not itemised here). RawTherapee-absent skip, CR2/NEF conversion, `-o`/`-j`/`-c` args, default `RawJpegQuality` 90 and failure recording are in `tests/local/local.steps.convert-still-media.tests.ps1:592`, `:636`, `:658`, `:680`, `:708`, `:729`

## ConvertStillMedia.ps1

- Inputs: batch JSON or folder; `DeleteOriginal`, `ThrottleLimit`, `JpegQuality` (90), `RawJpegQuality` (90), `Skip*` switches, `DestDir`, `SkipPassthrough`. Outputs: `Converted`, `Skipped`, `MetadataOnly`, `Failed`, `Errors`, `BytesSaved`, `SpaceSaved`, `Details`, `Failures`, `BatchJsonPath`.
- [keep] Needs ImageMagick or ffmpeg, else throw; ImageMagick absent → warning, image formats skipped — `src/steps/ConvertStillMedia.ps1:79-84`
- [keep] Targets: JPEG→JPEG, WebP→WebP, PNG→PNG, TIFF→TIFF (same-extension re-encode); BMP→PNG, HEIC/HEIF→JPEG (format change); RAW via RawTherapee; DNG skipped — `src/steps/ConvertStillMedia.ps1:1-15`; selection in `src/helpers/core/ImageConversionUtilities.ps1:53`
- [change] Records with step `converted-image` skipped — `src/steps/ConvertStillMedia.ps1:131-132` C#: the library store replaces the batch JSON.
- [keep] HEIC with `captureMode` `hdr` or `proraw` is not re-encoded: `imageProcessingMode = metadata-only`, reason set, action `MetadataOnly` — `src/steps/ConvertStillMedia.ps1:135-156`
- [keep] Display-P3 sources get a P3→sRGB ImageMagick transform for jpeg, webp, png, bmp, tiff — `src/steps/ConvertStillMedia.ps1:249-261`
- [change] JPEG and PNG stills (not Display P3) are encoded with cjxl `--quality 90 --effort 7` (JPEG with `--lossless_jpeg=0`) and named `.JXL`. HEIC quality comes from `JpegQuality`. C#: `src/Conversion/src/MediaConverter.cs`. PowerShell (old): `src/steps/ConvertStillMedia.ps1:255-267`
- [change] Same-extension re-encode writes `<base>.converting.tmp.<ext>`, then replaces the original — `src/steps/ConvertStillMedia.ps1:243`, `:497-499` C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] Re-encode is committed even when output is not smaller (test `tests/local/local.steps.convert-still-media.tests.ps1:306`) C#: a failure delivers or keeps the source and records an error.
- [bug] Comment at `:242` says "commit only if smaller". Code and test commit always. The comment is wrong.
- [bug] Same-extension commit runs `Remove-Item` on the original before `Rename-Item` moves the temp file into place. If the rename fails, the only copy is already deleted — `src/steps/ConvertStillMedia.ps1:497-499`
- [change] Format change: output `<base>.<newExt>`; collision with another file → ` (n)` — `src/steps/ConvertStillMedia.ps1:238-240`, `:459-472` C#: quarantine and duplicates live under the destination, with _001 collisions.
- [keep] Format change with `DeleteOriginal` removes the source after commit — `src/steps/ConvertStillMedia.ps1:523-526`
- [change] Failure: `corrupt = true`, `corruptReason = "still image conversion failed: <reason>"`; partial output deleted — `src/steps/ConvertStillMedia.ps1:437-445` C#: a failure delivers or keeps the source and records an error.
- [change] Metadata copy: one exiftool argfile, `-tagsFromFile <src> -all:all`, and for ImageMagick output `-XMP-photoshop:ICCProfile=<sRGB name>` — `src/steps/ConvertStillMedia.ps1:378-402` C#: implementation detail, not behaviour.
- [change] Metadata argfile written to `$env:TEMP` — `src/steps/ConvertStillMedia.ps1:393`
- [change] Success fields: `fileSizeInKb = max(1, ceil(bytes/1024))`, `originalEncoding`, `newEncoding`, step `converted-image`; `updatedFileName` and `resolvedPath` only for format change — `src/steps/ConvertStillMedia.ps1:577-591` C#: the library store replaces the batch JSON.
- [change] Per-type table emitted as `ConversionSummaryTable` — `src/steps/ConvertStillMedia.ps1:632-663` C#: the library store replaces the batch JSON.
- Tests (`tests/local/local.steps.convert-still-media.tests.ps1`): throws with neither tool (`:95`); PNG skipped without ImageMagick (`:108`); HDR HEIC metadata-only (`:175`); DNG skipped (`:210`); no duplicate `converted-image` step on rerun (`:413`); tool failure marks corrupt (`:445`); `BatchJsonPath` always present (`:532`)

## AddEmbeddedThumbnail.ps1

- Inputs: batch JSON or folder; `MaxSize` (500), `JpegQuality` (80), `Force`, `ThrottleLimit` (4), `GpuSettings`. Outputs: `Total`, `EmbeddedImages`, `EmbeddedVideos`, `Skipped`, `Failed`, `Details`, `BatchJsonPath`.
- [keep] Thumbable images: `.jpg .jpeg .webp .heic`; video: `.mp4`; PNG, DNG, BMP excluded — `src/steps/AddEmbeddedThumbnail.ps1:351-352`
- [change] Zero-byte check at `:114` still lists `.png` and `.dng`, which can never reach it (dead branch). C# should not port it.
- [change] Records with step `thumbnailed` skipped unless `Force` — `src/steps/AddEmbeddedThumbnail.ps1:93-97` C#: the library store replaces the batch JSON.
- [change] Source path = `sourcePath` + (`updatedFileName` or `originalFileName`) if it exists, else `resolvedPath` — `src/steps/AddEmbeddedThumbnail.ps1:99-107` C#: implementation detail, not behaviour.
- [bug] Zero-byte check (`:113-117`) covers only `.jpg/.jpeg/.png/.dng`. Zero-byte `.webp`, `.heic`, `.mp4` go to the tools and fail there instead of being reported `skipped-invalid`.
- [change] Zero-byte or unreadable source → `skipped-invalid`, reason `Zero-byte or unreadable file` — `src/steps/AddEmbeddedThumbnail.ps1:166-185` C#: implementation detail, not behaviour.
- [keep] HEIC goes to ImageMagick only when libvips and ImageMagick are both present; otherwise libvips — `src/steps/AddEmbeddedThumbnail.ps1:118-123`, `:418-419`
- [keep] Image thumbnails: libvips batched per directory; ImageMagick per file as fallback — `src/steps/AddEmbeddedThumbnail.ps1:420-760`
- [keep] ImageMagick args: `-thumbnail <MaxSize>x<MaxSize>>` (shrink only), `-quality <JpegQuality>`, `-colorspace sRGB` — `src/steps/AddEmbeddedThumbnail.ps1:458-464`, `:479-485`
- [change] Video duration from `originalMeta.Duration` (TimeSpan) or `duration` field — `src/steps/AddEmbeddedThumbnail.ps1:132-142` C#: implementation detail, not behaviour.
- [change] Seek point: duration > 2 s → duration/2; duration ≤ 2 s → 40% of duration; unknown → 0 s with post-input seek — `src/steps/AddEmbeddedThumbnail.ps1:798-809` C#: implementation detail, not behaviour.
- [change] ffmpeg filter `scale=<MaxSize>:<MaxSize>:force_original_aspect_ratio=decrease` (fits inside box); `-frames:v 1 -vsync 0 -an -q:v 2` — `src/steps/AddEmbeddedThumbnail.ps1:816-831` C#: implementation detail, not behaviour.
- [keep] Retry ladder when no packets: post-input seek, `-fflags +genpts`, then software decode if hardware decode was used — `src/steps/AddEmbeddedThumbnail.ps1:841-849`
- [keep] Non-zero ffmpeg exit still accepted when a non-empty frame file exists (test `tests/local/local.steps.video-conversion.tests.ps1:919`)
- [keep] Embedding: one exiftool argfile; images `-ThumbnailImage<=<temp>`, MP4 `-CoverArt<=<temp>`, each with `-overwrite_original` — `src/steps/AddEmbeddedThumbnail.ps1:237-247`
- [keep] Updated count parsed from output lines matching `(\d+) image files? updated` — `src/steps/AddEmbeddedThumbnail.ps1:257-260`
- [bug] On partial exiftool failure, `Stamp-AddEmbeddedThumbnailStep` stamps the first N image records and then the first N video records, regardless of which actually failed. The `thumbnailed` token can land on a file that was not embedded — `src/steps/AddEmbeddedThumbnail.ps1:263-268`
- [keep] Embed failure reported via `ReportError` and counted in `Failed` — `src/steps/AddEmbeddedThumbnail.ps1:270-286`
- [change] Argfile and temp thumbnails written under `$env:TEMP` — `src/steps/AddEmbeddedThumbnail.ps1:397`, `:456`
- [change] Batch JSON written after embed — `src/steps/AddEmbeddedThumbnail.ps1:289` C#: the library store replaces the batch JSON.
- Tests (`tests/local/local.steps.video-conversion.tests.ps1`): libvips JPEG (`:532`); zero-byte skipped as invalid (`:551`); HEIC via ImageMagick when both present (`:609`); `thumbnailed` token skipped (`:721`); no-packet poster frames not a failure when both seeks yield none (`:868`); ffmpeg non-zero with output accepted (`:919`)

## Find-MediaDuplicates.ps1

- Inputs: batch JSON or folder; `DuplicatesFolder` (`Duplicates`), `ExistingHashes`. Outputs: `TotalFiles`, `DuplicateGroups`, `DuplicatesFound`, `DuplicatesMoved`, `FilesKept`, `BytesSaved`, `Errors`, `Details`, `BatchJsonPath`, `HashMap`.
- [change] Algorithm: `SHA256`; `SHA1` when free physical memory < 2 GB (2097152 KB) — `src/helpers/core/ContentHash.ps1:21-32` C#: content hashing and duplicate handling work differently inside.
- [change] Hash is over a metadata-stripped copy (exiftool); falls back to the original if exiftool fails — `src/helpers/core/ContentHash.ps1:37-46` C#: content hashing and duplicate handling work differently inside.
- [change] Stored `contentHash` reused only when `hashAlgorithm` matches; new hashes stored with `hashAlgorithm` — `src/steps/Find-MediaDuplicates.ps1:186-188`, `:204-207`, `:232` C#: content hashing and duplicate handling work differently inside.
- [keep] Candidates exclude records flagged `duplicate` — `src/steps/Find-MediaDuplicates.ps1:180`
- [change] Hash failure: counted in `Errors`, file left out of grouping — `src/steps/Find-MediaDuplicates.ps1:224-230` C#: content hashing and duplicate handling work differently inside.
- [keep] Group = two or more equal hashes; groups without a current-batch file are ignored — `src/steps/Find-MediaDuplicates.ps1:245-252`
- [change] A prior-chunk keeper always wins and is never moved; within a chunk the winner is a fold of `Select-DuplicateWinner` — `src/steps/Find-MediaDuplicates.ps1:257-263` C#: content hashing and duplicate handling work differently inside.
- [change] `Select-DuplicateWinner` order: true resolution metric over size proxy; more megapixels; lower format rank; larger file size; valid DateTimeOriginal; then lexicographic — `src/helpers/core/ContentHash.ps1:764-813`; tests `tests/local/local.steps.duplicate-detection.tests.ps1:146`, `:153`, `:160`, `:167` C#: content hashing and duplicate handling work differently inside.
- [change] Duplicates move to `<sourceRoot>/<DuplicatesFolder>/<relative path>`; relative path falls back to file name when rooted, `.`, `..` or containing `:` — `src/steps/Find-MediaDuplicates.ps1:280-284`; test `tests/local/local.steps.duplicate-detection.tests.ps1:232` C#: quarantine and duplicates live under the destination, with _001 collisions.
- [change] Moved record: `duplicate = true`, `duplicateOf`, `duplicateFolder`, `updatedFolder`, `resolvedPath = dest`, step `deduped` — `src/steps/Find-MediaDuplicates.ps1:299-306` C#: the library store replaces the batch JSON.
- [change] Keeper gets step `deduped` only when it comes from the current batch — `src/steps/Find-MediaDuplicates.ps1:320-325` C#: content hashing and duplicate handling work differently inside.
- [bug] `BytesSaved` adds the size of each moved file. A move on one volume frees nothing, so the name overstates the result — `src/steps/Find-MediaDuplicates.ps1:290-292`
- [change] Batch-level fields `duplicatesFolder`, `hashAlgorithm` written — `src/steps/Find-MediaDuplicates.ps1:340-342` C#: the library store replaces the batch JSON.
- [keep] Output `HashMap` carries keepers forward for cross-chunk runs — `src/steps/Find-MediaDuplicates.ps1:351-371`
- Tests (`tests/local/local.steps.duplicate-detection.tests.ps1`): identical content detected (`:126`); unique files not moved (`:176`); custom folder name (`:213`); second run does not re-move (`:344`); `Get-FileListBatch` skips Duplicates and Corrupt folders (`:367`, `:407`); duplicate records excluded from `Read-BatchJson` by default (`:647`)

## Find-NearDuplicates.ps1 and helpers/core/NearDuplicateDetection.ps1

- Inputs: batch JSON or folder; `DuplicatesFolder` (`Duplicates`), `HammingThreshold` (10), `HistogramCorrelationMin` (0.85), `LargeBucketThreshold` (500), `DisableParallel`. Outputs: `TotalFiles`, `CandidateFiles`, `SkippedNoResolution`, `LargeBucketsSearched`, `NearDuplicatesFound`, `NearDuplicateGroups`, `DuplicatesMoved`, `Errors`, `Details`, `BatchJsonPath`.
- [change] pHash library unavailable → zero counts and return — `src/steps/Find-NearDuplicates.ps1:28-40` C#: content hashing and duplicate handling work differently inside.
- [change] Candidates: not `corrupt`, `duplicate` or `blurMoved`; resolvable path; image extension — `src/steps/Find-NearDuplicates.ps1:52-56` C#: content hashing and duplicate handling work differently inside.
- [change] Records without `id` get a GUID — `src/steps/Find-NearDuplicates.ps1:90-93` C#: content hashing and duplicate handling work differently inside.
- [change] Skip reasons stored as `pHashSkipped`: `no-resolution`, `image-open-failed`, `pHash-failed`, `pHash-unavailable` — `src/steps/Find-NearDuplicates.ps1:117-179`, `:215` C#: content hashing and duplicate handling work differently inside.
- [change] Errors stored as `pHashError`; such files are not compared — `src/steps/Find-NearDuplicates.ps1:223`; `src/helpers/core/NearDuplicateDetection.ps1:24` C#: content hashing and duplicate handling work differently inside.
- [change] Bucket key = resolution metric rounded to nearest 0.5, formatted `F1` — `src/steps/Find-NearDuplicates.ps1:155` C#: content hashing and duplicate handling work differently inside.
- [bug] Bucket keys are culture-formatted strings (`F1`, `[double]` parse). Under a comma-decimal locale the adjacency lookup `bucketKey + 0.5` can miss. C# should use invariant culture or integer half-steps — `src/steps/Find-NearDuplicates.ps1:155`, `:247`
- [change] Each bucket is also compared with the bucket at `+0.5` — `src/steps/Find-NearDuplicates.ps1:247-248`, `:272-276` C#: content hashing and duplicate handling work differently inside.
- [change] Buckets above `LargeBucketThreshold` (500) use a BK-tree with radius `HammingThreshold` — `src/steps/Find-NearDuplicates.ps1:250-261`; `src/helpers/core/NearDuplicateDetection.ps1:342-363` C#: content hashing and duplicate handling work differently inside.
- [keep] Hamming distance ≤ 10 proceeds; above 10, a rotation check runs only when camera identity matches and DateTimeOriginal is within 30 days — `src/helpers/core/NearDuplicateDetection.ps1:28`, `:290-305`
- [keep] Camera identity = lower-cased `make|model` — `src/helpers/core/NearDuplicateDetection.ps1:234-242`
- [keep] Rotation match: rotated Hamming ≤ threshold, transposed dimensions within 0.02, histogram correlation ≥ 0.85 — `src/helpers/core/NearDuplicateDetection.ps1:48`, `:66-73`
- [keep] Rotation pairs: `pHashRole = rotation`, shared `pHashGroup`, both kept — `src/helpers/core/NearDuplicateDetection.ps1:118-129`; test `tests/local/local.steps.duplicate-detection.tests.ps1:1114`
- [keep] Histogram correlation < 0.85 rejects the pair — `src/helpers/core/NearDuplicateDetection.ps1:100`
- [keep] Dimension tolerance 0.02 (same or transposed). Width or height difference > 0.05 with coverage < 0.95 → `pHashRole = crop`, both kept — `src/helpers/core/NearDuplicateDetection.ps1:111-149`
- [change] EXIF vs decoded dimension mismatch → `dimensionMismatch = true` — `src/steps/Find-NearDuplicates.ps1:228-230`; test `tests/local/local.steps.duplicate-detection.tests.ps1:1162` C#: content hashing and duplicate handling work differently inside.
- [keep] Edit signal on either record (`Software` matching editor pattern, `History`, or `XMP:HistoryAction`): roles `edit`/`original` (or `ambiguous` when both); nothing moved — `src/helpers/core/NearDuplicateDetection.ps1:163-182`, `:195-216`; test `tests/local/local.steps.duplicate-detection.tests.ps1:1189`
- [keep] Otherwise the winner comes from `Select-DuplicateWinner`; loser gets `pHashRole = near-duplicate` and is moved — `src/helpers/core/NearDuplicateDetection.ps1:184-192`
- [change] Move target `<sourceRoot>/<DuplicatesFolder>/<relative path>`; on success loser gets `duplicate = true`, `duplicateOf`, `duplicateFolder`, `updatedFolder`, `resolvedPath` — `src/helpers/core/NearDuplicateDetection.ps1:259-270` C#: the library store replaces the batch JSON.
- [bug] Latent: `Commit-NearDuplicateMove` has no fallback for a rooted or `.` relative path (unlike `Find-MediaDuplicates`). `Join-Path` sits outside the `try`, so the exception escapes the step — `src/helpers/core/NearDuplicateDetection.ps1:259-262`
- [keep] Failed move → `MoveFailed` logged, `Errors++` — `src/helpers/core/NearDuplicateDetection.ps1:282-285`
- [change] Batch written at end — `src/steps/Find-NearDuplicates.ps1:281` C#: the library store replaces the batch JSON.
- Tests (`tests/local/local.steps.duplicate-detection.tests.ps1`): uniform pHash not an error (`:904`); pair detected and moved (`:976`); BK-tree for large buckets (`:1044`); rotation kept (`:1082`, `:1114`)

## CrossLibraryDedup.ps1 (with helpers/core/CrossBatchDuplicates.ps1)

- Inputs: previous library batch path, gallery batch path, `DuplicatesFolder`, `IsSubGallery`, pipeline stats, error handle. Outputs: `HasMatches`, `Matches`.
- [keep] Runs `Get-LibraryDuplicatesOfGallery`; if matches, `Move-GalleryDuplicatesFromLibrary` with `-SubGalleryWins` set from `IsSubGallery` — `src/steps/CrossLibraryDedup.ps1:22-29`
- [change] Stats accumulated: `LibraryDuplicatesMoved`, `LibraryMetadataTransferred`, `Errors` — `src/steps/CrossLibraryDedup.ps1:31-39` C#: content hashing and duplicate handling work differently inside.
- [change] Warning text hard-codes "Repair-GalleryMedia" — `src/steps/CrossLibraryDedup.ps1:55`
- [keep] Exception: error report entry (Hard, step 0), `Errors++`, then rethrow — `src/steps/CrossLibraryDedup.ps1:54-62`
- [change] Rethrow stops the pipeline; C# should decide whether this is fatal

## Copy-ToTemp.ps1 and Copy-Back.ps1

- [change] Zip sources extracted into a chunk folder in temp when temp is in use and a temp path exists — `src/steps/Copy-ToTemp.ps1:21-38` C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] Otherwise files copied to `TempAlloc.TempPath\<chunkFolder>` when `UseTemp`; copy failure or no resolvable files → in-place processing — `src/steps/Copy-ToTemp.ps1:42-63` C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] Copy-Back runs only when `UseTemp`, a chunk batch path is set, and `ChunkWorkDir` differs from `SourcePath` — `src/steps/Copy-Back.ps1:24` C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] Corrupt and duplicate roots: `EffectiveSourceRoot\<CorruptFolder>` and `EffectiveSourceRoot\<DuplicatesFolder>` — `src/steps/Copy-Back.ps1:26-27` C#: quarantine and duplicates live under the destination, with _001 collisions.
- [keep] Files moved back via `Move-ChunkFilesToSource` (`src/helpers/orchestrators/OrchestratorRuntime.ps1:427`); non-media files left to the later batch-cleanup step — `src/steps/Copy-Back.ps1:28-32`

## Check-Integrity.ps1

- Inputs: folder, batch JSON, `ExtensionsFixed` (for summary only). Outputs: counts `total`, `corrupt`, `clean`, `moved`; batch updates.
- [change] Quarantine folder = `<Path>\<CorruptFolder>`; corrupt files moved there keeping relative path — `src/steps/Check-Integrity.ps1:110`, `:303-313` C#: quarantine and duplicates live under the destination, with _001 collisions.
- [change] Flags: `corrupt = true`, `corruptReason`, `corruptFolder` (relative to `Path`) — `src/steps/Check-Integrity.ps1:270-271`, `:322-328` C#: the library store replaces the batch JSON.
- [change] Top-level batch `corruptFolder` written — `src/steps/Check-Integrity.ps1:337`; test `tests/local/local.steps.duplicate-detection.tests.ps1:531` C#: the library store replaces the batch JSON.
- [keep] Type from magic bytes: EBML `1A45DFA3` → video; `FFD8FF` → JPEG; PNG 8-byte signature; `II`/`MM` → TIFF-family image — `src/steps/Check-Integrity.ps1:155`, `:166`, `:170-171`, `:175`
- [keep] Zero-byte or missing file → corrupt — `src/steps/Check-Integrity.ps1:129`
- [change] Video check: `ffmpeg -v error -i <file> -f null -`; exit 0 = OK; 8 parallel workers — `src/steps/Check-Integrity.ps1:189-196` C#: implementation detail, not behaviour.
- [change] Video check calls `ffmpeg` from PATH directly, not the module FFmpeg wrapper — `src/steps/Check-Integrity.ps1:192`
- [change] Image check: HEIC needs `ftyp` at offset 4; DNG and TIFF need TIFF magic 42; WebP and PNG check header; others via System.Drawing — `src/steps/Check-Integrity.ps1:207-239` C#: implementation detail, not behaviour.
- [change] Live Photo pair: if either half is corrupt, both get `corrupt` with `paired with corrupted file (...)` — `src/steps/Check-Integrity.ps1:285-299` C#: implementation detail, not behaviour.
- [change] Quarantine `Move-Item` is not wrapped per file; one failure ends the loop — `src/steps/Check-Integrity.ps1:313`

## InvokeUnzipMedia.ps1

- Inputs: `Path`, `DestinationPath`. Outputs: `ZipsProcessed`, `FilesExtracted`, `DuplicatesMoved`, `Errors`, `Details`, `BatchJsonPath`.
- [keep] Finds `*.zip` recursively under `Path` — `src/steps/InvokeUnzipMedia.ps1:69`
- [keep] Entries written flat into `DestinationPath` using entry name; directory entries skipped — `src/steps/InvokeUnzipMedia.ps1:91-93`
- [keep] Name collision → `_001`, `_002`, ... before extension (`Resolve-FileCollision`, format `_{0:D3}`) — `src/steps/InvokeUnzipMedia.ps1:96`; `src/helpers/orchestrators/PipelineEngine.ps1:1152-1173`; test `tests/local/local.steps.zip-and-unzip.tests.ps1:134`
- [keep] Failed zip logged and counted; next zip still processed — `src/steps/InvokeUnzipMedia.ps1:120-130`
- [keep] Source zips are not deleted — `src/steps/InvokeUnzipMedia.ps1:84-119`
- [bug] Hash de-duplication lists every top-level file in `DestinationPath`, including files already there before the run. A pre-existing file can be moved to `duplicates` as a copy of an unrelated new file — `src/steps/InvokeUnzipMedia.ps1:135-146`
- [bug] `Move-Item -Force` into `duplicates\<name>` overwrites a same-named file already there, losing the earlier duplicate — `src/steps/InvokeUnzipMedia.ps1:155-157`
- [change] Content hash via `Get-ContentHashBatch`; first file in enumeration order kept — `src/steps/InvokeUnzipMedia.ps1:138-168` C#: content hashing and duplicate handling work differently inside.
- [change] Duplicates moved to `<DestinationPath>\duplicates`, created on demand — `src/steps/InvokeUnzipMedia.ps1:134`, `:152-154` C#: quarantine and duplicates live under the destination, with _001 collisions.
- [change] Batch produced by `Get-FileListBatch(DestinationPath)` — `src/steps/InvokeUnzipMedia.ps1:174` C#: the library store replaces the batch JSON.
- [keep] No zips → still returns batch and zero counts — `src/steps/InvokeUnzipMedia.ps1:72-79`
- Tests (`tests/local/local.steps.zip-and-unzip.tests.ps1`): no zips → zero (`:71`); two zips colliding keep both (`:134`); identical files to `duplicates` (`:153`); unique files stay (`:170`); empty zip (`:206`)

## Invoke-OutputLayout.ps1

- Inputs: batch JSON, `DestDir`, `OutputLayout`, `Path`. Outputs: `SidecarsWritten`, `Skipped`, `Errors`, `OutputLayout`, `SidecarFormat`.
- [change] Layout priority: `-OutputLayout` → `Global-Batch.json` `processing.outputLayout` → `buildSidecar` (true → PhotoPrism, false → None) → default `PhotoPrism` — `src/steps/Invoke-OutputLayout.ps1:89-112` C#: small intentional difference.
- [keep] Layout → format: `PhotoPrism`/`Flat` → `Xmp`; `Lightroom` → `XmpAndGoogleJson`; `GooglePhotos` → `GooglePhotosJson`; `MicrosoftPhotos`/`ByMode`/`None` → none — `src/steps/Invoke-OutputLayout.ps1:114-120`
- [change] `buildSidecar` fallback (`:101-104`) exists for backward compatibility. Under the CLAUDE.md rule, do not port it without user approval; fix the stored data instead
- [keep] Records with `corrupt` or `duplicate` skipped — `src/steps/Invoke-OutputLayout.ps1:145`
- [keep] With `-Path`: final path = `Path\<folder>\<updatedFileName or originalFileName>`; folder is `updatedFolder`/`originalFolder` only for `ByMode`, otherwise flat under `Path` — `src/steps/Invoke-OutputLayout.ps1:147-159`
- [change] Without `-Path`: `resolvedPath` used — `src/steps/Invoke-OutputLayout.ps1:162` C#: the library store replaces the batch JSON.
- [change] Missing final file → skipped — `src/steps/Invoke-OutputLayout.ps1:165-169` C#: a failure delivers or keeps the source and records an error.
- [change] `resolvedPath` replaced in memory with the final path so sidecars land beside the file — `src/steps/Invoke-OutputLayout.ps1:173` C#: the library store replaces the batch JSON.
- [bug] Flat layouts (`.` folder) do no collision check: two records with the same final filename overwrite each other's sidecar — `src/steps/Invoke-OutputLayout.ps1:150-159`, `:187-196`
- [change] Any sidecar-writer exception counts as one error for the whole batch; partial failures are not counted per file — `src/steps/Invoke-OutputLayout.ps1:185-204`

## Sync-StackMetadata.ps1

- Inputs: folder, batch JSON. Outputs: `TotalGroups`, `Synced`, `Errors`, `BatchJsonPath`.
- [keep] Records grouped by `pHashGroup`; groups under two members ignored — `src/steps/Sync-StackMetadata.ps1:24-32`, `:48`
- [keep] Group winner = fold of `Select-DuplicateWinner` — `src/steps/Sync-StackMetadata.ps1:51-54`
- [keep] Source metadata = winner's `updatedMeta`, else `originalMeta` — `src/steps/Sync-StackMetadata.ps1:56-58`
- [keep] Synced fields (17): `DateTimeOriginal`, `CreateDate`, `MediaCreateDate`, `XMP:DateCreated`, `IPTC:DateCreated`, `IPTC:TimeCreated`, `XMP:Source`, `IPTC:Source`, `XMP:Creator`, `IPTC:By-line`, `XMP:Description`, `IPTC:Caption-Abstract`, `GPSLatitude`, `GPSLongitude`, `GPSLatitudeRef`, `GPSLongitudeRef`, `XMP:Subject` — `src/steps/Sync-StackMetadata.ps1:38-44`
- [keep] Field skipped on a member when already present and non-empty in `pendingMeta`, else `updatedMeta`, else `originalMeta` — `src/steps/Sync-StackMetadata.ps1:61-92`
- [keep] Queued via `Set-PendingMeta`; empty and null values not queued — `src/steps/Sync-StackMetadata.ps1:104-111`
- [bug] Line 28 `-not $rec.PSObject.Properties.Name -contains 'pHashGroup'` parses as `(-not ...) -contains ...` and is always false. The filter works only through the second clause (`-not $rec.pHashGroup`). Correct form: `-not ($rec.PSObject.Properties.Name -contains 'pHashGroup')` — `src/steps/Sync-StackMetadata.ps1:28`
- [keep] Batch written after sync — `src/steps/Sync-StackMetadata.ps1:123`
- [change] Sync runs over every pHash group, including `rotation`, `crop` and `edit` roles, not only true duplicates. C# should confirm which roles share metadata — `src/steps/Sync-StackMetadata.ps1:46-48`; roles set in `src/helpers/core/NearDuplicateDetection.ps1:118-189`

## Invoke-SessionBackfill.ps1

- Inputs: folder, batch JSON, `SessionWindowHours` (6), `GpsInterpolationMaxMinutes` (30). Outputs: `SessionsFound`, `FilesBackfilled`, `GpsInterpolated`, `Errors`, `BatchJsonPath`.
- [change] Eligible records from `Get-EligibleBatchRecords`; sorted by `originalFolder`, then `originalFileName` — `src/steps/Invoke-SessionBackfill.ps1:33`, `:59-62` C#: one pass or one planner replaces several.
- [change] Sessions are built in filename order, split on folder change, key change, or capture-time gap > 6 h. Filename order is not capture-time order; C# should sort by capture time within a folder — `src/steps/Invoke-SessionBackfill.ps1:59-95`
- [keep] Sessions need at least two records — `src/steps/Invoke-SessionBackfill.ps1:101`
- [change] Donors ordered by descending richness (`Get-RecordRichnessScore`) — `src/steps/Invoke-SessionBackfill.ps1:106-109` C#: one pass or one planner replaces several.
- [keep] Target fields checked: `OffsetTimeOriginal`, `LensModel`, `FocalLengthIn35mmFormat`, and `Creator` (both `XMP:Creator` and `IPTC:By-line` empty) — `src/steps/Invoke-SessionBackfill.ps1:126-131`
- [bug] Donor fill: the `break` statements are inside a `switch` inside `foreach ($donor)`. `break` leaves only the switch, so the donor loop continues and later (less rich) donors overwrite the value already chosen. Effective rule: the least-rich donor that has the field wins — `src/steps/Invoke-SessionBackfill.ps1:134-177`, specifically `:143`, `:154`, `:161`, `:172`
- [change] `LensModel` donor also supplies `FocalLengthIn35mmFormat` when present — `src/steps/Invoke-SessionBackfill.ps1:146-155` C#: one pass or one planner replaces several.
- [keep] `Creator` fill writes both `XMP:Creator` and `IPTC:By-line` — `src/steps/Invoke-SessionBackfill.ps1:164-173`
- [keep] Queued via `Set-PendingMeta` and `Add-BackfilledField` — `src/steps/Invoke-SessionBackfill.ps1:180-185`
- [keep] GPS interpolation: interior record without GPS, neighbours with GPS; time gap must be ≤ 2 × `GpsInterpolationMaxMinutes` (60 min) — `src/steps/Invoke-SessionBackfill.ps1:195-207`
- [keep] Neighbour distance must be ≤ 5000 m (Haversine returns metres) — `src/steps/Invoke-SessionBackfill.ps1:208-209`; `src/helpers/core/GeocodingCache.ps1:151-166`
- [keep] Interpolation weight = time fraction between neighbours, clamped to [0,1]; 0.5 when times equal — `src/steps/Invoke-SessionBackfill.ps1:214-217`
- [change] Interpolated GPS adds keywords `pipeline:gps-estimated:interpolated` and `pipeline:backfill`; sets `gpsInterpolated = true` — `src/steps/Invoke-SessionBackfill.ps1:220-227` C#: implementation detail, not behaviour.

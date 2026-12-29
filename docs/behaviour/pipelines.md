# Pipeline behaviour: gallery, subgallery, snapchat, instagram, tiktok

Source of truth: the PowerShell module under `src/`. Paths are relative to the repo root. Tags: `[keep]` preserve in C#, `[change]` intentional difference, `[bug]` defect to fix or not copy. Test references are to files under `tests/`.

## Entry point

- [keep] `-Pipeline` is validated to `gallery, subgallery, snapchat, instagram, tiktok` (`src/Repair-MediaFiles.ps1:8`).
- [keep] Default DestDir is `MyDocuments\MediaProcessing` (`src/Repair-MediaFiles.ps1` default parameter block).
- [keep] `tiktok` reads `SourcePath\user_data_tiktok.json` (`src/Repair-MediaFiles.ps1` pipeline switch, `tiktok` branch).
- [keep] `subgallery` gallery name is `GalleryName`, or the leaf of `SourcePath` when unset (`src/Repair-MediaFiles.ps1`).

## Shared orchestrator lifecycle

- [change] Run start order: Initialize-DestDir, Initialize-ErrorReport, New-PipelineBatch, logging, optional temp allocation, Resolve-PipelineParameters, Invoke-ModelPreflight, Get-PipelineCapabilities, Suspend-FolderIndexing (`src/helpers/orchestrators/OrchestratorRuntime.ps1:9-135`). C#: small intentional difference.
- [keep] Capability check throws when ExifTool is missing (`src/helpers/orchestrators/PipelineUtilities.ps1:17-67`).
- [change] Run end: resume indexing, remove Defender exclusions, save temp on failure, remove temp, clear progress and cancel handler (`src/helpers/orchestrators/OrchestratorRuntime.ps1:137-191`). C#: a failure delivers or keeps the source and records an error.
- [bug] `Save-TempFolderOnFailure` copies with `-Force`, overwriting files already under `source/<subdir>` (`src/helpers/orchestrators/OrchestratorRuntime.ps1:320`). Violates never-overwrite.
- [change] `Copy-PipelineSourceFiles` renames on collision with ` (n)` suffix (`src/helpers/orchestrators/OrchestratorRuntime.ps1:349-418`). C#: quarantine and duplicates live under the destination, with _001 collisions.
- [change] `Invoke-OrchestratorStep` rethrows unless `ContinueOnError` (`src/helpers/orchestrators/PipelineUtilities.ps1:122-202`). C#: a failure delivers or keeps the source and records an error.
- [change] Step order inside `Invoke-MediaPipeline`: Find-MediaDuplicates, Repair-FileExtensions, Check-Integrity, Repair-ExifMetadata, rename Photos/Screenshots/Videos/LivePhotos, optional Detect-BlurImages, Find-NearDuplicates, Classify-SceneMedia, Detect-ArtMedia, Detect-OutfitMedia, Detect-NsfwImages, Enrich-MediaMetadata, Invoke-AiEnrichment, Write-MediaMetadata, Sync-StackMetadata, Invoke-SessionBackfill, Add-EmbeddedThumbnail, Convert-MovToMp4, Convert-StillMedia, Detect-ArtMedia (`src/helpers/orchestrators/PipelineEngine.ps1:734-943`). C#: one pass or one planner replaces several.
- [bug] Detect-ArtMedia runs twice when `CanDetectArt` is true: once in analysis steps (`src/helpers/orchestrators/PipelineEngine.ps1:330`, with ArtProvider and ArtThrottleLimit) and again in write/conversion steps (`src/helpers/orchestrators/PipelineEngine.ps1:706`, without them).
- [keep] Convert-MovToMp4 and Convert-StillMedia remove the original only after the output is committed (`src/steps/ConvertMovToMp4.ps1:23-26`, `src/steps/ConvertStillMedia.ps1:498,524`).
- [bug] `Move-ChunkFilesToSource` deletes originals whenever the destination path exists, regardless of `$moveSucceeded` (`src/helpers/orchestrators/PipelineUtilities.ps1` region of `src/helpers/orchestrators/PipelineEngine.ps1:427-691`, lines 622-630, comment at 620). If the move failed and a different file already sits at the destination, the original is lost. Violates source removal only after verified delivery.
- [keep] `Move-ChunkFilesToSource` uses `[System.IO.File]::Move` (no overwrite; throws on collision) (`src/helpers/orchestrators/OrchestratorRuntime.ps1:559`).
- [bug] `destDirCache` is a snapshot not updated after moves (`src/helpers/orchestrators/OrchestratorRuntime.ps1:458-469`), so same-chunk collisions can be missed (`:509-540`).
- [keep] Batch JSON records carry `originalFileName`, `updatedFileName`, `resolvedPath`, `originalFolder`, `updatedFolder`, `corrupt`, `duplicate`, `pendingMeta`, `steps` (`src/helpers/orchestrators/PipelineUtilities.ps1:496-532`).
- [change] Cross-library dedup runs only when DestDir and previous library batch path are set (`src/orchestrators/Repair-GalleryMedia.ps1:751-841`, `src/steps/CrossLibraryDedup.ps1:6`). C#: one pass or one planner replaces several.

## gallery (`src/orchestrators/Repair-GalleryMedia.ps1`)

Inputs and folder shapes
- [keep] Input is a gallery folder of media, or one or more ZIP exports (`src/orchestrators/Repair-GalleryMedia.ps1:134-166`).
- [keep] With no `GalleryName` and more than one ZIP, each ZIP is processed by a recursive call (`src/orchestrators/Repair-GalleryMedia.ps1:134-164`).
- [bug] The fan-out `return` (`:164`) follows `Start-OrchestratorRun` (`:105`), so the parent orchestrator context is never completed.
- [bug] The combined fan-out result sums only TotalFiles, ExifRepaired, Converted, StillConverted, DatesSynced, PhotosRenamed, VideosRenamed, LivePhotosRenamed, DuplicatesFound and Errors (`:146-163`). CorruptDetected, LibraryDuplicatesMoved, MetadataWritten, DedupBytesSaved, CorruptBytesSaved, MovBytesSaved and StillBytesSaved are dropped.
- [bug] `$extractRoot` is set to `$null` and never reassigned (`src/orchestrators/Repair-GalleryMedia.ps1:130,170`), so the ZIP non-media copy sweeps at `:525-534` never run (see also `src/helpers/orchestrators/GalleryMediaProcessing.ps1:832-840`).
- [bug] `$strategy` is read at `:685,725-726` but never assigned in this function, so the logged and returned ProcessingStrategy is empty.
- [keep] When DestDir is set, the library root is `DestDir\library` (`src/orchestrators/Repair-GalleryMedia.ps1:219-236`).

Strategy and staging
- [change] `Get-GalleryProcessingStrategy`: SSD source means in-place; HDD with MOV share below 6% or conversion disabled means in-place; otherwise stage to a non-source SSD under `MediaProcessingTemp` (`src/helpers/orchestrators/GalleryMediaProcessing.ps1:74-205`). C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] `$useTemp` derives from `TempAlloc` (`src/helpers/orchestrators/GalleryMediaProcessing.ps1:424`). C#: staging then delivery replaces in-place work, copy-back and drive choice.

Step order per chunk (`Invoke-GalleryChunkLoop`, `src/helpers/orchestrators/GalleryMediaProcessing.ps1:279-749`)
- [change] Copy-ToTemp, Defender scan, New-ChunkBatch, Convert-RawToDng, Invoke-MediaPipeline, Sync-FileDates, Invoke-CopyBackStep, Invoke-OutputLayout, Merge-ChunkBatch, Invoke-PipelineCleanup, Invoke-BatchCleanup. C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] Unused `$cfArg` and `$dfArg` assignments at the top of the loop function (`src/helpers/orchestrators/GalleryMediaProcessing.ps1`, first lines of `Invoke-GalleryChunkLoop`).

Output layout, deletion and moves
- [change] Non-media files from the chunk work dir move to the write-back root, skipping existing destinations (`src/steps/Invoke-BatchCleanup.ps1:40-60`). C#: quarantine and duplicates live under the destination, with _001 collisions.
- [keep] Duplicates move to a duplicates folder, quarantine-style (`src/steps/Find-MediaDuplicates.ps1:283-295`); corrupt files move to a Corrupt folder with `Force` (`src/steps/Check-Integrity.ps1:305-316`). `Move-Item -Force` here overwrites an existing file at the target (`src/steps/Check-Integrity.ps1:313`, `src/steps/Find-MediaDuplicates.ps1:291`). Treat as a `[bug]` against never-overwrite if the target name collides.
- [keep] Temp is removed by Invoke-PipelineCleanup (`src/steps/Invoke-PipelineCleanup.ps1:111`).

Edge cases
- [bug] Multi-ZIP gallery: see fan-out bugs above.
- [keep] Gallery tests: `tests/local/local.orchestrators.gallery.tests.ps1` (strategy mocked at `:864`).

## subgallery (`src/orchestrators/Repair-GalleryMedia.ps1`, `GalleryName` set)

- [keep] Same orchestrator as gallery with a named gallery (`src/Repair-MediaFiles.ps1` subgallery branch).
- [keep] `Get-EffectiveGalleryName` resolves the name (`src/helpers/orchestrators/PipelineUtilities.ps1`).
- [keep] No fan-out: a named subgallery skips the multi-ZIP branch (`src/orchestrators/Repair-GalleryMedia.ps1:134`).
- [bug] Same `$strategy` and dropped-counter issues as gallery where the code path is shared.
- [change] Strategy tests: `tests/local/local.helpers.orchestrators.pipeline-utilities.tests.ps1:581-722`. C#: staging then delivery replaces in-place work, copy-back and drive choice.

## snapchat (`src/orchestrators/Repair-SnapchatMetadata.ps1`, `src/helpers/orchestrators/SnapchatProcessing.ps1`)

Inputs and folder shapes
- [keep] Input is `memories_history.json` (or export folder) plus memories, chat media and gallery media (`src/helpers/orchestrators/SnapchatProcessing.ps1:86-221`).
- [change] Export root resolution: existing extracted root is used when found (`src/helpers/orchestrators/SnapchatProcessing.ps1:249-369`). C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] When ZIPs exist and no fast destination is found, extraction writes to `extracted/` inside the source path, i.e. in place (`src/helpers/orchestrators/SnapchatProcessing.ps1:249-369`, `Expand-SnapchatExport` default at `:886-990`).
- [change] ZIP entries are split by size and extracted in a background runspace with `Resolve-FileCollision` (`src/helpers/orchestrators/SnapchatProcessing.ps1:719-852`). C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] `Find-FastLocalDrive` picks the extraction target (`src/helpers/orchestrators/SnapchatProcessing.ps1:857-884`). C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [change] Gallery directory is resolved through `Get-GalleryMediaDir` (`src/helpers/orchestrators/SnapchatProcessing.ps1:223`). C#: one pass or one planner replaces several.

Matching rules
- [keep] Memories match by UUID first, then by datetime stem (`src/helpers/orchestrators/SnapchatProcessing.ps1:547-664`).
- [bug] `Import-SnapchatMemoriesMap` keys by stem first-wins at seconds precision (`:456-494`), so two memories in the same second can map to the wrong file.
- [keep] Chat media match on the filename token after the date prefix against `chat_history.json` (`src/helpers/orchestrators/SnapchatProcessing.ps1:547-664`).
- [change] Overlay files are paired by `-main` / `-overlay` suffix (`src/helpers/orchestrators/SnapchatProcessing.ps1:1239-1248`). C#: dropped.
- [bug] Overlay rename uses `Move-Item -Force` inside temp (`:1239-1248`), overwriting an existing overlay.
- [bug] `$orphanCount` is undefined in this scope (`src/orchestrators/Repair-SnapchatMetadata.ps1:762-772`); the value is `$__matchResult.OrphanCount`, so orphan path-inference never runs.

Hashing and duplicates
- [bug] `Invoke-SnapchatBulkHash` writes stripped copies to `$env:TEMP\snap_hash_<mode>_<PID>` keyed by `originalFileName` (`src/helpers/orchestrators/SnapchatProcessing.ps1:666-712`, line 690). Same-named files in different folders collide and produce wrong hashes, so false duplicates. Also uses `$env:TEMP`, against the scratch-location rule.
- [bug] `Merge-SnapchatJsonFiles` deletes conflict copies (`:80-82`) even when the merged write (`:55-76`, errors only logged verbose) failed.

Processing and write-back
- [change] Per-folder processing runs inside a scriptblock (`src/orchestrators/Repair-SnapchatMetadata.ps1:539`). C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [bug] Assignments to `$cancelled` inside that scriptblock (`:723,804,872-873,924,935`) are scope-local. Cancel and Defender threats (`:860-873`) do not reach the outer `$cancelled`, so later sections still run.
- [bug] Batched gallery path calls `Expand-ZipEntriesToDest -ZipPath ... -DestinationPath` (`src/orchestrators/Repair-SnapchatMetadata.ps1:1052-1053`). The function takes `-ZipFiles` and `-DestPath`, and `$galleryZipFile` is undefined (should be `$__galleryZipFile`). The batched gallery branch fails.
- [bug] Cross-folder dedup runs over `$exportRoot` only (`:1215-1239`) although its description claims gallery priority. Gallery is outside exportRoot, so gallery copies are never compared.
- [bug] Second `Repair-SnapchatMedia` definition (`:1404-1428`) forwards `@PSBoundParameters` (SkipGeocoding, SkipDedup, SkipIntegrity, ThrottleLimit, SkipJpegReencode) to the first definition (`:182`), which does not declare them. The first definition is shadowed and the wrapper errors when those switches are passed.
- [bug] A duplicate `Resolve-SnapchatGalleryDir` exists at `:94-177` and `:371-454` (drift risk).
- [bug] `Invoke-SnapchatWriteBack` candidate sources include `batchFolderRoot\originalFileName` (`src/helpers/orchestrators/SnapchatProcessing.ps1:1341-1347`), so an original can be moved into the destination instead of the processed copy.
- [bug] Final-layout write deletes an existing destination before `File.Move` (`src/helpers/orchestrators/SnapchatProcessing.ps1:1365-1367`). Overwrites existing final files.
- [bug] Origin cleanup (`:1402-1421`) deletes `origPath` for every batch file, including those whose move `continue`d at `:1375` or never ran. Source removal happens before delivery is verified.
- [change] Temp chunk files are cleared only when `ChunkCount > 1` (`:1423-1426`). C#: staging then delivery replaces in-place work, copy-back and drive choice.
- [keep] Tests: `tests/local/local.orchestrators.snapchat*.tests.ps1` and `tests/integration/debug.tests.ps1` (`debug.sidecar.snapchat`, `:551`).

## instagram (`src/orchestrators/Repair-InstagramMetadata.ps1`, `src/helpers/orchestrators/InstagramProcessing.ps1`)

Inputs and folder shapes
- [keep] Input is an Instagram export folder with activity JSON; username from `personal_information.json`, else the sanitized folder name (`src/helpers/orchestrators/InstagramProcessing.ps1:614-648`).
- [keep] Sections: posts, stories, reels, archived_posts, profile_photos, other (`src/helpers/orchestrators/InstagramProcessing.ps1:584-611`).
- [keep] Public function is `Repair-InstagramMedia`; there is no `Repair-InstagramMetadata` wrapper (`src/orchestrators/Repair-InstagramMetadata.ps1:68`).
- [keep] Activity JSON read into a URI-keyed map, first-seen wins, URIs normalised (`src/helpers/orchestrators/InstagramProcessing.ps1:25-150`).
- [keep] Mojibake text is repaired (`src/helpers/orchestrators/InstagramProcessing.ps1:230-277`).
- [change] GPS null-island (more than 10 m from origin) is rejected (`src/helpers/orchestrators/InstagramProcessing.ps1:312-439`). C#: small intentional difference.

Step order
- [keep] Sections loop (`src/orchestrators/Repair-InstagramMetadata.ps1:341-887`). Per section: Defender scan before pipeline (`:694-721`); a threat sets `$cancelled` then `break`.
- [keep] Write-back (`:769`, `Invoke-InstagramWriteBack`), then Rename-Photos and Rename-Videos (`:835-836`).
- [bug] `-EstimatedBytes $__ramNeededBytes` is read at `:145` before it is set at `:179` (passes 0). `$__jsonOverheadMB` is undefined at `:186`.
- [change] Odd step numbers `-StepNumber -2` (`:374`) and `-StepNumber -1` (`:809`) are used.
- [bug] `$indexStates` is reassigned at `:294`; the source-path suspension states from `:155` are never resumed. Only the orchestrator-context states are resumed by `Complete-OrchestratorRun` (`src/helpers/orchestrators/OrchestratorRuntime.ps1:175`).
- [bug] `$stats['BatchJsonPath']` is overwritten per section (`:898-899,860-862`). Final Sync-FileDates and Invoke-OutputLayout (`:897-960`) act only on the last section's batch, so earlier sections may get no sync or sidecars.
- [bug] Hash temp keyed by `originalFileName` (`:605-606`), same collision as Snapchat.
- [bug] `ChunkBatchPath` is `"$instaUsername-ChunkBatch.json"` (`:652-665`), shared across sections and chunks.

Write-back and deletion
- [keep] Move uses `Resolve-FlatDestinationPath` (collision-safe) (`src/helpers/orchestrators/InstagramProcessing.ps1:820-830`).
- [change] Cross-section dedup runs only with more than one active section (`src/orchestrators/Repair-InstagramMetadata.ps1:965-983`, `src/helpers/orchestrators/InstagramProcessing.ps1:678-730`). C#: one pass or one planner replaces several.
- [bug] Fallback `tempAlt` in the source parent (`src/helpers/orchestrators/InstagramProcessing.ps1:809-813`) can pick up an original.
- [bug] Origin deletion runs after the loop (`:880-900`) without a per-file move-success check, same pattern as Snapchat.
- [keep] Finalize-InstagramOutputRoot flattens with collision-safe names (`src/helpers/orchestrators/InstagramProcessing.ps1:911-965`, `:926` uses `Move-Item -Force` into a collision-free name).
- [bug] `Finalize-InstagramOutputRoot` runs in `finally` (`src/orchestrators/Repair-InstagramMetadata.ps1:986-994`), so flatten and rename still run after cancel or failure.
- [keep] Copy-InstagramSectionFilesToTemp (`src/helpers/orchestrators/InstagramProcessing.ps1:733-763`).
- [keep] Tests: `tests/local/local.helpers.orchestrators.repair-instagram-metadata.tests.ps1`, `tests/integration/debug.tests.ps1` (`debug.sidecar.instagram`, `:727`).

## tiktok (`src/orchestrators/Repair-TikTokMedia.ps1`, `src/helpers/orchestrators/TikTokProcessing.ps1`)

Inputs and folder shapes
- [keep] Input is `user_data_tiktok.json` (`src/Repair-MediaFiles.ps1` tiktok branch). Parsed by `Read-TikTokJson` (`src/helpers/orchestrators/TikTokProcessing.ps1:43-112`).
- [keep] Username from `Profile And Settings > Profile Info > ProfileMap.userName`, defaulting to `tiktok_user` (`:76-88`), with `\/:*?"<>|` replaced by `_` (`:91`).
- [bug] Sanitisation at `:91` does not handle dot-only names (`..`), so a traversal-shaped user name still reaches `Join-Path` in `src/orchestrators/Repair-TikTokMedia.ps1` (lines near 174, 251, 367, 489).
- [keep] Video list from `Post > Posts > VideoList` (`:93-104`).
- [keep] Entries without `Link` are skipped (`src/helpers/orchestrators/TikTokProcessing.ps1:295-302`).
- [keep] Each entry may have several newline-separated links; every successful one is added, the first with the cover (`:304-356`).
- [keep] Cover image is downloaded only for the first video URL of an entry (`:333-344`).
- [keep] Expired exports: five consecutive failures before any success throw (`:314-322`).

Step order
- [bug] `Invoke-MediaPipeline` runs (downloads, metadata, conversions, writes) before the Defender scan (`src/orchestrators/Repair-TikTokMedia.ps1:397-416` vs scan at `:466-530`). Untrusted media is processed before it is scanned.
- [bug] `Invoke-OutputLayout` (sidecars) runs at `:451`, before the scan, so sidecars of media later quarantined may be delivered.
- [bug] `-EstimatedBytes $__estBytes` is read at `:120` before it is set at `:198`.
- [bug] Sync-FileDates catch in `src/orchestrators/Repair-TikTokMedia.ps1:436` has a garbled error message ("batch write failed") for an unrelated step.

Output layout, deletion and moves
- [change] Quarantine moves use `File.Move` into `DestDir\Quarantine\tiktok\<user>` (`src/orchestrators/Repair-TikTokMedia.ps1:512-520`). Throws on collision. C#: quarantine and duplicates live under the destination, with _001 collisions.
- [keep] Write-back skips corrupt and quarantined records (`src/helpers/orchestrators/TikTokProcessing.ps1:445`).
- [keep] Destination name is collision-safe via `Resolve-FlatDestinationPath` (`:456`).
- [bug] Write-back moves use `File.Move` with no overwrite check (`:458`); on failure it logs verbose, adds to `Errors` and continues (`:460-464`), which is correct, but the failed record stays in the batch with its original path.
- [change] Dates are set from `updatedMeta` or `originalMeta` (`:472-478`). C#: small intentional difference.
- [keep] Cover embedding runs ExifTool only for `.mp4` records with a cover (`:482-487`, `:502-523`).
- [bug] Batch JSON is written back at `:493`, but the temporary cover argument file is in `GetTempPath()` (`:503`), not the scratch location.
- [keep] Tests: `tests/local/local.orchestrators.tiktok*.tests.ps1` and `tests/local/local.helpers.orchestrators.tiktok.tests.ps1`.

## Summary of bugs (for triage)

1. `src/helpers/orchestrators/InstagramProcessing.ps1` + `src/orchestrators/Repair-InstagramMetadata.ps1:898-899`: last-section batch only receives final sync and sidecars.
2. `src/orchestrators/Repair-TikTokMedia.ps1:397-530`: untrusted media is processed before Defender scan.
3. `src/helpers/orchestrators/SnapchatProcessing.ps1:1402-1421`: origin deletion without verified delivery.
4. `src/helpers/orchestrators/PipelineUtilities.ps1` region of `src/helpers/orchestrators/PipelineEngine.ps1:622-630`: original deleted after failed move when dest exists.
5. `src/helpers/orchestrators/SnapchatProcessing.ps1:1365-1367`: final layout overwrites existing files.
6. `src/helpers/orchestrators/OrchestratorRuntime.ps1:320`: failure-save overwrites existing files.
7. `src/orchestrators/Repair-SnapchatMetadata.ps1:1052-1053`: batched gallery path calls `Expand-ZipEntriesToDest` with wrong parameter names.
8. `src/orchestrators/Repair-GalleryMedia.ps1:164`: fan-out returns without completing the parent orchestrator context.

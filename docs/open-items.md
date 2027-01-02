# Open items

Checks or parts of a unit that are not done yet, and where they are picked up.

- Golden comparison of repair and sync output (unit 8): needs the pipeline, so it runs in unit 13.
- Geocode answers are cached for one run only (unit 8).
- `magick`, `vips`, `rawtherapee` and `cjxl` wrappers and the tool locator move from unit 5 to unit 11.
  RawTherapee and cjxl are not installed on the development machine.
- `rescan` is not wired to the CLI (unit 13).
- Peak memory of the 100,000-record store test is not recorded (unit 3).
- `ExifCheck` reports date, offset and GPS tag problems, but nothing calls it yet: the repair pass and output do not
  use it. Its date rule ignores ModifyDate, unlike the module's consistency check. Wiring it in needs a decision on
  what a finding does (repair, skip or report).
- The Quick Sync arguments carry over the module's `-preset p1`, which is an NVENC preset name, so the Quick Sync
  test encode probably fails and libx264 is used. No Intel hardware was available to check.
- `pipeline:tz-uncertain` marks an offset that came only from the home time zone. The module wrote it on a low
  timezone confidence that none of its own code ever set, so this trigger is a new choice.
- The package has not been published. CI runs on pull requests and passed on PR 8. Branch protection for `main`
  and `dev` is not checked here.
- After the split into component projects, output matched the earlier layout with AI off. No run with real models
  has been compared with old output yet.
- Old-output comparison: the old run's output is `test/dest`; its input (379 files, `main_gallery_test/sample.zip` in the
  test archive) is extracted to `D:/MediaProcessing/scratch/golden/in`. The .NET run (AI off, no place lookups) delivered 369 and set aside
  6 duplicates, with no errors. Dates, layout and metadata compared by counts only (no file matches the old output by
  content, because metadata writes change the bytes):
  - Layout: the old output keeps original names in one flat `library` folder with 128 sidecars; the new run renames
    to PhotoPrism names and writes 271 sidecars. The old run's settings are not recorded here.
  - Dates: DateTimeOriginal on 368 of 369 new files, against 214 of 379 old files.
  - Place and camera: Make and Model on 245 new files, against 141 old; GPS on 239 against 143. Not checked per file.
  - Keywords on 171 new files against 212 old, and Subject on 191 against 261. AI tags are off in the new run, so the
    difference is probably those tags. Not confirmed.
  Differences, not yet explained:
  - MOV: the 98 Live Photo videos are now converted to MP4 and keep their still's name (`LIVE_` stem, one still and one
    MP4 per pair). Rerun on the old input: 146 MP4, no MOV, matching the old output's count. The ContentIdentifier
    survives conversion (checked on one file with ffmpeg and exiftool; the app's own encoder is not checked).
  - DNG: all 15 kept as `.dng` because `.dng` is not in the RAW extension list, so conversion returns unchanged and
    RawTherapee is never called for them.
  - 4 extensionless files (`1686263397939`, `1686263883376`, each with a ` (2)` copy) were dropped silently. Fixed:
    extensionless stills now enter the scan (`adcf5ca`). On the rerun one came out as `IMG_2026-01-04_001.JXL` and
    three went to `Duplicates`. The `1686263397939` pair was judged a duplicate of another library file; which one
    is not checked.
- Undated files take their file time (not 2003-07-04 12:00). File times are extraction dates in the test folder.
- Extensionless TIFF and raw files are not identified by content, so they stay unprocessed.
- Cli and Analysis test projects are not run for the format change. Analysis is tied to the integration tests.
- The scene model is a downloaded ResNet-18 from a community conversion (`TurdiyevIslombek/koz-models`). Its accuracy
  was checked on 23 sample pictures only, and its licence is CC BY with the conversion repo under MIT (`docs/models.md`).
- Seven tests skip when `CI=true`, because they run real ffmpeg and ImageMagick conversions that fail on the
  windows-latest runner: `ConversionTests` (A_video_becomes_mp4_with_its_date, An_existing_output_name_is_not_overwritten,
  A_thumbnail_is_embedded, A_frame_is_used_even_when_ffmpeg_reports_failure), `PipelineTests`
  (A_gallery_run_delivers_renames_dates_and_removes_originals, A_live_photo_video_is_converted_and_keeps_its_still_name)
  and `ThumbnailPipelineTests` (A_run_converts_the_video_and_embeds_previews). They run locally. The runner cause is
  not diagnosed.
- Tests for most units were written together with the code, without a recorded failing run.
- Golden comparison of enrichment (unit 9) also runs in unit 13. Lens fields EXIF:FocalLength and
  EXIF:FocalLengthIn35mmFormat are not approved fields and are not written.
- Conversion (unit 11): real HEIC decoding and RawTherapee are untested (no HEIC encoder or RawTherapee here).
  The libvips path was dropped; ImageMagick makes all image thumbnails. A format change (HEIC, BMP) is kept
  even when larger; only same format re-encodes are skipped for size.
- Content hashes of real HEIC and DNG files (unit 12) are untested: neither can be made here. If ImageMagick
  cannot decode one, it is hashed whole, so copies differing only in metadata are not matched.
- Hashing cost (unit 12): about 0.53 s for a 3 MP still on the development machine, so 100,000 take about
  15 hours one at a time. Unit 13 must fingerprint in parallel.
- Unit 13 "comparison passes" is not met. The PowerShell baseline cannot be compared: its gallery pipeline stops
  at step 1, and the patched capture processes one file of seven. A run of the C# version on the same
  fixtures delivers six files and sets aside one exact duplicate, with no errors. This also covers the
  comparisons deferred by units 8 and 9.
- Unit 13: the engine also corrects a still whose extension names another still format (a JPEG called .png).
  The PowerShell version only named extensionless files and treated the others as corrupt.
- 100,000-item benchmark (unit 14, Release): backfill 0.5 s, rename planning 12.9 s, library inserts 5.1 s in one
  transaction, 34 ms each when committed singly (about an hour for 100,000), reading all entries 1.4 s. Unit 22
  should decide whether delivery commits in batches.
- Unit 14: the PowerShell layout comparison cannot run (baseline broken, see unit 13). Stack sync is the duplicate
  keeper taking missing tags (unit 12); files are not otherwise stacked.
- Companion files (.aae, .xmp, .json) are delivered with their media; their source copies are never removed.
- Units 15 to 17: no comparison against the PowerShell pipelines was run (baseline broken, see unit 13). The
  export formats come from reading the PowerShell code; no real Snapchat, Instagram or TikTok export was used,
  and TikTok was tested only against made-up HTTP responses.
- ImageMagick cannot open paths past 260 characters, and such a file is then treated as corrupt. Staging folder
  names are short, but a very long file name or temp root can still hit this.
- Export zips are kept, because their JSON files are not delivered. Zip runs cannot resume mid-way; a rerun
  extracts again and duplicates are set aside.
- `--dry-run` is refused for export pipelines.
- Unit 20: no decision or score comparison with the module was run. NSFW and face use replacement models and
  there is no labelled fixture set with real content, so their accuracy is unmeasured. The real models were only
  run on a plain gradient, to check that inputs and outputs fit. Outfit was checked on 14 real pictures
  (13 tagged); `MEDIAPROCESSING_TEST_OUTFITS` reruns that check. NSFW flagged all 15 files of a
  set meant to be flagged (`MEDIAPROCESSING_TEST_NSFW`); false positives are unmeasured. Art (CLIP build) and scene (Places365, built and embedded) are checked only on small sets; see
  `docs/models.md`. Scene accuracy is unmeasured, and its export was not compared with the original weights' output.
- The "doctor" and default download of models on first run: NSFW is on by default and downloads 12 MB.
- Unit 21: the confidence is the model's own claim, not a measured probability. Caption quality was checked on
  one made-up set of facts only. The CPU and Vulkan backends were not timed on a large library.
- Unit 22 benchmark: 500 generated 800x600 JPEGs, AI off, originals kept: 264 s first run, 1 s rerun, 83 MB
  peak. At that rate 100,000 files take about 15 hours; the 100,000-file run was not done. The time is mostly
  one ImageMagick process per file in integrity, thumbnail, delivery fingerprint and conversion; only
  integrity runs in parallel. No comparison with the module: its gallery pipeline fails at the first step.
- Unit 22 clean machine (Windows Sandbox, network off): `doctor` reported the tools missing, then found them
  once they were on PATH. The pipeline stopped at the scan because Sandbox has no Defender service
  (0x800106ba), delivering and removing nothing. So a full run on a clean machine is still unverified.
  `doctor` now scans an empty folder and reports "cannot scan"; that change was not re-run in Sandbox.
- Unit 22: `install` was tested with a fake winget; it installed nothing.
- Unit 22: with AI on (nsfw, face, outfit, blur, llm; no scene or art) 20 pictures took 28 s including model
  loading.
- Trial (every third name of a real folder, 256 files, 1.6 GB): originals kept, AI on, 42 min, mostly captions,
  which hit the 30-minute budget. That run quarantined an iPhone ProRAW DNG and a PNG wrongly; both are fixed
  and were re-run alone, not the whole set. Delete-after-verify on a second copy with AI off took 347 s:
  220 delivered and removed, 33 duplicates and 3 corrupt left in place, 256 accounted for.
- 33 files were moved as duplicates; 13 are byte-identical copies, the other 20 matched on content or
  likeness and have not been checked by eye.
- A raw file judged by its layout is not checked for damage inside a tile. Its face regions are measured on the
  preview.
## Parity gaps (2026-12-30)

- c106: done. JPEG and PNG stills (not Display P3) are encoded with cjxl `--quality 90 --effort 7` (JPEG with `--lossless_jpeg=0`) and named `.JXL`. Base tests stub cjxl (`CjxlStub`); integration tests use the installed cjxl.
- c135: closed as no gap. Thumbnailer uses no hardware decode, so the software decode step is not needed; no change made.
- c101: when ImageMagick is missing, the run fails. Decided: the installer will supply it, so no skip path.
- a48: outfit scoring runs without a face model (decided; the test asserts this).
- c179: rotation pairs share a group and role in the output, but the `related-*.md` report line does not show them.
- a108: the NSFW settings record is nested in `Settings.cs`, not in its own file.
- m9: the existing test `Videos_prefer_the_media_date_and_stills_the_original_date` was renamed and its still expectation changed to the new order. Confirm.
- a31, a46: the C# outfit scorer has no entropy input, so the entropy boost (< 5.5, +0.05) is not applied. The
  fashion filename token (+0.08) and the fitting-room software boost (+0.08) are not implemented either. Gap; not fixed.
- m147: metadata.md describes the PowerShell order (format, then resolution). The C# order is true resolution, then
  megapixels (core-steps.md:155, [change]). Documented difference; the test asserts the C# order.
- m100: the PowerShell AllDates bug (ISO with Z) does not occur in C#; the test checks EXIF form.
- c14: edit naming (`-edit-N`, core-steps.md:14) is not covered by a C# test. Two edit-signalled records give one edit
  and one ambiguous (core-steps.md:183), which the dedup test asserts.
- c197, c198: tested in `ParityDedupRuleTests`. The dedup exception is logged and the run continues; PowerShell rethrows and stops (documented difference in `docs/behaviour.md`).
- D7: outfit scoring passed on 14 real pictures. Preprocessing a30 has a unit test; a26 has one.
- The 47 untested rules: 31 candidates are covered by the rule tests; the remaining 16 are unknown (see the plan).

## Open decisions (2026-12-31)

- DNG: 15 files kept as `.dng` because `.dng` is not in the RAW list, so they are never converted. Decide whether they should be converted.
- Rights tags: the pipeline writes `DataMining`, `Marked` and `UsageTerms` (`Enricher.cs`). The input has none of them. Decide whether to keep this default.
- Duplicate match: the `1686263397939` pair was judged a duplicate of another library file. Check which file.
- Cleanup: remove the merged worktrees and branches (`outfit-check`, `open-items-docs`, `parity-verify`, `undated-date-fix`) once confirmed.
- Accuracy: scene and art models are unmeasured beyond small sets. Needs a labelled test set.

## Release and CI (2026-12-31)

- CI does not run on pushes to `wip`: the workflow triggers on pushes to `main` and on PRs only. Decide whether `wip` needs a trigger.
- Licences: NudeNet 320n (deepghs card says Apache-2.0; base YOLOv8 is AGPL-3.0) and SegFormer-B2 clothes (GitHub says MIT; Hugging Face tag `other`; NVIDIA terms may apply) are unresolved. Both are marked in `models.json` and `docs/models.md`. Needs a legal decision before commercial use.
- Package size: about 450 MB with the embedded models, over the 250 MB nuget.org limit.
- Worktree `D:\MediaProcessing\MediaProcessing-wt\exif-repair-merge` is an empty folder that is locked by a running process. Restart the app, then delete it.
- Smells 18 and 19 (service owns the lock; persistent job queue): integration tests were not run on request. The service
  pipe has an enqueue command, but nothing starts `JobBacklog`, so queued runs wait until something calls it.
- Smells 20 (watcher): `ServiceWatcher` watches a folder and queues settled files, with a real-folder test and a pause
  test. Still missing: no service host starts it (the repo has no service executable yet), the host must set
  `Paused` while a run is active, zip completeness is not checked, and a queued file is not dropped once it is gone.
- Smells 6 and 7: the sidecar and collision characterisation test for `GalleryPipeline.Name` is not written; the
  existing rename tests cover it indirectly. The worst-case timing test for live photo pairing is not written, since
  the plan rules out fixed timing bounds; it belongs with the benchmarks in hardening 4.
- Smells 2: the out-of-order print-order test (`prints[i]` matches `incoming[i]`) is not written.
- Integration tests run on request (`dotnet test src/Cli/tests --filter Integration`): 17 passed, 10 skipped because
  the test-data variables (`MEDIAPROCESSING_TEST_DATA`, `MEDIAPROCESSING_TEST_DATA_ZIP`) are not set. The service-pipe
  path (smells 18 and 19) has no integration test yet; its unit tests pass.
- Smells 21 (reconcile): `SourceReconciler` queues one run when a source file is not in the `files` table, and the
  watcher runs it every 10 minutes (not at start-up, so it cannot race a pause). It skips while a job is queued or
  running. Open: a source file the pipeline never tracks (for example a skipped non-media file) is found untracked
  on every pass, so a run is queued each interval that has nothing to process. Needs a decision: track skipped files
  too, or filter to media extensions.
- Smells 20 (pause): `ServiceWatcher.Paused` skips queuing, but nothing sets it: the service host does not exist yet,
  so no run tells the watcher it is active.
- Smells 17 (crash safety): a run that stops after a file is moved into the library, before its step is marked done,
  no longer delivers the file twice on rerun. The library row is written right after the move, and delivery skips a
  file whose bytes are already in the library. Not done: the start-up reconcile of `renames.jsonl` and
  `duplicates.jsonl` against disk (a move with the target present and the source gone). A fault between the media move
  and the library row is not covered.

## Smells unit 2 follow-up

- Wiring tests missing: PipelineHost ConcurrentRunner carries MAGICK_THREAD_LIMIT=1 while Runner does not; GalleryPipeline dedup and integrity stages use ConcurrentRunner; CliComponents converter runner is limited. Add each as a test.

## Unattended removal (unit 22) follow-up

- Service host: read UnattendedRemoveOriginals from the shared machine settings file under ProgramData, and pass it to ServiceWatcher.Start. Then add a settings round-trip test and a README row.

## Unit 6 follow-up

- Cli test for a name taken in any target folder (ByMode): two source folders, one pre-existing target name; both deliver with _001_001.

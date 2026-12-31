# Fix code smells and performance issues found in review
State: draft
Change: Subagent review (Sonnet, read-only) disproved or narrowed several units: Unit 2 premise wrong (PLINQ already caps at ProcessorCount); Unit 4 has no sync-over-async; Unit 6 File.Exists duplicates do not exist; Unit 10 test claim false. Folding all findings in.

## Units

### Unit 1: Dedup: cache library tags for comparisons
Status: pending

Problem: Deduplicator reads library tags with reader.Read inside SamePhoto, Relate (edit/crop path and turned-copy path). One library file is read again per comparison.

- [ ] Test with a counting reader: each library file is read at most once per comparison read, with lazy loading (a library file never compared is read 0 times).
- [ ] Test invalidation: a library winner that gains a date or GPS from Transfer is re-read before a later comparison, so a stale cache cannot change who is moved.
- [ ] Exclude Transfer's re-read of the target from the cache, or invalidate it after Execute.
- [ ] Assert Kept, Moved, Failed and Related explicitly for the edit, crop and turned-copy paths.
- [ ] Done when the counting, invalidation and result tests pass and DedupTests stay green.

### Unit 2: Dedup: parallelism unit dropped
Status: pending

Premise disproved: PLINQ already defaults to ProcessorCount and each Fingerprint runs its tools in sequence. Reopen only if oversubscription from multithreaded magick or ffmpeg is observed; then cap via MAGICK_THREAD_LIMIT and test against that limit.

- [ ] Ask the user whether an observed oversubscription problem exists before reopening.

### Unit 3: Fingerprinter: cancellation through the call chain
Status: pending

Problem: MediaFingerprinter.Run blocks with GetAwaiter().GetResult() and CancellationToken.None, so Ctrl+C cannot stop a running tool.

- [ ] Test that cancelling during a fake long tool call returns promptly with OperationCanceledException.
- [ ] Thread a CancellationToken through Fingerprint and IFileFingerprinter. Callers include LibraryStore.Rescan, Deduplicator.Run, GalleryPipeline.Deliver, CLI Rescan and Undo, plus tests. FileHashFingerprinter stays synchronous on safety-check paths (SafeFile, SourceRemoval, RecoverMoves, copy check).
- [ ] Use WithCancellation or Parallel.ForEachAsync so cancellation is not wrapped in AggregateException.
- [ ] Deduplicate's catch-all in GalleryPipeline must exclude OperationCanceledException; test that a cancelled run writes no errors-*.json.
- [ ] Undo passes CancellationToken.None after journal rollback, or documents that rescan is needed; test that a cancelled Rescan keeps the old rows.
- [ ] Done when all tests pass; public signature changes need user approval (see questions).

Order: do this before Units 8 and 10.

### Unit 4: OffsetPlan: lookup cost and donor selection
Status: pending

Problem: Neighbours does donors.MinBy per missing file, which is O(files x donors) per folder. The GeoTimeZone call is synchronous; there is no sync-over-async to remove.

- [ ] Add tests for: equidistant donors (lower index wins, as MinBy does today), donor only before, only after, single donor, no donors, two folders.
- [ ] Add a benchmark against a baseline with a large folder; do not use a fixed timing bound, which is flaky in CI.
- [ ] Replace the linear scan with a sorted-donor search that keeps the same tie rule.
- [ ] Done when new tests pass and existing repair tests give identical output.

### Unit 5: LivePhotoPairing: pairing lookups
Status: pending

Problem: Group scans the full stills list per video and calls Folder() and Conflicting() repeatedly.

- [ ] Add a worst-case timing test: distinct content ids on both sides, unmatched videos with StillImageTime, near-identical times spread over many folders. Confirm it fails today before changing code.
- [ ] Add characterisation tests: same id in two folders; conflicting ids blocking name and time matches; two stills within 5 s giving no pair; a still already taken is not reused by time; full output order including singles.
- [ ] Keep current comparers: ContentId ordinal and case-sensitive; folder and name OrdinalIgnoreCase. Whitespace ContentId is skipped by the uuid pass but still counts in Conflicting; test case-differing ids.
- [ ] Filter taken at query time, not at index-build time.
- [ ] Done when all tests pass with pairing order and precedence unchanged.

### Unit 6: GalleryPipeline.Name: remove quadratic lookups
Status: pending

Problem: RenamePlanner sidecar checks are not quadratic; the real hot spot is GalleryPipeline.Name (about lines 711-717): folders.Values.Distinct per isTaken call and files.Find per move.

- [ ] Add a characterisation test that pins name assignment for a folder with sidecars and collisions.
- [ ] Precompute the distinct folder set once; index files by path.
- [ ] Done when the characterisation test passes unchanged.

### Unit 7: ExifToolSession: cancellable reads and writes
Status: pending

Problem: Execute blocks on Task.WhenAll(...).Wait(_timeout) with no CancellationToken. Stop waits 3 s before killing, so a busy exiftool is slow to stop.

- [ ] Test that cancelling during a fake slow exiftool returns within a stated bound (kill directly on cancel, not after ShutdownWait).
- [ ] Thread a token from ExifToolMetadataReader, MetadataWriter, SidecarWriter, Thumbnailer, MediaConverter, Deduplicator and GalleryPipeline, or a session-level token with a pipeline-level test.
- [ ] Do not cancel writes mid -overwrite_original, or clean up the _exiftool_tmp file; test it, since a leftover temp file blocks later writes.
- [ ] Tests: session works again after a cancel; an already-cancelled token sends nothing; timeout still throws TimeoutException; faulted read tasks are observed.
- [ ] Done when all tests pass.

### Unit 8: GalleryPipeline: characterise, then split (after Unit 9)
Status: pending

Smell: GalleryPipeline.cs is 878 lines and mixes input, dedup, metadata repair, export and cleanup.

- [ ] Run Unit 9 first, so findings and line references are current.
- [ ] List the characterisation gaps now and add tests for each: related-*.md for rotation and crop, errors-*.json, tiktok-done.txt, step-marker rerun, MoveAside of zips, Supply and CoverArt, duplicate Live Photo video handling, Restore of a pipeline-written duplicates.jsonl line, temp cleanup on failure.
- [ ] Extract one stage per commit, with tests green after each, so any one can be reverted. Stage order matters: Supply before Dedup; places task started before repair. Nested Staged and Run become top-level internal files (one type per file).
- [ ] Done when characterisation tests pass unchanged and no stage exceeds a reviewed size.

### Unit 9: Finish review of files not yet read (first)
Status: pending

Not covered by the first pass: GalleryPipeline body, ImageAnalyzer (ReadAllBytesAsync near line 318; OnnxModel lock near line 55), Enricher, Geocoder, MediaConverter (four lock(_gate) sites), Cli/PipelineHandler (seven GetAwaiter().GetResult() calls). Known O(n^2) files.Find and Exists in GalleryPipeline (about 300, 520, 532, 540, 557, 712-716); copy verification hashes each file twice.

- [ ] Run this unit first, before Units 3 and 8.
- [ ] Read each listed file and record a verdict as a revise note.
- [ ] Each concrete finding becomes a new unit with a failing test first.
- [ ] Done when every listed file has a recorded verdict.

### Unit 10: CLI: async entry points (after handler tests)
Status: pending

Problem: src/Cli/src/PipelineHandler.cs calls .GetAwaiter().GetResult() at about lines 39, 79, 133, 146, 160, 168, 184.

- [ ] Write handler tests first for Run, Doctor, Install and the undo commands. Existing CliTests use fakes; only SyncDates runs for real. Seams are needed because handlers construct ProcessRunner directly.
- [ ] Make handlers async. Set ProcessTerminationTimeout = null on the root command (verify against the package version); test that cancellation still stops between files and cleans temp.
- [ ] Extend CommandLineExitTests with faulted tasks: OperationCanceledException and FatalRunException keep their exit codes through InvokeAsync.
- [ ] Done when no GetResult remains in src/Cli/src and tests are green.

Public ICliHandler and CliApp.Invoke signatures need user approval (see questions).

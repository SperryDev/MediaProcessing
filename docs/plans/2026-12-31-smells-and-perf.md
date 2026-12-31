# Fix code smells and performance issues found in review
State: draft
Change: Subagent review (Sonnet, read-only) disproved or narrowed several units: Unit 2 premise wrong (PLINQ already caps at ProcessorCount); Unit 4 has no sync-over-async; Unit 6 File.Exists duplicates do not exist; Unit 10 test claim false. Folding all findings in.
Change: User answered the open questions: public signature changes allowed (bump the package version); tests use fakes only; oversubscription was observed, so Unit 2 is reinstated with a cap.

## Units

### Unit 1: Dedup: cache library tags for comparisons
Status: pending

Problem: Deduplicator reads library tags with reader.Read inside SamePhoto and Relate (edit, crop and turned-copy paths). One library file is read again per comparison.

- [ ] Test with a counting fake reader: each library file is read at most once per comparison, and a library file never compared is read 0 times.
- [ ] Test invalidation: a library winner that gains a date or GPS from Transfer is re-read before a later comparison.
- [ ] Exclude Transfer's re-read of the target from the cache, or invalidate it after Execute.
- [ ] Assert Kept, Moved, Failed and Related explicitly for the edit, crop and turned-copy paths.
- [ ] Done when the counting, invalidation and result tests pass and DedupTests stay green.

### Unit 2: Dedup: cap fingerprint concurrency
Status: pending

Problem: oversubscription from multithreaded magick and ffmpeg was observed during dedup (user confirmed). PLINQ defaults to ProcessorCount, which is too many when each process is multithreaded.

- [ ] Test with a fake IProcessRunner that records peak concurrent processes; assert peak stays within the cap. It fails today.
- [ ] Set MAGICK_THREAD_LIMIT for child processes and cap fingerprint degree of parallelism with a named constant.
- [ ] Assert prints[i] matches incoming[i] when the fake finishes out of order.
- [ ] Done when the cap test passes and print order is deterministic.

### Unit 3: Fingerprinter: cancellation through the call chain
Status: pending

Problem: MediaFingerprinter.Run blocks with GetAwaiter().GetResult() and CancellationToken.None, so Ctrl+C cannot stop a running tool.

- [ ] Test with a fake that cancelling during a long tool call returns promptly with OperationCanceledException.
- [ ] Thread a CancellationToken through Fingerprint and IFileFingerprinter (breaking change allowed; bump the package version). Callers: LibraryStore.Rescan, Deduplicator.Run, GalleryPipeline.Deliver, CLI Rescan and Undo, and tests. FileHashFingerprinter stays synchronous on safety-check paths (SafeFile, SourceRemoval, RecoverMoves, copy check).
- [ ] Use WithCancellation or Parallel.ForEachAsync so cancellation is not wrapped in AggregateException.
- [ ] Deduplicate's catch-all in GalleryPipeline must exclude OperationCanceledException; test that a cancelled run writes no errors-*.json.
- [ ] Undo passes CancellationToken.None after journal rollback, or documents that rescan is needed; test that a cancelled Rescan keeps the old rows.
- [ ] Done when all fake-based tests pass.

Do this before Units 8 and 10.

### Unit 4: OffsetPlan: lookup cost and donor selection
Status: pending

Problem: Neighbours does donors.MinBy per missing file, O(files x donors) per folder. GeoTimeZone is synchronous; there is no sync-over-async to remove.

- [ ] Add tests: equidistant donors (lower index wins, as MinBy does today), donor only before, only after, single donor, no donors, two folders.
- [ ] Add a benchmark against a baseline for a large folder; no fixed timing bound (flaky in CI).
- [ ] Replace the linear scan with a sorted-donor search that keeps the same tie rule.
- [ ] Done when new tests pass and existing repair tests give identical output.

### Unit 5: LivePhotoPairing: pairing lookups
Status: pending

Problem: Group scans the full stills list per video and calls Folder() and Conflicting() repeatedly.

- [ ] Add a worst-case timing test (distinct content ids on both sides; unmatched videos with StillImageTime; times spread over many folders). Confirm it fails today.
- [ ] Add characterisation tests: same id in two folders; conflicting ids blocking name and time matches; two stills within 5 s; a taken still not reused by time; full output order including singles.
- [ ] Keep current comparers: ContentId ordinal and case-sensitive; folder and name OrdinalIgnoreCase. Test case-differing ids.
- [ ] Filter taken at query time, not at index-build time.
- [ ] Done when all tests pass with order and precedence unchanged.

### Unit 6: GalleryPipeline.Name: remove quadratic lookups
Status: pending

Problem: GalleryPipeline.Name (about lines 711-717) calls folders.Values.Distinct per isTaken call and files.Find per move.

- [ ] Add a characterisation test pinning name assignment for a folder with sidecars and collisions.
- [ ] Precompute the distinct folder set once; index files by path.
- [ ] Done when the characterisation test passes unchanged.

### Unit 7: ExifToolSession: cancellable reads and writes
Status: pending

Problem: Execute blocks on Task.WhenAll(...).Wait(_timeout) with no token. Stop waits 3 s before killing a busy exiftool.

- [ ] Test with a fake slow exiftool that cancelling returns within a stated bound (kill on cancel, not after ShutdownWait).
- [ ] Thread a token from ExifToolMetadataReader, MetadataWriter, SidecarWriter, Thumbnailer, MediaConverter, Deduplicator and GalleryPipeline, or a session-level token with a pipeline-level test.
- [ ] Do not cancel writes mid -overwrite_original, or clean up the _exiftool_tmp file; test it.
- [ ] Tests: session works again after a cancel; cancelled token sends nothing; timeout still throws TimeoutException; faulted read tasks observed.
- [ ] Done when all fake-based tests pass.

### Unit 8: GalleryPipeline: characterise, then split (after Unit 9)
Status: pending

Smell: GalleryPipeline.cs is 878 lines mixing input, dedup, repair, export and cleanup.

- [ ] Run Unit 9 first, so line references are current.
- [ ] Add characterisation tests for each gap: related-*.md for rotation and crop, errors-*.json, tiktok-done.txt, step-marker rerun, MoveAside of zips, Supply and CoverArt, duplicate Live Photo video handling, Restore of duplicates.jsonl, temp cleanup on failure. Fakes only.
- [ ] Extract one stage per commit, tests green after each. Keep stage order (Supply before Dedup; places task started before repair). Nested Staged and Run become top-level internal files.
- [ ] Done when characterisation tests pass unchanged and no stage exceeds a reviewed size.

### Unit 9: Finish review of files not yet read (first)
Status: pending

Not yet read: GalleryPipeline body, ImageAnalyzer (ReadAllBytesAsync near 318; OnnxModel lock near 55), Enricher, Geocoder, MediaConverter (four lock(_gate) sites), Cli/PipelineHandler (seven GetResult calls). Known O(n^2) files.Find and Exists in GalleryPipeline (about 300, 520, 532, 540, 557, 712-716); copy verification hashes each file twice.

- [ ] Run this unit first, before Units 3 and 8.
- [ ] Read each listed file; record a verdict as a revise note.
- [ ] Each concrete finding becomes a new unit with a failing test first.
- [ ] Done when every listed file has a verdict.

### Unit 10: CLI: async entry points (after handler tests)
Status: pending

Problem: PipelineHandler.cs calls .GetAwaiter().GetResult() at about lines 39, 79, 133, 146, 160, 168, 184.

- [ ] Write fake-based handler tests first for Run, Doctor, Install and undo commands. Seams needed because handlers build ProcessRunner directly.
- [ ] Make handlers async (public ICliHandler and CliApp.Invoke may change; bump the package version). Set ProcessTerminationTimeout = null on the root command (verify against the package version); test cancellation still stops between files and cleans temp.
- [ ] Extend CommandLineExitTests with faulted tasks: OperationCanceledException and FatalRunException keep exit codes through InvokeAsync.
- [ ] Done when no GetResult remains in src/Cli/src and tests are green.

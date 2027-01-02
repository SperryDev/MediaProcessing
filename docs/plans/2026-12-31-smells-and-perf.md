# Fix code smells and performance issues found in review
State: implementing
Change: Subagent review (Sonnet, read-only) disproved or narrowed several units: Unit 2 premise wrong (PLINQ already caps at ProcessorCount); Unit 4 has no sync-over-async; Unit 6 File.Exists duplicates do not exist; Unit 10 test claim false. Folding all findings in.
Change: User answered the open questions: public signature changes allowed (bump the package version); tests use fakes only; oversubscription was observed, so Unit 2 is reinstated with a cap.
Change: User asked to add the host-separation units (composition root, typed progress, host-supplied settings, abstractions project, stable result shapes) so the core can be hosted as a service, GUI or MCP server.
Change: User decided: the service owns the destination lock; the CLI works through the service. Unattended removal of originals becomes a config item. User asked for resume and watcher units.
Branch: feature/smells-unit-13-host-settings
Worktree: D:/MediaProcessing/MediaProcessing-wt/smells-unit-13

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
Review: model=sonnet prompt=1f88cd0c28a1
Concurrency: no [high] The order test cannot detect wrong pairing: ReverseDelay gives every file the same hash, so it passes with AsOrdered() removed. Fix: distinct hashes in duplicate pairs, assert exact Kept and each move's From and keeper. [high] ffmpeg oversubscription not addressed: QuarantineAsync (GalleryPipeline.Dedup.cs:47) runs IntegrityChecker under Parallel.ForEachAsync at ProcessorCount; neither cap nor MAGICK_THREAD_LIMIT affects it. Question for user. [medium] MAGICK_THREAD_LIMIT=1 applies to every child ProcessRunner starts, slowing single-image magick work. Question for user. [medium] WithDegreeOfParallelism(4) exceeds ProcessorCount on machines with fewer than 4 processors. Fix: Math.Min(4, Environment.ProcessorCount). [medium] Cap test does not fail without the cap on a 4-processor machine and can be flaky on timing. Fix: gate or barrier in the fake, cap settable by the test. [low] ProcessRunnerEnvironmentTests passes if the host already has MAGICK_THREAD_LIMIT=1. Fix: set a different parent value and restore it. [low] ProcessRunner overwrites a user-set MAGICK_THREAD_LIMIT. Question for user. [low] Deduplicator.cs:21 comment justifies 4 with multithreaded ffmpeg, which the fingerprint path does not use. Fix: correct comment, justify with measurement. [low] Unit text muddled: Problem line, fake described as IProcessRunner but fakes IFileFingerprinter, done condition not shown by order test. Fix: rewrite and record deviation. QUESTION: Should the integrity step (full ffmpeg decode) be capped in this unit? QUESTION: Should the fingerprint cap be fixed at 4, scale with core count, or be a setting? QUESTION: Should a MAGICK_THREAD_LIMIT set by the user take priority over the forced value of 1? QUESTION: Is slower single-image magick work acceptable, or should the limit apply only to parallel runs?

Problem: oversubscription from multithreaded magick and ffmpeg was observed during dedup (user confirmed). PLINQ defaults to ProcessorCount, too many when each process is multithreaded. Sonnet review found PLINQ already caps at ProcessorCount; the fixed cap and MAGICK_THREAD_LIMIT below are the change.

- [ ] Test with a fake IProcessRunner that records peak concurrent processes; assert peak stays within the cap. Done in 836c48f (FingerprintConcurrencyTests); checkbox left for the reviewer.
- [ ] Set MAGICK_THREAD_LIMIT for child processes and cap fingerprint degree of parallelism with a named constant. Done in 836c48f and ac2407d (ProcessRunnerEnvironmentTests).
- [ ] Assert the keeper follows incoming order when the fake finishes out of order. Done in 68c4ca5 (FingerprintOrderTests). prints[i] is paired with incoming[i] by AsOrdered(), which the test does not observe directly.
- [ ] Done when the cap test passes and print order is deterministic.

Decisions (user, after review): the cap is Math.Min(4, ProcessorCount); the integrity check is capped at the same limit (IntegrityChecker.BrokenAsync, tested in IntegrityConcurrencyTests); MAGICK_THREAD_LIMIT=1 is set only on the parallel runner (PipelineServices.ParallelRunner, built by PipelineHost) and only when the user has not set it. Single-image magick work keeps every thread.
Done: MediaConverter's parallel conversions use a limited runner (CliComponents). The cap test was checked red without the cap (peak 15 against 4).
Rerun review (Sonnet) findings folded in: the cap and integrity tests use an injected limit of 2, so they show the cap on any machine; the order test uses distinct hashes (a0/a2 and a1/a3) and asserts exact keepers and moves; the unlimited env test asserts the literal unset variable.
Follow-up (not in this unit's planned tests): wiring tests that PipelineHost.ConcurrentRunner sets the limit, that the dedup and integrity stages use ConcurrentRunner, and that CliComponents' converter runner is limited. Recorded in docs/open-items.md.

### Unit 3: Fingerprinter: cancellation through the call chain
Status: done
Commit: d3c8a99

Problem: MediaFingerprinter.Run blocks with GetAwaiter().GetResult() and CancellationToken.None, so Ctrl+C cannot stop a running tool.

- [ ] Test with a fake that cancelling during a long tool call returns promptly with OperationCanceledException.
- [ ] Thread a CancellationToken through Fingerprint and IFileFingerprinter (breaking change allowed; bump the package version). Callers: LibraryStore.Rescan, Deduplicator.Run, GalleryPipeline.Deliver, CLI Rescan and Undo, and tests. FileHashFingerprinter stays synchronous on safety-check paths (SafeFile, SourceRemoval, RecoverMoves, copy check).
- [ ] Use WithCancellation or Parallel.ForEachAsync so cancellation is not wrapped in AggregateException.
- [ ] Deduplicate's catch-all in GalleryPipeline must exclude OperationCanceledException; test that a cancelled run writes no errors-*.json.
- [ ] Undo passes CancellationToken.None after journal rollback, or documents that rescan is needed; test that a cancelled Rescan keeps the old rows.
- [ ] Done when all fake-based tests pass.

Do this before Units 8, 10 and 11.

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
Status: done

Smell: GalleryPipeline.cs is 878 lines mixing input, dedup, repair, export and cleanup.

- [x] Run Unit 9 first, so line references are current.
- [x] Add characterisation tests for each gap: related-*.md for rotation and crop, errors-*.json, tiktok-done.txt, step-marker rerun, MoveAside of zips, Supply and CoverArt, duplicate Live Photo video handling, Restore of duplicates.jsonl, temp cleanup on failure. Deviation: real tools (ExifTool, ImageMagick, ffmpeg) in Cli tests, not fakes, as the user chose.
- [x] Extract one stage per commit, tests green after each. Keep stage order. Nested Staged and Run became top-level internal files; the stages are partial-class files of GalleryPipeline (Deliver, Dedup, Repair, Enrich, Chunk), not separate classes.
- [x] Done when characterisation tests pass unchanged and no stage exceeds a reviewed size. Deviation: no size threshold was set; the largest file is GalleryPipeline.Chunk.cs at 216 lines. The user marked the unit done.

Open: the rotation fixture needs camera tags to be related (see Unit 1 notes). Two intermittent failures were seen once each (ModelStoreTests, IntegrationDataTests); not investigated.

### Unit 9: Finish review of files not yet read (first)
Status: done

Not yet read: GalleryPipeline body, ImageAnalyzer (ReadAllBytesAsync near 318; OnnxModel lock near 55), Enricher, Geocoder, MediaConverter (four lock(_gate) sites), Cli/PipelineHandler (seven GetResult calls). Known O(n^2) files.Find and Exists in GalleryPipeline (about 300, 520, 532, 540, 557, 712-716); copy verification hashes each file twice.

- [ ] Run this unit first, before Units 3 and 8.
- [ ] Read each listed file; record a verdict as a revise note.
- [ ] Each concrete finding becomes a new unit with a failing test first.
- [ ] Done when every listed file has a verdict.

Verdicts (targeted reads; not every line of each file was read):
- GalleryPipeline.cs: revise. Files.Find per item remains at about 538, 546, 563-572 and 589 (Name at 300 is fixed in unit 6). Line 522 passes a files.Exists scan as the dedup sub-gallery callback, called per incoming file: O(n x m). New unit 23 (index by path; set for Exists). Copy verification (about 240-256): not confirmed as hashing twice from the lines read; needs a measurement before it becomes a unit.
- MediaConverter.cs: keep. The locks at about 100 (profile choice) and 159 (name reservation) are short; conversion runs outside them.
- ImageAnalyzer.cs: keep. ReadAllBytesAsync reads one fixed-size raw buffer (size x size x 3), not a large file.
- Enricher.cs, Geocoder.cs: keep. No sync-over-async found by search (no Wait() or Result). Not read line by line.
- Cli/PipelineHandler.cs: covered by unit 10 (done).

### Unit 10: CLI: async entry points (after handler tests)
Status: done
Commit: 0b04484

Problem: PipelineHandler.cs calls .GetAwaiter().GetResult() at about lines 39, 79, 133, 146, 160, 168, 184.

- [ ] Write fake-based handler tests first for Run, Doctor, Install and undo commands. Seams needed because handlers build ProcessRunner directly.
- [ ] Make handlers async (public ICliHandler and CliApp.Invoke may change; bump the package version). Set ProcessTerminationTimeout = null on the root command (verify against the package version); test cancellation still stops between files and cleans temp.
- [ ] Extend CommandLineExitTests with faulted tasks: OperationCanceledException and FatalRunException keep exit codes through InvokeAsync.
- [ ] Done when no GetResult remains in src/Cli/src and tests are green.

### Unit 11: Core: move the composition root out of Cli
Status: done (HostTools in 5015b87; fixture test in 3f9c812). Lite gate: Core 341 passed, Cli 188 passed.

Problem: PipelineHandler.Run builds ProcessRunner, ExifToolSession, HttpClient, AiServices and PipelineServices itself. A service, GUI or MCP host would have to copy this wiring.

- [ ] Write a fake-based test that PipelineHost.Create(settings, options) returns services that run GalleryPipeline end to end on a small fixture folder. It fails today (no such type).
- [ ] Add PipelineHost.Create in Core: takes settings and a host-supplied tool and model folder; returns PipelineServices plus an IAsyncDisposable.
- [ ] Cli PipelineHandler calls PipelineHost.Create; it keeps only parsing and printing.
- [ ] Done when Cli and the new test both pass and Cli holds no ProcessRunner or ExifToolSession construction.

Depends on Unit 3 (cancellation) and Unit 10 (async handlers).

### Unit 12: Core: typed progress events; move ConsoleProgress to Cli
Status: pending

Problem: progress is a single Action<string> (OnStep). Hosts get no structured step, item, warning or done events. ConsoleProgress, a console renderer, sits in Core.

- [ ] Write a test that a run emits PipelineEvent records for step start, item done, warning, error and finish, in order. It fails today.
- [ ] Add PipelineEvent records and IProgress<PipelineEvent> in Core; keep OnStep as an adapter until Cli moves.
- [ ] Move ConsoleProgress to src/Cli/src and render events there.
- [ ] Done when no Console or TextWriter rendering remains in src/Core/src and the event-order test passes.

### Unit 13: Core: host-supplied settings and folders
Status: done
Commit: a91604a

Problem: PipelineHandler reads settings and derives AppFolder and model paths from disk itself (LoadSettings, AppFolder).

- [ ] Write a test that GalleryPipeline runs from a Settings object and paths passed in, with no reads from the user profile. It fails today.
- [ ] Move LoadSettings and AppFolder into Cli; Core takes a Settings instance and folder paths.
- [ ] Done when Core reads no path under the user profile and tests pass.

### Unit 14: Abstractions project for shared contracts (needs approval)
Status: done
Commit: c81473e

Problem: the contracts live in Core/src/Contracts beside implementations. A GUI or MCP host that references only contracts would still pull in ONNX and ImageMagick dependencies.

- [ ] Ask the user for approval first: this changes public namespaces (CLAUDE.md requires it).
- [ ] Write a test that the Abstractions project references no package other than the BCL, and that Core and components still compile against it. It fails today (no project).
- [ ] Move the interfaces and event and result records to MediaProcessing.Abstractions; Core references it.
- [ ] Done when the dependency test passes and the package still builds with warnings as errors.

Do not start until the user approves.

### Unit 15: Stable result shapes for serialisation
Status: done
Commit: dea848f

Problem: RunSummary, DedupResult and the events are records with no serialised contract. MCP or a service API needs stable JSON.

- [ ] Write a golden-file test that serialises RunSummary and DedupResult to JSON and compares against a committed fixture. It fails today (no fixture).
- [ ] Add explicit property names and a schema version field; keep the existing record shapes unchanged for Cli output.
- [ ] Done when the golden test passes and Cli output is unchanged.

### Unit 16: Run record: resume identity and options check
Status: done. Resume test starts from a pre-cancelled run on an empty source folder, not a cancel after step N (no files to step through). Added `--force` (RunOptions.Force, default false). Lite gate: Core 343, Cli 188, Package 27 passed.

Problem: no run record. A restart cannot tell an interrupted run from a finished one, or that options changed.

- [ ] Write a test: start a run, cancel it after step N, restart with the same options; assert it resumes the same run id and finishes. It fails today.
- [ ] Write a test: restart with changed options is refused unless the user forces it. It fails today.
- [ ] Add a runs table in LibraryStore (run id, options hash, status, started, finished, current stage).
- [ ] Done when both tests pass and existing PipelineTests stay green.

Depends on Unit 11 (host creates the run).

### Unit 17: Crash safety: idempotent delivery
Status: pending

Problem: a crash between a move and CompleteStep can redo or double-deliver a file.

- [ ] Write a test: a fake fault after the move and before CompleteStep; rerun must not deliver the file twice. It fails today.
- [ ] On startup, reconcile renames.jsonl and duplicates.jsonl against disk: a move with the target present and the source gone is marked done; the reverse is retried or reported.
- [ ] Done when the fault test and reconciliation tests pass.

Depends on Unit 16.

### Unit 18: Service owns the destination lock
Status: done (9030200). Service library over the named pipe; run, status, undo-rename and restore-duplicates go to a running service; CLI forwards them; Controller split. Not verified: integration tests (not run on request). The in-process path is covered by the existing Cli tests.

Decision (user): the service owns the destination; the CLI works through it. Problem: LibraryStore.Open takes an exclusive lock, so the CLI and a running service block each other.

- [ ] Write a test: while a service holds the destination, a CLI run is refused with a clear message, or forwarded to the service. It fails today.
- [ ] Add a local IPC endpoint on the service (named pipe on Windows) for run, status and undo requests.
- [ ] CLI sends requests to the service when it is running; otherwise it runs in-process as now.
- [ ] Done when both paths pass the tests and the lock is never taken twice.

Depends on Units 11 and 16.

### Unit 19: Persistent job queue in the service
Status: done. Jobs persist in library.db (jobs table); JobBacklog (Controller) runs them one at a time and recovers running jobs on start. Not yet wired: the service's pipe has no enqueue command and does not start the backlog on its own. Lite gate: Core 343, Service 5, Cli 173 (integration not run), repo rules 29.

Problem: a service loses queued runs on restart.

- [ ] Write a test: enqueue two jobs, restart the host, both run once in order. It fails today.
- [ ] Store jobs in library.db with state (queued, running, done, failed); one run at a time per destination.
- [ ] Done when the restart test passes.

Depends on Units 16 and 18.

### Unit 20: Watcher host: settle, group, overflow, pause
Status: partly done. WatchTracker (Controller) covers settle, group by name stem, zip completeness and overflow rescan (4 tests, red first). Not done: the FileSystemWatcher host in the service and pause. Lite gate: Service 9, repo rules 29.

Problem: no watcher exists. Files can be half-written when seen; Live Photo halves and zip exports can arrive minutes apart; buffer overflows drop events.

- [ ] Write fake-clock tests: a file still growing is not enqueued; a Live Photo pair arriving 3 minutes apart is grouped; a zip is enqueued only when its central directory reads; an overflow triggers a full rescan. All fail today.
- [ ] Add a watcher in the service host (not Core) that enqueues settled groups as jobs.
- [ ] Pause enqueueing while a run is active; resume after it ends.
- [ ] Done when the fake-clock and overflow tests pass.

Depends on Unit 19.

### Unit 21: Reconciliation against the files table
Status: pending

Problem: missed watcher events leave files unprocessed.

- [ ] Write a test: a file present in the source but absent from the files table is enqueued by the periodic reconcile. It fails today.
- [ ] Add a timer in the service that compares the source folders with the files table and enqueues the difference.
- [ ] Done when the reconcile test passes.

Depends on Unit 20.

### Unit 22: Config: unattended removal of originals (default off)
Status: pending

Decision (user): removing originals with the watcher is a config item.

- [ ] Write a test: with the watcher on and the default settings, originals are kept after delivery. It fails today.
- [ ] Add a setting (for example UnattendedRemoveOriginals, default false) in Settings; the service honours it and the CLI keeps its current prompt.
- [ ] Done when the default test passes and the setting round-trips through Settings parsing.

Depends on Unit 13.

### Unit 23: GalleryPipeline dedup lookups (from the unit 9 review)
Status: pending

Problem: the dedup sub-gallery callback scans files per incoming file (files.Exists), and the move, failure and Relate paths call files.Find per item.

- [ ] Characterisation test: a duplicate Live Photo video moves with its still, and a failed dedup item keeps its source name in errors.
- [ ] Build a set of paths that have a video, and a dictionary by path, once per dedup run; use them in the callback and in the loops.
- [ ] Done when the characterisation test passes unchanged.

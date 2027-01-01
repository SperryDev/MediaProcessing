# Implement: Fix code smells and performance issues found in review
Plan: docs/plans/2026-12-31-smells-and-perf.md
Worktree: D:/MediaProcessing/MediaProcessing-wt/smells-unit-13
Branch: feature/smells-unit-13-host-settings

Use the AiDevHelpers MCP tools for every step they cover, in the preferred IDE (ide_get_preferred; when none is stored, the IDE that has the solution open, else Visual Studio).

Build a changed project as soon as no other step or running unit will change it, or a project it uses, before its next test. Build only the changed projects and the test projects they affect, once, then test without building again. Clean and rebuild the solution only when an error blocks the work and a normal build cannot clear it.

## Unit 1: Dedup: cache library tags for comparisons

Problem: Deduplicator reads library tags with reader.Read inside SamePhoto and Relate (edit, crop and turned-copy paths). One library file is read again per comparison.

- [ ] Test with a counting fake reader: each library file is read at most once per comparison, and a library file never compared is read 0 times.
- [ ] Test invalidation: a library winner that gains a date or GPS from Transfer is re-read before a later comparison.
- [ ] Exclude Transfer's re-read of the target from the cache, or invalidate it after Execute.
- [ ] Assert Kept, Moved, Failed and Related explicitly for the edit, crop and turned-copy paths.
- [ ] Done when the counting, invalidation and result tests pass and DedupTests stay green.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 2: Dedup: cap fingerprint concurrency

Problem: oversubscription from multithreaded magick and ffmpeg was observed during dedup (user confirmed). PLINQ defaults to ProcessorCount, too many when each process is multithreaded.

- [ ] Test with a fake IProcessRunner that records peak concurrent processes; assert peak stays within the cap. It fails today.
- [ ] Set MAGICK_THREAD_LIMIT for child processes and cap fingerprint degree of parallelism with a named constant.
- [ ] Assert prints[i] matches incoming[i] when the fake finishes out of order.
- [ ] Done when the cap test passes and print order is deterministic.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 3: Fingerprinter: cancellation through the call chain

Problem: MediaFingerprinter.Run blocks with GetAwaiter().GetResult() and CancellationToken.None, so Ctrl+C cannot stop a running tool.

- [ ] Test with a fake that cancelling during a long tool call returns promptly with OperationCanceledException.
- [ ] Thread a CancellationToken through Fingerprint and IFileFingerprinter (breaking change allowed; bump the package version). Callers: LibraryStore.Rescan, Deduplicator.Run, GalleryPipeline.Deliver, CLI Rescan and Undo, and tests. FileHashFingerprinter stays synchronous on safety-check paths (SafeFile, SourceRemoval, RecoverMoves, copy check).
- [ ] Use WithCancellation or Parallel.ForEachAsync so cancellation is not wrapped in AggregateException.
- [ ] Deduplicate's catch-all in GalleryPipeline must exclude OperationCanceledException; test that a cancelled run writes no errors-*.json.
- [ ] Undo passes CancellationToken.None after journal rollback, or documents that rescan is needed; test that a cancelled Rescan keeps the old rows.
- [ ] Done when all fake-based tests pass.

Do this before Units 8, 10 and 11.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 4: OffsetPlan: lookup cost and donor selection

Problem: Neighbours does donors.MinBy per missing file, O(files x donors) per folder. GeoTimeZone is synchronous; there is no sync-over-async to remove.

- [ ] Add tests: equidistant donors (lower index wins, as MinBy does today), donor only before, only after, single donor, no donors, two folders.
- [ ] Add a benchmark against a baseline for a large folder; no fixed timing bound (flaky in CI).
- [ ] Replace the linear scan with a sorted-donor search that keeps the same tie rule.
- [ ] Done when new tests pass and existing repair tests give identical output.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 5: LivePhotoPairing: pairing lookups

Problem: Group scans the full stills list per video and calls Folder() and Conflicting() repeatedly.

- [ ] Add a worst-case timing test (distinct content ids on both sides; unmatched videos with StillImageTime; times spread over many folders). Confirm it fails today.
- [ ] Add characterisation tests: same id in two folders; conflicting ids blocking name and time matches; two stills within 5 s; a taken still not reused by time; full output order including singles.
- [ ] Keep current comparers: ContentId ordinal and case-sensitive; folder and name OrdinalIgnoreCase. Test case-differing ids.
- [ ] Filter taken at query time, not at index-build time.
- [ ] Done when all tests pass with order and precedence unchanged.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 6: GalleryPipeline.Name: remove quadratic lookups

Problem: GalleryPipeline.Name (about lines 711-717) calls folders.Values.Distinct per isTaken call and files.Find per move.

- [ ] Add a characterisation test pinning name assignment for a folder with sidecars and collisions.
- [ ] Precompute the distinct folder set once; index files by path.
- [ ] Done when the characterisation test passes unchanged.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 7: ExifToolSession: cancellable reads and writes

Problem: Execute blocks on Task.WhenAll(...).Wait(_timeout) with no token. Stop waits 3 s before killing a busy exiftool.

- [ ] Test with a fake slow exiftool that cancelling returns within a stated bound (kill on cancel, not after ShutdownWait).
- [ ] Thread a token from ExifToolMetadataReader, MetadataWriter, SidecarWriter, Thumbnailer, MediaConverter, Deduplicator and GalleryPipeline, or a session-level token with a pipeline-level test.
- [ ] Do not cancel writes mid -overwrite_original, or clean up the _exiftool_tmp file; test it.
- [ ] Tests: session works again after a cancel; cancelled token sends nothing; timeout still throws TimeoutException; faulted read tasks observed.
- [ ] Done when all fake-based tests pass.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 8: GalleryPipeline: characterise, then split (after Unit 9)

Smell: GalleryPipeline.cs is 878 lines mixing input, dedup, repair, export and cleanup.

- [ ] Run Unit 9 first, so line references are current.
- [ ] Add characterisation tests for each gap: related-*.md for rotation and crop, errors-*.json, tiktok-done.txt, step-marker rerun, MoveAside of zips, Supply and CoverArt, duplicate Live Photo video handling, Restore of duplicates.jsonl, temp cleanup on failure. Fakes only.
- [ ] Extract one stage per commit, tests green after each. Keep stage order (Supply before Dedup; places task started before repair). Nested Staged and Run become top-level internal files.
- [ ] Done when characterisation tests pass unchanged and no stage exceeds a reviewed size.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 9: Finish review of files not yet read (first)

Not yet read: GalleryPipeline body, ImageAnalyzer (ReadAllBytesAsync near 318; OnnxModel lock near 55), Enricher, Geocoder, MediaConverter (four lock(_gate) sites), Cli/PipelineHandler (seven GetResult calls). Known O(n^2) files.Find and Exists in GalleryPipeline (about 300, 520, 532, 540, 557, 712-716); copy verification hashes each file twice.

- [ ] Run this unit first, before Units 3 and 8.
- [ ] Read each listed file; record a verdict as a revise note.
- [ ] Each concrete finding becomes a new unit with a failing test first.
- [ ] Done when every listed file has a verdict.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 10: CLI: async entry points (after handler tests)

Problem: PipelineHandler.cs calls .GetAwaiter().GetResult() at about lines 39, 79, 133, 146, 160, 168, 184.

- [ ] Write fake-based handler tests first for Run, Doctor, Install and undo commands. Seams needed because handlers build ProcessRunner directly.
- [ ] Make handlers async (public ICliHandler and CliApp.Invoke may change; bump the package version). Set ProcessTerminationTimeout = null on the root command (verify against the package version); test cancellation still stops between files and cleans temp.
- [ ] Extend CommandLineExitTests with faulted tasks: OperationCanceledException and FatalRunException keep exit codes through InvokeAsync.
- [ ] Done when no GetResult remains in src/Cli/src and tests are green.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 11: Core: move the composition root out of Cli

Problem: PipelineHandler.Run builds ProcessRunner, ExifToolSession, HttpClient, AiServices and PipelineServices itself. A service, GUI or MCP host would have to copy this wiring.

- [ ] Write a fake-based test that PipelineHost.Create(settings, options) returns services that run GalleryPipeline end to end on a small fixture folder. It fails today (no such type).
- [ ] Add PipelineHost.Create in Core: takes settings and a host-supplied tool and model folder; returns PipelineServices plus an IAsyncDisposable.
- [ ] Cli PipelineHandler calls PipelineHost.Create; it keeps only parsing and printing.
- [ ] Done when Cli and the new test both pass and Cli holds no ProcessRunner or ExifToolSession construction.

Depends on Unit 3 (cancellation) and Unit 10 (async handlers).

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 12: Core: typed progress events; move ConsoleProgress to Cli

Problem: progress is a single Action<string> (OnStep). Hosts get no structured step, item, warning or done events. ConsoleProgress, a console renderer, sits in Core.

- [ ] Write a test that a run emits PipelineEvent records for step start, item done, warning, error and finish, in order. It fails today.
- [ ] Add PipelineEvent records and IProgress<PipelineEvent> in Core; keep OnStep as an adapter until Cli moves.
- [ ] Move ConsoleProgress to src/Cli/src and render events there.
- [ ] Done when no Console or TextWriter rendering remains in src/Core/src and the event-order test passes.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 13: Core: host-supplied settings and folders

Problem: PipelineHandler reads settings and derives AppFolder and model paths from disk itself (LoadSettings, AppFolder).

- [ ] Write a test that GalleryPipeline runs from a Settings object and paths passed in, with no reads from the user profile. It fails today.
- [ ] Move LoadSettings and AppFolder into Cli; Core takes a Settings instance and folder paths.
- [ ] Done when Core reads no path under the user profile and tests pass.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 14: Abstractions project for shared contracts (needs approval)

Problem: the contracts live in Core/src/Contracts beside implementations. A GUI or MCP host that references only contracts would still pull in ONNX and ImageMagick dependencies.

- [ ] Ask the user for approval first: this changes public namespaces (CLAUDE.md requires it).
- [ ] Write a test that the Abstractions project references no package other than the BCL, and that Core and components still compile against it. It fails today (no project).
- [ ] Move the interfaces and event and result records to MediaProcessing.Abstractions; Core references it.
- [ ] Done when the dependency test passes and the package still builds with warnings as errors.

Do not start until the user approves.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 15: Stable result shapes for serialisation

Problem: RunSummary, DedupResult and the events are records with no serialised contract. MCP or a service API needs stable JSON.

- [ ] Write a golden-file test that serialises RunSummary and DedupResult to JSON and compares against a committed fixture. It fails today (no fixture).
- [ ] Add explicit property names and a schema version field; keep the existing record shapes unchanged for Cli output.
- [ ] Done when the golden test passes and Cli output is unchanged.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 16: Run record: resume identity and options check

Problem: no run record. A restart cannot tell an interrupted run from a finished one, or that options changed.

- [ ] Write a test: start a run, cancel it after step N, restart with the same options; assert it resumes the same run id and finishes. It fails today.
- [ ] Write a test: restart with changed options is refused unless the user forces it. It fails today.
- [ ] Add a runs table in LibraryStore (run id, options hash, status, started, finished, current stage).
- [ ] Done when both tests pass and existing PipelineTests stay green.

Depends on Unit 11 (host creates the run).

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 17: Crash safety: idempotent delivery

Problem: a crash between a move and CompleteStep can redo or double-deliver a file.

- [ ] Write a test: a fake fault after the move and before CompleteStep; rerun must not deliver the file twice. It fails today.
- [ ] On startup, reconcile renames.jsonl and duplicates.jsonl against disk: a move with the target present and the source gone is marked done; the reverse is retried or reported.
- [ ] Done when the fault test and reconciliation tests pass.

Depends on Unit 16.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 18: Service owns the destination lock

Decision (user): the service owns the destination; the CLI works through it. Problem: LibraryStore.Open takes an exclusive lock, so the CLI and a running service block each other.

- [ ] Write a test: while a service holds the destination, a CLI run is refused with a clear message, or forwarded to the service. It fails today.
- [ ] Add a local IPC endpoint on the service (named pipe on Windows) for run, status and undo requests.
- [ ] CLI sends requests to the service when it is running; otherwise it runs in-process as now.
- [ ] Done when both paths pass the tests and the lock is never taken twice.

Depends on Units 11 and 16.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 19: Persistent job queue in the service

Problem: a service loses queued runs on restart.

- [ ] Write a test: enqueue two jobs, restart the host, both run once in order. It fails today.
- [ ] Store jobs in library.db with state (queued, running, done, failed); one run at a time per destination.
- [ ] Done when the restart test passes.

Depends on Units 16 and 18.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 20: Watcher host: settle, group, overflow, pause

Problem: no watcher exists. Files can be half-written when seen; Live Photo halves and zip exports can arrive minutes apart; buffer overflows drop events.

- [ ] Write fake-clock tests: a file still growing is not enqueued; a Live Photo pair arriving 3 minutes apart is grouped; a zip is enqueued only when its central directory reads; an overflow triggers a full rescan. All fail today.
- [ ] Add a watcher in the service host (not Core) that enqueues settled groups as jobs.
- [ ] Pause enqueueing while a run is active; resume after it ends.
- [ ] Done when the fake-clock and overflow tests pass.

Depends on Unit 19.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 21: Reconciliation against the files table

Problem: missed watcher events leave files unprocessed.

- [ ] Write a test: a file present in the source but absent from the files table is enqueued by the periodic reconcile. It fails today.
- [ ] Add a timer in the service that compares the source folders with the files table and enqueues the difference.
- [ ] Done when the reconcile test passes.

Depends on Unit 20.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 22: Config: unattended removal of originals (default off)

Decision (user): removing originals with the watcher is a config item.

- [ ] Write a test: with the watcher on and the default settings, originals are kept after delivery. It fails today.
- [ ] Add a setting (for example UnattendedRemoveOriginals, default false) in Settings; the service honours it and the CLI keeps its current prompt.
- [ ] Done when the default test passes and the setting round-trips through Settings parsing.

Depends on Unit 13.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

# Fix code smells and performance issues found in review
State: draft

## Units

### Unit 1: Dedup: read library tags once per run
Status: pending

Problem: Deduplicator.cs reads metadata with reader.Read for InLibrary candidates inside SamePhoto (line ~219), Relate (~155, ~184) and the turned-copy search, so one library file is read again for every comparison.

- [ ] Add a test in src/Core/tests/DedupTests.cs with a counting reader; assert each library path is read at most once per run. It fails today.
- [ ] Cache tags per Candidate (Lazy<MediaTags> or read once at index time).
- [ ] Done when the counting test passes, all DedupTests stay green, and result lists are unchanged.

### Unit 2: Dedup: bound fingerprint parallelism
Status: pending

Problem: Deduplicator.cs line ~61 runs incoming.AsParallel() over fingerprinter.Fingerprint, which starts ffmpeg and magick processes with no degree limit.

- [ ] Test with a fake IProcessRunner that records peak concurrent calls; assert peak <= Environment.ProcessorCount. It fails today on a large batch.
- [ ] Use ParallelOptions with MaxDegreeOfParallelism = Environment.ProcessorCount (or a named constant).
- [ ] Done when the concurrency test passes and print order stays deterministic.

### Unit 3: Fingerprinter: remove sync-over-async and honour cancellation
Status: pending

Problem: MediaFingerprinter.cs line ~149 calls runner.RunAsync(...).GetAwaiter().GetResult() with CancellationToken.None and a 10-minute timeout, so Ctrl+C cannot stop a running tool.

- [ ] Test that cancelling during a fake long-running tool call returns promptly with OperationCanceledException.
- [ ] Thread a CancellationToken through Fingerprint and IFileFingerprinter and await RunAsync. Check Cli and tests for call sites; no public namespace changes.
- [ ] Done when the cancellation test passes and all callers compile with warnings as errors.

### Unit 4: OffsetPlan: remove .Result and make Neighbours scale
Status: pending

Problem: OffsetPlan.cs line ~32 uses TimeZoneLookup.GetTimeZone(...).Result; Format calls TimeZoneInfo.FindSystemTimeZoneById on every call; Neighbours (lines ~57-75) does donors.MinBy per missing file, which is O(files x donors) per folder.

- [ ] Add a test with a 5,000-file folder where most lack offsets, asserting Neighbours finishes under a generous bound; add a test that the nearest donor is picked. The timing test fails today.
- [ ] Remove .Result (async path, or cache the zone lookup), and cache zone-to-TimeZoneInfo.
- [ ] Pick the nearest donor by binary search over sorted donor indices.
- [ ] Done when new tests pass and existing repair tests give identical output.

### Unit 5: LivePhotoPairing: index stills by folder and content id
Status: pending

Problem: LivePhotoPairing.cs lines ~33, ~43, ~63-65 scan the full stills list per video and call Folder() and Conflicting() repeatedly; cost is O(videos x stills) with string work each time.

- [ ] Add a 10,000-item test asserting Group completes under a generous bound, plus a characterisation test that pins current pairs on existing fixtures. The timing test fails today.
- [ ] Precompute folder per item and build lookups (by content id, by folder, by name key) before pairing.
- [ ] Done when timing and characterisation tests pass, with pairing order and precedence unchanged.

### Unit 6: RenamePlanner: O(1) sidecar duplicate check
Status: pending

Problem: RenamePlanner.cs line ~134 uses moves.Exists (linear) inside a loop over sidecar extensions, and File.Exists runs up to six times per item.

- [ ] Add a characterisation test that Add produces the same moves for an item with a sidecar already planned.
- [ ] Keep a HashSet<string> of planned From paths (OrdinalIgnoreCase) beside the list; cut duplicate File.Exists calls where it reads cleanly.
- [ ] Done when the characterisation test passes unchanged.

### Unit 7: ExifToolSession: cancellable Execute
Status: pending

Problem: ExifToolSession.cs Execute blocks on Task.WhenAll(...).Wait(_timeout) with no CancellationToken; Stop runs only on timeout.

- [ ] Test that cancelling during a fake slow exiftool returns within a short bound. It fails today.
- [ ] Add an optional CancellationToken to Execute; on cancel, Stop and throw OperationCanceledException.
- [ ] Done when the cancellation test passes and existing ExifTool tests stay green.

### Unit 8: GalleryPipeline: characterise, then split the 878-line class
Status: pending

Smell: src/Core/src/Services/Pipeline/GalleryPipeline.cs is 878 lines and mixes input, dedup, metadata repair, export and cleanup.

- [ ] Add characterisation tests through the public RunAsync path for any stage PipelineTests does not already pin. They must pass before any move.
- [ ] Extract one class per stage behind the existing RunAsync. No public namespace changes; ask before deleting any file.
- [ ] Done when characterisation tests pass unchanged and GalleryPipeline.cs is under 300 lines.

### Unit 9: Finish review of files not yet read
Status: pending

Not covered by the first pass: GalleryPipeline.cs body, ImageAnalyzer.cs (File.ReadAllBytesAsync near line ~318; OnnxModel lock near line ~55), Enricher.cs, Geocoder.cs, MediaConverter.cs (four lock(_gate) sites), Cli/PipelineHandler.cs (seven GetAwaiter().GetResult() calls).

- [ ] Read each listed file and record a verdict (no issue, or a concrete finding) as a revise note on this plan.
- [ ] Add a unit for each concrete finding.
- [ ] Done when every listed file has a recorded verdict.

### Unit 10: CLI: move sync-over-async to async entry points
Status: pending

Problem: src/Cli/src/PipelineHandler.cs calls .GetAwaiter().GetResult() at lines ~39, 79, 133, 146, 160, 168, 184.

- [ ] Confirm existing CliTests pin the exit codes of these handlers.
- [ ] Make handler methods async and await them from the command entry point.
- [ ] Done when no GetResult remains in src/Cli/src and CliTests are green.

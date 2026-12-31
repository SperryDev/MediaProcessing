# Hardening follow-ups for the service and data layer
State: draft
Change: User asked to add the EF Core move to this plan. Unit 1 (schema versioning) is replaced by the EF Core plan's migrations unit, and the rest are unchanged.
Change: Review findings and answers folded in: dedicated service account, local-only integration tests, warn-only tool versions, green build as the merge gate. Open decisions are marked OPEN.
Change: User answered the open questions: a separate user group may connect and use the service's actions (group name still to be chosen); tool versions use an accepted range (same major.minor); a file still held open stays unqueued; repository async waits for smells-and-perf units 3 and 10. The batch rule moves to the plan header; the stale change notes are removed.
Change: User named the group: MediaProcessingAdmins. Recorded in unit 2 and the decisions record. The group is separate from the built-in Administrators group, as decided earlier.

## Units

### Unit 1: Schema work is delivered by the EF Core plan
Status: pending

Pointer only; not a unit of work. Done when 2026-12-31-efcore-library-store is complete.

- [ ] Done when the EF Core plan is complete.

Blocks smells-and-perf units 16-19.

### Unit 2: Pipe ACL: service account, owner, and MediaProcessingAdmins
Status: pending

Decision: the service runs as a dedicated Windows account. Decision (user): members of the MediaProcessingAdmins group may connect and use the service's actions. This group is separate from the built-in Administrators group. Fold into smells-and-perf unit 18's creation step.

- [ ] Test: assert the exact PipeSecurity rules: the service account, the owning user and MediaProcessingAdmins only; no Everyone, Anonymous or Network. It fails until the ACL is set.
- [ ] Create the pipe with FirstPipeInstance and deny NETWORK.
- [ ] Test: the CLI verifies the server's owner before sending a request; a positive owner-connect test.
- [ ] Test: a MediaProcessingAdmins member connects and runs an action; a non-member is refused (manual, needs a second account).
- [ ] Create the MediaProcessingAdmins group, if it does not exist, as a separate approved system change.
- [ ] Done when the ACL and owner-check tests pass.

### Unit 3: Integration tests run locally, never on a public runner
Status: pending

Decision: integration tests run from a local script only. The personal test archive must not reach any hosted runner.

- [ ] Problem restated: ci.yml already installs the tools and runs the suite; tests skip only when test data is missing.
- [ ] Test: the local run fails if any integration test is skipped while test data is present.
- [ ] Pin tool versions per unit 7 first.
- [ ] Ask before running them (CLAUDE.md). No job is added to ci.yml; any future workflow goes in its own file.
- [ ] Done when the local script runs green with zero skipped.

### Unit 4: Benchmarks mapped to each perf unit
Status: pending

Map each perf unit to a benchmark or a count assertion: OffsetPlan (smells unit 4), LivePhotoPairing (smells unit 5), GalleryPipeline.Name (smells unit 7), dedup reads and concurrency (smells units 1-2, count assertions). RenamePlanner has no perf unit, so it gets no benchmark.

- [ ] Inputs: a large folder, many unmatched videos, many collisions, sized to hit the slow path.
- [ ] Commit a summary file with machine and commit hash.
- [ ] Project follows RepoRules: src/<Area> layout, solution folder, IsPackable=false, central versions; check BenchmarkDotNet's licence.
- [ ] Done when the baseline is committed before the matching perf unit starts.

### Unit 5: Watcher real-folder test, written before the watcher
Status: pending

Written inside smells-and-perf unit 20, before the implementation, so the red state is real.

- [ ] Overflow test: disable reconcile, force overflow with a small buffer and a blocked handler; assert the Error path fired and dropped files were enqueued.
- [ ] Slow-writer test: hold the file open past the settle window; assert no enqueue until close, then exactly one enqueue with full size.
- [ ] Decision: a file still held open stays unqueued, even after the settle window; it is enqueued only once closed.
- [ ] Settle window is injectable; generous timeouts.
- [ ] Done when both tests pass on Windows.

### Unit 6: Decision and open-item records
Status: pending

Decisions go in a labelled decisions section of docs/behaviour.md, since its existing content is differences from the PowerShell module.

- [ ] Record: the service owns the destination lock; the CLI works through it; unattended removal of originals defaults to off; EF Core for LibraryStore; a dedicated service account; the MediaProcessingAdmins group may use the service; integration tests run locally only; tool versions warn in doctor; accepted version ranges; stalled open files stay unqueued; repository async after smells-and-perf units 3 and 10.
- [ ] List unbuilt items in docs/open-items.md: pipe ACL, watcher, service lock, originals config, integration lane.
- [ ] Done when a reader finds every decision and open item without the plan files.

### Unit 7: Tool version pins: accepted ranges and parsing
Status: pending

Decision: a newer tool version warns in doctor; it does not block a run. Decision: accept a range (same major.minor); a newer minor warns.

- [ ] Parse the full version: Toolchain.cs:18 reduces magick 7.1.2-38 to 7.1, so patch upgrades go unnoticed. Test that 7.1.2-39 is accepted within 7.1.
- [ ] Test the range boundaries and a newer minor for each of exiftool, magick, ffmpeg and the remaining tool named in Toolchain.Tools. Older versions already report TooOld (Toolchain.cs:33).
- [ ] Define InstallAsync for a newer tool (it must not try to install an older one) and test it.
- [ ] Reconcile the existing Toolchain.Tools columns (ffmpeg min 9.0, pin 9.1) rather than adding a third.
- [ ] Done when the range tests pass.

### Unit 8: Merge gate and batch order
Status: pending

Batch rule and order are in the plan header; this unit only confirms them.

- [ ] Confirm the header lists the merge gate (green local full build and test run) and the batch order.
- [ ] Done when the header is confirmed.

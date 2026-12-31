# Hardening follow-ups for the service and data layer
State: draft
Change: User asked to add the EF Core move to this plan. Unit 1 (schema versioning) is replaced by the EF Core plan's migrations unit, and the rest are unchanged.
Change: Review findings and answers folded in: dedicated service account, local-only integration tests, warn-only tool versions, green build as the merge gate. Open decisions are marked OPEN.

## Units

### Unit 1: Schema work is delivered by the EF Core plan
Status: pending

Pointer only; not a unit of work. Done when 2026-12-31-efcore-library-store is complete (its units are revised and it needs a new approval before implementation).

- [ ] Done when the EF Core plan is complete.

Blocks smells-and-perf units 16-19.

### Unit 2: Pipe ACL for a dedicated service account
Status: pending

Decision: the service runs as a dedicated Windows account. Fold this into smells-and-perf unit 18's creation step, so there is no open window.

- [ ] Test: assert the exact PipeSecurity rules: only the service account and the owning user; no Everyone, Anonymous or Network. It fails until the ACL is set.
- [ ] Create the pipe with FirstPipeInstance and deny NETWORK.
- [ ] Test: the CLI verifies the server's owner before sending a request; a positive owner-connect test.
- [ ] Cross-user refusal is a manual check (needs a second account).
- [ ] OPEN: whether an elevated or other admin CLI may connect (see questions).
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
- [ ] Settle window is injectable; generous timeouts.
- [ ] OPEN: whether a stalled but still-open file stays unqueued (exclusive-open check).
- [ ] Done when both tests pass on Windows.

### Unit 6: Decision and open-item records
Status: pending

Decisions go in a labelled decisions section of docs/behaviour.md, since its existing content is differences from the PowerShell module.

- [ ] Record: the service owns the destination lock; the CLI works through it; unattended removal of originals defaults to off; EF Core for LibraryStore; a dedicated service account; integration tests run locally only; tool versions warn in doctor.
- [ ] List unbuilt items in docs/open-items.md: pipe ACL, watcher, service lock, originals config, integration lane.
- [ ] Done when a reader finds every decision and open item without the plan files.

### Unit 7: Tool version pins: boundaries and parsing
Status: pending

Decision: a newer tool version warns in doctor; it does not block a run.

- [ ] Parse the full version: Toolchain.cs:18 reduces magick 7.1.2-38 to 7.1, so patch upgrades go unnoticed. Test that 7.1.2-39 is detected.
- [ ] Test exact boundaries and a newer version for each of exiftool, magick, ffmpeg and the fourth tool. Older versions already report TooOld (Toolchain.cs:33).
- [ ] Define InstallAsync for a newer tool (it must not try to install an older one) and test it.
- [ ] Reconcile the existing Toolchain.Tools columns (ffmpeg min 9.0, pin 9.1) rather than adding a third.
- [ ] OPEN: exact versions or an accepted range (see questions).
- [ ] Done when the boundary tests pass.

### Unit 8: Merge gate and batch order
Status: pending

Decision: a plan unit merges into wip after a green local full build and test run.

- [ ] Move the batch rule to the plan header; it is not a unit.
- [ ] Batch order: EF Core plan, then smells-and-perf units 16-19; the logger plan; smells-and-perf unit 3 before units 8, 10 and 11.
- [ ] Done when the batch order is in the plan header.

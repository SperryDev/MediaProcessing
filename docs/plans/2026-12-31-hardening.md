# Hardening follow-ups for the service and data layer
State: draft
Change: User asked to add the EF Core move to this plan. Unit 1 (schema versioning) is replaced by the EF Core plan's migrations unit, and the rest are unchanged.

## Units

### Unit 1: Schema versioning via EF Core migrations (see 2026-12-31-efcore-library-store)
Status: pending

Replaced: schema versioning moves to the EF Core plan, which uses migrations with a baseline from the current schema.

- [ ] Do not implement separately; deliver through 2026-12-31-efcore-library-store units 1-6.
- [ ] Test: upgrading a v1 library.db fixture keeps every row (owned by the EF Core plan's migrations unit).
- [ ] Done when the EF Core plan's upgrade test passes.

Blocks smells-and-perf units 16-19. The database rules were read from C:/Users/rsper/claude_rules/rules/ef-data-access.md; the earlier database.md was not found.

### Unit 2: Restrict the service pipe to its owning user
Status: pending

Problem: the named pipe for CLI requests (smells-and-perf unit 18) must not accept other users.

- [ ] Test: a connection from a different Windows identity is refused. It fails until the ACL is set.
- [ ] Set the pipe ACL to the owning user and the service account only.
- [ ] Done when the refusal test passes.

Depends on smells-and-perf unit 18.

### Unit 3: Integration lane, approval-gated
Status: pending

Problem: real exiftool, magick and ffmpeg never run, because all tests use fakes.

- [ ] Ask the user before adding the job (CLAUDE.md requires it for src/Cli/tests/Integration*).
- [ ] Add a manual or scheduled CI job that runs the integration tests with pinned tool versions.
- [ ] Done when the job runs green once on demand.

Do not start until the user approves.

### Unit 4: Benchmark baselines for perf units
Status: pending

Problem: the perf units replaced fixed timing bounds with measured claims that have no baseline.

- [ ] Add a BenchmarkDotNet project with a baseline run for OffsetPlan, LivePhotoPairing and RenamePlanner before their changes.
- [ ] Done when baseline numbers are recorded in the benchmark output and each perf unit cites them.

Blocks the perf units of 2026-12-31-smells-and-perf.

### Unit 5: Windows real-folder watcher test
Status: pending

Problem: FileSystemWatcher behaves differently on Windows than in a fake.

- [ ] Test on a real temp folder: a file copied in slowly is enqueued only after it settles; a burst that overflows triggers a rescan. It fails until the watcher exists.
- [ ] Done when the real-folder test passes on Windows.

Depends on smells-and-perf unit 20.

### Unit 6: Record decisions in docs
Status: pending

Problem: decisions made in chat (service owns the lock; unattended removal of originals defaults to off; EF Core for LibraryStore) exist only in plans.

- [ ] Add the three decisions to docs/behaviour.md; add open items to docs/open-items.md.
- [ ] Done when a reader can find all three decisions without the plan files.

### Unit 7: Pin external tool versions
Status: pending

Problem: a silent exiftool, magick or ffmpeg upgrade can change output.

- [ ] Test: the toolchain check reports an unsupported version as a failure. It fails today.
- [ ] Record the accepted versions in the toolchain check and report a mismatch.
- [ ] Done when the version test passes.

### Unit 8: Approval and merge gates for plan batches
Status: pending

Problem: large plans land in one go, and a broken batch is hard to isolate.

- [ ] Approve and merge each plan in batches of no more than six units.
- [ ] Run the build and tests green before each merge into wip.
- [ ] Done when each batch is merged with a green build recorded in its commit message.

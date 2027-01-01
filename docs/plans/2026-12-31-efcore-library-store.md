# Move LibraryStore to EF Core
State: approved
Change: Review found blockers in the approved plan: legacy databases without migration history, a runs table that does not exist yet, backups that miss WAL rows, a port that breaks existing tests, and raw SQL needed for WAL setup. Revised; open decisions are marked OPEN.
Change: User decided repository async comes after smells-and-perf units 3 and 10; unit 8 is updated to match.

## Units

### Unit 1: Add EF Core SQLite packages, declared centrally
Status: pending

Check packages with dependency-selection first. EF Core version matches Microsoft.Data.Sqlite 11.0.1. Design package is PrivateAssets=all. Runtime package is declared in Directory.Packages.props and src/Package/src (CLAUDE.md).

- [ ] Test: restore has no NU1605 or NU1608 warnings; PackageTests passes with the design package as private.
- [ ] Done when the build is green with warnings as errors.

### Unit 2: Characterisation tests before any port
Status: pending

Pin current behaviour in the existing LibraryStore, which passes today.

- [ ] Tests: IsNameReserved is NOCASE; ORDER BY path is ordinal; Track clears steps when size or time changes; moves composite key behaviour; 100k insert completes within its bound (clear the change tracker or batch).
- [ ] Done when all characterisation tests pass on the current code.

### Unit 3: Model matches the current schema, without runs
Status: pending

Current schema is LibraryStore.cs:16-23: files, steps, moves, library. The runs table comes later, in smells-and-perf unit 16.

- [ ] Test: a fresh database from the model matches PRAGMA table_info, primary keys and indexes of the current schema. It fails until the model exists.
- [ ] Fluent API configurations only; max length on every string; named indexes.
- [ ] Done when the schema test passes.

### Unit 4: Baseline migration with legacy detection
Status: pending

Existing library.db files have tables but no __EFMigrationsHistory.

- [ ] Test: a legacy fixture built from the exact Schema SQL with rows, no history table, migrates and keeps every row. It fails today.
- [ ] Test: a fresh database gets the same schema as the legacy one after migration.
- [ ] If the tables exist without history, insert the baseline history row instead of creating the tables.
- [ ] Done when both tests pass.

### Unit 5: Backup under the lock, before any migration
Status: pending

Copying library.db alone loses rows still in the WAL.

- [ ] Test: a backup taken with uncheckpointed WAL rows contains those rows. It fails until the backup exists.
- [ ] Use SqliteConnection.BackupDatabase, taken while the destination lock is held, before any migration runs.
- [ ] Done when the backup test passes.

### Unit 6: Upgrade reads every column
Status: pending

Keeping rows is not enough: the upgrade must keep values.

- [ ] Test: after upgrade, read every column through the new API, including perceptualHash above long.MaxValue, histogram blobs and NULLs. Run twice, then write, and check each value.
- [ ] Done when the test passes.

### Unit 7: DbContext and unit of work
Status: pending

Reads untracked; writes in one transaction; nested writes join the outer one.

- [ ] Test: a write that throws midway leaves no partial rows.
- [ ] Test: the outer write fails after the inner succeeds; a fresh context shows neither row.
- [ ] Test: an inner failure rolls back the whole write.
- [ ] Done when all three pass.

### Unit 8: Facade keeps the public LibraryStore type
Status: pending

LibraryStore stays as a facade, so its existing tests keep their assertions and no public type is removed (approval not needed).

- [ ] Test: existing LibraryStore tests pass unchanged against the facade.
- [ ] Logging: Debug on success and Error on failure, each tested. The ILogger injection follows logger-plan unit 3.
- [ ] Done when the existing tests pass.

### Unit 9: Async repositories after smells-and-perf units 3 and 10
Status: pending

Decision (user): do smells-and-perf units 3 and 10 first; repositories become async only after them.

- [ ] Confirm smells-and-perf units 3 and 10 are merged.
- [ ] Test: repository methods accept a CancellationToken and are async; existing tests pass.
- [ ] Done when the async repository tests pass.

Do not start until smells-and-perf units 3 and 10 are merged.

### Unit 10: Raw SQL allowed, upserts as read-then-write
Status: pending

Allowed raw SQL: PRAGMA journal_mode=WAL outside any migration transaction; WAL checkpoint; VACUUM. Each carries a why comment.

- [ ] Test: repeat Add, Track, CompleteStep and PlanMove each give the same result as one call. It fails until upserts are read-then-write.
- [ ] Port the callers: PipelineHandler.cs:106 and :230, RecoverMoves at GalleryPipeline.cs:93.
- [ ] Done when the repeat-call tests pass and no other raw SQL remains.

Order: after smells-and-perf units 3 and 8.

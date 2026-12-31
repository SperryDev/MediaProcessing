# Move LibraryStore to EF Core
State: approved

## Units

### Unit 1: Add EF Core SQLite provider, declared centrally
Status: pending

Decision (user): move LibraryStore to EF Core. Problem: LibraryStore uses Microsoft.Data.Sqlite with raw SQL.

- [ ] Check the new packages with the dependency-selection skill before adding them.
- [ ] Declare Microsoft.EntityFrameworkCore.Sqlite and its design package in Directory.Packages.props, and in src/Package/src per CLAUDE.md.
- [ ] Test: the solution restores with no NU1605 or NU1608 warnings and builds with warnings as errors.
- [ ] Done when the build is green.

### Unit 2: Entity configurations (Fluent API only)
Status: pending

Rule (ef-data-access.md): entity configurations use the Fluent API; max length on every string; named indexes; scope unique keys to their parent.

- [ ] Test: the model of the files, steps, moves, library and runs tables matches the current schema (column names, types, primary keys, indexes). It fails until configured.
- [ ] Add one *Configuration.cs file per entity, in the rule's file-name pattern.
- [ ] Done when the model test passes.

### Unit 3: One DbContext and a unit of work
Status: pending

Rule: one DbContext; the unit of work is the single entry point for reads and writes; reads untracked; writes in one transaction; nested writes join the outer one.

- [ ] Test: a write that throws midway leaves no partial rows. It fails until the transaction is in place.
- [ ] Test: a nested write joins the outer transaction (one commit, one rollback).
- [ ] Add LibraryDbContext (name matches the *DbContext* pattern) and a unit of work class.
- [ ] Keep the destination lock in place: the service owns it (see smells-and-perf unit 18).
- [ ] Done when both tests pass.

### Unit 4: Migrations with a baseline from the current schema
Status: pending

Replaces hardening unit 1 (schema versioning): EF migrations carry the version.

- [ ] Test: upgrading a v1 library.db fixture keeps every row. It fails until the baseline exists.
- [ ] Generate a baseline migration that reproduces the current schema exactly, and back up library.db before any migration runs.
- [ ] Done when the upgrade test passes.

Blocks smells-and-perf units 16-19 (run record, crash safety, service lock, job queue).

### Unit 5: Port LibraryStore to repositories
Status: pending

Rule: repositories take a CancellationToken, wrap work in the unit of work, log Debug on success and Error on failure (name and exception type, no stack trace), then rethrow. Query builders are internal static methods returning IQueryable<T>.

- [ ] Test: a failing repository call logs one Error with the exception type and no stack trace. It fails until logging is added.
- [ ] Test: the existing LibraryStore tests pass unchanged against the new repositories.
- [ ] Add repositories and query builders; use AsNoTracking on reads; page with bounds (skip >= 0, 1 <= take <= max).
- [ ] Done when both tests pass.

### Unit 6: Port callers and remove raw SQL
Status: pending

Rule: raw SQL only where LINQ cannot express the query, with a why comment. Prefer read-modify-write on one column over whole-row Update.

- [ ] Port Rescan, Deduplicator and GalleryPipeline callers to the repositories, one at a time, tests green after each.
- [ ] Remove the raw SQL that LINQ can express; keep only WAL checkpoint and VACUUM, each with a why comment.
- [ ] Done when no raw SQL remains outside those two, and the full test suite is green.

File renames to match the rule's patterns need approval before they happen (CLAUDE.md asks before deleting or renaming public types).

# Implement: Rewrite the MediaProcessing PowerShell module as a C# library and CLI
Plan: docs/plans/2026-12-28-csharp-rewrite.md
Worktree: D:\PsScripts-wt\csharp-plan
Branch: feature/csharp-conversion-plan

Use the AiDevHelpers MCP tools for every step they cover, in the preferred IDE (ide_get_preferred; when none is stored, the IDE that has the solution open, else Visual Studio).

Build a changed project as soon as no other step or running unit will change it, or a project it uses, before its next test. Build only the changed projects and the test projects they affect, once, then test without building again. Clean and rebuild the solution only when an error blocks the work and a normal build cannot clear it.

## Unit 1: Solution scaffold, CLI contract and CI

csharp/MediaProcessing.slnx: src/MediaProcessing.Core, src/MediaProcessing.Cli, tests/MediaProcessing.Core.Tests (xUnit). net10.0, nullable, warnings as errors, central package management. PowerShell module stays unchanged. CLI: source path, --dest (default Documents/MediaProcessing), --pipeline gallery|subgallery|snapchat|instagram|tiktok, --step repair|rename|convert|enrich|sync|thumbnail|integrity|nsfw|screenshots, --gallery-name, --gallery-path, --perf, --originals delete|keep|move-aside, --dry-run; commands undo-rename, restore-duplicates, rescan, doctor, install; exit codes.
- [ ] Failing test: every pipeline, step, option and command name parses and maps to a handler; unknown name exits non-zero
- [ ] Projects, .editorconfig, bin/obj ignore, Windows CI workflow filtered to csharp/
- [ ] Done: build and test pass locally and on the pull request

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 2: Behaviour inventory, fixtures and comparer

csharp/docs/behaviour.md classifies each behaviour keep, change or bug; volatile fields (ids, timestamps) normalised. A machine-readable allow-list keyed by fixture and field drives the comparer. Known bugs not to copy: final layout overwrites with -Force, borderline blur always unrecoverable, LLM placeholder output. Capture only on a disposable copy with isolated dest and settings, pinned tool versions and time zone, network stubbed. Fixtures: synthetic by default; non-sensitive real exports only if supplied.
- [ ] Failing test: unlisted difference, missing, extra and moved files fail; listed difference passes
- [ ] List required fixture cases per source (ContentIdentifier, HEIC, RAW, maker notes, Snapchat protobuf, zips) and port the rules in tests/local into behaviour.md
- [ ] Capture per-step and per-pipeline output
- [ ] Done: comparer and fixtures committed

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 3: Model, run state, library store and settings

Typed MediaRecord. SQLite run state (per file, per step) plus a per-destination library store: content hashes, pHash and histogram data, reserved names, GPS cache, history. An existing module output library is rescanned into the store without changing it; old JSON is not imported. Destination is locked against concurrent runs. Settings: validated JSON, including originals policy delete-after-verify (default), keep, or move-aside.
- [ ] Failing test: kill between file move and commit, and between metadata write and commit, then resume without loss or double processing; changed source is reprocessed
- [ ] Failing test: rescan of a module-produced library changes no file, reserves existing names, stores all hashes, and a re-imported file is detected as a duplicate
- [ ] Failing test: invalid setting names the field; unknown metadata field rejected; Keywords and PersonInImage append only; second run on a locked destination refused
- [ ] Implement store, move journal, rescan, settings
- [ ] Done: 100k records inserted under 30 s and queried by key under 5 ms, peak memory recorded

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 4: Logging, errors and cancellation

Microsoft.Extensions.Logging file sink, console progress (plain when redirected), error report. Fatal cases listed (temp drive lost, scan failure, geocoder 403) abort with a non-zero code; others are recorded and the run continues. Temp is kept on failure for resume; the only copy of a file is never deleted.
- [ ] Failing test: recoverable versus fatal; cancellation token stops the run cleanly; parallel logging stays intact
- [ ] Implement
- [ ] Done: tests pass

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 5: External tool layer

Process runner and wrappers for exiftool (-stay_open with UTF-8 argfile), ffmpeg, ImageMagick, libvips, RawTherapee, cjxl and MpCmdRun. Paths via ArgumentList. Defender scanning kept; Defender exclusions are not added (recorded change, no elevation).
- [ ] Failing test: exiftool non-ASCII names, multi-line values, stderr and ready framing, hang timeout, restart after crash; cancel stops child processes and removes partial outputs
- [ ] Failing test: full ffmpeg arguments per encoder; test-encode decides GPU use; fallback chain re-encode, strip audio, libx264; exit code and output existence checked
- [ ] Done: unit tests pass; integration tests run against pinned tools and fail when one is missing

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 6: Metadata reading, writing and source detection

MetadataExtractor primary, exiftool fallback. Full date chain: subsec with offset, MOV TrackCreateDate, DateTimeOriginal, MediaCreateDate, CreateDate (videos prefer MediaCreateDate). Argfile writes per chunk, only to temp or output copies. Camera normalization, camera profiles, lens and color profile data.
- [ ] Failing test: each date branch incl. UTC video and DST, 0000 dates; failed or partial write leaves a usable file and no _original; one bad file in a batch
- [ ] Failing test: each rule in docs/instructions/metadata-fields.md and each source in media-source-detection.md
- [ ] Done: metadata comparison passes

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 7: Input, zips, pairing, chunking, temp space and originals policy

Live Photo pair detection (ContentIdentifier, then filename, then orphan pairing) runs here; size-bounded chunks keep pairs together. Temp is a run-owned marked subfolder of a configurable root (no ImDisk code). One removal rule: a source is removed only as the last action of a run, after every step for it succeeded, the delivered file matches the verified staged output by size and hash, and the store committed. Only files that were themselves delivered and verified are removed: unsupported, unreferenced, duplicate or corrupt sources follow their own move and are otherwise kept; a zip or export is removed only when every entry is accounted for. Policy keep or move-aside is honoured.
- [ ] Failing test: UUID match with different names, ambiguous group, same name in two folders, pair on a chunk boundary, names unique across chunks, oversized file
- [ ] Failing test: failure in a late step keeps the source; archive with one unaccounted entry is kept; unsupported and unreferenced files kept
- [ ] Failing test: zip traversal, absolute and drive paths, duplicate and case-colliding names, long or reserved names, corrupt and partial zips, size limit; interrupted cross-volume move; existing destination never overwritten; cleanup leaves unrelated files; temp root equal to or inside source or destination refused
- [ ] Implement, including multi-zip sub-galleries, non-media files and merging iCloud conflict JSON in temp
- [ ] Done: tests pass

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 8: Repair, extension fix, date sync and geocoding

Nominatim for reverse geocoding (1100 ms spacing, User-Agent, 429 backoff, 403 fatal, radius cache) and Overpass for venue names; setting to disable all network lookups. Undated sentinel date 2003-07-04 kept and recorded.
- [ ] Failing test: neighbour offset with none or conflicting neighbours, existing offset untouched; unknown content left alone, HEIC/MOV/MP4 brands, existing target, sidecar and pair renamed together; geocoder limits and opt-out
- [ ] Implement
- [ ] Done: comparison passes for repair and sync

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 9: Metadata enrichment (no LLM)

Ports EnrichMediaMetadata.ps1: keywords, rights, source, location, lens and color profile fields.
- [ ] Failing test: each enriched field, append-only tags, rerun adds nothing
- [ ] Implement
- [ ] Done: comparison passes

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 10: Renaming

Uses the pairs from unit 7. Names reserved in the library store. Every rename journaled with dry run and undo. Pairing and renaming run before video conversion.
- [ ] Failing test: every filename prefix case (burst, Instagram, Chime, front camera, scan), no-date file, second run no-op, second run into same output
- [ ] Failing test: dry run changes nothing; undo restores media and sidecar names, also after an interrupted run, and refuses to overwrite
- [ ] Implement
- [ ] Done: names match behaviour.md

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 11: Conversion and thumbnails

MOV to MP4, stills, RAW to DNG, thumbnails, on staged copies only. Per-format rules listed in behaviour.md. When conversion is skipped (output larger) or fails, the source file itself is delivered. Source removal happens only through the unit 7 rule.
- [ ] Failing test: zero-byte or truncated output with exit 0 is rejected (decode, duration, metadata); skipped and failed conversions deliver the source file verified; name collision; parallel and NVENC session cap
- [ ] Implement
- [ ] Done: integration tests pass

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 12: Integrity, scan and duplicates

Exact and near duplicates are moved automatically to Duplicates, corrupt files to Corrupt, never overwriting, journaled, with a restore command. Metadata is transferred and verified before the move. Near duplicates are compared against the library store, so chunk size does not change results. Keeper and cross-library rules written in behaviour.md (sub-gallery wins).
- [ ] Failing test: metadata-only difference hashes equal and different pixels differ, incl. MOV, HEIC, DNG; pHash and histogram thresholds, burst shots not moved, BK tree matches brute force; near duplicate found across chunks and runs; restore works
- [ ] Failing test: one per keeper and cross-library rule incl. sub-gallery wins, store updated after a move, crash between metadata transfer and move
- [ ] Failing test: truncated image and video, corrupt member takes its pair, threat detected, scan failure aborts
- [ ] Done: tests pass; hashing cost at 100k files recorded

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 13: Pipeline engine and gallery pipelines

Step order: copy, scan, RAW to DNG, dedup and integrity, repair, rename, analysis, enrich, AI, write, stack sync, backfill, thumbnail, MOV, still, art, copy back, layout, cleanup, set file dates, commit, remove originals. All tools work on the staged copy. --step keeps originals unless --originals says otherwise.
- [ ] Failing test: order including pairing before conversion and dates set after final placement; no tool writes a source file; each --step; cancel and resume
- [ ] Implement engine, gallery and subgallery
- [ ] Done: comparison passes with AI off, excluding unit 14 behaviour

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 14: Output layout, sidecars and stacks

Layout modes incl. PhotoPrism and None, XMP and JSON sidecars placed next to their media, stack metadata, session backfill, batch cleanup.
- [ ] Failing test: two runs with the same dates never overwrite; sidecars follow their media; each layout mode; stack winner propagation; backfill rules; cleanup touches only run-owned files
- [ ] Implement
- [ ] Done: tests and comparison pass; early 100k benchmark recorded

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 15: Snapchat pipeline

Inputs: export folder or zips, plus --gallery-path.
- [ ] Failing test: main and overlay pairs, orphans, memories and chat maps, GPS from location strings, cross-folder duplicates, split zips with a missing part (fails) and duplicate entries
- [ ] Implement using only run-owned temp
- [ ] Done: comparison passes

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 16: Instagram pipeline

Flattened output; only empty folders removed.
- [ ] Failing test: sections, cross-section duplicates, hashtags, several usernames and JSON parts, missing and unreferenced media, mojibake repaired while correct Unicode and emoji stay, seconds versus milliseconds, name collisions
- [ ] Implement
- [ ] Done: comparison passes

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 17: TikTok pipeline

Atomic resumable downloads, https TikTok hosts only, bounded rate-limited retry, current request headers kept.
- [ ] Failing test: recorded responses for expired and 403 links (not marked done), partial download, wrong content type or size, foreign host, N/A fields, filename collision, profile assets and covers
- [ ] Implement
- [ ] Done: comparison passes on recorded responses

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 18: Model spike: availability and reproduction

Before any detector: verify origin, licence, URL and hash of every model, incl. art-classifier.onnx.data, the fine-tuned art model and replacements for the pip nudenet model (check installed version and labels) and InsightFace. Choose the LLM model (text or vision) and LLamaSharp backend, and one onnxruntime package (DirectML or CUDA) that ships beside it.
- [ ] Failing test: manifest validation rejects an entry without URL, hash or licence
- [ ] Write csharp/docs/models.md; ask the user about any model that cannot be reproduced
- [ ] Done: manifest complete

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 19: Model manager and ONNX runtime

Download, hash verify, custom model path, offline use.
- [ ] Failing test: wrong hash, failed and interrupted download, offline, custom path, provider selection via injected GPU detector, missing CUDA DLL message
- [ ] Implement
- [ ] Done: small model runs on CPU in CI

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 20: Image analysis steps

NSFW, face, scene, art, outfit, blur, including video frame sampling, scene gating and MWG face regions. Python tools removed. Where the same model runs, compare with module output; where a model is replaced, use a labelled fixture set with expected classes. Borderline blur without an LLM is reported as uncertain, not unrecoverable.
- [ ] Failing test: equal class decisions and per-model score tolerance, near-threshold cases, EXIF orientation, frame sampling, scene gating, region coordinates, uncertain blur
- [ ] Implement each detector
- [ ] Done: tests pass with AI on

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 21: Local LLM enrichment (new feature)

Built fresh on current LLamaSharp; never writes fallback or placeholder values. Eligible files, stated inputs (text only unless a vision model was chosen), confidence threshold, timeout and time budget are defined first.
- [ ] Failing test: unparseable output, low confidence, timeout and missing model write nothing and warn; smoke test with a small real model
- [ ] Implement
- [ ] Done: tests pass

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 22: Installer, publish, trial and cutover

doctor and opt-in tool install with pinned versions (elevation, winget, models). Self-contained win-x64 publish.
- [ ] Failing test: doctor reports missing and wrong-version tools
- [ ] Smoke test the published exe on a clean machine
- [ ] Benchmark 100k files on the same hardware and settings as the module with AI off, cold and warm, with peak memory; record AI-on time separately
- [ ] Trial on a copy of a real library with originals kept, then a delete-after-verify run on a disposable copy that accounts for every source file by hash; the module stays as rollback; ask before removing it
- [ ] Update README, CLAUDE.md and docs/instructions
- [ ] Done: full comparison passes and AI-off throughput is no worse than the module

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

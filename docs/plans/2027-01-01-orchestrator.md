# Orchestrator: run the five open plans in dependency order
State: draft

## Units

### Unit 1: Baseline: dependency map and readiness
Status: pending

- [ ] Read all five open plans with the plan tool (smells-and-perf, adopt-sperrydev-logger, efcore-library-store, hardening, installer-admins-group).
- [ ] Confirm the dependency map: efcore unit 9 needs smells-and-perf units 3 and 10; hardening unit 1 is delivered by efcore; hardening unit 5 must land before smells-and-perf unit 20.
- [ ] Run plan next on each plan and record ready units.
- [ ] Leave dotnet-layout (unit 10 held) and dotnet-layout-namespaces (no units) out of scope.
- [ ] Done when: a written dependency map exists in the plan context and every open unit has exactly one wave.

### Unit 2: Wave 1: independent units in parallel
Status: pending

- [ ] installer-admins-group units 1-2, each plan in its own worktree and branch.
- [ ] adopt-sperrydev-logger units 1-3, in its own worktree and branch; submodule branched with the same name.
- [ ] smells-and-perf units 1-7 (dedup, fingerprinter, OffsetPlan, LivePhotoPairing, GalleryPipeline.Name, ExifToolSession), in their own worktree.
- [ ] Done when: each unit is set done with its commit, and the full gate passes on each branch.

### Unit 3: Smells-and-perf: review and core cleanup
Status: pending

- [ ] smells-and-perf unit 9 (finish review of unread files) first.
- [ ] smells-and-perf unit 8 (characterise, then split GalleryPipeline) after unit 9.
- [ ] smells-and-perf unit 10 (CLI async, after handler tests) then units 11-13 (composition root, typed progress, host settings).
- [ ] Done when: units 8-13 are done with commits and the gate passes.

### Unit 4: Smells-and-perf: contracts and gated approval
Status: pending

- [ ] smells-and-perf units 15-16 (stable result shapes, run record resume identity).
- [ ] smells-and-perf unit 14 (Abstractions project) needs the user's approval: stop this unit, ask the user, and keep every other unit running.
- [ ] Done when: units 15-16 are done and unit 14 is either approved and done or held with a question recorded.

### Unit 5: Hardening test first, then watcher and persistence
Status: pending

- [ ] hardening unit 5 (watcher real-folder test, written before the watcher) must be done before smells-and-perf unit 20.
- [ ] smells-and-perf units 17-19 (idempotent delivery, destination lock, persistent job queue).
- [ ] smells-and-perf units 20-22 (watcher host, reconciliation, unattended removal default off) after hardening unit 5.
- [ ] Done when: units 17-22 are done or the unit 14 hold does not block them, with commits and the gate passing.

### Unit 6: EF Core library store
Status: pending

- [ ] efcore-library-store units 1-8 (packages, characterisation tests, model, baseline migration, backup under the lock, upgrade, DbContext, facade) after wave 1.
- [ ] efcore-library-store units 9-10 (async repositories, raw SQL and upserts) only after smells-and-perf units 3 and 10 are done.
- [ ] Done when: all ten efcore units are done and the gate passes.

### Unit 7: Hardening: service and data follow-ups
Status: pending

- [ ] hardening unit 1 is delivered by the EF Core plan: mark it done only with the efcore commit that delivers it.
- [ ] hardening units 2-4 (pipe ACL, local integration tests, benchmarks mapped to perf units) after EF Core unit 8.
- [ ] hardening units 6-8 (decision records, tool version pins, merge gate and batch order) last.
- [ ] Done when: all eight hardening units are done or delivered, with commits and the gate passing.

### Unit 8: Close out: gate, status and archive
Status: pending

- [ ] Run full-gate on each branch before merging to dev.
- [ ] Set each finished unit done with its commit using set_status.
- [ ] Archive each plan that is fully done with the archive action.
- [ ] Merges into dev only; no merge into main without explicit approval.
- [ ] Done when: every in-scope plan is archived or has a recorded hold with a question for the user.

# Orchestrator: run the five open plans in dependency order
State: draft
Change: Review found the draft used stale state: smells-unit-13 branch already has done units and in-flight WatchTracker files; hardening 2 and 3-4 gates were wrong; efcore 3-4 miss the runs and jobs tables; merge target is wip, not dev. User decisions: take over smells-unit-13, unit 14 approved, merge finished branches into wip and PR to dev only on request.

## Units

### Unit 1: Reconcile state across branches and worktrees
Status: pending

- [ ] For the main checkout and each worktree (smells-unit-13, hardening-unit-2, installer-admins-group, plan-review) read plan status and git log.
- [ ] Pick one base branch; record which units are done there. Never redo a done unit.
- [ ] Record the dependency map with every edge, including: installer 2 needs smells 13; hardening 2 folds into smells 18; hardening 1 blocks smells 16-19; hardening 4 baseline precedes its perf unit; efcore 8 logging follows logger 3; efcore 10 follows smells 3 and 8; smells 11 needs 3 and 10; smells 16 needs 11; smells 17 follows 16; 19 follows 16 and 18; 20 follows 19; 21 follows 20; 22 follows 13.
- [ ] Done when: the base, done list and edges are recorded in the plan context.

### Unit 2: Smells-and-perf remainder on smells-unit-13 (take over)
Status: pending

- [ ] Take over the in-flight WatchTracker.cs and WatchTrackerTests.cs work for smells unit 20 (watcher host) and finish it with its tests.
- [ ] Then smells units 21 and 22 (reconciliation; unattended removal default off, 22 after 13).
- [ ] Then smells unit 17 (idempotent delivery) if still pending after reconciliation.
- [ ] Remaining pending units from the reconciled list (1, 2, 4-7, 12, 23) in dependency order.
- [ ] Unit 14 is approved and done; do not reopen it.
- [ ] Done when: each unit is set done with its commit and the gate passes on the branch.

### Unit 3: Installer and logger adoption
Status: pending

- [ ] installer-admins-group 1 (installer creates and assigns MediaProcessingAdmins); hold its manual VM or test-account check and record it in open-items.
- [ ] installer-admins-group 2 (service configuration holds the group name) after smells 13.
- [ ] adopt-sperrydev-logger 1 (submodule). It may need a push to the Logger repo: ask before pushing.
- [ ] adopt-sperrydev-logger 2 (align Microsoft.Extensions.Logging versions).
- [ ] adopt-sperrydev-logger 3 deletes FileLoggerProvider: hold and ask the user before deleting.
- [ ] Done when: units not held are done with commits; held units have recorded questions.

### Unit 4: Hardening gated steps
Status: pending

- [ ] hardening 2 (pipe ACL) right after installer 2; it creates a group and its test needs a second account: hold that test and ask the user.
- [ ] hardening 3 (integration tests run locally): ask before running integration tests, per the repo rule.
- [ ] hardening 4 (benchmarks): the baseline must come from a pre-change commit or be recorded as missed. Open question for the user; hold until answered.
- [ ] hardening 5 (watcher real-folder test) is part of smells 20 and lands before smells 20 is marked done.
- [ ] hardening 6-8 (decision records, tool version pins, merge gate and batch order) last.
- [ ] Done when: ungated units are done; gated units have recorded questions.

### Unit 5: EF Core library store revised
Status: pending

- [ ] efcore 1-2 (packages, characterisation tests) after wave 1 base is set.
- [ ] efcore 3-4: the model and baseline migration include the runs (smells 16) and jobs (smells 19) tables, not only the legacy schema.
- [ ] efcore 5 (backup under the lock) must pass with a restore test before units 4 or 6 run on real library.db files.
- [ ] efcore 6-8 (upgrade, DbContext, facade). Unit 8 logging follows logger 3.
- [ ] efcore 9-10 only after smells 3 and 8 and 10 are merged into the base, not just done.
- [ ] hardening 1 is delivered by the final EF commit.
- [ ] Done when: all efcore units are done and the gate passes.

### Unit 6: Gate and merge into wip
Status: pending

- [ ] Gate per branch: build with warnings as errors, then dotnet test MediaProcessing.slnx excluding integration tests; run again after each merge.
- [ ] Merge finished branches into wip locally in the order set by unit 1, then push wip.
- [ ] Never open a PR to wip unless the user asks. A PR to dev opens only when the user asks.
- [ ] Archive a plan only after its work is merged into wip.
- [ ] Done when: each finished branch is in wip and pushed, and every plan is archived or has a recorded hold.

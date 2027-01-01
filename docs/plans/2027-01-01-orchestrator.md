# Orchestrator: run the five open plans in dependency order
State: approved
Change: Review found the draft used stale state: smells-unit-13 branch already has done units and in-flight WatchTracker files; hardening 2 and 3-4 gates were wrong; efcore 3-4 miss the runs and jobs tables; merge target is wip, not dev. User decisions: take over smells-unit-13, unit 14 approved, merge finished branches into wip and PR to dev only on request.
Change: Second review: per-plan state differs across branches; smells-unit-13 is clean and its WatchTracker files are committed (308579c); smells branch is 5 commits behind wip; installer plan on installer-admins-group (b52c336) is newer and elevated; pipe ACL gap; pipe enqueue gap; hardening 3 order; EF fixtures; merge into wip first. User answers: take over installer-admins-group; Logger public; delete FileLoggerProvider.cs; run integration tests for hardening 3 and smells 18-19 verification; custom service group may be existing or domain.

## Units

### Unit 1: Reconcile from the newest branch state
Status: pending

- [ ] Take each plan from its newest branch; record which branch wins per plan (installer from installer-admins-group b52c336; smells from smells-unit-13).
- [ ] Merge wip into smells-unit-13 first (it is 5 commits behind), then merge smells into wip.
- [ ] Record that the WatchTracker files are committed at 308579c and the worktree is clean.
- [ ] Check each smells unit 1, 2, 4-7 checklist item against the code: partial commits 836c48f, 3a8923f, 9411b4b, ab0084a.
- [ ] Record the dependency edges from current state: smells 13, then installer 2, then hardening 2, then installer 1. Smells 16-19 are done (18 and 19 with integration verification open).
- [ ] Done when: base, winning branch per plan, and edges are recorded in the plan context.

### Unit 2: Smells-and-perf remainder (take over)
Status: pending

- [ ] Add the missing pipe enqueue command and start JobBacklog in the service (gap noted under smells 19).
- [ ] Order perf units before the watcher work: remaining 1, 2, 4, 5, 6 with 23 (GalleryPipeline overlap), 7, and 12.
- [ ] Smells 20 (watcher host, pause): write hardening 5 real-folder tests first, then finish the FileSystemWatcher host and pause.
- [ ] Then smells 21 (reconciliation, after 20) and 22 (unattended removal default off, after 13); 17 if still pending.
- [ ] Record smells 18 and 19 integration gaps in docs/open-items.md; run integration tests for verification (approved).
- [ ] Unit 14 is approved and done; do not reopen it.
- [ ] Done when: each unit is set done with its commit and the gate passes.

### Unit 3: Installer (take over installer-admins-group)
Status: pending

- [ ] Installer 2: service configuration holds the group name; may be an existing local or domain group, or the default MediaProcessingAdmins.
- [ ] Hardening 2 (pipe ACL) after installer 2, per the edges; use an existing test group; second-account check held.
- [ ] Installer 1 after hardening 2: elevated Program Files and ProgramData install, uninstall and abort behaviour, SID rejection, VM or Sandbox tests. The manual VM check is held and recorded in open-items.
- [ ] Done when: units are done with commits; held checks recorded in open-items.

### Unit 4: Logger adoption
Status: pending

- [ ] Logger 1: submodule of the public SperryDev Logger repo. Push a same-named branch; hold only if the push carries new Logger commits or is rejected.
- [ ] Logger 2: align Microsoft.Extensions.Logging versions.
- [ ] Logger 3: read the Logger API, pick UseAppLogging or AddVideoForensicsLogging, delete FileLoggerProvider.cs (approved), wire the host. Add a test that no Serilog reference reaches Core or Abstractions.
- [ ] Done when: logger 1-3 are done with commits and the gate passes.

### Unit 5: Hardening gated steps
Status: pending

- [ ] Hardening 7 (tool version pins) before hardening 3.
- [ ] Hardening 3 (integration tests run locally): approved; run on the named branch and record results.
- [ ] Hardening 4 (benchmarks): build the baseline in a throwaway worktree at the commit before 9411b4b and ab0084a; no user answer needed. Fix the reference to smells unit 6 (GalleryPipeline.Name).
- [ ] Hardening 5 runs inside smells 20, before it is marked done.
- [ ] Hardening 6 and 8 last. Hardening plan stays draft until the user approves it.
- [ ] Done when: ungated units are done; the plan approval is recorded.

### Unit 6: EF Core library store revised
Status: pending

- [ ] Efcore 3-4: test three legacy fixtures (without runs or jobs, runs only, both). Create any missing table before stamping history.
- [ ] Efcore 5: backup under the lock; a restore test covers WAL and SHM files before any run on real library.db.
- [ ] Efcore 6-8 (upgrade, DbContext, facade). Unit 8 logging follows logger 3.
- [ ] Efcore 9-10 only after smells 3, 8 and 10 are merged into wip. Find the callers again, including JobBacklog and run-record callers.
- [ ] Hardening 1 is delivered by the final EF commit.
- [ ] Done when: all efcore units are done and the gate passes.

### Unit 7: Gate and merge into wip
Status: pending

- [ ] Gate per branch: build with warnings as errors, then dotnet test MediaProcessing.slnx --filter "Category!=Integration"; run again after each merge. Integration tests run only where approved.
- [ ] Merge finished branches into wip in the order set by unit 1: smells first, then installer; keep the more advanced state per plan. Push wip.
- [ ] Check origin/dev for squash commits missing from wip before any PR to dev. A PR to wip or dev opens only when the user asks.
- [ ] Archive a plan only after its work is in wip. The two dotnet-layout plans are out of scope.
- [ ] Done when: each finished branch is in wip and pushed, and every in-scope plan is archived or has a recorded hold.

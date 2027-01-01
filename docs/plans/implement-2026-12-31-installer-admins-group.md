# Implement: Installer defaults the service pipe group to MediaProcessingAdmins
Plan: docs/plans/2026-12-31-installer-admins-group.md
Worktree: D:/MediaProcessing/MediaProcessing-wt/installer-admins-group
Branch: feature/installer-admins-group

Use the AiDevHelpers MCP tools for every step they cover, in the preferred IDE (ide_get_preferred; when none is stored, the IDE that has the solution open, else Visual Studio).

Build a changed project as soon as no other step or running unit will change it, or a project it uses, before its next test. Build only the changed projects and the test projects they affect, once, then test without building again. Clean and rebuild the solution only when an error blocks the work and a normal build cannot clear it.

## Unit 1: Installer creates and assigns MediaProcessingAdmins by default

Decision (user): the installer defaults to the MediaProcessingAdmins group for the service pipe, and the choice can be changed. Installer script: installer/MediaProcessing.iss.

- [ ] Test: installing with defaults creates MediaProcessingAdmins if missing and grants it the pipe access rule; a second install does not duplicate it. It fails until the installer step exists.
- [ ] Add an installer page or switch that shows the group name, defaulting to MediaProcessingAdmins, and accepts another name.
- [ ] Test: a custom group name is written to the service configuration and is the one granted pipe access; the built-in Administrators group is never added by default.
- [ ] Creating a local group is a system change: confirm with the user before the installer creates it on a real machine.
- [ ] Done when both tests pass on a clean VM or a test account.

Blocks: pipe ACL in 2026-12-31-hardening unit 2 uses the name chosen here.

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

## Unit 2: Service configuration holds the group name

The chosen group name is stored in Settings so the service reads it at start, and changing it does not need a reinstall.

- [ ] Test: Settings round-trips a group name; a missing value falls back to MediaProcessingAdmins. It fails until the setting exists.
- [ ] Add the setting with that default; the service reads it when it builds the pipe ACL.
- [ ] Done when the round-trip and fallback tests pass.

Depends on smells-and-perf unit 13 (host-supplied settings).

- [ ] Write the failing test and record the red run.
- [ ] Implement until the test passes.
- [ ] Check the changed code for smells, SOLID and single-responsibility problems, and performance issues. Fix what you find.
- [ ] Run the lite gate, every step, with only the affected test projects. Not the full gate: that runs only before a PR.
- [ ] For each submodule the unit changed: merge the submodule's branch in the main checkout into the unit's submodule branch, retest, push that branch, and merge it into the submodule's branch in the main checkout, without asking. Commit the new submodule commit in the unit. Never merge into main, dev or a protected branch.
- [ ] Commit the unit on the worktree branch.
- [ ] Merge the unit into the plan's branch and that branch into the main checkout's branch, and push both work branches, without asking. Never merge into main, dev or a protected branch.
- [ ] Build the changed projects in the main checkout before you go to another branch or worktree. On an error: fix it on the work branch, merge into the main checkout's branch again, and build again.
- [ ] Clean up the branch and worktree you leave, without asking: remove the worktree and delete the local branch once the worktree is clean and its commits are merged. Keep the plan's own branch and worktree until the plan is done.

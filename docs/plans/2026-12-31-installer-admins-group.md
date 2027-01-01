# Installer defaults the service pipe group to MediaProcessingAdmins
State: implementing
Change: User decided: make the whole installer elevated so it can create MediaProcessingAdmins. This reverses the per-user install (PrivilegesRequired=lowest, no HKLM writes) recorded in installer/MediaProcessing.iss. Its post-install model download runs as the elevated account, so its path must be checked.
Change: User decisions: install machine-wide to Program Files and ProgramData (elevated); abort the install if elevation or group creation is declined; uninstall removes the group only if the installer created it; the installing user is added to the group. Review findings folded in: name validation, SID resolution with broad-group rejection, machine-wide admin-write storage for the name, ordering against smells-and-perf unit 13 and hardening unit 2, and test fixes.
Branch: feature/installer-admins-group
Worktree: D:/MediaProcessing/MediaProcessing-wt/installer-admins-group

## Units

### Unit 1: Machine-wide install: group creation and membership
Status: pending

Decisions (user): install to Program Files and ProgramData, elevated. If elevation or group creation is declined, abort. Uninstall removes MediaProcessingAdmins only if this installer created it. The installing user is added to the group.

Blocked until smells-and-perf unit 13 and hardening unit 2 are done (see Unit 2).

- [ ] Test (VM or Windows Sandbox, scripted silent install): with defaults, Get-LocalGroup shows MediaProcessingAdmins and the installing user is a member. It fails until the step exists.
- [ ] Test: a second install does not error, and the group's SID and members are unchanged.
- [ ] Test: declining elevation aborts the install and leaves no group behind.
- [ ] Test: uninstall removes the group only when this installer created it; a pre-existing group is kept.
- [ ] Validate the group name: a strict character set and length limit; pass it to commands safely quoted (no unvalidated command line).
- [ ] Resolve the name to a SID; reject Administrators, Users, Everyone, Authenticated Users and their localized equivalents, in the installer and in the service.
- [ ] If a group of the chosen name already exists, show its current members and require confirmation before granting access.
- [ ] Run the group step first in ssPostInstall; a failure there aborts, and the model download does not run.
- [ ] Silent install uses the default group name with no prompt (user decision).
- [ ] Done when the VM tests pass.

OPEN: an existing or domain group as the custom name (see questions).

### Unit 2: Group name stored machine-wide, and the service reads it
Status: pending

Storage: the chosen name is written to ProgramData, admin-write only, so the dedicated service account can read it and a standard user cannot change it to point the ACL at Users.

Depends on smells-and-perf unit 13 (host-supplied settings), which is done (a91604a). Order: this unit, then Unit 1's ACL step.

- [ ] Test: the ACL builder uses the stored name; a nonexistent group fails closed with a clear error. The round-trip alone is not enough.
- [ ] Test: a reinstall keeps a custom name (preload the stored value) rather than resetting it to the default.
- [ ] Pipe ACL assertions (exact rules, no Everyone or Network, no S-1-5-32-544) live in hardening unit 2, which uses this name and does not create the group.
- [ ] Done when both tests pass.

# Installer defaults the service pipe group to MediaProcessingAdmins
State: implementing
Branch: feature/installer-admins-group
Worktree: D:/MediaProcessing/MediaProcessing-wt/installer-admins-group

## Units

### Unit 1: Installer creates and assigns MediaProcessingAdmins by default
Status: pending

Decision (user): the installer defaults to the MediaProcessingAdmins group for the service pipe, and the choice can be changed. Installer script: installer/MediaProcessing.iss.

- [ ] Test: installing with defaults creates MediaProcessingAdmins if missing and grants it the pipe access rule; a second install does not duplicate it. It fails until the installer step exists.
- [ ] Add an installer page or switch that shows the group name, defaulting to MediaProcessingAdmins, and accepts another name.
- [ ] Test: a custom group name is written to the service configuration and is the one granted pipe access; the built-in Administrators group is never added by default.
- [ ] Creating a local group is a system change: confirm with the user before the installer creates it on a real machine.
- [ ] Done when both tests pass on a clean VM or a test account.

Blocks: pipe ACL in 2026-12-31-hardening unit 2 uses the name chosen here.

### Unit 2: Service configuration holds the group name
Status: pending

The chosen group name is stored in Settings so the service reads it at start, and changing it does not need a reinstall.

- [ ] Test: Settings round-trips a group name; a missing value falls back to MediaProcessingAdmins. It fails until the setting exists.
- [ ] Add the setting with that default; the service reads it when it builds the pipe ACL.
- [ ] Done when the round-trip and fallback tests pass.

Depends on smells-and-perf unit 13 (host-supplied settings).

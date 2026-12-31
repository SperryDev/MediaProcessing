# Adopt SperryDev.Logger as the host logger
State: approved

## Units

### Unit 1: Reference SperryDev.Logger as a submodule
Status: pending

Decision (user): consume SperryDev.Logger as a git submodule; it is not on NuGet (package id returns BlobNotFound).

- [ ] Add the submodule under src/ at the Logger repo's main branch, on a branch with the same name as the superproject branch, from the same base (CLAUDE.md submodule rule).
- [ ] Push the submodule branch first, then commit the superproject .gitmodules change.
- [ ] Test: the solution restores and builds with warnings as errors, and the Logger test project runs.
- [ ] Done when the build and Logger tests are green on the branch.

### Unit 2: Align Microsoft.Extensions.Logging versions
Status: pending

Problem: Logger pins Microsoft.Extensions.Logging 10.0.15 and Abstractions 11.0.0; this repo's Directory.Packages.props pins Abstractions 11.0.1 and has no Logging package. Logger also pulls Microsoft.CodeAnalysis 5.12.0 transitively.

- [ ] Test: restore reports no NU1605 or NU1608 warnings and no duplicate assembly versions in the Cli output.
- [ ] Pin each shared package once in Directory.Packages.props; add any new third-party package to src/Package/src as CLAUDE.md requires.
- [ ] Done when the restore test passes and the package still builds with warnings as errors.

Depends on Unit 1.

### Unit 3: Wire the host to Logger; keep Core on abstractions
Status: pending

Problem: Core/Services/Diagnostics/FileLoggerProvider.cs is a hand-rolled file logger. Core should depend only on Microsoft.Extensions.Logging.Abstractions.

- [ ] Test: a Cli run writes at least one line to the log directory (a settings override makes this testable; default is %ProgramData%\MediaProcessing\logs).
- [ ] Test: the Core project has no Serilog or SperryDev.Logger reference.
- [ ] In the Cli host, call UseAppLogging("MediaProcessing") or AddVideoForensicsLogging, then remove FileLoggerProvider.
- [ ] Done when both tests pass and FileLoggerProvider is deleted (ask before deleting a file, per CLAUDE.md).

Depends on Unit 2. The service host (plan units 16-22) reuses this wiring.

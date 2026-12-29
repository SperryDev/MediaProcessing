# Contributing — Tests & Mocking (short guide)

## Formatting & Whitespace

- **No trailing whitespace**: Please avoid trailing whitespace in files. Editors should trim trailing whitespace on save; the CI will fail when trailing whitespace is detected.
- The CI helper `ci/run-tests.ps1` runs `scripts/check_trailing_whitespace.ps1` before running tests.
- To enable local pre-commit checks, run:

  `git config core.hooksPath .githooks`

- To remove trailing whitespace across files automatically, you can run the provided script:

  `pwsh -NoProfile -File .\scripts\fix_trailing_whitespace.ps1 -Root .`

Running tests locally

- Use the project helper: `pwsh -NoProfile -File .\ci\run-tests.ps1` to run the full test suite. This script ensures the workspace `src` is preferred in `$env:PSModulePath`, imports the local `MediaProcessing.psm1` and runs `Invoke-Pester`.

Avoiding duplicate module collisions

- A common cause of inconsistent tests is having another copy of `MediaProcessing` installed in the user's module path. The CI script and tests prefer importing the module from `./src` by path and remove previously loaded copies with `Remove-Module MediaProcessing -Force`.
- If you see: "Multiple script or manifest modules named 'MediaProcessing' are currently loaded", verify installed module copies with `Get-Module -ListAvailable -Name MediaProcessing` and remove/uninstall any non-workspace versions if necessary.

Mock scoping tips

- When mocking functions from the module under test, use `-ModuleName MediaProcessing` on `Mock` and `Assert-MockCalled` to properly scope the mock into the module; otherwise Pester may not find the mock in module scope.
- Use `Remove-Module MediaProcessing -Force` and `Import-Module $modulePath -Force` in `BeforeAll` or `BeforeEach` as appropriate to ensure tests import the local module copy consistently.

Test data

- Use `Reset-TestData` in test setup to ensure deterministic test fixtures.

If you add new tests that depend on platform-specific tools (like ImDisk), mark them as integration or system tests and provide clear instructions in the test or README about how to run them on Windows with elevated privileges. Note: system-level ImDisk tests that verify physical-memory backing (AWE) require `imdisk.exe` on PATH, the `awealloc.sys` driver, and an elevated process with `SeLockMemoryPrivilege`. The repository CI exposes a dedicated `system-tests` job that runs only on **self-hosted Windows runners** labeled `imdisk`; ensure any CI changes include an equivalent privileged runner rather than enabling these tests on public hosted runners.

New CI jobs and best practices

- We added two example-focused CI jobs:
  - `examples-tests` — runs all example integration tests with mocks on hosted runners.
  - `examples-stub-tests` — runs the same example tests with `FORCE_IMDISK_TESTS=1` so code paths that do not require ImDisk are exercised on hosted CI.

- Local guidance:
  - Run example tests (mocked): `Invoke-Pester -Script tests\integration.examples.*.tests.ps1`
  - Run example tests in stub mode: `$env:FORCE_IMDISK_TESTS='1'; Invoke-Pester -Script tests\integration.examples.*.tests.ps1`

- When adding example tests, prefer behavior-based assertions (mock verifiable calls, filesystem artifacts, debug files) instead of matching progress strings in stdout. This makes tests less flaky across environments and CI runners.


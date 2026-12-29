# PsScripts integration tests and test reset logic (archived)

Copied verbatim from PsScripts master, with line endings normalised to LF. These are Pester (PowerShell) tests for the PsScripts module. They are reference only: nothing here runs under `dotnet test`, and they will not run in this repo until ported.

- `integration/`: the seven integration test files (`tests/integration/`).
- `helpers/TestDataHelpers.ps1`: `Reset-TestData`, which rebuilds the test-data folder.
- `helpers/test-setup.ps1`: setup that the reset logic and tests use.
- `helpers/IntegrationTestPrerequisites.ps1`: prerequisite checks for the integration tests.

Not copied: `tests/integration/testdata/step-count/IMG_step_count_test.jpg` (binary fixture), and the other `tests/helpers/` scripts (mocks, fixtures, and the other test helpers).

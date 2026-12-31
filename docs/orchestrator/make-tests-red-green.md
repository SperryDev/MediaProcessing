# Make All Tests Red/Green

## Goal

Ensure the repository reaches a clean red/green state by fixing all failing tests and validating the full suite with the canonical CI helper.

## Why

A reliable red/green workflow is essential for regression control, merge readiness, and contributor confidence. The repository already defines a canonical acceptance gate in `ci/run-tests.ps1`; this plan aligns work to that existing workflow.

## Scope

- Full suite validation using `ci/run-tests.ps1`
- Test naming and fixture policy compliance
- Fix failing or flaky unit, integration, and system tests
- Ensure static analysis passes across `src` and `tests`
- Preserve existing helper and mock infrastructure

## Plan

1. Establish the baseline
   - Run `pwsh -NoProfile -File .\ci\run-tests.ps1` from repository root.
   - Capture suite-level results and skipped tests.
   - Confirm tool prerequisites: `exiftool`, `ffmpeg`, and any system-level components required by system tests.
   - Confirm fixture availability in `tests/test-data`.

2. Validate CI pre-checks and naming rules
   - Confirm `scripts/check_trailing_whitespace.ps1` and `scripts/check-test-data-paths.ps1` succeed.
   - Confirm `scripts/validate-test-names.ps1` passes for `tests/`.
   - Ensure `tests/README.md` guidance remains accurate and aligned with current suite structure.

3. Triage failures
   - Unit failures (logic, module import, mocks)
   - Integration failures (external tools, test fixtures, environment assumptions)
   - System / prerequisite failures (missing commands or platform checks)
   - Analyzer failures (`Invoke-ScriptAnalyzer` warnings/errors)

4. Fix root causes
   - Correct production code defects in `src/` with minimal regressions.
   - Fix broken tests by using existing helpers, robust setup/cleanup, and proper mocking.
   - Make integration tests skip cleanly when dependencies are absent, without hiding real regressions.
   - Resolve flaky tests by removing environment or timing assumptions.

5. Verify and lock in the gate
   - Run `pwsh -NoProfile -File .\ci\run-tests.ps1` and confirm zero failures.
   - Run `Invoke-ScriptAnalyzer -Path ./src,./tests -Recurse -Settings ./PSScriptAnalyzerSettings.psd1` and confirm no violations.
   - Optionally re-run the full suite to validate stability.

## Files to update

- `ci/run-tests.ps1`
- `tests/README.md`
- `PSScriptAnalyzerSettings.psd1`
- `scripts/check_trailing_whitespace.ps1`
- `scripts/check-test-data-paths.ps1`
- any failing test or source file discovered during baseline runs

## Notes

- Use existing test helpers in `tests/helpers/` for mocks and working-copy setup.
- Preserve current repo conventions for test file naming and path structure.
- `ci/run-tests.ps1` is the canonical acceptance gate for this repository.

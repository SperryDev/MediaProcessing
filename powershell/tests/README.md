# PowerShell Media Processing - Test Suite

## Overview

This test suite validates the media processing scripts using Pester, PowerShell's testing framework.

## Prerequisites

> **Migration note:** The thin top-level CLI wrapper scripts previously under `src/` have been removed; use the module functions directly in tests and automation. Historical versions are available in the repository history if you need to reference the previous CLI behaviors.

> **Example:** Import the module and run JSON-batch-driven orchestration in tests or automation:
>
> ```powershell
> Import-Module (Join-Path $PSScriptRoot '..\src\MediaProcessing.psm1') -Force
> $batch = Get-FileListBatch -Path (Join-Path $PSScriptRoot 'test-data\media') -EnsureParent
> Repair-GalleryMedia -Path (Join-Path $PSScriptRoot 'test-data\media') -BatchJsonPath $batch
> ```

Prefer calling exported module functions (for example: `Repair-ExifMetadata`, `Rename-Videos`, `Convert-MovToMp4`) in tests and automation. Do not rely on thin wrapper shims; call canonical functions directly.

### Install Pester

```powershell
Install-Module -Name Pester -Force -SkipPublisherCheck
```

> **Recommended:** Use Pester **>= 5.8** if available — this adds nicer data-driven test naming (`It -TestName`) and improved test discovery output.

### Required Tools

Tests marked with `-Skip` require external dependencies:- **exiftool** - Download from <https://exiftool.org/-> **ffmpeg** - Download from <https://ffmpeg.org/Tests> will automatically skip if dependencies are missing.## Running Tests### Run All Tests```powershellInvoke-Pester -Path .\tests```### Run Specific Test File```powershellInvoke-Pester -Path .\tests\fix-img-names.Tests.ps1```### Run Tests with Output```powershellInvoke-Pester -Path .\tests -Output Detailed```### Generate Code Coverage```powershellInvoke-Pester -Path .\tests -CodeCoverage .\src\*.ps1```## Test Structure

- `tests/local` — Local/constant/unit-style tests (fast, no external deps)
- `tests/integration` — Full end-to-end integration tests (may require `exiftool` and `ffmpeg`)

### Test Organization & Naming 🔖

- **All test fixtures must live under `tests/test-data` only** — do not create `test-data` folders under other subfolders.
- **Automated tests must not depend on external integration directories.** External paths are allowed only in interactive launch configurations and example-only scripts.
- **No zero-byte fixture files are allowed in `tests/test-data/media`.** Generated fixtures must contain non-empty placeholder content when needed.
- **Tests that modify files should use working copies.** Use `New-TestWorkingCopy` and `Remove-TestWorkingCopy` rather than writing into canonical fixtures.
- **Filename conventions** (enforced by `scripts/validate-test-names.ps1`):
  - `tests/local/` — prefix filenames with `local.` and align the next segment to the source area when practical (e.g., `local.steps.metadata-write-operations.tests.ps1`, `local.helpers.system.onnx-inference.tests.ps1`)
  - `tests/integration/` — prefix filenames with `integration.` and align the next segment to the source area when practical (e.g., `integration.steps.transform-operations.tests.ps1`, `integration.orchestrators.gallery.tests.ps1`)
  - `tests/system/` — prefix filenames with `system.` (e.g., `system.testdata.tests.ps1`). Debug system tests should be named `system.debug.*`.
  - `tests/helpers/` — prefix helper-focused tests with `helpers.` (e.g., `helpers.mock-invoke-ffmpeg.tests.ps1`)
- Filenames should be **lowercase**, use **dots** between scope and name, and **hyphens** within descriptive names for readability (e.g., `local.steps.analysis-detection-operations.tests.ps1`).
- CI will run `scripts/validate-test-names.ps1` to ensure compliance before running tests.

### Unit Tests

Each script has a corresponding `.Tests.ps1` file:

- `check-fix-exif.Tests.ps1` - EXIF metadata validation and repair
- `fix-img-names.Tests.ps1` - Image renaming logic and Live Photo detection
- `fix-vid-names.Tests.ps1` - Video renaming logic
- `rename-live-photos.Tests.ps1` - Live Photo pair detection and renaming
- `sync-file-dates.Tests.ps1` - EXIF to filesystem date synchronization
- `convert-mov-to-mp4.Tests.ps1` - MOV to MP4 conversion
- `process-all-media.Tests.ps1` - Pipeline orchestration
- `process-zip-folders.Tests.ps1` - Batch folder processing
- `remove-zip-duplicates.Tests.ps1` - SHA256-based deduplication

### Test Categories

#### Static Analysis Tests

Run without external dependencies. Validate:

- Script syntax and structure
- Parameter definitions
- Required code patterns (ArrayList, LiteralPath, etc.)
- Performance optimizations
- Error handling patterns

#### Integration Tests

Require exiftool/ffmpeg. Validate:

- End-to-end script execution
- File operations (rename, convert, delete)
- EXIF metadata reading/writing
- Live Photo detection accuracy

Integration tests rely on `tests/helpers/test-setup.ps1` to populate `tests/test-data/media`; run `./tests/helpers/test-setup.ps1` before running integration tests. The setup intentionally fails if no raw fixtures are available.

## Test Data

### Automatic Refresh

Integration tests automatically refresh test data under `tests/test-data/media`:
```powershell
BeforeEach {
    $testDataPath = Join-Path $PSScriptRoot "..\test-data\media"
    if (Test-Path $testDataPath) { Remove-Item $testDataPath -Recurse -Force }

  # Prepare fixtures using test-setup

    ./tests/helpers/test-setup.ps1
}

```

### Manual Refresh

Use the VS Code task or run:
```powershell
# Prepare test fixtures using the canonical setup script
./tests/helpers/test-setup.ps1
```

## Continuous Integration

### GitHub Actions Example

```yaml
name: Test PowerShell Scripts
on: [push, pull_request]
jobs:
  test:
    runs-on: windows-latest
    steps:
      - uses: actions/checkout@v3
      - name: Install Pester
        run: Install-Module -Name Pester -Force -SkipPublisherCheck
        shell: pwsh
      - name: Install ExifTool
        run: choco install exiftool -y
        shell: pwsh
      - name: Install FFmpeg
        run: choco install ffmpeg -y
        shell: pwsh
      - name: Run Tests
        run: Invoke-Pester -Path .\tests -Output Detailed
        shell: pwsh
```

## Writing New Tests

### Test Template

```powershell
BeforeAll { $scriptPath = Join-Path $PSScriptRoot "..\src\your-script.ps1" }
Describe "your-script.ps1" {
    Context "Feature Category" {
        It "Should do something specific" {
            # Arrange
            $input = "test"
            # Act
            $result = & $scriptPath -Parameter $input
            # Assert
            $result | Should -Be "expected"
        }
    }
}
```

### Best Practices

1. **Use BeforeEach** for test data setup
2. **Skip integration tests** when dependencies missing: `-Skip:(-not (Test-ExifToolAvailable))`
3. **Test both success and failure** paths
4. **Validate static patterns** in addition to runtime behavior
5. **Clean up temp files** in AfterEach blocks
6. **Use descriptive test names** that explain what's being validated

## Performance Testing

To benchmark script performance on large datasets:

```powershell
Measure-Command { & .\src\process-all-media.ps1 -Path .\tests\test-data\media }
```

## Troubleshooting

### Tests Not Found

Ensure you're in the project root: `c:\PsScripts`

### Skipped Tests

Check that exiftool and ffmpeg are in PATH:

```powershell
Get-Command exiftool
Get-Command ffmpeg
```

### Test Data Issues

If test fixtures are corrupted or missing, run:

```powershell
./tests/helpers/test-setup.ps1
```

### Working copies & performance 💡

- **Canonical fixtures live under `tests/test-data` only**. Treat those files as read-only fixtures.
- Tests that need to modify files (rename, convert, delete) should create a working copy and operate on that copy (for example under `tests/test-data/tmp`). Use the provided helpers: `New-TestWorkingCopy` and `Remove-TestWorkingCopy` from `tests/helpers/TestDataHelpers.ps1`.
- Production code may internally copy files into a temporary working area (RAM disk or `$env:TEMP`) for performance-sensitive operations; tests should not rely on those implementation details and should assert observable behavior on the working copy instead.

### Diagnostic helpers 🩺

- Location: `tests/helpers/DiagInvokeOptionalFunction.ps1`
- Purpose: Inspect how functions are discovered and invoked across scopes (module-scoped via `Function:\<Module>\Name`, global, and nested scriptblock scopes) to help debug `Invoke-OptionalFunction` and similar resolution problems.
- Quick usage (interactive):

```powershell
# Run demo that creates artifacts and prints a summary
pwsh .\tests\helpers\DiagInvokeOptionalFunction.ps1
```

- From a test context (recommended):

```powershell
. "$PSScriptRoot/helpers/DiagInvokeOptionalFunction.ps1"
Invoke-DiagInvokeOptionalFunction -CreateModuleScoped -CreateGlobal -CreateNested -KeepArtifacts -Verbose
```

- Notes:
  - The helper will create temporary functions and (by default) clean them up unless `-KeepArtifacts` is supplied.
  - Use the summary fields `ModuleScopedInvoke`, `GlobalInvoke`, and `NestedInvoke` to determine which invocation strategies succeed in your environment.
  - The diagnostic Pester test includes a CI gate and will be skipped in CI unless the environment variable `RUN_DIAGNOSTIC_TESTS` is set to `1`. To run diagnostics in CI (for example in GitHub Actions), add `env: RUN_DIAGNOSTIC_TESTS: '1'` to your workflow step.
  - Add this helper in a debug-only test or run manually when diagnosing scoping issues.## Coverage Goals- **Unit Tests**: 100% of scripts have test files- **Static Analysis**: 100% coverage of critical patterns- **Integration Tests**: 80%+ coverage when dependencies available- **Edge Cases**: Null inputs, empty folders, corrupt EXIF, special characters in filenames

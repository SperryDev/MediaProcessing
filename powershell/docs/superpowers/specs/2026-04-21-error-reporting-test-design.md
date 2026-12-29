# Error Reporting Integration Test Design

**Date:** 2026-04-21
**Status:** Design Approval
**Scope:** Generic integration test for error reporting system across all orchestrators

## Overview

This specification defines an integration test suite that validates the error reporting system works end-to-end across the MediaProcessing module. The test deliberately triggers errors at different pipeline stages, captures them using the error reporting API, and verifies that error reports are correctly structured, written to disk, and linked to batch JSON files.

## Problem Statement

Currently, there is no integration test verifying:
- Error reporting functions (`Add-ErrorReportEntry`, `Write-ErrorReportFile`, `Add-BatchErrorReportReferences`) work correctly in a real pipeline context
- Error collector captures all error types (file operations, metadata, conversion, batch processing, pipeline logic)
- Error report JSON files are correctly structured and contain complete information
- Error report references are properly added to batch JSON files
- Error reporting integrates correctly with orchestrators (Import-GalleryMedia, Import-SnapchatMedia, etc.)

## Success Criteria

The test suite passes when:

✅ All error types trigger and are captured in error collector
✅ Error report files are written with valid JSON structure and correct schema version
✅ Error count in report matches actual number of errors
✅ Each error entry contains required fields: `pipeline`, `timestampUtc`, `stepDescription`, `errorDescription`, `fullError`, and optional path/filename fields
✅ Error reports are linked to batch JSON via `errorReports` array
✅ Test works generically across different error injection scenarios
✅ Test completion time is under 10 seconds (fast feedback)

## Architecture

### Components

#### 1. Test Orchestrator Scaffold (`New-TestOrchestrationPipeline`)

A minimal orchestrator function that:
- Accepts error injection configuration (which errors to trigger at which steps)
- Uses real batch processing helpers (Get-FileListBatch, Read-BatchJson, Write-BatchJson)
- Uses real error reporting API (New-ErrorReportCollector, Add-ErrorReportEntry, Write-ErrorReportFile, Add-BatchErrorReportReferences)
- Executes a simplified pipeline: file scan → batch creation → intentional errors → report writing
- Returns structured result object with report path and error collector state

**Signature:**
```powershell
New-TestOrchestrationPipeline -SourcePath <string> -DestPath <string> -ErrorInjectionPoints <hashtable> -Pipeline <string>
```

Returns:
```powershell
@{
    ReportPath     = <string>
    ErrorCollector = <ArrayList>
    ErrorCount     = <int>
    BatchJsonPath  = <string>
}
```

#### 2. Test Data Initialization (`Initialize-ErrorReportTestData`)

A helper that creates a test working directory with intentionally malformed files and batch records:

**Responsibilities:**
- Create subdirectories for source, destination, and batch
- Generate malformed media files (corrupt EXIF, corrupt MP4 header, etc.)
- Create batch JSON with mixed valid and invalid records
- Return paths and metadata for test assertions

**Returns:**
```powershell
@{
    SourcePath      = <string>
    DestPath        = <string>
    BatchJsonPath   = <string>
    TestFileMap     = @{ 'file-type' = @(paths) }
    ErrorTypesReady = @('FileOps', 'Metadata', 'Conversion', 'BatchProcessing', 'PipelineLogic')
}
```

#### 3. Error Report Validation (`Assert-ErrorReportValid`)

A Pester assertion helper that validates:
- Report file exists and is valid JSON
- Schema version is '1.0'
- Generated timestamp is recent (within 60 seconds)
- Pipeline name matches expected
- Error count and actual errors array length match
- Each error has required fields populated
- All error descriptions are non-empty strings

## Error Types to Trigger

### File Operations
**Error:** Source file not found during processing
**Trigger:** Delete file after batch creation but before processing step
**Expected:** Entry with `errorDescription` containing "file not found" or similar

**Error:** Destination path invalid/inaccessible
**Trigger:** Pass read-only or non-existent destination directory
**Expected:** Entry with `errorDescription` about path access failure

### Metadata
**Error:** Corrupted EXIF metadata
**Trigger:** Inject malformed EXIF bytes into test JPG file
**Expected:** Entry with `errorDescription` from metadata reader error

**Error:** Invalid date format in metadata
**Trigger:** Create metadata with bogus date string (e.g., "9999:99:99 99:99:99")
**Expected:** Entry with `errorDescription` about date validation failure

### Conversion
**Error:** ffmpeg failure (unsupported/corrupted file)
**Trigger:** Create file with valid extension but corrupt header (e.g., MP4 with PDF content)
**Expected:** Entry with `errorDescription` from ffmpeg stderr capture

**Error:** Unsupported media format
**Trigger:** Create file with unsupported codec or container
**Expected:** Entry with `errorDescription` about unsupported format

### Batch Processing
**Error:** Malformed batch JSON
**Trigger:** Create JSON with invalid structure (missing `files` array, wrong types)
**Expected:** Entry with `errorDescription` about JSON parsing or schema violation

**Error:** Missing required batch fields
**Trigger:** Omit `sourcePath`, `originalFileName`, or other required fields from batch record
**Expected:** Entry with `errorDescription` about missing field

### Pipeline Logic
**Error:** Integrity check failure (duplicate detection)
**Trigger:** Create two files with identical content hash
**Expected:** Entry with `errorDescription` about duplicate detected

## Test File Organization

### New Files

**`tests/integration/integration.error-reports.tests.ps1`** (~200 lines)
- Main test suite for error reporting
- `Describe 'Error Report Collection and Writing'`
  - `It 'Captures file operation errors'`
  - `It 'Captures metadata errors'`
  - `It 'Captures conversion errors'`
  - `It 'Captures batch processing errors'`
  - `It 'Captures pipeline logic errors'`
  - `It 'Writes error report with correct schema and structure'`
  - `It 'Links error reports to batch JSON via errorReports array'`
  - `It 'Handles multiple errors in single pipeline run'`

**`tests/helpers/ErrorReportTestHelpers.ps1`** (~150 lines)
- `Initialize-ErrorReportTestData`
- `New-TestOrchestrationPipeline`
- `Assert-ErrorReportValid`
- Helper functions for creating corrupt test files

**`tests/test-data/error-reports/README.md`**
- Documents how test data is generated
- Lists error types and their trigger conditions

### Enhanced Files

**`tests/integration/integration.orchestrators.tests.ps1`**
- Add error verification assertions to existing orchestrator tests
- When orchestrators naturally fail, verify error reporting captured them

## Test Data Storage

Directory structure:
```
tests/test-data/error-reports/
├── corrupt-exif.jpg          (malformed EXIF bytes)
├── corrupt-mp4.mp4           (corrupt MP4 header)
├── corrupt-metadata.jpg      (invalid date format in metadata)
├── malformed-batch.json      (invalid JSON structure)
└── README.md                 (explains generation)
```

**Note:** Corrupt files are minimal (< 10KB each) — only enough to trigger parser failures, not full valid files.

## Test Execution Flow

```
Initialize Test Data
  ↓
For each error type:
  ├─ New-TestOrchestrationPipeline (with that error injection)
  ├─ Verify error was captured in collector
  ├─ Verify error report file was written
  ├─ Assert-ErrorReportValid (validate report structure)
  ├─ Verify error linked in batch JSON
  └─ Cleanup
  ↓
Run "all errors at once" test
  ├─ Inject all error types simultaneously
  ├─ Verify error count = expected total
  ├─ Verify each error type appears in report
  └─ Cleanup
  ↓
Test complete
```

## Implementation Details

### Test Orchestrator Signature

```powershell
function New-TestOrchestrationPipeline {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$SourcePath,
        [Parameter(Mandatory=$true)][string]$DestPath,
        [Parameter(Mandatory=$false)][hashtable]$ErrorInjectionPoints = @{},
        [Parameter(Mandatory=$false)][string]$Pipeline = 'TestPipeline'
    )

    # Validate paths
    # Create error collector
    # Create batch from source
    # For each injection point: add error to collector
    # Write error report
    # Add report reference to batch JSON
    # Return result object
}
```

### Error Injection Pattern

```powershell
$injectionPoints = @{
    'FileOperations'    = $true
    'Metadata'          = $true
    'Conversion'        = $false
    'BatchProcessing'   = $false
    'PipelineLogic'     = $false
}
```

When `$injectionPoints['FileOperations']` is true, the orchestrator simulates:
```powershell
$collector = New-ErrorReportCollector
Add-ErrorReportEntry -Collector $collector `
    -Pipeline $Pipeline `
    -StepDescription 'FileOperation' `
    -ErrorDescription 'Source file not found: X:\missing.jpg' `
    -SourcePath 'X:\missing.jpg'
```

### Report Path Convention

Error reports written to: `$DestPath\error_reports\ErrorReport-<pipeline>-<timestamp>-test.json`

This follows existing orchestrator convention (see `Write-ErrorReportFile`).

### Cleanup

Each test uses `BeforeEach`/`AfterEach`:
- **BeforeEach:** `Initialize-ErrorReportTestData` → creates fresh working directory
- **AfterEach:** Remove entire test working directory and any orphaned files

## Performance & Constraints

- **Target execution time:** < 10 seconds for full error-reporting test suite
- **Test data size:** Minimal corrupt files (< 10KB each) to keep test fast
- **Isolation:** Each test case gets fresh working directory, no cross-test pollution
- **Dependencies:** Requires `Invoke-Pester`, module already imported, no external tools required (all errors are file/JSON/object-level, not ffmpeg/exiftool)

## Assumptions & Constraints

1. **No real ffmpeg/exiftool in tests:** Conversion and metadata errors are simulated via direct error injection, not by calling actual tools. This keeps tests fast and deterministic.

2. **Error messages are illustrative:** Specific error text may vary based on how the pipeline catches exceptions. Tests verify error *presence* and *structure*, not exact wording.

3. **Batch JSON always written:** Even when errors occur, batch JSON is created so we can test error report linking.

4. **Generic across orchestrators:** The test suite works for any orchestrator that:
   - Uses `New-ErrorReportCollector`
   - Calls `Add-ErrorReportEntry` when errors occur
   - Calls `Write-ErrorReportFile` at completion
   - Optionally calls `Add-BatchErrorReportReferences`

5. **No permission tests:** Read-only path tests are skipped on non-admin sessions (tests use `Set-ItResult -Skipped` when not elevated).

## Related Functions & Files

**Error Reporting API** (`src/helpers/ErrorReports.ps1`)
- `Get-ErrorReportCollector`
- `New-ErrorReportCollector`
- `Add-ErrorReportEntry`
- `Write-ErrorReportFile`
- `Add-BatchErrorReportReferences`

**Batch Processing** (`src/helpers/BatchJson.ps1`)
- `Get-FileListBatch`
- `Read-BatchJson`
- `Write-BatchJson`

**Logging** (`src/helpers/Logging.ps1`)
- Provides context for structured error logging

**Orchestrators** (consumers of error reporting)
- `src/scripts/Import-GalleryMedia.ps1`
- `src/scripts/Import-SnapchatMetadata.ps1`
- `src/scripts/Import-InstagramMetadata.ps1`
- `src/scripts/CleanMedia.ps1`

## Open Questions

None — design is ready for implementation.

## Acceptance Criteria Checklist

- [ ] Test file created at `tests/integration/integration.error-reports.tests.ps1`
- [ ] Test helpers created at `tests/helpers/ErrorReportTestHelpers.ps1`
- [ ] All error types (FileOps, Metadata, Conversion, Batch, Pipeline) trigger and are captured
- [ ] Error report structure validated (schema, fields, timestamps)
- [ ] Error reports linked to batch JSON `errorReports` array
- [ ] "All errors at once" test passes
- [ ] Test execution time < 10 seconds
- [ ] Test cleanup removes all temp files
- [ ] Enhancement to `integration.orchestrators.tests.ps1` adds error verification
- [ ] All tests pass in isolation and as part of CI suite
- [ ] Documentation in `tests/test-data/error-reports/README.md` explains test data generation

# Error Report Test Data

This directory contains intentionally malformed files used to trigger errors in integration tests.

## Files

### corrupt-exif.jpg
Minimal valid JPEG with corrupted EXIF metadata (malformed EXIF header).
- Size: ~1 KB
- Triggers: EXIF parsing errors
- Used in: Error reporting integration tests

### corrupt-mp4.mp4
File with MP4 extension but corrupted header (contains invalid box structure).
- Size: ~1 KB
- Triggers: Video conversion/parsing errors
- Used in: Error reporting integration tests

### corrupt-metadata.jpg
Valid JPEG with metadata containing invalid date string (e.g., "9999:99:99 99:99:99").
- Size: ~1 KB
- Triggers: Date validation errors
- Used in: Error reporting integration tests

### malformed-batch.json
JSON file with invalid structure (missing required arrays, wrong types).
- Triggers: Batch JSON parsing errors
- Used in: Error reporting integration tests

### insufficient-batch.json
Valid JSON but missing required batch fields (missing `sourcePath`, `files` array, etc.).
- Triggers: Batch schema validation errors
- Used in: Error reporting integration tests

## Generation

These files are created by test helpers during test initialization. This README documents their purpose.

## Test Coverage

These test data files are used by the error reporting integration tests to verify:
- Error detection and logging
- Proper error classification and reporting
- Recovery and fallback behaviors
- Clear error messages for users

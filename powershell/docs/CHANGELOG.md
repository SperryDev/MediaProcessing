# Changelog

## Unreleased (2026-01-25)

### Added

- Implemented an in-module `Convert-MovToMp4` with CSV-first processing, temp allocation, FFmpeg conversion, collision handling, and safe cleanup. 🔧
- Added `Invoke-MediaProcessing` orchestration function (CSV-driven pipeline, indexing control, skip switches). 🔁
- Ported and consolidated ZIP/deduplication logic into `Remove-ZipDuplicates` and `Invoke-ZipFolderProcessing`. 📦
- Improved temp allocation helpers: `New-ProcessingTempFolder`, `New-RamDiskForConvert`, `Remove-ProcessingTempFolder`. 🧠
- Added progress batching and various utility helpers (`Write-ProgressBatch`, `Get-TempCsvPath`, `Get-FolderSize`). 📈
- Added data-driven unit tests for `ConvertFrom-ExifDateString` (now covered in `tests/local/local.helpers.core.date-parsing.tests.ps1`) covering ISO variants, milliseconds, quoted inputs, and fallback behavior. 🧪 (Note: previously tested under the legacy name `ConvertFrom-ExifDate`.)
- Added an example-based test (`tests/integration.examples.invoke-media.tests.ps1`) that runs `examples/Clean-Media_example.ps1` against a temporary copy of `tests/test-data/media`, verifies renames, CSV cleanup, and conversion/delete behaviors. ✅
- Added a CI smoke-check step to validate `ConvertFrom-ExifDateString` on representative samples during the `unit-tests` job. 🔍
- Added tests for the conversion + delete flow using mocked `ffmpeg` to validate `Convert-MovToMp4` delete behavior without requiring external tools. 🧰
- Added automatic video encoder selection for `Convert-MovToMp4` (auto-detects NVENC/QSV/HEVC; falls back to `libx264`) and a runtime override parameter `-VideoEncoderPreference`; added unit tests for selection and override. 🎛️
  - Default preference list: `@('h264_nvenc','hevc_nvenc','h264_qsv','hevc_qsv','libx264')`.
  - Example usage: `Convert-MovToMp4 -Path 'C:\MyPhotos' -VideoEncoderPreference @('hevc_nvenc','h264_nvenc','libx264')`.

### Changed

- Export/installer alignment: added `Remove-ZipDuplicates` to the module manifest `FunctionsToExport` and corrected the installer `Available commands` list so the manifest, module exports, and installer output are consistent.
- Moved batch helpers into `src/BatchJson.ps1` (`Read-BatchJson`, `Write-BatchJson`, `Get-FileListBatch`, `Write-ProgressBatch`) and removed duplicate implementations across the module. ✅
- Centralized sanity & validation helpers in `src/CommonFunctions.ps1` and fixed a malformed comment that caused a parser error during import. 🔧

- Migrated to a **module-first** API: core functionality now lives in `src/MediaProcessing.psm1`. Module functions accept a JSON batch produced by `Get-FileListBatch` to avoid repeated ExifTool scans. ⚙️
- Updated rename/repair/convert functions to prefer CSV-driven flows and standardized behaviors. 🔁
- Improved diagnostics, error-handling, and testability for CI-friendly, non-interactive runs. ✅
- Updated `examples/Clean-Media_example.ps1` to enable conversion (`-DoConvert`) and deletion (`-DeleteOriginal`) **by default**, and made the conversion step **safe** (warns and skips when `ffmpeg` is not present). 🔧
- Hardened `ConvertFrom-ExifDateString` (defensive overload handling, array-based TryParseExact, tolerant fallbacks) and replaced direct ParseExact usages across the module to reduce parse failures on real-world EXIF strings. 🛠️ (The legacy wrapper `ConvertFrom-ExifDate` was removed; use `ConvertFrom-ExifDateString`.)
- Simplified and normalized source script filenames to PascalCase (removed hyphenated filenames) to improve discoverability and consistency. Files renamed include (but are not limited to): `Convert-FilesFromCsv.ps1` → `ConvertFilesFromCsv.ps1`, `Convert-MovToMp4.ps1` → `ConvertMovToMp4.ps1`, `Install-MediaProcessing.ps1` → `InstallMediaProcessing.ps1`, `Invoke-ZipFolderProcessing.ps1` → `InvokeZipFolderProcessing.ps1`, `Rename-FilesFromCsv.ps1` → `RenameFilesFromCsv.ps1`, `Rename-ImageFiles.ps1` → `RenameImageFiles.ps1`, `Rename-LivePhotos.ps1` → `RenameLivePhotos.ps1`, `Repair-ExifMetadata.ps1` → `RepairExifMetadata.ps1`.
- Updated tests, examples, docs, and installer scripts to reference the new PascalCase filenames; removed duplicate installer file and fixed installer helpers to call the canonical `InstallMediaProcessing.ps1`.
- Standardized example scripts to use module helpers (e.g., `Test-ExifToolAvailable`, `Test-FFmpegAvailable`) for consistent detection and messaging.
- Fixed a potential variable collision in `Get-PreferredVideoEncoder` by renaming internal args to `$encArgs` so the automatic `$args` remains unaffected.


### Fixed

- Resolved a collection initialization bug in `Convert-MovToMp4` tests by using `System.Collections.ArrayList`. 🐞
- Hardened EXIF date parsing with fallbacks and improved invalid-date detection. 🛠️
- Fixed an argument-transformation issue by allowing `ConvertFrom-ExifDateString` to accept a `$null` fallback (typed as `object`), preventing binding errors during bulk processing. ✅
- Hardened the `MockInvokeFFmpeg` test helper to validate `-i` arguments (reject option-like tokens) and prevent creation of files from CLI option tokens; added `tests/helpers/enforce-no-zero-length-root-files.tests.ps1` to guard against tests leaving zero-byte files in the repository root.

### Removed

- Thin CLI wrapper scripts (previously in `src/legacy-cli`) have been permanently removed. ⚠️
- Removed the `Invoke-MediaProcessing` compatibility shim; callers must use `Clean-Media` instead.

### Breaking Changes

- Top-level CLI `.ps1` scripts were removed. Call exported module functions from `MediaProcessing.psm1` instead.
- Some functions now require or prefer a `BatchJsonPath` parameter (generate one with `Get-FileListBatch -Path <folder> -EnsureParent`).
- Release Notes / Migration: The function `ConvertFrom-ExifDate` has been removed and replaced with `ConvertFrom-ExifDateString` to use an approved verb. Update any scripts, tests, or CI steps that call `ConvertFrom-ExifDate` to call `ConvertFrom-ExifDateString` instead. CI smoke checks and tests in this repo were updated to the new name; if you need temporary backward compatibility, add a thin wrapper that forwards to `ConvertFrom-ExifDateString` but prefer updating callers to the new name.
- The legacy compatibility wrapper `Process-Media` was removed (breaking change). Callers should call `Invoke-MediaProcessing` instead. Examples and tests were updated to use `Invoke-MediaProcessing`, and current routing coverage lives in `tests/local/local.orchestrators.module-infrastructure.tests.ps1`.

---

## Unreleased (2026-01-20)

- **Tests:** Added deterministic test instrumentation for `Invoke-AdministratorOrElevate` and clarified comments in `tests/TestDataHelpers.Tests.ps1` and `tests/TestDataHelpers.ps1` to avoid brittle `Start-Process` mocks. This improves CI reliability when asserting elevation behavior. (See tests/TestDataHelpers.Tests.ps1)


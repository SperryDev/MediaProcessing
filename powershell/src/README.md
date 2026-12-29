# MediaProcessing module layout 🔧

This document describes the split of `src/MediaProcessing.psm1` into focused script files. The goal is to keep functions small, testable, and well-organized while preserving the module's exported API.

By convention the module now generates its MediaProcessing JSON batch files **inside the source folder** being scanned (named `MediaProcessing-Batch_<guid>.json`), avoiding temporary directories unless an explicit path is supplied.

Files and responsibilities:

- `MediaProcessing.psm1` — module loader that dot-sources the implementation files and exports public functions.
- `CommonFunctions.ps1` — small utilities: date parsing, extension patterns, file-size formatting, progress helpers, availability checks (ffmpeg/exiftool), and test-friendly helpers used across the module.
- `RepairExifMetadata.ps1` — CSV-first repair logic and `Repair-ExifMetadata` implementation.
- `scripts/Rename-Files.ps1` — `Rename-Videos`, `Rename-LivePhotos` (JSON-first rename entry points and Live Photo orchestration).
- `RenameFilesFromCsv.ps1` — core logic for performing rename operations given an ExifTool CSV.
- `scripts/ConvertMovToMp4.ps1` — conversion logic and the `Invoke-FFmpeg` wrapper to make ffmpeg calls testable.
- `helpers/ProcessingTemp.ps1` — temp/ram-disk allocation helpers: `New-RamDiskForConvert`, `New-ProcessingTempFolder`, `Copy-FilesToTemp`, `Remove-RamDiskForConvert`, and cleanup helpers.
- `InstallMediaProcessing.ps1` — installer/repair helper for module setup.

Why this layout?

- Makes code easier to reason about and test.
- Centralizes shared utilities in `CommonFunctions.ps1` so tests and implementations share a single source of truth.
- Keeps the module's public surface unchanged while improving maintainability.

Note: Some duplicated implementations were intentionally removed from `MediaProcessing.psm1` and now live in the files above. If you need to extend or patch behavior, update the specific source file rather than the loader.

## Command reference & documentation ✅
Below is a short reference to the key scripts and the primary command(s) defined within each file. Each function now includes `comment-based help` (Get-Help friendly) with `.SYNOPSIS`, `.DESCRIPTION`, `.PARAMETER` and `.EXAMPLE` sections.

| File                                 | Primary Commands                                                                                                                   | Notes                                                                                                                                                                             |
| ------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `CommonFunctions.ps1`                | `Get-FallbackDate`, `ConvertFrom-ExifDateString`, `Get-RelativePath`, `Get-TempCsvPath`, utility functions                         | Shared helpers used by all scripts                                                                                                                                                |
| `scripts/Check-Integrity.ps1`        | `Check-Integrity`, `Test-VideoIntegrity`, `Test-ImageIntegrity`                                                                    | Scans files for corruption and quarantines into a folder (default `Corrupt`); records `corruptReason` and `corruptFolder` in the batch. Helpers are exported for mocking in tests |
| `scripts/RepairExifMetadata.ps1`     | `Repair-ExifMetadata`, `Get-FileListBatch`                                                                                         | JSON-batch EXIF repair flow                                                                                                                                                       |
| `scripts/Rename-Files.ps1`           | `Rename-Videos`, `Rename-LivePhotos`                                                                                               | Image/video renaming and Live Photo orchestration                                                                                                                                 |
| `scripts/ConvertMovToMp4.ps1`        | `Convert-MovToMp4`, `Invoke-FFmpeg`                                                                                                | Conversion pipeline; `Invoke-FFmpeg` is testable wrapper                                                                                                                          |
| `helpers/ProcessingTemp.ps1`         | `New-ProcessingTempFolder`, `New-RamDiskForConvert`, `Copy-FilesToTemp`, `Remove-ProcessingTempFolder`, `Remove-RamDiskForConvert` | RAM disk and temp area management                                                                                                                                                 |
| `scripts/InstallMediaProcessing.ps1` | `Install-MediaProcessing`, `Repair-MediaProcessing`                                                                                | Installer and repair helpers (moved to `src/scripts/`)                                                                                                                            |

Tips:
- Use `Get-Help <CommandName> -Full` to see the embedded examples and parameter documentation.
- `Invoke-ScriptAnalyzer -Path ./src -Recurse` helps find missing help or style issues.

---

## Video encoder selection (Convert-MovToMp4) 🔁

`Convert-MovToMp4` supports automatic selection of a preferred hardware-accelerated encoder when available and provides a runtime override to select encoders explicitly.

- New parameter: `-VideoEncoderPreference` (string[])
  - Example: `-VideoEncoderPreference @('hevc_nvenc','h264_nvenc','libx264')`
  - When provided, this list is used in preference order to pick an encoder if ffmpeg reports the encoder in its `-encoders` output.
  - If not provided, the module probes ffmpeg and selects the first available encoder from the default preference list: `@('h264_nvenc','hevc_nvenc','h264_qsv','hevc_qsv','libx264')`.

- Recognized encoder tokens (case-insensitive):
  - `h264_nvenc` — NVIDIA H.264 encoder (NVENC)
  - `hevc_nvenc` — NVIDIA HEVC encoder (NVENC hevc)
  - `h264_qsv` — Intel QuickSync H.264
  - `hevc_qsv` — Intel QuickSync HEVC
  - `libx264` — software fallback using libx264

- Encoder tuning
  - NVENC selections use a high-quality preset (e.g., `-preset p7`, CQ mode by default)
  - QSV selections use a conservative bitrate preset (e.g., `-b:v 4M`)
  - `libx264` uses `-crf 18` and `-preset slow` for high visual quality

- Behavior:
  - `Get-PreferredVideoEncoder` probes `ffmpeg -encoders` (via the module's `Invoke-FFmpeg` wrapper) and selects the first matching token from the preference list.
  - The detected encoder is converted to a pre-defined set of ffmpeg args that are appended to the ffmpeg invocation.

- Tests:
  - Unit tests were added to verify auto-selection of NVENC / HEVC NVENC and that `-VideoEncoderPreference` overrides detection.

If you'd like a different default preference list (e.g., preferring HEVC-capable encoders first), say the word and I can change the default ordering.

---

## Repair-GalleryMedia (orchestrator) 🔁

_Documentation snapshot — Module version: 1.1.0.0_

`Repair-GalleryMedia` is the canonical orchestration function (the legacy `Invoke-MediaProcessing` shim has been removed). It performs EXIF/XMP repairs, renaming (Live Photos, Images, Videos), and optional MOV→MP4 conversion in a safe, JSON-batch-driven order. See `examples/Repair-GalleryMedia_example.ps1` for a demonstrative preview-and-run script and `tests/local.clean-media.behavior.tests.ps1` for unit tests that validate repair-before-rename behavior and encoder preference forwarding.

Key behavior
- Runs EXIF repair (`Repair-ExifMetadata`) immediately before each renaming step to ensure the renames use the most up-to-date metadata.
- Regenerates a MediaProcessing JSON batch after each repair so subsequent steps operate on refreshed metadata (the function cleans up any temporary batch files it generated).
- Performs renaming in this order: Live Photos → Images → Videos (each step can be skipped).
- Optionally runs `Convert-MovToMp4` after renames (conversion will use the latest CSV and respects `-VideoEncoderPreference`).

Parameters (high-level)

- `-Path <string>`: Target folder to process (defaults to current directory).
- `-BatchJsonPath <string>`: Optional pre-generated MediaProcessing JSON batch to use; when omitted, `Repair-GalleryMedia` generates and re-uses a batch for downstream steps.
- `-IsMain`: When supplied, marks this run as the main gallery import and propagates the generated batch path into shared pipeline settings.
- Steps may be fine‑tuned via batch-driven workflows; individual skip flags for renaming/conversion were removed in favor of a simpler, opinionated orchestration.
- `-TempPath <string>`: Optional temp folder to use for conversions.
- `-ForceRamDisk`: Forwarded to conversion helper; attempt RAM-disk allocation.
- `-DeleteOriginal`: Forwarded to conversion helper; delete original MOV files after successful conversion.
- `-VideoEncoderPreference <string[]>`: Forwarded to `Convert-MovToMp4` to override encoder selection (see Video encoder selection section).

Examples

- Default run (repairs → renames → conversion):

```powershell
Repair-GalleryMedia -Path 'C:\MyPhotos'
```

- Run without conversion and only rename images (useful for quick metadata-based renames):

```powershell
Repair-GalleryMedia -Path 'C:\MyPhotos'
```

- Run conversion using HEVC NVENC when available and delete originals:

```powershell
Repair-GalleryMedia -Path 'C:\MyPhotos' -VideoEncoderPreference @('hevc_nvenc','h264_nvenc','libx264') -DeleteOriginal
```

Notes & testing

- `Repair-GalleryMedia` favors JSON-batch workflows to minimize repeated exiftool invocations and to make behavior deterministic for tests and CI.
- Unit tests were added (`tests/Process-Media.Tests.ps1`) that verify EXIF repairs are invoked ahead of each rename step and that conversion flags/encoder preferences are forwarded.
- For large libraries, run `Get-FileListBatch -Path <folder> -EnsureParent` once and pass `-BatchJsonPath` to reuse a single batch file across multiple runs or stages to reduce I/O.

---

If you'd like, I can add a short example script that runs `Repair-GalleryMedia` with a dry-run style preview (generates a report without performing writes).

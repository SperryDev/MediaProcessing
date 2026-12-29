# PowerShell Media Processing

[![CI](https://github.com/OWNER/REPO/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/OWNER/REPO/actions/workflows/ci.yml)
> Replace `OWNER/REPO` in the badge URL with your GitHub repository path (this placeholder is used so the README works locally).

This repository provides PowerShell scripts and a module for organizing and normalizing media files (photos/videos) with EXIF metadata processing, file renaming, and Live Photo handling.

## C# version

A C# rewrite is in [`csharp/`](../csharp/README.md). The PowerShell module below stays until it has been tried on a real library.

## Migration Note (CLI removal) ✅

The thin top-level CLI wrapper scripts that previously lived under `src/` have been permanently removed in favor of a **module-first** design. The authoritative implementation of the pipeline and helper commands now resides in `src/MediaProcessing.psm1` as exported functions (for example: `Repair-ExifMetadata`, `Convert-MovToMp4`, `Rename-Videos`, `Rename-LivePhotos`, `Sync-FileDates`).

Why this change:

- **Single implementation point:** Centralizing logic in the module reduces duplication and makes it safer for automation and CI.
- **JSON-batch pipeline:** Steps accept a generated JSON batch so EXIF data is collected only once for the whole pipeline, improving performance and correctness on large libraries.

How to update your usage:

- Import the module and call functions, e.g.:

```powershell
Import-Module (Join-Path $PSScriptRoot 'src\MediaProcessing.psm1') -Force
Repair-ExifMetadata -Path 'C:\MyPhotos'
$batch = Get-FileListBatch -Path 'C:\MyPhotos' -EnsureParent
Repair-GalleryMedia -Path 'C:\MyPhotos' -BatchJsonPath $batch

Note: `Invoke-MediaProcessing` has been removed — use `Repair-GalleryMedia`.
```

- Note on EXIF date parsing: the function `ConvertFrom-ExifDate` was renamed to `ConvertFrom-ExifDateString` to use an approved verb; update any callers accordingly. Example:

```powershell
# Old (removed): ConvertFrom-ExifDate -DateString $s -Formats @('yyyy-MM-dd HH:mm:ss') -Fallback $null
# New: ConvertFrom-ExifDateString -DateString $s -Formats @('yyyy-MM-dd HH:mm:ss') -Fallback $null
```

- If you need historical CLI behavior, check the repository history or tags in Git. If you need the old CLI restored for a specific reason, open an issue so we can consider a supported compatibility shim.

- To preview changes before applying them, prefer running tests or using the `-WhatIf`/dry-run modes when available.

## Examples ✅

- Import the module and repair EXIF metadata in-place:

```powershell
Import-Module (Join-Path $PSScriptRoot 'src\MediaProcessing.psm1') -Force
Repair-ExifMetadata -Path 'C:\MyPhotos'
```

- Generate a JSON batch and run the full, JSON-batch-driven orchestration (recommended for large libraries):

```powershell
$batch = Get-FileListBatch -Path 'C:\MyPhotos' -EnsureParent
Repair-GalleryMedia -Path 'C:\MyPhotos' -BatchJsonPath $batch
```

- Convert MOV to MP4 for files listed in a CSV and delete originals:

```powershell
Convert-MovToMp4 -Path 'C:\MyPhotos' -BatchJsonPath $batch -DeleteOriginal
```

**Video encoder selection:** `Convert-MovToMp4` can auto-select a hardware-accelerated encoder when available and supports a runtime override via `-VideoEncoderPreference` (string[]). Example: `-VideoEncoderPreference @('hevc_nvenc','h264_nvenc','libx264')`. The module probes `ffmpeg -encoders` and selects the first match from the preference list; defaults to a safe preference order (NVENC → QSV → libx264).

- Rename files in a folder (images and videos):

```powershell
# Preferred: operate on a folder directly
Rename-Photos -Path 'C:\MyPhotos'
Rename-Videos -Path 'C:\MyPhotos'

# Or, if you already generated a JSON batch with Get-FileListBatch, you can pass it directly:
# Rename-Photos -BatchJsonPath $batch -BasePath 'C:\MyPhotos'
# Rename-Videos  -BatchJsonPath $batch -BasePath 'C:\MyPhotos'
# Use a dry-run preview when a -WhatIf/dry-run mode is available in future releases
```

Legacy CLI scripts have been permanently removed from the repository. If you need historical behavior, consult the repository history (git) or open an issue to request a supported compatibility shim.

---

See `tests/README.md` for test instructions and integration test setup.

## Continuous Integration (CI) 🧪

We run a GitHub Actions workflow (`.github/workflows/ci.yml`) that validates the module, runs unit tests, and exercises example scripts. Key jobs:

- **unit-tests** — lints the code (PSScriptAnalyzer), runs the unit test suite (Pester), and performs small smoke checks.
- **examples-tests** — runs all example integration tests under `tests/` (those matching `integration.examples.*.tests.ps1`) using mocked dependencies so examples are validated in CI without requiring hardware or privileged runners.
- **examples-stub-tests** — the same example tests executed with `FORCE_IMDISK_TESTS=1` to exercise imdisk-stub paths and ensure code paths that do not require ImDisk are exercised on hosted runners.
- **integration-tests** — system-level tests that require a self-hosted, elevated Windows runner with ImDisk installed (these are gated and only run via workflow_dispatch).

How to run CI-like checks locally

- Run unit tests and linter (same as CI):

  pwsh -NoProfile -File .\ci\run-tests.ps1

- Run the example integration tests (mocked):

  pwsh -NoProfile -Command "Invoke-Pester -Script tests\integration.examples.*.tests.ps1"

- Run the example tests in _stubbed_ mode (simulate ImDisk/no-hardware):

  pwsh -NoProfile -Command "$env:FORCE_IMDISK_TESTS='1'; Invoke-Pester -Script tests\integration.examples.*.tests.ps1"

- Run a single example test file locally (useful during development):

  pwsh -NoProfile -Command "Invoke-Pester -Script tests\integration.examples.invoke-media.tests.ps1 -Verbose"

Notes

- Do not enable system-level ImDisk tests on public hosted runners — they require elevation and an ImDisk-capable self-hosted runner. Use `FORCE_IMDISK_TESTS=1` on hosted CI to exercise equivalent code paths.
- CI uploads test result artifacts (`examples-test-results`, `examples-stub-test-results`, `unit-test-results`, etc.) to help debugging failures in PRs.

If you'd like a CI badge added to this README pointing to the workflow run, tell me which badge style you prefer and I will add it.

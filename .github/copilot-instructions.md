# MediaProcessing — Copilot Instructions

**Language: PowerShell 7.2+.** Ternary, null-coalescing, `&&` chains all valid. Never add PS version guards.

**Silent-failure traps:** `$null -eq $x` (not reversed) · `-ErrorAction Stop` inside every `try/catch` · `"$($obj.Prop)"` not `"$obj.Prop"` · `@(cmdlet)` before indexing · `ConvertTo-Json -Depth 10` · clone with `@($col)` before mutating in `foreach`.

A PowerShell module for normalizing photos and videos at scale (100k+ files): EXIF metadata repair, metadata-driven renaming, Live Photo detection, and MOV→MP4 conversion.

> **Scale requirement:** 100,000+ files per run. Per-file overhead of 1 ms = 100 s total; 8.7 ms/call = 17 min. Always batch; never call module-internal functions via `&` in per-file loops.

## Downstream consumers

PhotoPrism, Microsoft Photos, Adobe Lightroom. See metadata field requirements:

@file ../docs/instructions/metadata-fields.md

## Commands

```powershell
pwsh -NoProfile -File .\ci\run-tests.ps1          # full suite (mirrors CI)
Invoke-Pester -Path .\tests                        # CI-equivalent, no wrapper
Invoke-Pester -Path .\tests\local                  # unit tests only
pwsh -NoProfile -File .\ci\run-psa.ps1             # static analysis
```

## Debugging rules

**On any failure:** Check [docs/instructions/powershell-gotchas.md](../docs/instructions/powershell-gotchas.md) first. If no match, fix it and add a new entry.

**On test failures / writing tests:** Check [docs/instructions/pester-v5-testing-guidelines.md](../docs/instructions/pester-v5-testing-guidelines.md).

**Run PSA before debugging:** `pwsh -NoProfile -File .\ci\run-psa.ps1`. If `.psa-last-run` is older than changed files, run PSA before touching code.

**Pattern fixes are batch fixes:** When fixing a pattern bug, grep for the same pattern across sibling functions. One bug = find all instances.

**Logging-safe rule:** Functions called before `Initialize-ProcessingLogging` runs (e.g. `Get-PipelineCapabilities`, `Start-OrchestratorRun`) must use only `Write-Verbose`, never `Write-ProcessingLog`. Calling it before logging is set up with `$ErrorActionPreference = 'Stop'` silently kills the function and returns `$null`.

## Architecture

**Pipeline order:** `Repair-ExifMetadata` → `Sync-FileDates` → `Rename-LivePhotos` → `Convert-MovToMp4` → `Rename-Photos` / `Rename-Videos`

> **Critical:** `Rename-LivePhotos` must run **before** `Convert-MovToMp4`. Live Photo MOVs become `.mp4` after conversion and are invisible to pair detection.

**Canonical locations:**
- `src/helpers/CommonFunctions.ps1` — date parsing, extension patterns, tool checks
- `src/helpers/BatchJson.ps1` — JSON batch generation and serialization
- `src/helpers/ProcessingTemp.ps1` — RAM disk helpers
- `src/helpers/SyncFileDates.ps1` — filesystem date sync
- `src/scripts/ConvertMovToMp4.ps1` — MOV→MP4 with NVENC → QSV → libx264 fallback
- `src/scripts/Rename-Files.ps1` — `Rename-Videos`, `Rename-LivePhotos`, `Rename-Photos`
- `src/scripts/RepairExifMetadata.ps1` — EXIF repair with batch JSON workflow

**Test layout:** `tests/local/` (unit, no deps) · `tests/integration/` (exiftool + ffmpeg) · `tests/system/` (elevation + ImDisk) · `tests/helpers/` (shared utilities)

## Shared helpers — read before writing new logic

@file ../docs/instructions/helper-reference.md

## Dot-sourcing patterns

@file ../docs/instructions/dot-sourcing-patterns.md

## Orchestrator pattern

@file ../docs/instructions/orchestrator-pattern.md

## `-DestDir` output-routing convention

@file ../docs/instructions/dest-dir-convention.md

## Media source detection

@file ../docs/instructions/media-source-detection.md

## PowerShell gotchas — check on failure, not upfront

@file ../docs/instructions/powershell-gotchas.md

## Pester v5 testing guidelines — check when writing/debugging tests

@file ../docs/instructions/pester-v5-testing-guidelines.md

## Key conventions (summary)

- **SOLID**: single responsibility, open/closed (extend via `Get-MediaSource`, `Get-MediaFilePrefix`, `Get-MetadataFieldSchema`), no `if ($newThing)` scattered across functions.
- **Metadata writes**: always `Set-PendingMeta` → `Write-PendingMeta`. Never write `updatedMeta` directly. One flush per pipeline run.
- **exiftool**: CSV export once per run to `$env:TEMP`, parse in memory, delete in `finally`. Never per-file.
- **ffmpeg**: always `-map_metadata 0`. Use `Invoke-FFmpeg` / `Invoke-FFmpegWithFallback` wrappers.
- **RAM disk**: `New-ProcessingTempFolder` / `Remove-ProcessingTempFolder` in `try/finally`.
- **Date priority**: `DateTimeOriginal` > `MediaCreateDate` > `CreateDate`. Reject `^0000:` dates.
- **Live Photo detection**: must run `Rename-LivePhotos` before `Convert-MovToMp4`.
- **Exports**: `Repair-MediaFiles` is the sole public function. Never add others to `FunctionsToExport`.
- **PSScriptAnalyzer**: no `Write-Host`, no `exit`, no empty `catch {}`, prefer `-LiteralPath`.
- **Step logging contract**: every step emits `FunctionStart` and `FunctionSummary` (with `outcome=`) on all return paths.
- **Duplicate resolution**: always preserve the metadata-richer copy (count populated EXIF fields before discarding).
- **`Read-BatchJson`** overwrites `resolvedPath` from `sourcePath + originalFileName` — set those fields correctly in test batches.
- **Test CWD**: `tests\temp` (not `$env:TEMP`). Pre-test cleanup: delete and recreate `tests\temp`. No skip outcomes. Unique Pester explorer paths. Files under 800 lines.
- **Plans**: save to `feature_plans\`; commit before each step; move to `feature_plans\completed\` when done.
- **`Sync-FileDates` is filesystem-only**: never add exiftool calls; reads `updatedMeta` (fallback `originalMeta`) and applies only `SetCreationTime` / `SetLastWriteTime` / `SetLastAccessTime`.
- **`Repair-ExifMetadata` date tiers**: `originalMeta` → `updatedMeta` → `pendingMeta` (highest priority). Apply same pattern for new date fields.
- **Metadata write path**: `Invoke-BulkExifWrite` (CSV) cannot do `+=` appends — use argfile path for tags requiring append semantics.

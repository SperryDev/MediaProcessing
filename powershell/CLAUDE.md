# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## C# rewrite

`csharp/` holds the C# version; its rules are in `csharp/CLAUDE.md`. The rules below are for the PowerShell module.

## Language

**PowerShell 7.2+** (module declares `PowerShellVersion = '7.2'`). Use PS7 syntax freely: ternary `$a ? $b : $c`, null-coalescing `$x ?? $y`, pipeline chains `cmd1 && cmd2`. Never add `$PSVersionTable.PSVersion.Major -ge 7` guards.

**Common traps — these cause silent wrong behavior, not errors:**
- `$null -eq $x` not `$x -eq $null` (null must be on the left)
- `try/catch` only catches terminating errors — add `-ErrorAction Stop` to every cmdlet inside a catch block
- `"$obj.Property"` prints literally — use `"$($obj.Property)"`
- `@(Get-ChildItem ...)` — always wrap in `@()` before indexing; single result returns scalar
- `ConvertTo-Json` default depth is 2 — always pass `-Depth 10` (or appropriate)
- `foreach` over a collection you're modifying throws — clone with `@($collection)` first

## What this project is

A PowerShell module (`MediaProcessing`) for normalizing photos and videos at scale (100k+ files): EXIF metadata repair, metadata-driven renaming, Live Photo detection, and MOV→MP4 conversion.

**Scale requirement:** 100k+ files per run. Per-file overhead of 1 ms = 100 s; 8.7 ms/call = ~17 min. Always prefer batch operations over per-file calls; use `[System.Collections.ArrayList]` for mutable lists; precompile regexes; never call module-internal functions via `&` inside per-file loops.

## Downstream consumers

**PhotoPrism**, **Microsoft Photos**, **Adobe Lightroom**. See [docs/instructions/metadata-fields.md](docs/instructions/metadata-fields.md) for per-app field requirements.

## Debugging rules

**On any failure:** Check [docs/instructions/powershell-gotchas.md](docs/instructions/powershell-gotchas.md) first. If no match, fix it and add a new entry.

**On test failures / writing tests:** Check [docs/instructions/pester-v5-testing-guidelines.md](docs/instructions/pester-v5-testing-guidelines.md).

**Run PSA before debugging:** `pwsh -NoProfile -File .\ci\run-psa.ps1`. If `.psa-last-run` is older than changed files, run PSA before touching code.

**Pattern fixes are batch fixes:** When fixing a pattern bug, grep for the same pattern across sibling functions. One bug = find all instances.

**Logging-safe rule:** Functions called before `Initialize-ProcessingLogging` runs (e.g. `Get-PipelineCapabilities`, `Start-OrchestratorRun`) must use only `Write-Verbose`, never `Write-ProcessingLog`. Calling it before logging is set up with `$ErrorActionPreference = 'Stop'` silently kills the function and returns `$null`.

## Commands

```powershell
pwsh -NoProfile -File .\ci\run-tests.ps1          # full suite (mirrors CI)
Invoke-Pester -Path .\tests                        # CI-equivalent, no wrapper
Invoke-Pester -Path .\tests\local                  # unit tests only
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.steps.rename-files.tests.ps1 -Verbose"
pwsh -NoProfile -File .\ci\run-psa.ps1             # static analysis
```

## Plans

Save plans as markdown under `feature_plans\`. Commit working changes before creating a spec file. Commit each completed step before starting the next. Move completed plans to `feature_plans\completed\`. Save in-progress work to `feature_plans\wip-*.md` before hitting context limits.

**Debug scripts:** Place in `f:\PsScripts\temp\`; run with that as CWD.

**`.vscode/launch.json`:** Every entry must include `"console": "integratedTerminal"`.

**Terminal test-run rule:** Prefer background terminal (`isBackground: true`), focus with `run_vscode_command workbench.action.terminal.focus`, use `await_terminal` (not `get_terminal_output`) to read results. Reuse existing terminals. Never redirect output to a file.

**Try/catch for Pester (MANDATORY):** Always wrap `Invoke-Pester` in `try { Invoke-Pester ... -ErrorAction Stop } catch { Write-Error "Pester failed: $($_.Exception.Message)"; exit 1 }`.

**CI-equivalent fallback:** If user skips `ci/run-tests.ps1`, run `Invoke-Pester -Path .\tests` as the required full-test validation.

## Pester v5 Testing Guidance

See [docs/instructions/pester-v5-testing-guidelines.md](docs/instructions/pester-v5-testing-guidelines.md) — check when writing tests or diagnosing failures, not upfront.

Use `await_terminal` with a generous timeout; never let a run exceed 2 minutes. `get_terminal_output` returns partial output — never use it to read test results.

## Architecture

**Module entry point:** `src/MediaProcessing.psm1`

**Pipeline order:** `Repair-ExifMetadata` → `Sync-FileDates` → `Rename-LivePhotos` → `Convert-MovToMp4` → `Rename-Photos` / `Rename-Videos`

> **Critical:** `Rename-LivePhotos` must run **before** `Convert-MovToMp4`. Live Photo MOVs become `.mp4` after conversion and are invisible to pair detection.

**Canonical locations:**
- `src/helpers/CommonFunctions.ps1` — date parsing, extension patterns, tool availability checks
- `src/helpers/BatchJson.ps1` — JSON batch generation, progress tracking
- `src/helpers/ProcessingTemp.ps1` — `New-ProcessingTempFolder`, `Remove-ProcessingTempFolder`
- `src/helpers/SyncFileDates.ps1` — filesystem date sync
- `src/scripts/ConvertMovToMp4.ps1` — MOV→MP4, hardware encoder auto-selection (NVENC → QSV → libx264)
- `src/scripts/Rename-Files.ps1` — `Rename-Videos`, `Rename-LivePhotos`, `Rename-Photos`
- `src/scripts/RepairExifMetadata.ps1` — EXIF repair with batch JSON workflow

**Test layout:** `tests/local/` (unit, no deps) · `tests/integration/` (exiftool + ffmpeg) · `tests/system/` (elevation + ImDisk) · `tests/helpers/` (shared utilities)

## Shared helper functions

See [docs/instructions/helper-reference.md](docs/instructions/helper-reference.md) before writing new logic. Do not re-implement existing helpers.

**Step location and logging contract (mandatory):**

- Shared/reusable steps → `src/steps/`; pipeline-specific steps → `src/helpers/orchestrators/`
- Every step must emit `event=FunctionStart` on entry and `event=FunctionSummary` (with `outcome=`) on every return path.
- After filtering files, emit `Starting <action> for <N> file(s).` before mutation begins.
- Recoverable failures → `level=Warning` with specific `event=`; fatal paths → `level=Error`.
- Validate logging with file-sink assertions in `tests/local/local.steps.*.tests.ps1`. Cover: FunctionStart, FunctionSummary+outcome, at least one Warning/Error path, and pre-action count when applicable.
- Legacy steps missing this contract must be fixed in the same change that touches them.

**Orchestrator pattern:** See [docs/instructions/orchestrator-pattern.md](docs/instructions/orchestrator-pattern.md). Key points: suspend/resume folder indexing via `$indexStates`; emit `FunctionStart`, per-step `StepStart`, `FunctionSummary` on all return paths; pre-compute `$stepTotal`; test cancellation at natural boundaries; call `Remove-ProcessingTempFolder` in `finally`.

**JSON-batch workflow:** `Get-FileListBatch` calls exiftool once per folder → persists `MediaProcessing-Batch_<guid>.json`. All pipeline steps reuse it — never call exiftool per file.

**Metadata population (`Read-BatchChunkMetadata`):** MetadataExtractor (.NET) is primary (9× faster). Exiftool fallback applies only to HEIC/HEIF and exception-throwing files. No-date files stay as-is — exiftool won't find dates either.

## Required conventions

**SOLID:** Single Responsibility (one function, one job); Open/Closed (new sources in `Get-MediaSource`, new prefixes in `Get-MediaFilePrefix` — never scatter `if ($newThing)` branches); Liskov (handle any valid pipeline record); Interface Segregation (pass only needed fields, not whole batch objects); Dependency Inversion (call `Invoke-FFmpeg`/`Test-ExifToolAvailable` — never inline `ffmpeg.exe`/`exiftool.exe` in orchestrators).

**Metadata field compliance:** Field definitions in `src/helpers/MetadataSchema.ps1` (`Get-MetadataFieldSchema`). Only pass schema field names to `Set-PendingMeta` (case-sensitive). See [docs/instructions/metadata-fields.md](docs/instructions/metadata-fields.md). Use `Test-MetadataFieldCompliance` to validate; `Repair-ExifMetadata` auto-corrects and logs `MetadataViolation` warnings.

**Metadata write path:** Never write `updatedMeta` directly. Queue via `Set-PendingMeta`, flush with `Write-PendingMeta` or `Invoke-MediaConvert`. `Invoke-BulkExifWrite` (CSV) cannot do `+=` appends — use argfile path for any tag requiring append semantics.

**exiftool:** Export CSV once per run to `$env:TEMP`, parse in memory, delete in `finally`. Never call per-file.

**Date priority:** `DateTimeOriginal` > `MediaCreateDate` > `CreateDate` (videos prefer `MediaCreateDate`). Treat `^0000:` dates as invalid.

**ffmpeg:** Always pass `-map_metadata 0`. Use `exiftool -IPTCDigest=new` when writing metadata.

**RAM disk:** Always use `New-ProcessingTempFolder` / `Remove-ProcessingTempFolder`. In tests, mock to return a deterministic path (e.g. `R:\MediaConverterTemp`).

**Single metadata write contract:** All steps queue changes via `Set-PendingMeta`. Only one `Write-PendingMeta` call per pipeline run writes to disk — on the temp/RAM copy just before write-back. Steps that flush early violate this contract.

**Duplicate resolution:** `Get-ContentHash` strips metadata before hashing. When resolving duplicates, count populated EXIF fields in each copy; if the discarded copy is richer, transfer its metadata via `Set-PendingMeta` before moving it to Duplicates. Never blindly discard the metadata-richer file.

**`Repair-ExifMetadata` reads `pendingMeta`:** Date-decision reads three tiers: `originalMeta` → `updatedMeta` → `pendingMeta` (highest). Apply same pattern when adding new date fields.

**`Sync-FileDates` is filesystem-only:** Never add exiftool calls. Reads `updatedMeta` (fallback `originalMeta`) and applies only `SetCreationTime` / `SetLastWriteTime` / `SetLastAccessTime`.

**Orchestrator RAM/temp pattern:** Copy working set to `New-ProcessingTempFolder` after first scan. All pipeline steps operate on the temp copy. Conversion writes output directly to source. Write-back moves non-converted files from temp to source using `updatedFileName` (fallback `originalFileName`). `Sync-FileDates` runs on source after write-back. `Remove-ProcessingTempFolder` in `finally`.

**Live Photo detection (critical):** Hashtable keyed by directory + canonical basename (strip `(n)` suffixes). Match image+video pairs; skip in rename steps. Update all scripts and tests when changing this logic.

**Library code rules (PSScriptAnalyzer enforced):** No `Write-Host`; no `exit`; no empty `catch {}`; prefer `-LiteralPath` (exception: `New-Item` — use `-Path`).

**Progress bars:** Three stacked ANSI bars (bottom-pinned): Chunk (top, batches > 1) → Orchestrator → Step. Falls back to `Write-Progress` IDs 0/1/2 outside ConsoleHost. `[Console]::Write()` is intentional and excluded from PSA. Follow same ordering for new bars.

**Performance:** `[System.Collections.ArrayList]` for mutable lists; precompile regexes; stream CSV; batch progress every ~50 files. Never `& $mod { FunctionName }` in per-file loops (~8.7 ms/call).

**Dot-sourcing:** See [docs/instructions/dot-sourcing-patterns.md](docs/instructions/dot-sourcing-patterns.md). Use `.` operator (not `&`) to load helpers. In tests prefer `InModuleScope MediaProcessing {}`. Never dot-source `BatchJson.ps1` into external scripts — inline only the needed function.

**Testing:**
- Use `Create-MockInvokeFFmpegScript` / `Install-MockInvokeFFmpeg` from `tests/helpers/MockInvokeFFmpeg.ps1` — no ad-hoc ffmpeg mocks
- Use `New-TestWorkingCopy` / `Remove-TestWorkingCopy` for isolation
- CWD for test runs: `tests\temp` (not `$env:TEMP`). Delete and recreate before each run.
- No artifacts under `C:\Users\...\AppData\Local\Temp\...` — root all test I/O under `tests\temp`
- Never call `Set-ItResult -Skipped`; assert deterministically
- File naming: `<scope>.<source-area>.<description>.tests.ps1`
- Every `Describe >> Context >> It` chain must be unique; duplicate names are a test-authoring error
- Keep files under ~800 lines; combine into canonical files: `system.tests.ps1`, `integration.steps.rename-operations.tests.ps1`, `integration.steps.transform-operations.tests.ps1`, `integration.steps.metadata-operations.tests.ps1`, `integration.orchestrators.*.tests.ps1`
- No ImDisk tests on hosted CI runners; use `FORCE_IMDISK_TESTS=1`
- `Read-BatchJson` overwrites `resolvedPath` from `sourcePath + originalFileName` — set those fields in test batches, not `resolvedPath` directly

**No legacy support / no compatibility shims:** Update callers directly. No wrapper scripts for old CLI behavior.

**`-DestDir` convention:** See [docs/instructions/dest-dir-convention.md](docs/instructions/dest-dir-convention.md).

**Exports:** `FunctionsToExport` and `Export-ModuleMember` list **only** `'Repair-MediaFiles'`. Never add orchestrators, helpers, or steps without direct user approval. Private functions: use `InModuleScope MediaProcessing {}` in tests, not module exports.

**`Get-MediaSource` detection patterns:** See [docs/instructions/media-source-detection.md](docs/instructions/media-source-detection.md). Never add ad-hoc source checks outside `Get-MediaSource`.

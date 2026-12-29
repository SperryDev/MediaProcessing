# PowerShell Gotchas — Failure Triage Guide

When a script fails, check this list first before patching code. If a matching gotcha exists, apply that fix path. If the failure doesn't match any gotcha, add a new entry after resolving.

## Common Gotchas & Fixes

### Assignment vs. Comparison in Conditionals
- `if ($value = $null)` (single `=`) is a silent assignment, always falsy
- **Fix:** Use `$null -eq $value` (null on the left)
- **Grep pattern:** `if ($\w+ = $null)` to find bugs

### `return if` Silently Returns Empty String
- `return if (condition) { 'A' } else { 'B' }` silently returns `""` — `if` is a statement, not an expression
- **Fix:** Always use `if (condition) { return 'A' } else { return 'B' }`
- **Scan:** Check for `return if` in any new or reviewed code

### `$x = if (...)` Unrolls IEnumerable Values
- `$x = if (...) { value }` enumerates `IEnumerable` values through the pipeline
- Types like `System.Text.Json.Nodes.JsonObject` implement `IEnumerable` and unroll into `Object[]`
- **Fix:** Use direct assignment inside each branch: `if (...) { $x = value } else { $x = other }`

### `New-Item` Does NOT Support `-LiteralPath`
- `New-Item -LiteralPath ...` throws parameter binding error
- **Fix:** Use `New-Item -Path <path> ...` instead
- For untrusted paths, normalize/resolve first, then pass via `-Path`

### `Join-Path` with Absolute Child Path Concatenates Literally
- PowerShell 7's `Join-Path $absBase $child` does NOT treat absolute `$child` as a new root
- Result: `R:\foo\E:\bar\name` — invalid path
- **Fix:** Never pre-join an absolute base with folder-name parameters before forwarding downstream
- Pass the raw name and let the callee join it with the correct base at point of use

### 2D→1D Array Refactoring Breaks Reads
- When refactoring `double[,]` to flat `double[]`, remaining `$arr[$i, $j]` syntax throws at runtime
- **Fix:** After any such refactor, grep `$varname\[.*,.*\]` and fix reads to `$arr[$i * $Size + $j]`

### `try/catch` Only Catches Terminating Errors
- Most cmdlets emit non-terminating errors that skip `catch` entirely
- `try { Remove-Item $f } catch { ... }` will NOT catch "access denied"
- **Fix:** Always add `-ErrorAction Stop`: `try { Remove-Item $f -ErrorAction Stop } catch { ... }`
- **Applies to:** `Copy-Item`, `Move-Item`, `Rename-Item`, `Get-Content`, and any per-item-fail cmdlet

### `$?` Unreliable After Pipelines
- `$?` reflects only the last cmdlet's exit status, not the entire pipeline
- **Fix:** Use `-ErrorAction Stop` + `try/catch` instead of `if ($?)`

### `$null` Method Calls Throw `MethodInvocationException`
- Calling `.Method()` on a `$null` variable throws
- **Fix:** Always null-check first: `if ($null -ne $obj) { $obj.Method() }`

### `Get-ChildItem -Include/-Exclude` Silently Ignored Without `-Recurse`
- **Fix:** Use `-Filter '*.jpg'` (OS-level glob, faster) for non-recursive filtering instead

### `New-Item -Force` Truncates File Content
- `New-Item -Force` on an existing file truncates content
- **Fix:** Guard with `if (-not (Test-Path -LiteralPath $f))` before `New-Item` when preservation needed

### `@()` Required to Guarantee Array
- Cmdlets return scalar when exactly one object matches
- **Fix:** Always use `$files = @(Get-ChildItem $dir -Filter '*.jpg')` before indexing

### String Interpolation Requires `$()`
- `"Path: $obj.Property"` outputs literally
- `$(())` is Bash syntax and parse error in PowerShell
- **Fix:** Use `"Path: $($obj.Property)"` and `"Size: $($n * 2)"`

### `[void]` is a Cast, Not Suppression
- **Reliable suppression:** Use `$null = expr` for pipelines
- **Acceptable:** `[void]$list.Add($item)` for single method calls on non-null objects

### `-Include/-Exclude` Glob, Not Regex
- `*.ps1` is valid; `\.(ps1|psm1)$` is not
- **Fix:** Use `Where-Object { $_ -match 'regex' }` for regex filtering

### `ConvertTo-Json` Default Depth is 2
- Nested objects deeper than 2 levels silently serialize as `"..."`
- **Fix:** Always specify depth explicitly: `ConvertTo-Json $obj -Depth 10`

### `foreach` Over Mutated Collection Skips Items or Throws
- Modifying a collection inside the `foreach` loop that iterates it invalidates the enumerator
- **Fix:** Clone first: `foreach ($item in @($collection))`, or iterate backward with `for` index when removing

## Pipeline-Specific Traps

### `Get-PipelineCapabilities` Returns `$null` When Called Before Logging is Initialized
- **Symptom:** `$caps` is `$null` after `Start-OrchestratorRun`; all conversion/thumbnail flags are `$false`; 0 files converted
- **Cause:** `Write-ProcessingLog` internally calls `Initialize-ProcessingLogging`. Under `$ErrorActionPreference = 'Stop'`, if logging isn't set up yet, this throws and kills the calling function silently
- **Fix:** Functions called before `Initialize-ProcessingLogging` (e.g. `Get-PipelineCapabilities`, `Start-OrchestratorRun`) must use only `Write-Verbose`, never `Write-ProcessingLog`
- **Grep:** If `$caps?.CanConvertMov` is `$false` unexpectedly, check whether `Write-ProcessingLog` was added inside `Get-PipelineCapabilities`

### `Build-GalleryMediaChunks` Produces Empty Chunk for ZIP Inputs
- **Symptom:** Pipeline runs 20+ steps, all counters 0, "0 file(s)" in every step log
- **Cause:** ZIP inputs have no pre-enumerated `$allMainFiles` (files are inside the ZIP, not on disk). `Split-BatchFileRecords` receives an empty list → produces no chunks → fallback adds one empty `ArrayList`. The chunk loop then processes 0 files
- **Fix:** After ZIP extraction in `Copy-GalleryChunkToTemp`, call `Get-FileListBatch` on `$chunkWorkDir` to build the batch from the extracted files and populate `$chunkFiles`
- **Grep:** If `Beginning batch 1 of 1 with 0 file(s)` appears in the log for a ZIP input, the batch generation after extraction is missing or broken

### `Get-OrCreate-PipelineBatchFilePath` Returns Stale Empty Batch
- **Symptom:** Pipeline runs but processes 0 files; `Invoke-MediaPipeline` debug shows `fileCount=1` with `firstResolvedPath='N/A'`; batch in `$DestDir/batches/library/` has 0 files
- **Cause:** Multiple prior runs accumulate numbered batch files (`Repair-GalleryMedia-71.json`, `-72.json`, etc.). The function was returning the most recent existing batch (which may have 0 files from a failed run) instead of regenerating
- **Fix:** Always call `Get-NextPipelineBatchFilePath` then `Get-FileListBatch` when `$CreateIfMissing` is present and a batch already exists — never return the existing stale batch

### `Split-Path -LiteralPath` and `-Parent` Cannot Be Combined
- **Symptom:** `ParameterSet cannot be resolved` runtime error from any code calling `Split-Path -LiteralPath $p -Parent`
- **Cause:** `-LiteralPath` belongs to the `LiteralPathSet` parameter set; `-Parent` belongs to `ParentSet`. PowerShell cannot satisfy both simultaneously
- **Fix:** Use `.NET` directly — no parameter sets, no ambiguity:
  ```powershell
  $parent = [System.IO.Path]::GetDirectoryName($p)
  ```
- **Grep:** `Split-Path -LiteralPath.*-Parent` or `Split-Path.*-Parent.*-LiteralPath`

### `New-ProcessingTempFolder` Without a `BaseTempPath` Reuses and Owns the Shared RAM Disk
- **Symptom:** A pipeline step (e.g. `Detect-NsfwImages`, `Convert-MovToMp4`) tears down `R:\MediaConverterTemp` mid-run, causing all subsequent steps to fail with "path not found" or "batch JSON not found"
- **Cause:** `New-ProcessingTempFolder` with no `BaseTempPath` calls `Try-ReuseProcessingRamDisk`, which returns the existing `R:\MediaConverterTemp` root. The caller sets `$ownTempAlloc = $true` and calls `Remove-ProcessingTempFolder` in its `finally` block — unmounting the shared RAM disk and deleting the chunk workdir
- **Fix:** Steps called from inside an active pipeline chunk must never call `New-ProcessingTempFolder` without a `BaseTempPath`. Always pre-allocate a subdirectory of the chunk workdir and pass it via the step's temp path parameter:
  ```powershell
  # In the chunk loop before invoking pipeline:
  $nsfwFrameTemp = Join-Path $chunkWorkDir '.nsfw-frames'
  [System.IO.Directory]::CreateDirectory($nsfwFrameTemp) | Out-Null
  # Pass as -FrameTempPath to Invoke-MediaPipeline / Detect-NsfwImages
  ```
  For `Convert-MovToMp4` called from `Invoke-PipelineWriteAndConversionSteps`, pass `-SkipInternalCopy` so no temp allocation occurs and conversion runs in-place in the chunk workdir
- **Grep:** Any call to `New-ProcessingTempFolder` inside a step function that doesn't guard with `if (-not $OwnedByPipeline)` or equivalent

## ZIP / Compression Traps

### `ZipArchiveEntry.ExtractToFile()` is a C# Extension Method — Not Callable in PowerShell
- **Symptom:** `.ExtractToFile($path)` throws `MethodInvocationException: method could not be found`
- **Cause:** C# extension methods are not visible to PowerShell's reflection-based method dispatch
- **Fix:** Use stream copy instead:
  ```powershell
  $entry = $zip.GetEntry('file.jpg')
  $src = $entry.Open()
  try {
      $dst = [System.IO.File]::Create($destPath)
      try { $src.CopyTo($dst) } finally { $dst.Dispose() }
  } finally { $src.Dispose() }
  ```
- **Applies to:** Any ZipArchive entry extraction — Snapchat, Instagram, TikTok ZIP processing

## Pester / Test Traps

### Mock Scriptblocks in `InModuleScope` Don't See Outer Variables Without `.GetNewClosure()`
- **Symptom:** Mock returns `$null` or wrong value; variables defined in `BeforeAll` are invisible inside the mock
- **Cause:** `InModuleScope` scriptblocks run in the module's scope, not the test's scope. Outer variables aren't captured automatically
- **Fix:** Append `.GetNewClosure()` to capture the enclosing scope:
  ```powershell
  InModuleScope MediaProcessing {
      $testBatch = @{ folders = @() }
      Mock Read-BatchJson { return $testBatch }.GetNewClosure()
  }
  ```
- **Applies to:** Any mock inside `InModuleScope` that references test-defined variables (batch objects, paths, test data)

## Path / Drive Traps

### `Join-Path` Validates Drive Existence — Use `[System.IO.Path]::Combine()` for RAM Disk Paths
- **Symptom:** `Join-Path $TempAlloc.TempPath 'chunk-0'` throws `DriveNotFoundException: Cannot find drive 'R'`
- **Cause:** `Join-Path` resolves the drive at call time. If the RAM disk was never allocated (failed silently or not mocked in tests), the `R:` drive doesn't exist
- **Fix:** Use `[System.IO.Path]::Combine()` — pure string concatenation, no drive validation:
  ```powershell
  $workDir = [System.IO.Path]::Combine($TempAlloc.TempPath, 'chunk-0')
  ```
- **Applies to:** All code combining `$TempAlloc.TempPath` with folder names; especially chunk work dirs and batch paths

## Collection / Type Traps

### `.Count` on a Scalar or Single-Item Cmdlet Result Returns `$null`, Not `0`
- **Symptom:** `if ($items.Count -eq 0)` silently passes when `$items` is a single object (not an array)
- **Cause:** PowerShell scalars don't have `.Count`; it returns `$null`. `$null -eq 0` is `$false` so the guard never fires
- **Fix:** Always wrap cmdlet output in `@()` before checking `.Count`:
  ```powershell
  $items = @(Get-ChildItem -Filter '*.jpg')
  if ($items.Count -eq 0) { ... }
  ```

### Inline `if` Assignment Unrolls `IEnumerable` Objects Into Flat Arrays
- **Symptom:** `$x = if ($cond) { $jsonObject }` produces `Object[]` instead of the original type; nested properties are lost
- **Cause:** PowerShell `if` emits values through the pipeline; `IEnumerable` types (JsonObject, hashtable arrays) get enumerated into `Object[]`
- **Fix:** Assign inside each branch:
  ```powershell
  if ($cond) { $x = $jsonObject } else { $x = $null }
  ```
- **Note:** Already in the inline cheat-sheet in CLAUDE.md — this is the lookup entry with more detail

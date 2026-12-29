# NSFW Detection — Video Support & Pipeline Ordering

**Date:** 2026-04-27
**Status:** Approved

## Problem

`Detect-NsfwImages` already classifies both images and videos (`.mp4` and `.mov`) via ffmpeg frame extraction. However, it is not yet wired into `Invoke-MediaPipeline` (used by Snapchat, Instagram, TikTok orchestrators) and is not positioned relative to `Convert-MovToMp4` in `Import-GalleryMedia`. Running NSFW detection before MOV→MP4 conversion means the classifier sees the original `.mov`, which may use codecs that cause ffmpeg frame extraction to fail. Running it after conversion ensures the `.mp4` (always decodable via libx264 fallback) is what gets checked.

## Decision

Run `Detect-NsfwImages` **after** all conversion steps (`Convert-MovToMp4`, `Convert-StillMedia`) in both `Invoke-MediaPipeline` and `Import-GalleryMedia`.

- Converted files are checked as `.mp4` — reliable frame extraction.
- Unconverted `.mov` files (Live Photo videos with `LIVE_` prefix, skipped by `Convert-MovToMp4`) remain in the batch with their `.mov` resolved path and are checked as `.mov`.
- No extension filtering changes: `Get-VideoExtensionPattern` already returns `(?i)\.(mp4|mov)$`.
- The `nsfwStatus` cache in batch records prevents re-checking on reruns regardless of extension.

## Files to Change

### `src/helpers/PipelineUtilities.ps1` — `Invoke-MediaPipeline`

Add `[bool]$SkipNsfwDetection` parameter (caller passes `(-not $nsfwEnabled)`).

After the `Convert-StillMedia` block (end of function, before `return $BatchJsonPath`), add a conditional `Detect-NsfwImages` step:

```powershell
# Detect-NsfwImages (after all conversions so .mp4 files are classified, not .mov)
if (-not $SkipNsfwDetection) {
    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath }
    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Detect-NsfwImages' `
        -Message ('Step {0} of {1}: Detect-NsfwImages' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Detect-NsfwImages' -Total $stepBarTotal
    try {
        $nsfwArgs = @{
            Path          = $WorkDir
            BatchJsonPath = $BatchJsonPath
        }
        if (-not [string]::IsNullOrWhiteSpace($FrameTempPath)) {
            $nsfwArgs.FrameTempPath = $FrameTempPath
        }
        $r = Detect-NsfwImages @nsfwArgs
        if ($r.BatchJsonPath) { $BatchJsonPath = $r.BatchJsonPath }
        $Stats['Errors'] += $r.Errors
    }
    catch {
        Write-Verbose "${CallerName}: Detect-NsfwImages failed — $($_.Exception.Message)"
        $Stats['Errors']++
    }
    Complete-StepProgressBar
}
```

Also add `[string]$FrameTempPath` parameter so callers can pass the orchestrator's existing temp allocation path through, avoiding a second `New-ProcessingTempFolder` call.

### `src/scripts/Import-GalleryMedia.ps1`

1. **Read NSFW enabled flag** after `$mainBatch` is populated (after the `Read-BatchJson` block, ~line 353):

   ```powershell
   $nsfwEnabled = $false
   if ($null -ne $mainBatch -and
       $mainBatch.PSObject.Properties.Name -contains 'settings' -and $null -ne $mainBatch.settings -and
       $mainBatch.settings.PSObject.Properties.Name -contains 'processing' -and $null -ne $mainBatch.settings.processing -and
       $mainBatch.settings.processing.PSObject.Properties.Name -contains 'nsfwDetector') {
       $nsfwEnabled = [bool]$mainBatch.settings.processing.nsfwDetector.enabled
   }
   ```

2. **Increment `$pipelineStepTotal`** by `([int]$nsfwEnabled)`.

3. **Add `'Detect-NsfwImages'` to `$stepNames`** conditionally after conversion steps:

   ```powershell
   if ($nsfwEnabled) { [void]$stepNames.Add('Detect-NsfwImages') }
   ```

4. **Pass `SkipNsfwDetection` and `FrameTempPath` to `Invoke-MediaPipeline`**:

   ```powershell
   -SkipNsfwDetection:(-not $nsfwEnabled) `
   -FrameTempPath ($tempAlloc.TempPath)
   ```

### Callers of `Invoke-MediaPipeline` (Snapchat, Instagram, TikTok orchestrators)

Each caller must:

- Read `$nsfwEnabled` from their batch/global settings (same pattern as Import-GalleryMedia above).
- Increment their `$stepTotal` by `([int]$nsfwEnabled)`.
- Pass `-SkipNsfwDetection:(-not $nsfwEnabled)` and `-FrameTempPath ($tempAlloc.TempPath)`.

`Detect-NsfwImages` is not added inline to each orchestrator — it runs inside `Invoke-MediaPipeline` to keep all three in sync.

## What Does NOT Change

- `Detect-NsfwImages` itself — no changes. It already handles `.mov` and `.mp4`, accepts `-FrameTempPath`, skips cached records, and queues keywords via `Set-PendingMeta`.
- `Get-VideoExtensionPattern` — already matches both extensions.
- The `nsfwStatus` / `nsfwScore` / `nsfwKeywordsAdded` batch fields — no schema changes.
- The `NSFW` keyword append path via `Set-PendingMeta`.

## Pipeline Step Order (Import-GalleryMedia, after change)

```text
Copy-ToTemp
[Invoke-DefenderScan]          — conditional
Find-MediaDuplicates
Check-Integrity
Repair-ExifMetadata
Enrich-MediaMetadata
Rename-LivePhotos
[Convert-MovToMp4]             — conditional
[Convert-RawToDng]             — conditional
[Convert-StillMedia]           — conditional
[Add-EmbeddedThumbnail]        — conditional
Rename-Photos
Rename-Screenshots
Rename-Videos
[Detect-NsfwImages]            — conditional (NEW, always after conversions)
Write-MediaMetadata
Sync-FileDates
Copy-Back
```

## Verification

- NSFW step appears in `$stepNames` list and `$pipelineStepTotal` only when `$nsfwEnabled` is true.
- `Invoke-MediaPipeline` receives `SkipNsfwDetection = $true` when NSFW is disabled — no regression.
- Converted `.mov` files are classified as `.mp4` (frame extraction succeeds via libx264 output).
- Unconverted `.mov` Live Photo videos (LIVE_ prefix) are classified as `.mov`.
- The orchestrator's `$tempAlloc.TempPath` is forwarded as `FrameTempPath` — no second temp allocation.
- Progress bar step count matches actual `Advance-OrchestratorProgressBar` call count.
- All three `Invoke-MediaPipeline` callers (Snapchat, Instagram, TikTok) pass the new parameters.

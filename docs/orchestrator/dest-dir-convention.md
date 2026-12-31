# `-DestDir` Output-Routing Convention

All pipeline converters and orchestrators support an optional (existing) or required (new) `-DestDir` parameter that redirects processed output to a different directory tree instead of writing back in-place.

## Converters (`Convert-MovToMp4`, `Convert-StillMedia`)

`-DestDir` is optional. When set, converted files are placed under `$DestDir` preserving their relative folder structure from `-Path`. Without it, files land alongside their sources (existing behaviour).

## `Repair-GalleryMedia` (library orchestrator)

`-DestDir` is optional. Processed files are written to `$DestDir/library`. Original source files are removed after successful write-back by the existing `Move-ChunkFilesToSource` cleanup logic.

## `Repair-SnapchatMedia` (special-purpose orchestrator)

`-DestDir` is **mandatory**. Processed files are written to `$DestDir/snapchat`. Original source files are explicitly removed after write-back. When called internally by `Repair-GalleryMedia`, pass the **root `$DestDir`** (not `$effectiveWriteBackRoot`) so Snapchat resolves its own subdir correctly via `Get-OrchestratorEffectivePath`.

## New orchestrators (required rule)

Every new orchestrator MUST declare `-DestDir` as a **mandatory** parameter (`[Parameter(Mandatory = $true)][string]$DestDir`). The orchestrator resolves its write-back root via `Get-OrchestratorEffectivePath -DestDir $DestDir -Pipeline '<PipelineName>'` (backed by `$script:PipelineSubdirMap` in `GlobalSettings.ps1`) — never inline `Join-Path $DestDir '<hardcoded-subdir>'`. Add the new pipeline name → subdir mapping to `$script:PipelineSubdirMap` first. Original files in source are removed after successful write-back. Gallery-type orchestrators that receive an external folder path use the leaf folder name as the subdir: e.g. `$DestDir/<Split-Path $GalleryPath -Leaf>`.

## Wire-through rule

When an orchestrator calls a converter step internally (in temp/RAM), do NOT pass `-DestDir` to the converter — the converter is processing the temp working copy and the orchestrator's own write-back handles final placement. `-DestDir` is only meaningful when a converter is called standalone by the user.

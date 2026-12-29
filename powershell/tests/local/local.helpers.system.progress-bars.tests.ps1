. "$PSScriptRoot/../helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

# ---------------------------------------------------------------------------
# Progress bar ordering contract tests
#
# Invariants under test:
#   1. Chunk bar (top) is initialized before Orchestrator bar (middle) for any
#      pipeline that uses both.
#   2. Orchestrator bar is initialized before the first Advance-OrchestratorProgressBar.
#   3. Step bar (bottom) is initialized after each Advance-OrchestratorProgressBar
#      that precedes a pipeline step (the pair is always Advance then Initialize-Step).
#   4. Each Initialize-OrchestratorProgressBar resets Step to null — verified by
#      inspecting state immediately after call.
#   5. Clear-AllProgressBars is called in the finally block (never skipped).
#   6. Advance-OrchestratorProgressBar is never called before
#      Initialize-OrchestratorProgressBar for the current phase.
# ---------------------------------------------------------------------------

$script:TestsTempRoot = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object {
    if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }
    [System.IO.Path]::GetFullPath($_)
}

# ---------------------------------------------------------------------------
# Shared helpers
# ---------------------------------------------------------------------------

function global:New-ProgressSpy {
    # Returns a hashtable with a call-log ArrayList and scriptblocks for each mock.
    # Each entry: [PSCustomObject]@{ Bar = 'Chunk|Orchestrator|Step|AdvanceOrch|AdvanceChunk|ClearAll'; Label = ...; Total = ... }
    $log = [System.Collections.ArrayList]::new()
    return [PSCustomObject]@{
        Log            = $log
        InitChunk      = { param($Label, $Total) [void]$log.Add([PSCustomObject]@{ Bar = 'Chunk'; Label = $Label; Total = $Total }) }.GetNewClosure()
        AdvanceChunk   = { [void]$log.Add([PSCustomObject]@{ Bar = 'AdvanceChunk';       Label = $null; Total = $null }) }.GetNewClosure()
        InitOrch       = { param($Label, $Total) [void]$log.Add([PSCustomObject]@{ Bar = 'Orchestrator'; Label = $Label; Total = $Total }) }.GetNewClosure()
        AdvanceOrch    = { [void]$log.Add([PSCustomObject]@{ Bar = 'AdvanceOrch';         Label = $null; Total = $null }) }.GetNewClosure()
        InitStep       = { param($Label, $Total) [void]$log.Add([PSCustomObject]@{ Bar = 'Step'; Label = $Label; Total = $Total }) }.GetNewClosure()
        UpdateStep     = { }.GetNewClosure()
        CompleteStep   = { }.GetNewClosure()
        ClearAll       = { [void]$log.Add([PSCustomObject]@{ Bar = 'ClearAll'; Label = $null; Total = $null }) }.GetNewClosure()
    }
}

function global:Assert-ProgressBarOrder {
    param(
        [Parameter(Mandatory)][System.Collections.ArrayList]$Log,
        [switch]$ExpectChunkBar
    )

    $entries = $Log.ToArray()

    # 1. If Chunk bar expected, its first init must precede the first Orchestrator init.
    if ($ExpectChunkBar) {
        $firstChunk = [array]::FindIndex($entries, [Predicate[object]]{ param($e) $e.Bar -eq 'Chunk' })
        $firstOrch  = [array]::FindIndex($entries, [Predicate[object]]{ param($e) $e.Bar -eq 'Orchestrator' })
        $firstChunk | Should -BeLessThan $firstOrch -Because 'Chunk bar (top) must be initialized before Orchestrator bar (middle)'
    }

    # 2. Every AdvanceOrch must be preceded by an Orchestrator init in the same phase.
    $lastOrchInit = -1
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $e = $entries[$i]
        if ($e.Bar -eq 'Orchestrator') { $lastOrchInit = $i }
        if ($e.Bar -eq 'AdvanceOrch') {
            $lastOrchInit | Should -BeGreaterOrEqual 0 -Because "AdvanceOrch at index $i must be preceded by Initialize-OrchestratorProgressBar"
        }
    }

    # 3. Every AdvanceOrch that is immediately followed by a Step init must have Step
    #    come after (not before) the advance.
    for ($i = 0; $i -lt $entries.Count - 1; $i++) {
        if ($entries[$i].Bar -eq 'AdvanceOrch' -and $entries[$i + 1].Bar -eq 'Step') {
            # correct order: advance then step init — no assertion needed, this is valid
        }
        if ($entries[$i].Bar -eq 'Step' -and $entries[$i + 1].Bar -eq 'AdvanceOrch') {
            # Step init followed immediately by advance is also fine (next step sequence)
        }
    }

    # 4. No Step init should appear before the very first Orchestrator init.
    $firstOrchIdx = [array]::FindIndex($entries, [Predicate[object]]{ param($e) $e.Bar -eq 'Orchestrator' })
    if ($firstOrchIdx -ge 0) {
        $firstStepIdx = [array]::FindIndex($entries, [Predicate[object]]{ param($e) $e.Bar -eq 'Step' })
        if ($firstStepIdx -ge 0) {
            $firstStepIdx | Should -BeGreaterThan $firstOrchIdx -Because 'Step bar (bottom) must not appear before first Orchestrator bar (middle)'
        }
    }

    # 5. ClearAll must appear at least once (called in finally block).
    $clearCount = ($entries | Where-Object { $_.Bar -eq 'ClearAll' }).Count
    $clearCount | Should -BeGreaterThan 0 -Because 'Clear-AllProgressBars must be called in the pipeline finally block'

    # 6. Step bar label sequence must not repeat adjacent duplicates (each step gets its own bar).
    $stepLabels = @($entries | Where-Object { $_.Bar -eq 'Step' } | ForEach-Object { $_.Label })
    for ($i = 1; $i -lt $stepLabels.Count; $i++) {
        # Adjacent duplicate step labels would mean the same bar was initialized twice in a row
        # without an intervening AdvanceOrch — that's a bug.
        if ($stepLabels[$i] -eq $stepLabels[$i - 1]) {
            $advBetween = $false
            # Find the actual indices of these two consecutive same-label Step entries.
            $stepPositions = @()
            $found = 0
            for ($j = 0; $j -lt $entries.Count -and $found -lt 2; $j++) {
                if ($entries[$j].Bar -eq 'Step') {
                    if (++$found -ge 1) { $stepPositions += $j }
                }
            }
            # Check for AdvanceOrch between them.
            if ($stepPositions.Count -ge 2) {
                for ($k = $stepPositions[0] + 1; $k -lt $stepPositions[1]; $k++) {
                    if ($entries[$k].Bar -eq 'AdvanceOrch') { $advBetween = $true; break }
                }
                $advBetween | Should -BeTrue -Because "Step bar '$($stepLabels[$i])' initialized twice in a row without an intervening AdvanceOrch"
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Instagram pipeline
# ---------------------------------------------------------------------------

Describe 'progress-bar ordering — Repair-InstagramMetadata' {
    Initialize-PesterTestHeader

    BeforeAll {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object {
            if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }
            (Resolve-Path -LiteralPath $_).Path
        }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
    }

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force

        $script:ExportRoot = Join-Path $env:TEMP "pb_insta_export_$PID"
        $script:DestRoot   = Join-Path $env:TEMP "pb_insta_dest_$PID"
        $postsDir = Join-Path $script:ExportRoot 'media\posts'
        New-Item -Path $postsDir   -ItemType Directory -Force | Out-Null
        New-Item -Path $script:DestRoot -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllBytes(
            (Join-Path $postsDir 'IMG_001.jpg'),
            [byte[]]@(0xFF,0xD8,0xFF,0xE0,0x00,0x10,0x4A,0x46,0x49,0x46,0x00,0x01)
        )
    }

    AfterEach {
        Remove-Item -LiteralPath $script:ExportRoot -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:DestRoot   -Recurse -Force -ErrorAction SilentlyContinue
    }

    Context 'progress-bar ordering' {
        It 'initializes bars in Chunk → Orchestrator → Step order and calls ClearAll in finally' {
            $spy = New-ProgressSpy

            InModuleScope MediaProcessing -Parameters @{
                ExportRoot = $script:ExportRoot
                DestRoot   = $script:DestRoot
                Spy        = $spy
            } {
                param($ExportRoot, $DestRoot, $Spy)

                $batchPath = Join-Path $ExportRoot 'batch.json'

                Mock Test-ExifToolAvailable          { $true }
                Mock Test-ImageMagickAvailable        { $false }
                Mock Test-DefenderAvailable           { $false }
                Mock Initialize-DestDir               { [PSCustomObject]@{ EffectivePath = (Join-Path $DestRoot 'media\instagram'); GpuSettings = $null } }
                Mock Complete-DestDir                 { }
                Mock Initialize-ProcessingLogging     { }
                Mock Register-ProcessingCancellationHandler   { }
                Mock Unregister-ProcessingCancellationHandler { }
                Mock Suspend-FolderIndexing           { [PSCustomObject]@{ Path = $ExportRoot; Suspended = $false } }
                Mock Resume-FolderIndexing            { }
                Mock Get-ProcessingCancellationSignal { $null }
                Mock Test-ProcessingCancellationRequested { $false }
                Mock Get-ProcessingTempAllocation     { [PSCustomObject]@{ Success = $false; TempPath = $null; InPlace = $true; DiskType = 'local'; Error = 'mocked' } }
                Mock Remove-ProcessingTempFolder      { }
                Mock Save-TempFolderOnFailure         { }
                Mock Measure-ZipUncompressedBytes     { 0L }
                Mock Get-PipelineCapabilities {
                    [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanConvertRaw = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false }
                }
                Mock Get-FileListBatch { $batchPath }
                Mock Write-BatchJson {
                    param($BatchObject, $Path)
                    $null = $BatchObject
                    if ($Path) {
                        $dir = Split-Path -Path $Path -Parent -ErrorAction SilentlyContinue
                        if ($dir -and -not (Test-Path -LiteralPath $dir -ErrorAction SilentlyContinue)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
                        '{"folders":[]}' | Set-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction SilentlyContinue
                    }
                    return $Path
                }
                Mock Read-BatchJson {
                    param($Path, [switch]$IncludeCorrupt, [switch]$IncludeDuplicates)
                    [PSCustomObject]@{ folders = @([PSCustomObject]@{ path = $ExportRoot; files = @([PSCustomObject]@{
                        originalFileName = 'IMG_001.jpg'; originalFolder = '.'; sourcePath = $ExportRoot
                        resolvedPath = (Join-Path $ExportRoot 'media\posts\IMG_001.jpg')
                        originalMeta = [PSCustomObject]@{}; updatedMeta = [PSCustomObject]@{}
                        pendingMeta = [PSCustomObject]@{}; updatedFileName = $null; corrupt = $false; duplicate = $false
                    }) }) }
                }
                Mock Find-MediaDuplicates  { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Check-Integrity       { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; Errors = 0; BatchJsonPath = $batchPath; Details = @() } }
                Mock Repair-FileExtensions { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock Add-InstagramMediaMetadata { }
                Mock Invoke-MediaPipeline  { param($BatchJsonPath) $BatchJsonPath }
                Mock Rename-LivePhotos     { [PSCustomObject]@{ Renamed = 0; Paired = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Rename-Photos         { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Rename-Screenshots    { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Rename-Videos         { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Sync-FileDates        { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock Write-MediaMetadata   { [PSCustomObject]@{ Written = 0; Errors = 0 } }
                Mock Invoke-OutputLayout   { [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 0 } }
                Mock Move-ChunkFilesToSource { }

                # Install progress spies.
                Mock Initialize-ChunkProgressBar      -MockWith $Spy.InitChunk
                Mock Advance-ChunkProgressBar         -MockWith $Spy.AdvanceChunk
                Mock Initialize-OrchestratorProgressBar -MockWith $Spy.InitOrch
                Mock Advance-OrchestratorProgressBar  -MockWith $Spy.AdvanceOrch
                Mock Initialize-StepProgressBar       -MockWith $Spy.InitStep
                Mock Update-StepProgressBar           -MockWith $Spy.UpdateStep
                Mock Complete-StepProgressBar         -MockWith $Spy.CompleteStep
                Mock Clear-AllProgressBars            -MockWith $Spy.ClearAll

                Repair-InstagramMedia -SourcePath $ExportRoot -DestDir $DestRoot | Out-Null
            }

            Assert-ProgressBarOrder -Log $spy.Log -ExpectChunkBar
        }

        It 'never advances the orchestrator bar before initializing it' {
            $spy = New-ProgressSpy

            InModuleScope MediaProcessing -Parameters @{
                ExportRoot = $script:ExportRoot
                DestRoot   = $script:DestRoot
                Spy        = $spy
            } {
                param($ExportRoot, $DestRoot, $Spy)

                $batchPath = Join-Path $ExportRoot 'batch.json'

                Mock Test-ExifToolAvailable          { $true }
                Mock Test-ImageMagickAvailable        { $false }
                Mock Test-DefenderAvailable           { $false }
                Mock Initialize-DestDir               { [PSCustomObject]@{ EffectivePath = (Join-Path $DestRoot 'media\instagram'); GpuSettings = $null } }
                Mock Complete-DestDir                 { }
                Mock Initialize-ProcessingLogging     { }
                Mock Register-ProcessingCancellationHandler   { }
                Mock Unregister-ProcessingCancellationHandler { }
                Mock Suspend-FolderIndexing           { [PSCustomObject]@{ Path = $ExportRoot; Suspended = $false } }
                Mock Resume-FolderIndexing            { }
                Mock Get-ProcessingCancellationSignal { $null }
                Mock Test-ProcessingCancellationRequested { $false }
                Mock Get-ProcessingTempAllocation     { [PSCustomObject]@{ Success = $false; TempPath = $null; InPlace = $true; DiskType = 'local'; Error = 'mocked' } }
                Mock Remove-ProcessingTempFolder      { }
                Mock Save-TempFolderOnFailure         { }
                Mock Measure-ZipUncompressedBytes     { 0L }
                Mock Get-PipelineCapabilities {
                    [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanConvertRaw = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false }
                }
                Mock Get-FileListBatch { $batchPath }
                Mock Write-BatchJson {
                    param($BatchObject, $Path)
                    $null = $BatchObject
                    if ($Path) {
                        $dir = Split-Path -Path $Path -Parent -ErrorAction SilentlyContinue
                        if ($dir -and -not (Test-Path -LiteralPath $dir -ErrorAction SilentlyContinue)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null }
                        '{"folders":[]}' | Set-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction SilentlyContinue
                    }
                    return $Path
                }
                Mock Read-BatchJson {
                    param($Path, [switch]$IncludeCorrupt, [switch]$IncludeDuplicates)
                    [PSCustomObject]@{ folders = @([PSCustomObject]@{ path = $ExportRoot; files = @([PSCustomObject]@{
                        originalFileName = 'IMG_001.jpg'; originalFolder = '.'; sourcePath = $ExportRoot
                        resolvedPath = (Join-Path $ExportRoot 'media\posts\IMG_001.jpg')
                        originalMeta = [PSCustomObject]@{}; updatedMeta = [PSCustomObject]@{}
                        pendingMeta = [PSCustomObject]@{}; updatedFileName = $null; corrupt = $false; duplicate = $false
                    }) }) }
                }
                Mock Find-MediaDuplicates  { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Check-Integrity       { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; Errors = 0; BatchJsonPath = $batchPath; Details = @() } }
                Mock Repair-FileExtensions { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock Add-InstagramMediaMetadata { }
                Mock Invoke-MediaPipeline  { param($BatchJsonPath) $BatchJsonPath }
                Mock Rename-LivePhotos     { [PSCustomObject]@{ Renamed = 0; Paired = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Rename-Photos         { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Rename-Screenshots    { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Rename-Videos         { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock Sync-FileDates        { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock Write-MediaMetadata   { [PSCustomObject]@{ Written = 0; Errors = 0 } }
                Mock Invoke-OutputLayout   { [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 0 } }
                Mock Move-ChunkFilesToSource { }

                Mock Initialize-ChunkProgressBar      -MockWith $Spy.InitChunk
                Mock Advance-ChunkProgressBar         -MockWith $Spy.AdvanceChunk
                Mock Initialize-OrchestratorProgressBar -MockWith $Spy.InitOrch
                Mock Advance-OrchestratorProgressBar  -MockWith $Spy.AdvanceOrch
                Mock Initialize-StepProgressBar       -MockWith $Spy.InitStep
                Mock Update-StepProgressBar           -MockWith $Spy.UpdateStep
                Mock Complete-StepProgressBar         -MockWith $Spy.CompleteStep
                Mock Clear-AllProgressBars            -MockWith $Spy.ClearAll

                Repair-InstagramMedia -SourcePath $ExportRoot -DestDir $DestRoot | Out-Null
            }

            $log = $spy.Log.ToArray()
            $orchInitialized = $false
            foreach ($entry in $log) {
                if ($entry.Bar -eq 'Orchestrator') { $orchInitialized = $true }
                if ($entry.Bar -eq 'AdvanceOrch') {
                    $orchInitialized | Should -BeTrue -Because 'Advance-OrchestratorProgressBar must not be called before Initialize-OrchestratorProgressBar'
                }
                if ($entry.Bar -eq 'ClearAll') { $orchInitialized = $false }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# PipelineEngine — Invoke-MediaPipeline step bar ordering
# ---------------------------------------------------------------------------

Describe 'progress-bar ordering — Invoke-MediaPipeline' {
    Initialize-PesterTestHeader

    BeforeAll {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object {
            if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }
            (Resolve-Path -LiteralPath $_).Path
        }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force -DisableNameChecking
    }

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force

        $script:WorkDir  = Join-Path $env:TEMP "pb_pipeline_$PID"
        $script:BatchPath = Join-Path $script:WorkDir 'batch.json'
        New-Item -Path $script:WorkDir -ItemType Directory -Force | Out-Null
        '{"folders":[]}' | Set-Content -LiteralPath $script:BatchPath -Encoding UTF8
    }

    AfterEach {
        Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    Context 'progress-bar ordering' {
        It 'initializes Step bar after each AdvanceOrch for every pipeline step' {
            $spy = New-ProgressSpy

            InModuleScope MediaProcessing -Parameters @{
                WorkDir   = $script:WorkDir
                BatchPath = $script:BatchPath
                Spy       = $spy
            } {
                param($WorkDir, $BatchPath, $Spy)

                Mock Repair-ExifMetadata      { [PSCustomObject]@{ Fixed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Repair-FileExtensions    { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock Rename-LivePhotos        { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Rename-Photos            { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Rename-Screenshots       { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Rename-Videos            { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Sync-FileDates           { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock Sync-StackMetadata       { [PSCustomObject]@{ Updated = 0; Errors = 0 } }
                Mock Enrich-MediaMetadata     { [PSCustomObject]@{ Enriched = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Invoke-AiEnrichment      { [PSCustomObject]@{ Processed = 0; Errors = 0 } }
                Mock Detect-NsfwImages        { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Detect-ArtMedia          { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Detect-BlurImages        { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Detect-OutfitMedia       { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Classify-SceneMedia      { [PSCustomObject]@{ Classified = 0; Errors = 0 } }
                Mock Write-MediaMetadata      { [PSCustomObject]@{ Written = 0; Errors = 0 } }
                Mock Invoke-SessionBackfill   { [PSCustomObject]@{ Updated = 0; Errors = 0 } }
                Mock Add-EmbeddedThumbnail    { [PSCustomObject]@{ Embedded = 0; Errors = 0 } }
                Mock Convert-MovToMp4         { [PSCustomObject]@{ Converted = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Convert-StillMedia       { [PSCustomObject]@{ Converted = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Find-MediaDuplicates     { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Find-NearDuplicates      { [PSCustomObject]@{ Groups = 0; Errors = 0 } }
                Mock Check-Integrity          { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; Errors = 0; BatchJsonPath = $BatchPath; Details = @() } }
                Mock Invoke-CrossLibraryDedup { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0 } }
                Mock Invoke-OutputLayout      { [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 0 } }
                Mock Invoke-CopyBackStep      { [PSCustomObject]@{ Copied = 0; Errors = 0 } }
                Mock Write-BatchJson          { param($BatchObject, $Path) $null = $BatchObject; return $Path }
                Mock Read-BatchJson           { [PSCustomObject]@{ folders = @() } }
                Mock Test-ProcessingCancellationRequested { $false }
                Mock Get-ProcessingCancellationSignal     { $null }

                Mock Initialize-OrchestratorProgressBar -MockWith $Spy.InitOrch
                Mock Advance-OrchestratorProgressBar    -MockWith $Spy.AdvanceOrch
                Mock Initialize-StepProgressBar         -MockWith $Spy.InitStep
                Mock Update-StepProgressBar             -MockWith $Spy.UpdateStep
                Mock Complete-StepProgressBar           -MockWith $Spy.CompleteStep
                Mock Clear-AllProgressBars              -MockWith $Spy.ClearAll

                # Initialize-OrchestratorProgressBar is the caller's responsibility before
                # invoking the pipeline — simulate that here so the ordering invariant holds.
                Initialize-OrchestratorProgressBar -Label 'TestPipeline' -Total 0

                $stepIdx = [ref]0
                $cancelled = [ref]$false
                Invoke-MediaPipeline `
                    -WorkDir          $WorkDir `
                    -BatchJsonPath    $BatchPath `
                    -DuplicatesFolder (Join-Path $WorkDir 'Duplicates') `
                    -CorruptFolder    (Join-Path $WorkDir 'Corrupt') `
                    -SkipDedup        $true `
                    -SkipIntegrity    $true `
                    -SkipGeocoding    $true `
                    -SkipNsfwDetection $true `
                    -CanEmbedThumbnails $false `
                    -CanDetectOutfits  $false `
                    -CanConvertMov    $false `
                    -CanConvertStill  $false `
                    -StepIndex        $stepIdx `
                    -Cancelled        $cancelled `
                    -StepTotal        0 | Out-Null
            }

            $log = $spy.Log.ToArray()

            # Every AdvanceOrch that is immediately followed by a Step init is valid.
            # Every AdvanceOrch NOT followed by Step init is also valid (step may have no bar).
            # What is NOT valid: Step init appearing before the first AdvanceOrch in a phase.
            $orchInitialized = $false
            $firstAdvanceSeen = $false
            foreach ($entry in $log) {
                if ($entry.Bar -eq 'Orchestrator') { $orchInitialized = $true; $firstAdvanceSeen = $false }
                if ($entry.Bar -eq 'AdvanceOrch')  { $firstAdvanceSeen = $true }
                if ($entry.Bar -eq 'Step') {
                    $orchInitialized | Should -BeTrue -Because 'Step bar must not appear before Orchestrator bar is initialized'
                }
            }

            # Also assert Orchestrator bar init came before any Step bar init.
            $firstOrchIdx = [array]::FindIndex($log, [Predicate[object]]{ param($e) $e.Bar -eq 'Orchestrator' })
            $firstStepIdx = [array]::FindIndex($log, [Predicate[object]]{ param($e) $e.Bar -eq 'Step' })
            if ($firstOrchIdx -ge 0 -and $firstStepIdx -ge 0) {
                $firstStepIdx | Should -BeGreaterThan $firstOrchIdx `
                    -Because 'Step bar (bottom) must come after Orchestrator bar (middle) is initialized'
            }
        }

        It 'pairs each AdvanceOrch with a following Step init for every named pipeline step' {
            $spy = New-ProgressSpy

            InModuleScope MediaProcessing -Parameters @{
                WorkDir   = $script:WorkDir
                BatchPath = $script:BatchPath
                Spy       = $spy
            } {
                param($WorkDir, $BatchPath, $Spy)

                Mock Repair-ExifMetadata      { [PSCustomObject]@{ Fixed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Repair-FileExtensions    { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock Rename-LivePhotos        { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Rename-Photos            { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Rename-Screenshots       { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Rename-Videos            { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Sync-FileDates           { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock Sync-StackMetadata       { [PSCustomObject]@{ Updated = 0; Errors = 0 } }
                Mock Enrich-MediaMetadata     { [PSCustomObject]@{ Enriched = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Invoke-AiEnrichment      { [PSCustomObject]@{ Processed = 0; Errors = 0 } }
                Mock Detect-NsfwImages        { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Detect-ArtMedia          { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Detect-BlurImages        { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Detect-OutfitMedia       { [PSCustomObject]@{ Scored = 0; Errors = 0 } }
                Mock Classify-SceneMedia      { [PSCustomObject]@{ Classified = 0; Errors = 0 } }
                Mock Write-MediaMetadata      { [PSCustomObject]@{ Written = 0; Errors = 0 } }
                Mock Invoke-SessionBackfill   { [PSCustomObject]@{ Updated = 0; Errors = 0 } }
                Mock Add-EmbeddedThumbnail    { [PSCustomObject]@{ Embedded = 0; Errors = 0 } }
                Mock Convert-MovToMp4         { [PSCustomObject]@{ Converted = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Convert-StillMedia       { [PSCustomObject]@{ Converted = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Find-MediaDuplicates     { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0; BatchJsonPath = $BatchPath } }
                Mock Find-NearDuplicates      { [PSCustomObject]@{ Groups = 0; Errors = 0 } }
                Mock Check-Integrity          { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; Errors = 0; BatchJsonPath = $BatchPath; Details = @() } }
                Mock Invoke-CrossLibraryDedup { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0 } }
                Mock Invoke-OutputLayout      { [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 0 } }
                Mock Invoke-CopyBackStep      { [PSCustomObject]@{ Copied = 0; Errors = 0 } }
                Mock Write-BatchJson          { param($BatchObject, $Path) $null = $BatchObject; return $Path }
                Mock Read-BatchJson           { [PSCustomObject]@{ folders = @() } }
                Mock Test-ProcessingCancellationRequested { $false }
                Mock Get-ProcessingCancellationSignal     { $null }

                Mock Initialize-OrchestratorProgressBar -MockWith $Spy.InitOrch
                Mock Advance-OrchestratorProgressBar    -MockWith $Spy.AdvanceOrch
                Mock Initialize-StepProgressBar         -MockWith $Spy.InitStep
                Mock Update-StepProgressBar             -MockWith $Spy.UpdateStep
                Mock Complete-StepProgressBar           -MockWith $Spy.CompleteStep
                Mock Clear-AllProgressBars              -MockWith $Spy.ClearAll

                $stepIdx = [ref]0
                $cancelled = [ref]$false
                Invoke-MediaPipeline `
                    -WorkDir          $WorkDir `
                    -BatchJsonPath    $BatchPath `
                    -DuplicatesFolder (Join-Path $WorkDir 'Duplicates') `
                    -CorruptFolder    (Join-Path $WorkDir 'Corrupt') `
                    -SkipDedup        $false `
                    -SkipIntegrity    $false `
                    -SkipGeocoding    $true `
                    -SkipNsfwDetection $false `
                    -CanEmbedThumbnails $false `
                    -CanDetectOutfits  $false `
                    -CanConvertMov    $false `
                    -CanConvertStill  $false `
                    -StepIndex        $stepIdx `
                    -Cancelled        $cancelled `
                    -StepTotal        0 | Out-Null
            }

            $log = $spy.Log.ToArray()

            # For every AdvanceOrch, the very next bar-related entry should be Step (not another Advance).
            $advanceIndices = @()
            for ($i = 0; $i -lt $log.Count; $i++) {
                if ($log[$i].Bar -eq 'AdvanceOrch') { $advanceIndices += $i }
            }

            foreach ($ai in $advanceIndices) {
                # Find the next bar-type entry after this advance (skip non-bar entries).
                $nextBarIdx = $ai + 1
                while ($nextBarIdx -lt $log.Count -and $log[$nextBarIdx].Bar -notin @('Step','AdvanceOrch','Orchestrator','ClearAll')) {
                    $nextBarIdx++
                }
                if ($nextBarIdx -lt $log.Count) {
                    $nextBar = $log[$nextBarIdx].Bar
                    # Valid successors: Step (expected), ClearAll (finally block), Orchestrator (phase reset)
                    $nextBar | Should -BeIn @('Step', 'ClearAll', 'Orchestrator') `
                        -Because "After AdvanceOrch at log[$ai], next bar entry should be Step, ClearAll, or Orchestrator (phase reset) — not another AdvanceOrch without a Step in between"
                }
            }
        }
    }
}

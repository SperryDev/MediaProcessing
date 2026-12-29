<#
.SYNOPSIS
    Shared DestDir initialisation and cross-pipeline settings management.
.DESCRIPTION
    Provides two public-to-module (but not exported) entry points:

      Initialize-DestDir  -DestDir <string> -Pipeline <string>
          Call at the TOP of every orchestrator that uses a DestDir.
          Creates the pipeline subdir, loads/creates dest/batches/Global-Batch.json,
          seeds the GPS geocoding caches from the global store, and makes the global
          logging config available as a fallback for Resolve-LoggingConfigFromBatch.
          Returns: PSCustomObject { EffectivePath; SettingsPath; Settings }

      Complete-DestDir  -DestDir <string> -Pipeline <string> -Stats <hashtable>
          Call in the FINALLY block of every orchestrator that used Initialize-DestDir.
          Exports current GPS cache state back to global settings, writes run stats,
          and persists the settings file.  No-op when DestDir is empty.

    All other functions in this file are private (script: scope or used only internally).
#>

# ---------------------------------------------------------------------------
# Module-level state
# ---------------------------------------------------------------------------
$script:GlobalSettingsFileName = 'Global-Batch.json'
$script:GlobalSettingsLockFileName = 'Global-Batch.json.lock'

# Maps canonical pipeline names to their DestDir subdir names.
# Add new pipelines here as they are created.
$script:PipelineSubdirMap = [ordered]@{
    'Repair-MediaFiles'       = 'library'
    'Repair-SnapchatMedia'    = 'snapchat'
    'Repair-InstagramMedia'   = 'instagram'
    'Repair-TikTokMedia'      = 'tiktok'
}

# Legacy pipeline aliases are no longer exported in the primary subdir map,
# but are still accepted for compatibility in internal path and path resolution.
$script:PipelineAliasMap = [ordered]@{
    'Clean-Media'             = 'Repair-MediaFiles'
    'Repair-GalleryMedia'     = 'Repair-MediaFiles'
    'Repair-SnapchatMetadata' = 'Repair-SnapchatMedia'
}

# Holds the logging section from global settings so Resolve-LoggingConfigFromBatch
# can use it as a fallback without requiring a parameter change on callers.
$script:MediaProcessingGlobalLoggingFallback = $null
$script:MediaProcessingGlobalSettings = $null

function script:Get-LocalTimestamp {
    $now = [DateTime]::Now
    $tz = [System.TimeZoneInfo]::Local
    $abbr = if ($tz.IsDaylightSavingTime($now)) {
        ($tz.DaylightName -split '\s+' | ForEach-Object { $_[0] }) -join ''
    }
    else {
        ($tz.StandardName -split '\s+' | ForEach-Object { $_[0] }) -join ''
    }
    return $now.ToString('yyyy-MM-ddTHH:mm:ss') + $abbr
}

# ---------------------------------------------------------------------------
# script:Get-PipelineDestRoots
#   Returns shared destination roots for a pipeline under a given DestDir.
# ---------------------------------------------------------------------------
function script:Get-PipelineDestRoots {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $false)][string]$Username = ''
    )
    $root = (Resolve-Path -LiteralPath $DestDir).Path
    $subdir = script:Get-PipelineSubdir -Pipeline $Pipeline
    # When a username is provided, nest all paths one level deeper: <subdir>/<username>.
    $leaf = if (-not [string]::IsNullOrWhiteSpace($Username)) { Join-Path $subdir $Username } else { $subdir }
    $mediaRoot = Join-Path $root $subdir          # legacy/unused direct path — do not use as staging
    $flatMediaRoot = Join-Path (Join-Path $root 'media') $leaf
    $sourceRoot = Join-Path (Join-Path $root 'source') $leaf   # staging path during processing
    $batchesRoot = Join-Path $root 'batches'
    $batchDir = Join-Path $batchesRoot $subdir      # dest/batches/<subdir>/
    $logsRoot = Join-Path $root 'logs'

    foreach ($path in @($batchesRoot, $logsRoot)) {
        if (-not (Test-Path -LiteralPath $path)) {
            New-Item -Path $path -ItemType Directory -Force | Out-Null
        }
    }

    return [PSCustomObject]@{
        Subdir        = $subdir
        MediaRoot     = $mediaRoot
        FlatMediaRoot = $flatMediaRoot
        SourceRoot    = $sourceRoot
        BatchesRoot   = $batchesRoot
        BatchDir      = $batchDir             # per-pipeline step batch directory
        LogsRoot      = $logsRoot
    }
}

# ---------------------------------------------------------------------------
# script:Get-GlobalSettingsPath
#   Returns the path to the combined global settings/batch file under dest/batches.
# ---------------------------------------------------------------------------
function script:Get-GlobalSettingsPath {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir
    )

    if ([string]::IsNullOrWhiteSpace($DestDir) -or -not (Test-Path -LiteralPath $DestDir)) { return '' }
    $root = Resolve-Path -LiteralPath $DestDir
    $batchesRoot = Join-Path $root.Path 'batches'
    if (-not (Test-Path -LiteralPath $batchesRoot)) {
        New-Item -Path $batchesRoot -ItemType Directory -Force | Out-Null
    }
    return Join-Path $batchesRoot $script:GlobalSettingsFileName
}

# ---------------------------------------------------------------------------
# script:Get-PipelineLogFilePath
#   Returns a timestamped log file path under <DestDir>/logs.
# ---------------------------------------------------------------------------
function script:Get-PipelineLogFilePath {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline
    )
    $roots = script:Get-PipelineDestRoots -DestDir $DestDir -Pipeline $Pipeline
    if (-not (Test-Path -LiteralPath $roots.LogsRoot)) {
        New-Item -Path $roots.LogsRoot -ItemType Directory -Force | Out-Null
    }
    $pipelineName = ($Pipeline -replace '[^A-Za-z0-9_-]', '-')
    $timestamp = (Get-Date -Format 'yyyy-MM-dd_HH-mm')
    return Join-Path $roots.LogsRoot "$pipelineName-$timestamp.txt"
}

# ---------------------------------------------------------------------------
# script:Get-PipelineBatchDir
#   Returns the per-pipeline step-batch directory: <DestDir>/batches/<subdir>/
#   Creates the directory if it does not yet exist.
# ---------------------------------------------------------------------------
function script:Get-PipelineBatchDir {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline
    )
    $roots = script:Get-PipelineDestRoots -DestDir $DestDir -Pipeline $Pipeline
    if (-not (Test-Path -LiteralPath $roots.BatchDir)) {
        New-Item -Path $roots.BatchDir -ItemType Directory -Force | Out-Null
    }
    return $roots.BatchDir
}

# ---------------------------------------------------------------------------
# script:Get-PipelineBatchFilePath
#   Returns the canonical pipeline batch file path for the most recent run when
#   using DestDir.  New pipeline runs are written to numbered files:
#   <DestDir>/batches/<subdir>/<Pipeline>-<index>.json.
# ---------------------------------------------------------------------------
function script:Get-PipelineBatchFilePath {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline
    )
    $batchDir = script:Get-PipelineBatchDir -DestDir $DestDir -Pipeline $Pipeline

    $pattern = '^' + [regex]::Escape($Pipeline) + '-([0-9]+)\.json$'
    $maxIndex = 0
    foreach ($file in Get-ChildItem -LiteralPath $batchDir -Filter "$Pipeline-*.json" -File -ErrorAction SilentlyContinue) {
        $match = [regex]::Match($file.Name, $pattern)
        if ($match.Success) {
            $index = [int]$match.Groups[1].Value
            if ($index -gt $maxIndex) { $maxIndex = $index }
        }
    }

    if ($maxIndex -gt 0) {
        return Join-Path $batchDir "$Pipeline-$maxIndex.json"
    }

    $legacyPath = Join-Path $batchDir "$($Pipeline)-Batch.json"
    if (Test-Path -LiteralPath $legacyPath) {
        return $legacyPath
    }

    return Join-Path $batchDir "$Pipeline-1.json"
}

# ---------------------------------------------------------------------------
# script:Get-NextPipelineBatchFilePath
#   Allocates the next available numbered pipeline batch path under DestDir.
# ---------------------------------------------------------------------------
function script:Get-NextPipelineBatchFilePath {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline
    )
    $batchDir = script:Get-PipelineBatchDir -DestDir $DestDir -Pipeline $Pipeline

    $pattern = '^' + [regex]::Escape($Pipeline) + '-([0-9]+)\.json$'
    $maxIndex = 0
    foreach ($file in Get-ChildItem -LiteralPath $batchDir -Filter "$Pipeline-*.json" -File -ErrorAction SilentlyContinue) {
        $match = [regex]::Match($file.Name, $pattern)
        if ($match.Success) {
            $index = [int]$match.Groups[1].Value
            if ($index -gt $maxIndex) { $maxIndex = $index }
        }
    }

    $nextIndex = $maxIndex + 1
    $nextPath = Join-Path $batchDir "$Pipeline-$nextIndex.json"
    while (Test-Path -LiteralPath $nextPath) {
        $nextIndex++
        $nextPath = Join-Path $batchDir "$Pipeline-$nextIndex.json"
    }

    return $nextPath
}

# ---------------------------------------------------------------------------
# script:Get-PipelineSourceRoot
#   Returns the shared source-file root under <DestDir>/source/<pipeline>.
# ---------------------------------------------------------------------------
function script:Get-PipelineSourceRoot {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline
    )
    $roots = script:Get-PipelineDestRoots -DestDir $DestDir -Pipeline $Pipeline
    if (-not (Test-Path -LiteralPath $roots.SourceRoot)) {
        New-Item -Path $roots.SourceRoot -ItemType Directory -Force | Out-Null
    }
    return $roots.SourceRoot
}

# ---------------------------------------------------------------------------
# script:Get-PipelineSubdir
#   Returns the DestDir subdir name for a given pipeline name.
#   Falls back to a lowercased, alphanumeric+hyphen slug.
# ---------------------------------------------------------------------------
function script:Get-PipelineSubdir {
    param([string]$Pipeline)

    if ($script:PipelineAliasMap.Contains($Pipeline)) {
        $Pipeline = $script:PipelineAliasMap[$Pipeline]
    }

    if ($script:PipelineSubdirMap.Contains($Pipeline)) {
        return $script:PipelineSubdirMap[$Pipeline]
    }
    # Slug fallback: lowercase, replace non-alphanumeric (except hyphens) with nothing
    return ($Pipeline.ToLowerInvariant() -replace '[^a-z0-9-]', '')
}

# ---------------------------------------------------------------------------
# Get-OrchestratorEffectivePath  (module-scoped — available to all orchestrators)
#   Returns the canonical output path for a pipeline under a given DestDir root.
#   This is the single authoritative source for computing <DestDir>/<subdir>.
#
#   All orchestrators MUST use this function (or $destCtx.EffectivePath from
#   Initialize-DestDir, which calls this internally) to resolve their output path.
#   Never inline Join-Path $DestDir '<hardcoded-subdir>' — add the pipeline to
#   $script:PipelineSubdirMap and call this helper instead.
#
#   When an orchestrator calls a child orchestrator, pass the ROOT $DestDir (not
#   its own $effectiveWriteBackRoot) so the child computes its own correct subdir.
# ---------------------------------------------------------------------------
function Get-OrchestratorEffectivePath {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $false)][string]$Username = ''
    )
    $roots = script:Get-PipelineDestRoots -DestDir $DestDir -Pipeline $Pipeline -Username $Username
    return $roots.SourceRoot
}

# ---------------------------------------------------------------------------
# script:New-GlobalSettingsSkeleton
#   Returns a fresh PSCustomObject with all required top-level keys.
# ---------------------------------------------------------------------------
function script:New-GlobalSettingsSkeleton {
    $now = script:Get-LocalTimestamp
    return [PSCustomObject]@{
        schemaVersion  = '2.0'
        generatedAt    = $now
        lastModifiedAt = $now
        paths          = [PSCustomObject]@{
            basePath        = ''
            errorReportPath = 'error_reports'
            logPath         = 'logs'
            mediaPath       = 'media'
        }
        logging        = [PSCustomObject]@{
            consoleLevel     = 'Info'
            fileLevel        = 'Debug'
            fileEnabled      = $true
            logFileEnabled   = $true
            errorEnabled     = $true
            errorJsonEnabled = $true
            logPath          = $null
            filePath         = $null
            errorPath        = $null
            errorJsonPath    = $null
        }
        steps          = [PSCustomObject]@{
            geocoding      = 'enabled'
            dedup          = 'enabled'
            integrity      = 'enabled'
            reencode       = [PSCustomObject]@{
                jpegReencode = 'enabled'
                webPReencode = 'enabled'
                pngReencode  = 'enabled'
            }
            thumbnails     = 'enabled'
            createSidecars = 'PhotoPrism'
            detections     = [PSCustomObject]@{
                nsfwDetection        = 'enabled'
                artClassification    = 'enabled'
                sceneClassifier      = 'disabled'
                outfitClassification = 'disabled'
                faceDetection        = 'disabled'
                ocr                  = 'enabled'
            }
            deleteOriginal = 'disabled'
        }
        software       = [PSCustomObject]@{
            ffmpegSettings  = [PSCustomObject]@{
                videoEncoder     = ''
                videoEncoderArgs = @()
                hwaccelDecode    = ''
                ffmpegAvailable  = $false
            }
            imageProcessing = [PSCustomObject]@{
                imageMagick        = $false
                rawTherapee        = $false
                rawTherapeeThreads = 0
            }
        }
        ai             = [PSCustomObject]@{
            defaultProvider = 'auto'
            onnxRuntime     = [PSCustomObject]@{
                executionProvider      = 'cpu'
                intraOpNumThreads      = 0
                interOpNumThreads      = 0
                executionMode          = 'Sequential'
                graphOptimizationLevel = 'All'
                enableMemoryPattern    = $true
                enableCpuMemArena      = $true
                logSeverityLevel       = 2
                deviceId               = 0
            }
            models          = [PSCustomObject]@{
                nsfwDetector         = [PSCustomObject]@{
                    enabled             = $true
                    modelPath           = $null
                    provider            = 'auto'
                    confidenceThreshold = 0.5
                    sceneTypeThresholds = [PSCustomObject]@{
                        explicit    = 0.5
                        topless     = 0.5
                        nude_beach  = 0.5
                        suggestive  = 0.65
                    }
                    exposedBreastMale = 'ignore'
                    coveredGenitalia  = 'ignore'
                    labelThresholds   = [PSCustomObject]@{}
                }
                artClassification    = [PSCustomObject]@{ enabled = $true;  modelPath = $null; provider = 'auto'; confidenceThreshold = 0.6;  borderlineThreshold = 0.45 }
                sceneClassifier      = [PSCustomObject]@{ enabled = $false; modelPath = $null; provider = 'auto'; confidenceThreshold = 0.5 }
                outfitClassification = [PSCustomObject]@{ enabled = $false; modelPath = $null; provider = 'auto'; confidenceThreshold = 0.45 }
                faceDetection        = [PSCustomObject]@{ enabled = $false; modelPath = $null; provider = 'auto'; confidenceThreshold = 0.5 }
                scanDetection        = [PSCustomObject]@{ enabled = $false; modelPath = $null; provider = 'auto'; confidenceThreshold = 'medium' }
            }
        }
        processing     = [PSCustomObject]@{
            buildSidecar   = $true
            outputLayout   = 'PhotoPrism'
            homeTimezone   = ''
            deleteOriginal = $false
        }
        gpu            = $null
        pipelines      = [System.Collections.ArrayList]::new()
        folders        = [System.Collections.ArrayList]::new()
        gpsCache       = [PSCustomObject]@{
            locationCache = [System.Collections.ArrayList]::new()
            cityRegistry  = [System.Collections.ArrayList]::new()
        }
    }
}

function script:Get-DefaultNsfwDetectorSettings {
    return [PSCustomObject]@{
        enabled = $true
        modelPath = $null
        provider = 'auto'
        confidenceThreshold = 0.5
        sceneTypeThresholds = [PSCustomObject]@{
            explicit = 0.5
            topless = 0.5
            nude_beach = 0.5
            suggestive = 0.5
        }
        exposedBreastMale = 'ignore'
        coveredGenitalia = 'ignore'
        labelThresholds = [PSCustomObject]@{}
    }
}

function script:Get-DefaultArtClassificationSettings {
    return [PSCustomObject]@{
        enabled = $true
        modelPath = $null
        provider = 'auto'
        confidenceThreshold = 0.6
        borderlineThreshold = 0.45
    }
}

function script:Get-DefaultOutfitClassificationSettings {
    return [PSCustomObject]@{
        enabled             = $false
        modelPath           = $null
        provider            = 'auto'
        confidenceThreshold = 0.45
    }
}

function script:Get-DefaultSceneClassificationSettings {
    return [PSCustomObject]@{
        enabled             = $false
        modelPath           = $null
        provider            = 'auto'
        confidenceThreshold = 0.5
    }
}

function script:Ensure-ProcessingModelSettingsDefaults {
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$Processing
    )

    if (-not ($Processing.PSObject.Properties.Name -contains 'nsfwDetector') -or $null -eq $Processing.nsfwDetector) {
        $Processing | Add-Member -NotePropertyName 'nsfwDetector' -NotePropertyValue (script:Get-DefaultNsfwDetectorSettings) -Force
    }
    else {
        if (-not ($Processing.nsfwDetector.PSObject.Properties.Name -contains 'sceneTypeThresholds')) {
            $Processing.nsfwDetector | Add-Member -NotePropertyName 'sceneTypeThresholds' -NotePropertyValue ([PSCustomObject]@{
                explicit = 0.5
                topless = 0.5
                nude_beach = 0.5
                suggestive = 0.5
            }) -Force
        }
        if (-not ($Processing.nsfwDetector.PSObject.Properties.Name -contains 'enabled')) {
            $Processing.nsfwDetector | Add-Member -NotePropertyName 'enabled' -NotePropertyValue $true -Force
        }
    }

    if (-not ($Processing.PSObject.Properties.Name -contains 'faceDetection') -or $null -eq $Processing.faceDetection) {
        $Processing | Add-Member -NotePropertyName 'faceDetection' -NotePropertyValue ([PSCustomObject]@{
            modelPath = $null
        }) -Force
    }

    if (-not ($Processing.PSObject.Properties.Name -contains 'artClassification') -or $null -eq $Processing.artClassification) {
        $Processing | Add-Member -NotePropertyName 'artClassification' -NotePropertyValue (script:Get-DefaultArtClassificationSettings) -Force
    }
    elseif (-not ($Processing.artClassification.PSObject.Properties.Name -contains 'borderlineThreshold')) {
        $Processing.artClassification | Add-Member -NotePropertyName 'borderlineThreshold' -NotePropertyValue 0.45 -Force
    }

    if (-not ($Processing.PSObject.Properties.Name -contains 'outfitClassification') -or $null -eq $Processing.outfitClassification) {
        $Processing | Add-Member -NotePropertyName 'outfitClassification' -NotePropertyValue (script:Get-DefaultOutfitClassificationSettings) -Force
    }

    if (-not ($Processing.PSObject.Properties.Name -contains 'sceneClassifier') -or $null -eq $Processing.sceneClassifier) {
        $Processing | Add-Member -NotePropertyName 'sceneClassifier' -NotePropertyValue (script:Get-DefaultSceneClassificationSettings) -Force
    }
}

# ---------------------------------------------------------------------------
# script:Ensure-GlobalSettingsDefaults
#   Applies additional run-time defaults when the settings file is created or
#   refreshed for a DestDir-based orchestrator.
function script:Ensure-GlobalSettingsDefaults {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][PSCustomObject]$Settings,
        [Parameter(Mandatory = $true)][string]$Pipeline
    )
    [void]$Pipeline

    if ([string]::IsNullOrWhiteSpace($DestDir) -or $null -eq $Settings) { return }

    $skel = script:New-GlobalSettingsSkeleton

    # ── paths ──────────────────────────────────────────────────────────────────
    if (-not ($Settings.PSObject.Properties.Name -contains 'paths') -or $null -eq $Settings.paths) {
        $Settings | Add-Member -NotePropertyName 'paths' -NotePropertyValue ([PSCustomObject]@{
            basePath        = ($DestDir -replace '\\','/')
            errorReportPath = 'error_reports'
            logPath         = 'logs'
            mediaPath       = 'media'
        }) -Force
    }
    else {
        if (-not ($Settings.paths.PSObject.Properties.Name -contains 'basePath') -or [string]::IsNullOrWhiteSpace([string]$Settings.paths.basePath)) {
            $Settings.paths | Add-Member -NotePropertyName 'basePath' -NotePropertyValue ($DestDir -replace '\\','/') -Force
        }
        if (-not ($Settings.paths.PSObject.Properties.Name -contains 'errorReportPath') -or [string]::IsNullOrWhiteSpace([string]$Settings.paths.errorReportPath)) {
            $Settings.paths | Add-Member -NotePropertyName 'errorReportPath' -NotePropertyValue 'error_reports' -Force
        }
        if (-not ($Settings.paths.PSObject.Properties.Name -contains 'logPath') -or [string]::IsNullOrWhiteSpace([string]$Settings.paths.logPath)) {
            $Settings.paths | Add-Member -NotePropertyName 'logPath' -NotePropertyValue 'logs' -Force
        }
        if (-not ($Settings.paths.PSObject.Properties.Name -contains 'mediaPath') -or [string]::IsNullOrWhiteSpace([string]$Settings.paths.mediaPath)) {
            $Settings.paths | Add-Member -NotePropertyName 'mediaPath' -NotePropertyValue 'media' -Force
        }
    }

    # ── logging ────────────────────────────────────────────────────────────────
    if (-not ($Settings.PSObject.Properties.Name -contains 'logging') -or $null -eq $Settings.logging) {
        $Settings | Add-Member -NotePropertyName 'logging' -NotePropertyValue $skel.logging -Force
    }
    else {
        if (-not ($Settings.logging.PSObject.Properties.Name -contains 'consoleLevel')) {
            $Settings.logging | Add-Member -NotePropertyName 'consoleLevel' -NotePropertyValue 'Info' -Force
        }
        if (-not ($Settings.logging.PSObject.Properties.Name -contains 'fileLevel')) {
            $Settings.logging | Add-Member -NotePropertyName 'fileLevel' -NotePropertyValue 'Debug' -Force
        }
        foreach ($__k in @('fileEnabled','logFileEnabled','errorEnabled','errorJsonEnabled')) {
            if (-not ($Settings.logging.PSObject.Properties.Name -contains $__k)) {
                $Settings.logging | Add-Member -NotePropertyName $__k -NotePropertyValue $true -Force
            }
        }
        foreach ($__k in @('logPath','filePath','errorPath','errorJsonPath')) {
            if (-not ($Settings.logging.PSObject.Properties.Name -contains $__k)) {
                $Settings.logging | Add-Member -NotePropertyName $__k -NotePropertyValue $null -Force
            }
        }
    }

    # ── pipelines / gpu / gpsCache ─────────────────────────────────────────────
    if (-not ($Settings.PSObject.Properties.Name -contains 'pipelines') -or $null -eq $Settings.pipelines) {
        $Settings | Add-Member -NotePropertyName 'pipelines' -NotePropertyValue ([System.Collections.ArrayList]::new()) -Force
    }
    if (-not ($Settings.PSObject.Properties.Name -contains 'gpu')) {
        $Settings | Add-Member -NotePropertyName 'gpu' -NotePropertyValue $null -Force
    }
    if (-not ($Settings.PSObject.Properties.Name -contains 'gpsCache') -or $null -eq $Settings.gpsCache) {
        $Settings | Add-Member -NotePropertyName 'gpsCache' -NotePropertyValue ([PSCustomObject]@{
            locationCache = [System.Collections.ArrayList]::new()
            cityRegistry  = [System.Collections.ArrayList]::new()
        }) -Force
    }

    # ── migrate steps: old processing.skip* → steps.* ─────────────────────────
    if (-not ($Settings.PSObject.Properties.Name -contains 'steps') -or $null -eq $Settings.steps) {
        $steps = $skel.steps
        if ($Settings.PSObject.Properties.Name -contains 'processing' -and $null -ne $Settings.processing) {
            $p = $Settings.processing
            $stepMap = @{ skipGeocoding='geocoding'; skipDedup='dedup'; skipIntegrity='integrity'; skipThumbnails='thumbnails' }
            foreach ($kv in $stepMap.GetEnumerator()) {
                if ($p.PSObject.Properties.Name -contains $kv.Key) {
                    $val = [bool]$p.($kv.Key) ? 'disabled' : 'enabled'
                    $steps | Add-Member -NotePropertyName $kv.Value -NotePropertyValue $val -Force
                }
            }
            $reencMap = @{ skipJpegReencode='jpegReencode'; skipWebPReencode='webPReencode'; skipPngReencode='pngReencode' }
            foreach ($kv in $reencMap.GetEnumerator()) {
                if ($p.PSObject.Properties.Name -contains $kv.Key) {
                    $val = [bool]$p.($kv.Key) ? 'disabled' : 'enabled'
                    $steps.reencode | Add-Member -NotePropertyName $kv.Value -NotePropertyValue $val -Force
                }
            }
            if ($p.PSObject.Properties.Name -contains 'deleteOriginal') {
                $val = [bool]$p.deleteOriginal ? 'enabled' : 'disabled'
                $steps | Add-Member -NotePropertyName 'deleteOriginal' -NotePropertyValue $val -Force
            }
        }
        $Settings | Add-Member -NotePropertyName 'steps' -NotePropertyValue $steps -Force
    }

    # ── ensure ai block + migrate old processing model configs → ai.models.* ───
    if (-not ($Settings.PSObject.Properties.Name -contains 'ai') -or $null -eq $Settings.ai) {
        $Settings | Add-Member -NotePropertyName 'ai' -NotePropertyValue ([PSCustomObject]@{
            defaultProvider = 'auto'
            onnxRuntime     = $skel.ai.onnxRuntime
            models          = [PSCustomObject]@{}
        }) -Force
    }
    else {
        if (-not ($Settings.ai.PSObject.Properties.Name -contains 'onnxRuntime') -or $null -eq $Settings.ai.onnxRuntime) {
            $Settings.ai | Add-Member -NotePropertyName 'onnxRuntime' -NotePropertyValue $skel.ai.onnxRuntime -Force
        }
        if (-not ($Settings.ai.PSObject.Properties.Name -contains 'defaultProvider')) {
            $Settings.ai | Add-Member -NotePropertyName 'defaultProvider' -NotePropertyValue 'auto' -Force
        }
        if (-not ($Settings.ai.PSObject.Properties.Name -contains 'models') -or $null -eq $Settings.ai.models) {
            $Settings.ai | Add-Member -NotePropertyName 'models' -NotePropertyValue ([PSCustomObject]@{}) -Force
        }
    }
    # Populate ai.models entries: processing.* takes priority over skeleton defaults
    $modelMap = @{ nsfwDetector='nsfwDetector'; artClassification='artClassification'; sceneClassifier='sceneClassifier'; outfitClassification='outfitClassification'; faceDetection='faceDetection'; scanDetection='scanDetection' }
    foreach ($kv in $modelMap.GetEnumerator()) {
        $newKey = $kv.Value
        if (-not ($Settings.ai.models.PSObject.Properties.Name -contains $newKey) -or $null -eq $Settings.ai.models.$newKey) {
            if ($Settings.PSObject.Properties.Name -contains 'processing' -and
                $null -ne $Settings.processing -and
                $Settings.processing.PSObject.Properties.Name -contains $kv.Key -and
                $null -ne $Settings.processing.($kv.Key)) {
                $Settings.ai.models | Add-Member -NotePropertyName $newKey -NotePropertyValue $Settings.processing.($kv.Key) -Force
            } else {
                $Settings.ai.models | Add-Member -NotePropertyName $newKey -NotePropertyValue $skel.ai.models.$newKey -Force
            }
        }
    }

    # ── software block ─────────────────────────────────────────────────────────
    if (-not ($Settings.PSObject.Properties.Name -contains 'software') -or $null -eq $Settings.software) {
        $Settings | Add-Member -NotePropertyName 'software' -NotePropertyValue $skel.software -Force
    }

    # ── processing: shrink to 4 fields ────────────────────────────────────────
    if ($Settings.PSObject.Properties.Name -contains 'processing' -and $null -ne $Settings.processing) {
        $newProc = [PSCustomObject]@{
            buildSidecar   = if ($Settings.processing.PSObject.Properties.Name -contains 'buildSidecar') { [bool]$Settings.processing.buildSidecar } else { $true }
            outputLayout   = if ($Settings.processing.PSObject.Properties.Name -contains 'outputLayout' -and -not [string]::IsNullOrWhiteSpace([string]$Settings.processing.outputLayout)) { [string]$Settings.processing.outputLayout } else { 'PhotoPrism' }
            homeTimezone   = if ($Settings.processing.PSObject.Properties.Name -contains 'homeTimezone') { [string]$Settings.processing.homeTimezone } else { '' }
            deleteOriginal = if ($Settings.processing.PSObject.Properties.Name -contains 'deleteOriginal') { [bool]$Settings.processing.deleteOriginal } else { $false }
        }
        $Settings | Add-Member -NotePropertyName 'processing' -NotePropertyValue $newProc -Force
    }
    else {
        $Settings | Add-Member -NotePropertyName 'processing' -NotePropertyValue $skel.processing -Force
    }

    $errorDir = Join-Path $DestDir 'error_reports'
    if (-not (Test-Path -LiteralPath $errorDir)) {
        New-Item -Path $errorDir -ItemType Directory -Force | Out-Null
    }
}

# ---------------------------------------------------------------------------
# script:Acquire-GlobalSettingsLock
#   Advisory file lock with a timeout.  Returns a FileStream or $null.
# ---------------------------------------------------------------------------
function script:Acquire-GlobalSettingsLock {
    param([string]$SettingsPath, [int]$TimeoutMs = 2000)
    $lockPath = $SettingsPath + '.lock'
    $deadline = [datetime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([datetime]::UtcNow -lt $deadline) {
        try {
            $fs = [System.IO.File]::Open(
                $lockPath,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None)
            return $fs
        }
        catch [System.IO.IOException] {
            Start-Sleep -Milliseconds 100
        }
    }
    Write-Verbose 'GlobalSettings: lock timeout — proceeding without advisory lock'
    return $null
}

# ---------------------------------------------------------------------------
# script:Release-GlobalSettingsLock
# ---------------------------------------------------------------------------
function script:Release-GlobalSettingsLock {
    param([object]$LockStream)
    if ($null -eq $LockStream) { return }
    try {
        $LockStream.Close()
        $LockStream.Dispose()
        $lockPath = $LockStream.Name
        if (Test-Path -LiteralPath $lockPath) {
            Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        }
    }
    catch { Write-Verbose "Lock-file cleanup failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
# Read-GlobalSettings
#   Reads the settings file at $DestDir.  Creates skeleton when absent.
#   Recovers from corrupt JSON by backing up the bad file then returning a
#   fresh skeleton.  Returns PSCustomObject.
# ---------------------------------------------------------------------------
function Read-GlobalSettings {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$DestDir
    )

    if ([string]::IsNullOrWhiteSpace($DestDir)) {
        return script:New-GlobalSettingsSkeleton
    }

    $settingsPath = script:Get-GlobalSettingsPath -DestDir $DestDir
    if (-not $settingsPath -or -not (Test-Path -LiteralPath $settingsPath)) {
        return script:New-GlobalSettingsSkeleton
    }

    try {
        $raw = [System.IO.File]::ReadAllText($settingsPath, [System.Text.Encoding]::UTF8)
        $parsed = $raw | ConvertFrom-Json

        if (-not ($parsed.PSObject.Properties.Name -contains 'paths') -or $null -eq $parsed.paths) {
            $parsed | Add-Member -NotePropertyName 'paths' -NotePropertyValue ([PSCustomObject]@{
                basePath        = ($DestDir -replace '\\','/')
                errorReportPath = 'error_reports'
                logPath         = 'logs'
                mediaPath       = 'media'
            }) -Force
        }
        else {
            if (-not ($parsed.paths.PSObject.Properties.Name -contains 'basePath')) {
                $parsed.paths | Add-Member -NotePropertyName 'basePath' -NotePropertyValue ($DestDir -replace '\\','/') -Force
            }
            if (-not ($parsed.paths.PSObject.Properties.Name -contains 'errorReportPath')) {
                $parsed.paths | Add-Member -NotePropertyName 'errorReportPath' -NotePropertyValue 'error_reports' -Force
            }
            if (-not ($parsed.paths.PSObject.Properties.Name -contains 'logPath')) {
                $parsed.paths | Add-Member -NotePropertyName 'logPath' -NotePropertyValue 'logs' -Force
            }
            if (-not ($parsed.paths.PSObject.Properties.Name -contains 'mediaPath')) {
                $parsed.paths | Add-Member -NotePropertyName 'mediaPath' -NotePropertyValue 'media' -Force
            }
        }

        if (-not ($parsed.PSObject.Properties.Name -contains 'pipelines') -or $null -eq $parsed.pipelines) {
            if ($parsed.PSObject.Properties.Name -contains 'folders' -and $parsed.folders) {
                $parsed | Add-Member -NotePropertyName 'pipelines' -NotePropertyValue $parsed.folders -Force
            }
            else {
                $parsed | Add-Member -NotePropertyName 'pipelines' -NotePropertyValue @() -Force
            }
        }

        # Ensure all top-level sections exist (forward-compat: a settings file
        # written by an older version may be missing newer sections).
        if (-not ($parsed.PSObject.Properties.Name -contains 'logging') -or $null -eq $parsed.logging) {
            $parsed | Add-Member -NotePropertyName 'logging' -NotePropertyValue (script:New-GlobalSettingsSkeleton).logging -Force
        }
        else {
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'consoleLevel')) {
                $parsed.logging | Add-Member -NotePropertyName 'consoleLevel' -NotePropertyValue 'Info' -Force
            }
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'fileLevel')) {
                $parsed.logging | Add-Member -NotePropertyName 'fileLevel' -NotePropertyValue 'Debug' -Force
            }
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'fileEnabled')) {
                $parsed.logging | Add-Member -NotePropertyName 'fileEnabled' -NotePropertyValue $true -Force
            }
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'logFileEnabled')) {
                if ($parsed.logging.PSObject.Properties.Name -contains 'fileEnabled') {
                    $parsed.logging | Add-Member -NotePropertyName 'logFileEnabled' -NotePropertyValue ([bool]$parsed.logging.fileEnabled) -Force
                }
                else {
                    $parsed.logging | Add-Member -NotePropertyName 'logFileEnabled' -NotePropertyValue $true -Force
                }
            }
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'logPath')) {
                $parsed.logging | Add-Member -NotePropertyName 'logPath' -NotePropertyValue $null -Force
            }
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'errorEnabled')) {
                $parsed.logging | Add-Member -NotePropertyName 'errorEnabled' -NotePropertyValue $true -Force
            }
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'errorJsonEnabled')) {
                if ($parsed.logging.PSObject.Properties.Name -contains 'errorEnabled') {
                    $parsed.logging | Add-Member -NotePropertyName 'errorJsonEnabled' -NotePropertyValue ([bool]$parsed.logging.errorEnabled) -Force
                }
                else {
                    $parsed.logging | Add-Member -NotePropertyName 'errorJsonEnabled' -NotePropertyValue $true -Force
                }
            }
            if (-not ($parsed.logging.PSObject.Properties.Name -contains 'errorJsonPath')) {
                $parsed.logging | Add-Member -NotePropertyName 'errorJsonPath' -NotePropertyValue $null -Force
            }
        }
        if (-not ($parsed.PSObject.Properties.Name -contains 'gpsCache') -or $null -eq $parsed.gpsCache) {
            $parsed | Add-Member -NotePropertyName 'gpsCache' -NotePropertyValue (script:New-GlobalSettingsSkeleton).gpsCache -Force
        }
        else {
            # Ensure gpsCache sub-arrays exist
            if (-not ($parsed.gpsCache.PSObject.Properties.Name -contains 'locationCache') -or $null -eq $parsed.gpsCache.locationCache) {
                $parsed.gpsCache | Add-Member -NotePropertyName 'locationCache' -NotePropertyValue @() -Force
            }
            if (-not ($parsed.gpsCache.PSObject.Properties.Name -contains 'cityRegistry') -or $null -eq $parsed.gpsCache.cityRegistry) {
                $parsed.gpsCache | Add-Member -NotePropertyName 'cityRegistry' -NotePropertyValue @() -Force
            }
        }
        if (-not ($parsed.PSObject.Properties.Name -contains 'gpu')) {
            $parsed | Add-Member -NotePropertyName 'gpu' -NotePropertyValue (script:New-GlobalSettingsSkeleton).gpu -Force
        }
        if (-not ($parsed.PSObject.Properties.Name -contains 'folders') -or $null -eq $parsed.folders) {
            if ($parsed.PSObject.Properties.Name -contains 'pipelines' -and $parsed.pipelines) {
                $parsed | Add-Member -NotePropertyName 'folders' -NotePropertyValue $parsed.pipelines -Force
            }
            else {
                $parsed | Add-Member -NotePropertyName 'folders' -NotePropertyValue @() -Force
            }
        }
        if (-not ($parsed.PSObject.Properties.Name -contains 'processing') -or $null -eq $parsed.processing) {
            if ($parsed.PSObject.Properties.Name -contains 'settings' -and $null -ne $parsed.settings) {
                $parsed | Add-Member -NotePropertyName 'processing' -NotePropertyValue ([PSCustomObject]@{
                        buildSidecar = if ($parsed.settings.PSObject.Properties.Name -contains 'buildSidecar') { [bool]$parsed.settings.buildSidecar } else { $true }
                        outputLayout = if ($parsed.settings.PSObject.Properties.Name -contains 'outputLayout') { [string]$parsed.settings.outputLayout } else { '' }
                        homeTimezone = ''
                    }) -Force
            }
            else {
                $parsed | Add-Member -NotePropertyName 'processing' -NotePropertyValue ([PSCustomObject]@{ buildSidecar = $true; outputLayout = ''; homeTimezone = '' }) -Force
            }
        }
        else {
            if (-not ($parsed.processing.PSObject.Properties.Name -contains 'buildSidecar')) {
                $parsed.processing | Add-Member -NotePropertyName 'buildSidecar' -NotePropertyValue $true -Force
            }
            if (-not ($parsed.processing.PSObject.Properties.Name -contains 'outputLayout')) {
                $parsed.processing | Add-Member -NotePropertyName 'outputLayout' -NotePropertyValue '' -Force
            }
            if (-not ($parsed.processing.PSObject.Properties.Name -contains 'homeTimezone')) {
                $parsed.processing | Add-Member -NotePropertyName 'homeTimezone' -NotePropertyValue '' -Force
            }
            $__svForCompat = if ($parsed.PSObject.Properties.Name -contains 'schemaVersion') { [string]$parsed.schemaVersion } else { '1.0' }
            if ($__svForCompat -notin @('2.0', '3.0')) {
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'tempPath')) {
                    $parsed.processing | Add-Member -NotePropertyName 'tempPath' -NotePropertyValue $null -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'videoEncoderPreference')) {
                    $parsed.processing | Add-Member -NotePropertyName 'videoEncoderPreference' -NotePropertyValue @() -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'skipGeocoding')) {
                    $parsed.processing | Add-Member -NotePropertyName 'skipGeocoding' -NotePropertyValue $false -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'skipDedup')) {
                    $parsed.processing | Add-Member -NotePropertyName 'skipDedup' -NotePropertyValue $false -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'skipIntegrity')) {
                    $parsed.processing | Add-Member -NotePropertyName 'skipIntegrity' -NotePropertyValue $false -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'skipJpegReencode')) {
                    $parsed.processing | Add-Member -NotePropertyName 'skipJpegReencode' -NotePropertyValue $false -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'skipWebPReencode')) {
                    $parsed.processing | Add-Member -NotePropertyName 'skipWebPReencode' -NotePropertyValue $false -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'skipPngReencode')) {
                    $parsed.processing | Add-Member -NotePropertyName 'skipPngReencode' -NotePropertyValue $false -Force
                }
                if (-not ($parsed.processing.PSObject.Properties.Name -contains 'skipThumbnails')) {
                    $parsed.processing | Add-Member -NotePropertyName 'skipThumbnails' -NotePropertyValue $false -Force
                }
            }
        }

        $svCheck = if ($parsed.PSObject.Properties.Name -contains 'schemaVersion') { [string]$parsed.schemaVersion } else { '1.0' }
        if ($svCheck -notin @('2.0', '3.0')) {
            script:Ensure-ProcessingModelSettingsDefaults -Processing $parsed.processing
        }

        # Unknown future schema version — warn, return parsed but mark read-only
        # by setting a sentinel the Write function checks.
        $sv = if ($parsed.PSObject.Properties.Name -contains 'schemaVersion') { [string]$parsed.schemaVersion } else { '1.0' }
        if ($sv -notin @('1.0', '2.0', '3.0')) {
            Write-Warning "GlobalSettings: settings file has unknown schemaVersion '$sv' — reads will succeed but writes are suppressed to avoid downgrade."
            $parsed | Add-Member -NotePropertyName '__readOnly' -NotePropertyValue $true -Force
        }

        return $parsed
    }
    catch {
        # Corrupt JSON — back up and return fresh skeleton
        $bakPath = $settingsPath + '.bak'
        try { Copy-Item -LiteralPath $settingsPath -Destination $bakPath -Force -ErrorAction SilentlyContinue } catch { Write-Verbose "Failed to back up corrupt settings: $($_.Exception.Message)" }
        Write-Verbose "GlobalSettings: corrupt settings file backed up to '$bakPath'; using fresh skeleton. Error: $($_.Exception.Message)"
        return script:New-GlobalSettingsSkeleton
    }
}

# ---------------------------------------------------------------------------
# Write-GlobalSettings
#   Writes global settings to the combined batch file at dest/batches/Global-Batch.json.
#   Updates lastModifiedAt before writing.
#   Returns $true on success, $false on failure.
# ---------------------------------------------------------------------------
function Write-GlobalSettings {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$DestDir,
        [Parameter(Mandatory = $true)][PSCustomObject]$Settings
    )

    if ([string]::IsNullOrWhiteSpace($DestDir)) { return $false }

    # Respect read-only sentinel (future schema version)
    if ($Settings.PSObject.Properties.Name -contains '__readOnly' -and $Settings.__readOnly) {
        Write-Verbose 'GlobalSettings: skipping write — settings file is read-only (future schema version)'
        return $false
    }

    $settingsPath = script:Get-GlobalSettingsPath -DestDir $DestDir
    if (-not $settingsPath) { return $false }

    $Settings.lastModifiedAt = script:Get-LocalTimestamp

    $lockStream = script:Acquire-GlobalSettingsLock -SettingsPath $settingsPath
    try {
        return script:Write-GlobalBatch -DestDir $DestDir -Settings $Settings
    }
    catch {
        Write-Verbose "GlobalSettings: failed to write settings: $($_.Exception.Message)"
        throw
    }
    finally {
        script:Release-GlobalSettingsLock -LockStream $lockStream
    }
}

# ---------------------------------------------------------------------------
# Get-GlobalSettings
#   Returns the current global settings object from the active session or optionally
#   reads it from the specified DestDir. Returns a skeleton object when no settings
#   are available.
# ---------------------------------------------------------------------------
function Get-GlobalSettings {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$DestDir
    )

    if (-not [string]::IsNullOrWhiteSpace($DestDir)) {
        return Read-GlobalSettings -DestDir $DestDir
    }

    if ($null -ne $script:MediaProcessingGlobalSettings) {
        return $script:MediaProcessingGlobalSettings
    }

    return script:New-GlobalSettingsSkeleton
}

function Get-GlobalModelSettings {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('nsfwDetector', 'artClassification', 'outfitClassification', 'sceneClassifier', 'faceDetection', 'scanDetection')]
        [string]$ModelName,
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$DestDir
    )

    $settings = Get-GlobalSettings -DestDir $DestDir
    if ($null -eq $settings) {
        $settings = script:New-GlobalSettingsSkeleton
    }

    if (-not ($settings.PSObject.Properties.Name -contains 'ai') -or $null -eq $settings.ai) {
        $settings | Add-Member -NotePropertyName 'ai' -NotePropertyValue (script:New-GlobalSettingsSkeleton).ai -Force
    }
    if (-not ($settings.ai.PSObject.Properties.Name -contains 'models') -or $null -eq $settings.ai.models) {
        $settings.ai | Add-Member -NotePropertyName 'models' -NotePropertyValue (script:New-GlobalSettingsSkeleton).ai.models -Force
    }

    return $settings.ai.models.$ModelName
}

function Get-GlobalOnnxRuntimeSettings {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$DestDir,
        [Parameter(Mandatory = $false)][object]$BatchSettings
    )

    $skel = (script:New-GlobalSettingsSkeleton).ai.onnxRuntime

    # Pipeline batch path: BatchSettings is batch.settings
    if ($null -ne $BatchSettings -and $BatchSettings.PSObject.Properties.Name -contains 'ai' -and $null -ne $BatchSettings.ai -and
        $BatchSettings.ai.PSObject.Properties.Name -contains 'onnxRuntime' -and $null -ne $BatchSettings.ai.onnxRuntime) {
        return $BatchSettings.ai.onnxRuntime
    }

    $settings = Get-GlobalSettings -DestDir $DestDir
    if ($null -ne $settings -and $settings.PSObject.Properties.Name -contains 'ai' -and $null -ne $settings.ai -and
        $settings.ai.PSObject.Properties.Name -contains 'onnxRuntime' -and $null -ne $settings.ai.onnxRuntime) {
        return $settings.ai.onnxRuntime
    }

    return $skel
}

function script:ConvertTo-OnnxProviderTristate {
    [CmdletBinding()]
    [OutputType([string])]
    param([object]$ExecutionProvider)

    if ($null -eq $ExecutionProvider) { return 'auto' }

    $values = @()
    if ($ExecutionProvider -is [System.Array] -or $ExecutionProvider -is [System.Collections.IEnumerable] -and $ExecutionProvider -isnot [string]) {
        $values = @($ExecutionProvider | ForEach-Object { [string]$_ })
    }
    else {
        $values = @([string]$ExecutionProvider)
    }

    foreach ($v in $values) {
        if ($v -in @('CUDA', 'TensorRT', 'OpenVINO', 'QNN', 'DirectML', 'gpu')) { return 'gpu' }
    }
    if ($values -contains 'cpu') { return 'cpu' }
    return 'auto'
}

function Set-GlobalModelSettings {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('nsfwDetector', 'artClassification', 'outfitClassification', 'sceneClassifier', 'faceDetection', 'scanDetection')]
        [string]$ModelName,
        [Parameter(Mandatory = $true)][object]$Values,
        [Parameter(Mandatory = $false)][AllowEmptyString()][string]$DestDir
    )

    $settings = Get-GlobalSettings -DestDir $DestDir
    if ($null -eq $settings) {
        $settings = script:New-GlobalSettingsSkeleton
    }

    if (-not ($settings.PSObject.Properties.Name -contains 'ai') -or $null -eq $settings.ai) {
        $settings | Add-Member -NotePropertyName 'ai' -NotePropertyValue (script:New-GlobalSettingsSkeleton).ai -Force
    }
    if (-not ($settings.ai.PSObject.Properties.Name -contains 'models') -or $null -eq $settings.ai.models) {
        $settings.ai | Add-Member -NotePropertyName 'models' -NotePropertyValue (script:New-GlobalSettingsSkeleton).ai.models -Force
    }

    if (-not ($settings.ai.models.PSObject.Properties.Name -contains $ModelName) -or $null -eq $settings.ai.models.$ModelName) {
        $settings.ai.models | Add-Member -NotePropertyName $ModelName -NotePropertyValue ([PSCustomObject]@{}) -Force
    }
    foreach ($prop in $Values.PSObject.Properties) {
        $settings.ai.models.$ModelName | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
    }

    $script:MediaProcessingGlobalSettings = $settings
    if (-not [string]::IsNullOrWhiteSpace($DestDir)) {
        [void](Write-GlobalSettings -DestDir $DestDir -Settings $settings)
    }

    return $settings.ai.models.$ModelName
}

# ---------------------------------------------------------------------------
# script:Merge-GpsCacheIntoSettings
#   Merges a BatchObject (with locationCache / cityRegistry arrays) into the
#   gpsCache section of $Settings.  New entries are appended; existing ones
#   (matched by Lat+Lon within 1m) are skipped to avoid duplicates.
# ---------------------------------------------------------------------------
function script:Merge-GpsCacheIntoSettings {
    param(
        [PSCustomObject]$Settings,
        [PSCustomObject]$CacheObject
    )

    if ($null -eq $CacheObject) { return }

    # locationCache merge
    if ($CacheObject.PSObject.Properties.Name -contains 'locationCache' -and
        $null -ne $CacheObject.locationCache) {
        $existingList = [System.Collections.ArrayList]@($Settings.gpsCache.locationCache)
        foreach ($entry in @($CacheObject.locationCache)) {
            if ($null -eq $entry) { continue }
            $lat = try { [double]$entry.Lat } catch { continue }
            $lon = try { [double]$entry.Lon } catch { continue }
            $duplicate = $false
            foreach ($existing in $existingList) {
                if ([Math]::Abs([double]$existing.Lat - $lat) -lt 0.00001 -and
                    [Math]::Abs([double]$existing.Lon - $lon) -lt 0.00001) {
                    $duplicate = $true
                    break
                }
            }
            if (-not $duplicate) { [void]$existingList.Add($entry) }
        }
        $Settings.gpsCache | Add-Member -NotePropertyName 'locationCache' -NotePropertyValue $existingList -Force
    }

    # cityRegistry merge
    if ($CacheObject.PSObject.Properties.Name -contains 'cityRegistry' -and
        $null -ne $CacheObject.cityRegistry) {
        $existingReg = [System.Collections.ArrayList]@($Settings.gpsCache.cityRegistry)
        foreach ($entry in @($CacheObject.cityRegistry)) {
            if ($null -eq $entry) { continue }
            $key = "$($entry.City)|$($entry.State)|$($entry.Country)".ToLowerInvariant()
            $exists = $false
            foreach ($ex in $existingReg) {
                if ("$($ex.City)|$($ex.State)|$($ex.Country)".ToLowerInvariant() -eq $key) {
                    $exists = $true; break
                }
            }
            if (-not $exists) { [void]$existingReg.Add($entry) }
        }
        $Settings.gpsCache | Add-Member -NotePropertyName 'cityRegistry' -NotePropertyValue $existingReg -Force
    }
}

# script:Set-GpuSettings moved to helpers\GpuDetection.ps1

# ---------------------------------------------------------------------------
# Initialize-DestDir  (private — not exported)
#   PRIMARY ENTRY POINT for all orchestrators that use a DestDir.
#
#   Side-effects (automatic — orchestrators need no extra calls):
#     1. Creates $DestDir and the pipeline subdir if absent.
#     2. Loads/creates dest/batches/Global-Batch.json.
#     3. Seeds Initialize-GeoCaches with the global gpsCache (full reset).
#     4. Sets $script:MediaProcessingGlobalLoggingFallback so that the
#        orchestrator's subsequent Initialize-ProcessingLogging call picks up
#        the global logging config as a fallback automatically.
#     5. Registers/updates the folders entry (preserves createdAt on re-runs).
#     6. Persists the updated settings file.
#
#   Returns: PSCustomObject { EffectivePath; SettingsPath; Settings; GpuSettings }
#   When DestDir is empty, returns PSCustomObject { EffectivePath = $null; ... }
# ---------------------------------------------------------------------------
function Initialize-DestDir {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $false)][string]$DestDir = '',
        [Parameter(Mandatory = $true )][string]$Pipeline,
        [Parameter(Mandatory = $false)][string]$Username = ''
    )

    $empty = [PSCustomObject]@{ EffectivePath = $null; SettingsPath = $null; Settings = $null }
    if ([string]::IsNullOrWhiteSpace($DestDir)) { return $empty }

    # 1. Create $DestDir root only. The staging directory (dest/source/<subdir>[/<username>])
    #    is NOT created here — username may not be known yet. Call Set-DestCtxUsername
    #    after the username is read from the export JSON to finalize EffectivePath and
    #    create the staging directory.
    if (-not (Test-Path -LiteralPath $DestDir)) {
        $destParent = [System.IO.Path]::GetDirectoryName($DestDir)
        if (-not [System.IO.Directory]::Exists($destParent)) {
            throw "Initialize-DestDir: DestDir '$DestDir' does not exist and its parent directory '$destParent' does not exist. Create the parent directory first."
        }
        New-Item -Path $DestDir -ItemType Directory -Force | Out-Null
    }
    $__roots = script:Get-PipelineDestRoots -DestDir $DestDir -Pipeline $Pipeline -Username $Username
    $subdir = $__roots.Subdir
    # Create the staging directory for this pipeline root.
    # User-specific pipelines may resolve a deeper path later when username is known,
    # but the subdir bucket itself should exist now.
    $effectivePath = $__roots.SourceRoot
    if (-not (Test-Path -LiteralPath $effectivePath)) {
        New-Item -Path $effectivePath -ItemType Directory -Force | Out-Null
    }

    # 2. Load (or create) settings
    $settingsPath = Join-Path $DestDir $script:GlobalSettingsFileName
    $settings = Read-GlobalSettings -DestDir $DestDir
    $script:MediaProcessingGlobalSettings = $settings
    script:Ensure-GlobalSettingsDefaults -DestDir $DestDir -Settings $settings -Pipeline $Pipeline

    # 2b. Check for the global batch at dest/batches/Global-Batch.json.
    #     • Missing: seed it immediately with the current defaults so every run
    #       after the first finds a valid file there.
    #     • Present: read it and fold its settings into the in-memory $settings
    #       so the global batch is the authoritative source for processing/logging
    #       defaults (outputLayout, buildSidecar, log levels, etc.).
    $globalBatchPath = script:Get-GlobalSettingsPath -DestDir $DestDir
    if (-not (Test-Path -LiteralPath $globalBatchPath)) {
        try { Write-GlobalSettings -DestDir $DestDir -Settings $settings | Out-Null }
        catch { Write-Verbose "Initialize-DestDir: initial global batch write failed: $($_.Exception.Message)" }
    }
    else {
        try {
            $__gb = Read-BatchJson -Path $globalBatchPath
            if ($null -ne $__gb -and $__gb.PSObject.Properties.Name -contains 'settings') {
                $__gbs = $__gb.settings
                if ($__gbs.PSObject.Properties.Name -contains 'outputLayout' -and
                    -not [string]::IsNullOrWhiteSpace([string]$__gbs.outputLayout)) {
                    $settings.processing.outputLayout = [string]$__gbs.outputLayout
                }
                if ($__gbs.PSObject.Properties.Name -contains 'buildSidecar') {
                    $settings.processing | Add-Member -NotePropertyName 'buildSidecar' `
                        -NotePropertyValue ([bool]$__gbs.buildSidecar) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'tempPath') {
                    $settings.processing | Add-Member -NotePropertyName 'tempPath' `
                        -NotePropertyValue ([string]$__gbs.tempPath) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'videoEncoderPreference') {
                    $settings.processing | Add-Member -NotePropertyName 'videoEncoderPreference' `
                        -NotePropertyValue (@($__gbs.videoEncoderPreference)) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'skipGeocoding') {
                    $settings.processing | Add-Member -NotePropertyName 'skipGeocoding' `
                        -NotePropertyValue ([bool]$__gbs.skipGeocoding) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'skipDedup') {
                    $settings.processing | Add-Member -NotePropertyName 'skipDedup' `
                        -NotePropertyValue ([bool]$__gbs.skipDedup) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'skipIntegrity') {
                    $settings.processing | Add-Member -NotePropertyName 'skipIntegrity' `
                        -NotePropertyValue ([bool]$__gbs.skipIntegrity) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'skipJpegReencode') {
                    $settings.processing | Add-Member -NotePropertyName 'skipJpegReencode' `
                        -NotePropertyValue ([bool]$__gbs.skipJpegReencode) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'skipWebPReencode') {
                    $settings.processing | Add-Member -NotePropertyName 'skipWebPReencode' `
                        -NotePropertyValue ([bool]$__gbs.skipWebPReencode) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'skipPngReencode') {
                    $settings.processing | Add-Member -NotePropertyName 'skipPngReencode' `
                        -NotePropertyValue ([bool]$__gbs.skipPngReencode) -Force
                }
                if ($__gbs.PSObject.Properties.Name -contains 'skipThumbnails') {
                    $settings.processing | Add-Member -NotePropertyName 'skipThumbnails' `
                        -NotePropertyValue ([bool]$__gbs.skipThumbnails) -Force
                }
            }
            if ($null -ne $__gb -and $__gb.PSObject.Properties.Name -contains 'logging') {
                $__gbl = $__gb.logging
                if ($__gbl.PSObject.Properties.Name -contains 'consoleLevel' -and
                    -not [string]::IsNullOrWhiteSpace([string]$__gbl.consoleLevel)) {
                    $settings.logging.consoleLevel = [string]$__gbl.consoleLevel
                }
                if ($__gbl.PSObject.Properties.Name -contains 'fileLevel' -and
                    -not [string]::IsNullOrWhiteSpace([string]$__gbl.fileLevel)) {
                    $settings.logging.fileLevel = [string]$__gbl.fileLevel
                }
                if ($__gbl.PSObject.Properties.Name -contains 'fileEnabled') {
                    $settings.logging | Add-Member -NotePropertyName 'fileEnabled' `
                        -NotePropertyValue ([bool]$__gbl.fileEnabled) -Force
                }
                if ($__gbl.PSObject.Properties.Name -contains 'logFileEnabled') {
                    $settings.logging | Add-Member -NotePropertyName 'fileEnabled' `
                        -NotePropertyValue ([bool]$__gbl.logFileEnabled) -Force
                }
                if ($__gbl.PSObject.Properties.Name -contains 'errorEnabled') {
                    $settings.logging | Add-Member -NotePropertyName 'errorEnabled' `
                        -NotePropertyValue ([bool]$__gbl.errorEnabled) -Force
                }
                if ($__gbl.PSObject.Properties.Name -contains 'errorJsonEnabled') {
                    $settings.logging | Add-Member -NotePropertyName 'errorJsonEnabled' `
                        -NotePropertyValue ([bool]$__gbl.errorJsonEnabled) -Force
                    if (-not ($settings.logging.PSObject.Properties.Name -contains 'errorEnabled')) {
                        $settings.logging | Add-Member -NotePropertyName 'errorEnabled' `
                            -NotePropertyValue ([bool]$__gbl.errorJsonEnabled) -Force
                    }
                }
            }
        }
        catch { Write-Verbose "Initialize-DestDir: global batch settings load failed: $($_.Exception.Message)" }
    }

    try {
        script:Ensure-PrerequisiteFilesForDestDir -DestDir $DestDir | Out-Null
    }
    catch {
        Write-Verbose "Initialize-DestDir: failed to ensure prerequisite manifests in DestDir '$DestDir': $($_.Exception.Message)"
    }

    # 2a. Set a fresh timestamped log file path for this run under <DestDir>/logs/.
    #     A new file is created per pipeline run so logs never interleave across
    #     executions. Format: <PipelineName>-YYYY-MM-DD_HH-mm.txt
    $logFilePath = script:Get-PipelineLogFilePath -DestDir $DestDir -Pipeline $Pipeline
    $settings.logging | Add-Member -NotePropertyName 'logPath' `
        -NotePropertyValue $logFilePath -Force
    $settings.logging | Add-Member -NotePropertyName 'filePath' `
        -NotePropertyValue $logFilePath -Force
    $errorJsonPath = Join-Path $DestDir $settings.paths.errorReportPath
    $settings.logging | Add-Member -NotePropertyName 'errorJsonPath' `
        -NotePropertyValue $errorJsonPath -Force
    # 3. Seed GPS geocoding caches from global store (full reset so global is primary)
    $gpsSeed = [PSCustomObject]@{
        locationCache = $settings.gpsCache.locationCache
        cityRegistry  = $settings.gpsCache.cityRegistry
    }
    Initialize-GeoCaches -BatchObject $gpsSeed

    # 3a. Supplement GPS cache from any existing batch files already present in the
    #     pipeline subdir (-Append preserves step-3 entries and adds new unique ones).
    if (Test-Path -LiteralPath $effectivePath) {
        $existingBatches = @(
            (Get-ChildItem -LiteralPath $effectivePath -Filter '*MediaProcessing-Batch*.json' -File -ErrorAction SilentlyContinue),
            (Get-ChildItem -LiteralPath $effectivePath -Filter '*Global-Batch*.json' -File -ErrorAction SilentlyContinue)
        )
        foreach ($eb in $existingBatches) {
            try {
                $ebObj = Read-BatchJson -Path $eb.FullName
                Initialize-GeoCaches -BatchObject $ebObj -Append
            }
            catch { Write-Verbose "Initialize-DestDir: GPS cache load from '$($eb.Name)' failed — $_" }
        }
    }

    # 4. Expose global logging config as automatic fallback
    $script:MediaProcessingGlobalLoggingFallback = $settings.logging

    # 4a. Detect GPU/encoder capabilities once per run.
    # Check pipeline batch first, then global batch, to avoid a redundant WMI + ffmpeg probe.
    # GPU detection result is valid for 1 hour.
    $gpuSettings = $null
    $pipelineBatchPath = script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline
    $__gpuCandidates = [System.Collections.ArrayList]::new()
    if (Test-Path -LiteralPath $pipelineBatchPath) {
        [void]$__gpuCandidates.Add(@{ Path = $pipelineBatchPath; Label = 'pipeline batch' })
    }
    $__globalBatchPath = script:Get-GlobalSettingsPath -DestDir $DestDir
    if ((Test-Path -LiteralPath $__globalBatchPath) -and $__globalBatchPath -ne $pipelineBatchPath) {
        [void]$__gpuCandidates.Add(@{ Path = $__globalBatchPath; Label = 'global batch' })
    }
    foreach ($__cand in $__gpuCandidates) {
        if ($null -ne $gpuSettings) { break }
        try {
            $__bForGpu = Read-BatchJson -Path $__cand.Path
            if ($__bForGpu -and ($__bForGpu.PSObject.Properties.Name -contains 'gpu') -and $null -ne $__bForGpu.gpu -and
                $__bForGpu.gpu.PSObject.Properties.Name -contains 'detectedAt' -and
                -not [string]::IsNullOrWhiteSpace([string]$__bForGpu.gpu.detectedAt)) {
                $__gpuAge = ([datetime]::UtcNow - [datetime]::Parse($__bForGpu.gpu.detectedAt, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal)).TotalMinutes
                if ($__gpuAge -lt 60) {
                    $gpuSettings = $__bForGpu.gpu
                    Write-Verbose "Initialize-DestDir: reusing cached GPU settings from $($__cand.Label) (detected $([math]::Round($__gpuAge,1)) min ago)."
                }
            }
        }
        catch { Write-Verbose "Initialize-DestDir: could not read $($__cand.Label) for GPU cache check — $_" }
    }
    if ($null -eq $gpuSettings) {
        $gpuSettings = script:Set-GpuSettings -Settings $settings
    }

    # 5. Register / update the folders entry
    $now = script:Get-LocalTimestamp
    # Normalize to forward slashes for cross-platform JSON readability
    $folderPathNorm = ($subdir -replace '\\', '/').TrimEnd('/')

    # Pipeline batch file path (relative from DestDir): batches/<subdir>/<Pipeline>-<index>.json
    $relBatchIndexPath = (Get-RelativePath -BasePath $DestDir -TargetPath (script:Get-NextPipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline)) -replace '\\', '/'

    $existingEntry = $null
    foreach ($f in @($settings.folders)) {
        $fp = if ($f.PSObject.Properties.Name -contains 'folderPath') { ([string]$f.folderPath -replace '\\', '/') } else { '' }
        $fpNorm = $fp.TrimEnd('/')
        $fpAbsolute = $fpNorm
        if (-not [string]::IsNullOrWhiteSpace($fpNorm) -and -not [System.IO.Path]::IsPathRooted($fpNorm)) {
            $fpAbsolute = ((Join-Path $DestDir $fpNorm) -replace '\\', '/').TrimEnd('/')
        }
        if ($fpNorm -eq $folderPathNorm -or $fpAbsolute -eq ((Join-Path $DestDir $subdir) -replace '\\', '/').TrimEnd('/')) {
            $existingEntry = $f
            break
        }
    }

    if ($null -eq $existingEntry) {
        $newEntry = [PSCustomObject]@{
            folderPath     = $folderPathNorm
            pipeline       = $Pipeline
            batchIndexPath = $relBatchIndexPath
            createdAt      = $now
            lastRunAt      = $now
            errorReports   = [System.Collections.ArrayList]::new()
            stats          = [PSCustomObject]@{}
        }
        if ($settings.folders -isnot [System.Collections.ArrayList]) {
            $list = [System.Collections.ArrayList]::new()
            foreach ($f in @($settings.folders)) { if ($null -ne $f) { [void]$list.Add($f) } }
            $settings | Add-Member -NotePropertyName 'folders' -NotePropertyValue $list -Force
        }
        [void]$settings.folders.Add($newEntry)
    }
    else {
        # Update mutable fields; preserve createdAt
        $existingEntry.pipeline = $Pipeline
        $existingEntry.lastRunAt = $now
    }

    # 6. Persist (include gpu so Write-GlobalBatch stamps it into Global-Batch.json)
    if ($null -ne $gpuSettings) {
        $settings | Add-Member -NotePropertyName 'gpu' -NotePropertyValue $gpuSettings -Force
    }
    [void](Write-GlobalSettings -DestDir $DestDir -Settings $settings)

    # 6a. Stamp GPU settings into the pipeline batch so subsequent pipeline steps
    # can read hardware capabilities without re-running the WMI + ffmpeg probe.
    if ($null -ne $gpuSettings -and (Test-Path -LiteralPath $pipelineBatchPath)) {
        try {
            $__pb = Read-BatchJson -Path $pipelineBatchPath
            if ($null -ne $__pb) {
                $__pb | Add-Member -NotePropertyName 'gpu' -NotePropertyValue $gpuSettings -Force
                [void](Write-BatchJson -BatchObject $__pb -Path $pipelineBatchPath)
            }
        }
        catch { Write-Verbose "Initialize-DestDir: could not stamp GPU settings into pipeline batch — $_" }
    }

    return [PSCustomObject]@{
        EffectivePath = $effectivePath
        SettingsPath  = $settingsPath
        Settings      = $settings
        GpuSettings   = $gpuSettings
    }
}

# ---------------------------------------------------------------------------
# Set-DestCtxUsername
#   Call after reading the username from the export JSON (Instagram, Snapchat, etc.)
#   to finalise EffectivePath = dest/source/<subdir>/<username> and create the
#   staging directory. Updates the destCtx object in place.
# ---------------------------------------------------------------------------
function Set-DestCtxUsername {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$DestCtx,
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $true)][string]$Username
    )

    if ([string]::IsNullOrWhiteSpace($Username)) { return }

    $roots = script:Get-PipelineDestRoots -DestDir $DestDir -Pipeline $Pipeline -Username $Username
    $effectivePath = $roots.SourceRoot
    if (-not (Test-Path -LiteralPath $effectivePath)) {
        New-Item -Path $effectivePath -ItemType Directory -Force | Out-Null
    }
    $DestCtx.EffectivePath = $effectivePath
}

# ---------------------------------------------------------------------------
# Complete-DestDir  (private — not exported)
#   TEARDOWN ENTRY POINT.  Call in the FINALLY block of every orchestrator
#   that called Initialize-DestDir.
#
#   Side-effects:
#     1. Exports current GPS cache state and merges it into global gpsCache.
#     2. Writes Stats to the matching folders entry + updates lastRunAt.
#     3. Refreshes dest/batches/<subdir>.json (pipeline batch index).
#     4. Persists the settings file.
#     5. Refreshes dest/batches/Global-Batch.json (global batch).
#
#   $Stats: hashtable with at minimum the core keys:
#     totalFiles, processedFiles, skippedFiles, errorFiles, durationSeconds
#   Pipeline-specific extra keys are stored verbatim.
#   Pass '_batchIndexPath' to explicitly override the folder entry's batchIndexPath.
#
#   No-op when DestDir is empty or Settings is $null.
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# script:Write-GlobalBatch
#   Writes (or refreshes) dest/batches/Global-Batch.json — the single top-level
#   index for the entire DestDir.  Contains global settings and a pipelines[]
#   array summarising every pipeline run recorded in the global settings folders
#   list.  Each pipeline entry includes its subdir, mediaPath (derived from
#   folderPath as 'media/<subdir>'), batchIndexPath, lastRunAt, and stats.
#   Uses atomic JSON write via Write-BatchJson so partial writes never corrupt it.
# ---------------------------------------------------------------------------
function script:Write-GlobalBatch {
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][PSCustomObject]$Settings
    )

    $globalBatchPath = script:Get-GlobalSettingsPath -DestDir $DestDir
    $now = script:Get-LocalTimestamp

    # Use pipelines array directly
    if ($Settings.PSObject.Properties.Name -contains 'pipelines' -and $Settings.pipelines) {
        $pipelines = [System.Collections.ArrayList]::new(@($Settings.pipelines))
    }
    else {
        $pipelines = [System.Collections.ArrayList]::new()
    }

    $pathsObj = [PSCustomObject]@{
        basePath        = ($DestDir -replace '\\','/')
        errorReportPath = if ($Settings.paths -and $Settings.paths.PSObject.Properties.Name -contains 'errorReportPath') { [string]$Settings.paths.errorReportPath } else { 'error_reports' }
        logPath         = if ($Settings.paths -and $Settings.paths.PSObject.Properties.Name -contains 'logPath') { [string]$Settings.paths.logPath } else { 'logs' }
        mediaPath       = if ($Settings.paths -and $Settings.paths.PSObject.Properties.Name -contains 'mediaPath') { [string]$Settings.paths.mediaPath } else { 'media' }
    }

    $loggingObj = [PSCustomObject]@{
        consoleLevel    = if ($Settings.logging.PSObject.Properties.Name -contains 'consoleLevel') { [string]$Settings.logging.consoleLevel } else { 'Info' }
        fileLevel       = if ($Settings.logging.PSObject.Properties.Name -contains 'fileLevel') { [string]$Settings.logging.fileLevel } else { 'Debug' }
        fileEnabled     = if ($Settings.logging.PSObject.Properties.Name -contains 'fileEnabled') { [bool]$Settings.logging.fileEnabled } else { $true }
        logFileEnabled  = if ($Settings.logging.PSObject.Properties.Name -contains 'logFileEnabled') { [bool]$Settings.logging.logFileEnabled } else { if ($Settings.logging.PSObject.Properties.Name -contains 'fileEnabled') { [bool]$Settings.logging.fileEnabled } else { $true } }
        errorEnabled    = if ($Settings.logging.PSObject.Properties.Name -contains 'errorEnabled') { [bool]$Settings.logging.errorEnabled } else { $true }
        errorJsonEnabled = if ($Settings.logging.PSObject.Properties.Name -contains 'errorJsonEnabled') { [bool]$Settings.logging.errorJsonEnabled } else { if ($Settings.logging.PSObject.Properties.Name -contains 'errorEnabled') { [bool]$Settings.logging.errorEnabled } else { $true } }
        logPath         = if ($Settings.logging.PSObject.Properties.Name -contains 'logPath' -and $Settings.logging.logPath) { [string]$Settings.logging.logPath } else { $null }
        filePath        = if ($Settings.logging.PSObject.Properties.Name -contains 'filePath' -and $Settings.logging.filePath) { [string]$Settings.logging.filePath } else { $null }
        errorPath       = if ($Settings.logging.PSObject.Properties.Name -contains 'errorPath' -and $Settings.logging.errorPath) { [string]$Settings.logging.errorPath } else { $null }
        errorJsonPath   = if ($Settings.logging.PSObject.Properties.Name -contains 'errorJsonPath' -and $Settings.logging.errorJsonPath) { [string]$Settings.logging.errorJsonPath } else { $null }
    }

    $gpsCacheObj = if ($Settings.PSObject.Properties.Name -contains 'gpsCache') { $Settings.gpsCache } else { [PSCustomObject]@{ locationCache = @(); cityRegistry = @() } }

    $skel = script:New-GlobalSettingsSkeleton
    $globalBatchHash = [ordered]@{}
    $globalBatchHash['schemaVersion']  = '2.0'
    $globalBatchHash['generatedAt']    = if ($Settings.PSObject.Properties.Name -contains 'generatedAt' -and $Settings.generatedAt) { $Settings.generatedAt } else { $now }
    $globalBatchHash['lastModifiedAt'] = $now
    $globalBatchHash['paths']          = $pathsObj
    $globalBatchHash['logging']        = $loggingObj
    $globalBatchHash['steps']          = if ($Settings.PSObject.Properties.Name -contains 'steps' -and $null -ne $Settings.steps) { $Settings.steps } else { $skel.steps }
    $globalBatchHash['software']       = if ($Settings.PSObject.Properties.Name -contains 'software' -and $null -ne $Settings.software) { $Settings.software } else { $skel.software }
    $globalBatchHash['ai']             = if ($Settings.PSObject.Properties.Name -contains 'ai' -and $null -ne $Settings.ai) { $Settings.ai } else { $skel.ai }
    $globalBatchHash['processing']     = if ($Settings.PSObject.Properties.Name -contains 'processing' -and $null -ne $Settings.processing) { $Settings.processing } else { $skel.processing }
    $globalBatchHash['gpu']            = if ($Settings.PSObject.Properties.Name -contains 'gpu') { $Settings.gpu } else { $null }
    $globalBatchHash['folders']        = if ($Settings.PSObject.Properties.Name -contains 'folders') { $Settings.folders } else { [System.Collections.ArrayList]::new() }
    $globalBatchHash['pipelines']      = $pipelines.ToArray()
    $globalBatchHash['gpsCache']       = $gpsCacheObj
    $globalBatch = [PSCustomObject]$globalBatchHash

    $batchDir = Split-Path -Path $globalBatchPath -Parent
    if (-not [string]::IsNullOrWhiteSpace($batchDir) -and -not (Test-Path -LiteralPath $batchDir)) {
        New-Item -Path $batchDir -ItemType Directory -Force | Out-Null
    }

    if (Get-Command -Name Write-BatchJson -ErrorAction SilentlyContinue) {
        try {
            Write-BatchJson -BatchObject $globalBatch -Path $globalBatchPath | Out-Null
        }
        catch {
            $json = $globalBatch | ConvertTo-Json -Depth 12 -Compress
            $tmp = "$globalBatchPath.tmp"
            $json | Out-File -FilePath $tmp -Encoding UTF8 -Force
            Move-Item -LiteralPath $tmp -Destination $globalBatchPath -Force
        }
    }
    else {
        $json = $globalBatch | ConvertTo-Json -Depth 12 -Compress
        $tmp = "$globalBatchPath.tmp"
        $json | Out-File -FilePath $tmp -Encoding UTF8 -Force
        Move-Item -LiteralPath $tmp -Destination $globalBatchPath -Force
    }

    return $true
}

# ---------------------------------------------------------------------------
# Invoke-PipelineFinalLayout
#   Called at the end of every DestDir-backed pipeline run.
#   1. Moves all media files from the staging path (dest/<subdir>) flat into
#      dest/media/<subdir>, overwriting any existing file with the same name.
#   2. Copies all non-batch, non-media files from the staging path to
#      dest/source/<subdir>, overwriting existing files.
#   3. Writes settings.mediaPath = FlatMediaRoot into the pipeline batch JSON
#      so consumers can compute a file's final location as mediaPath/newFileName.
# ---------------------------------------------------------------------------
function Invoke-PipelineFinalLayout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true )][string]$StagingPath,
        [Parameter(Mandatory = $true )][string]$FlatMediaRoot,
        [Parameter(Mandatory = $true )][string]$SourceRoot,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath = ''
    )

    if (-not (Test-Path -LiteralPath $FlatMediaRoot)) {
        New-Item -Path $FlatMediaRoot -ItemType Directory -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $SourceRoot)) {
        New-Item -Path $SourceRoot -ItemType Directory -Force | Out-Null
    }

    if (-not (Test-Path -LiteralPath $StagingPath)) { return }

    $imgPat = Get-ImageExtensionPattern
    $vidPat = Get-VideoExtensionPattern

    $allFiles = @(Get-ChildItem -LiteralPath $StagingPath -Recurse -File -ErrorAction SilentlyContinue)
    $mediaCount = 0
    $otherCount = 0

    foreach ($file in $allFiles) {
        $extLower = $file.Extension.ToLower()
        $isBatch = $file.Name -imatch '^Global-Batch\.json$|^.+-Global-Batch\.json$|^MediaProcessing-(Batch|Chunk).*\.json$'
        $isMedia = (-not $isBatch) -and (($extLower -imatch $imgPat) -or ($extLower -imatch $vidPat))

        $relativePath = Get-RelativePath -BasePath $StagingPath -TargetPath $file.FullName
        if ([string]::IsNullOrWhiteSpace($relativePath)) {
            $relativePath = $file.Name
        }
        $relativePath = $relativePath -replace '/','\\'

        if ($isMedia) {
            $destFile = Join-Path $FlatMediaRoot $relativePath
            $destDir = [System.IO.Path]::GetDirectoryName($destFile)
            if (-not (Test-Path -LiteralPath $destDir)) {
                New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            }
            if ($file.FullName -ne $destFile) {
                Move-Item -LiteralPath $file.FullName -Destination $destFile -Force
            }
            $mediaCount++
        }
        elseif (-not $isBatch) {
            $destFile = Join-Path $SourceRoot $relativePath
            $destDir = [System.IO.Path]::GetDirectoryName($destFile)
            if (-not (Test-Path -LiteralPath $destDir)) {
                New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            }
            if ($file.FullName -ne $destFile) {
                Copy-Item -LiteralPath $file.FullName -Destination $destFile -Force
            }
            $otherCount++
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($BatchJsonPath) -and (Test-Path -LiteralPath $BatchJsonPath)) {
        try {
            $batch = Read-BatchJson -Path $BatchJsonPath
            if ($null -ne $batch) {
                if (-not ($batch.PSObject.Properties.Name -contains 'settings') -or $null -eq $batch.settings) {
                    $batch | Add-Member -NotePropertyName 'settings' -NotePropertyValue ([PSCustomObject]@{}) -Force
                }
                $batch.settings | Add-Member -NotePropertyName 'mediaPath' -NotePropertyValue $FlatMediaRoot -Force
                Write-BatchJson -BatchObject $batch -Path $BatchJsonPath | Out-Null
            }
        }
        catch { Write-Verbose "Invoke-PipelineFinalLayout: batch mediaPath update failed: $($_.Exception.Message)" }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-PipelineFinalLayout' `
        -Message ("Final layout complete: moved $mediaCount media file(s) to '$FlatMediaRoot'; copied $otherCount source file(s) to '$SourceRoot'.")
}

function Complete-DestDir {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$DestDir = '',
        [Parameter(Mandatory = $true )][string]$Pipeline,
        [Parameter(Mandatory = $false)][object]$Stats = $null,
        [Parameter(Mandatory = $false)][string]$Username = ''
    )

    if ([string]::IsNullOrWhiteSpace($DestDir)) { return }

    $settings = Read-GlobalSettings -DestDir $DestDir

    # 1. Export GPS caches into a scratch object, then merge into settings
    $gpsScratch = [PSCustomObject]@{}
    Export-GeoCaches -BatchObject $gpsScratch
    script:Merge-GpsCacheIntoSettings -Settings $settings -CacheObject $gpsScratch

    # 2. Find the matching folder entry
    $subdir = script:Get-PipelineSubdir -Pipeline $Pipeline
    $__completeRoots = script:Get-PipelineDestRoots -DestDir $DestDir -Pipeline $Pipeline -Username $Username
    $effectivePath = $__completeRoots.SourceRoot
    $folderPathNorm = ($subdir -replace '\\', '/').TrimEnd('/')

    $now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
    $matchedEntry = $null
    foreach ($f in @($settings.folders)) {
        $fp = if ($f.PSObject.Properties.Name -contains 'folderPath') { ([string]$f.folderPath -replace '\\', '/') } else { '' }
        $fpNorm = $fp.TrimEnd('/')
        $fpAbsolute = $fpNorm
        if (-not [string]::IsNullOrWhiteSpace($fpNorm) -and -not [System.IO.Path]::IsPathRooted($fpNorm)) {
            $fpAbsolute = ((Join-Path $DestDir $fpNorm) -replace '\\', '/').TrimEnd('/')
        }
        if ($fpNorm -eq $folderPathNorm -or $fpAbsolute -eq ((Join-Path $DestDir $subdir) -replace '\\', '/').TrimEnd('/')) {
            $matchedEntry = $f
            break
        }
    }

    if ($null -eq $matchedEntry) {
        # Entry missing (e.g. Initialize-DestDir was not called) — create it now
        $matchedEntry = [PSCustomObject]@{
            folderPath     = $folderPathNorm
            pipeline       = $Pipeline
            batchIndexPath = (Get-RelativePath -BasePath $DestDir -TargetPath (script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline)) -replace '\\', '/'
            createdAt      = $now
            lastRunAt      = $now
            errorReports   = [System.Collections.ArrayList]::new()
            stats          = [PSCustomObject]@{}
        }
        if ($settings.folders -isnot [System.Collections.ArrayList]) {
            $list = [System.Collections.ArrayList]::new()
            foreach ($f in @($settings.folders)) { if ($null -ne $f) { [void]$list.Add($f) } }
            $settings | Add-Member -NotePropertyName 'folders' -NotePropertyValue $list -Force
        }
        [void]$settings.folders.Add($matchedEntry)
    }

    $matchedEntry.lastRunAt = $now

    # Add to pipelines array
    if ($settings.pipelines -isnot [System.Collections.ArrayList]) {
        $settings | Add-Member -NotePropertyName 'pipelines' -NotePropertyValue ([System.Collections.ArrayList]::new()) -Force
    }
    $pipelineEntry = [PSCustomObject]@{
        pipeline   = $Pipeline
        runAt      = $now
        finishedAt = $now
        settings   = [PSCustomObject]@{
            subMediaPath = $subdir
        }
        batchFile  = (Get-RelativePath -BasePath $DestDir -TargetPath (script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline)) -replace '\\', '/'
    }
    if ($null -ne $Stats) {
        foreach ($key in @($Stats.Keys)) {
            if ($key -eq '_isMain') {
                $pipelineEntry.settings | Add-Member -NotePropertyName 'isMain' -NotePropertyValue ([bool]$Stats[$key]) -Force
                continue
            }
            if ($key -eq '_galleryName') {
                $pipelineEntry.settings | Add-Member -NotePropertyName 'galleryName' -NotePropertyValue ([string]$Stats[$key]) -Force
                continue
            }
            if ($key -notmatch '^_') {
                $pipelineEntry.settings | Add-Member -NotePropertyName $key -NotePropertyValue $Stats[$key] -Force
            }
        }
    }
    [void]$settings.pipelines.Add($pipelineEntry)

    # 3. Write stats
    if ($null -ne $Stats) {
        $statsObj = [PSCustomObject]@{}
        foreach ($key in @($Stats.Keys)) {
            if ($key -eq '_batchIndexPath') {
                # Update batchIndexPath in the folder entry (new: pipeline index path)
                $matchedEntry | Add-Member -NotePropertyName 'batchIndexPath' `
                    -NotePropertyValue (([string]$Stats[$key]) -replace '\\', '/') -Force
                continue
            }
            if ($key -eq '_mainGalleryBatchPath') {
                $matchedEntry | Add-Member -NotePropertyName 'mainGalleryBatchPath' `
                    -NotePropertyValue (([string]$Stats[$key]) -replace '\\', '/') -Force
                continue
            }
            if ($key -eq '_isMain') {
                $matchedEntry | Add-Member -NotePropertyName 'isMain' `
                    -NotePropertyValue ([bool]$Stats[$key]) -Force
                continue
            }
            if ($key -eq '_galleryName') {
                $matchedEntry | Add-Member -NotePropertyName 'galleryName' `
                    -NotePropertyValue ([string]$Stats[$key]) -Force
                continue
            }
            if ($key -eq '_errorReportPaths') {
                $incomingRefs = @($Stats[$key] | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                if ($incomingRefs.Count -gt 0) {
                    if (-not ($matchedEntry.PSObject.Properties.Name -contains 'errorReports') -or $null -eq $matchedEntry.errorReports) {
                        $matchedEntry | Add-Member -NotePropertyName 'errorReports' -NotePropertyValue ([System.Collections.ArrayList]::new()) -Force
                    }
                    elseif ($matchedEntry.errorReports -isnot [System.Collections.ArrayList]) {
                        $existing = [System.Collections.ArrayList]::new()
                        foreach ($er in @($matchedEntry.errorReports)) {
                            if (-not [string]::IsNullOrWhiteSpace([string]$er)) {
                                [void]$existing.Add((([string]$er) -replace '\\', '/'))
                            }
                        }
                        $matchedEntry | Add-Member -NotePropertyName 'errorReports' -NotePropertyValue $existing -Force
                    }

                    foreach ($refPath in $incomingRefs) {
                        [void]$matchedEntry.errorReports.Add((([string]$refPath) -replace '\\', '/'))
                    }
                }
                continue
            }
            $statsObj | Add-Member -NotePropertyName $key -NotePropertyValue $Stats[$key] -Force
        }
        $matchedEntry | Add-Member -NotePropertyName 'stats' -NotePropertyValue $statsObj -Force
    }

    # Ensure batchIndexPath is always present on the folder entry (deterministic).
    $__batchIndexRel = (Get-RelativePath -BasePath $DestDir -TargetPath (script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline)) -replace '\\', '/'
    if (-not ($matchedEntry.PSObject.Properties.Name -contains 'batchIndexPath') -or
        [string]::IsNullOrWhiteSpace($matchedEntry.batchIndexPath)) {
        $matchedEntry | Add-Member -NotePropertyName 'batchIndexPath' -NotePropertyValue $__batchIndexRel -Force
    }

    # 4. Final layout: flatten media → dest/media/<subdir>[/<username>], source stays in place
    try {
        $__batchPath = script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline
        Invoke-PipelineFinalLayout `
            -StagingPath $effectivePath `
            -FlatMediaRoot $__completeRoots.FlatMediaRoot `
            -SourceRoot $__completeRoots.SourceRoot `
            -BatchJsonPath $__batchPath
    }
    catch { Write-Verbose "Complete-DestDir: Invoke-PipelineFinalLayout failed: $($_.Exception.Message)" }

    # 5. Persist global settings
    [void](Write-GlobalSettings -DestDir $DestDir -Settings $settings)

    # 6. Refresh the global batch at dest/batches/Global-Batch.json
    try { script:Write-GlobalBatch -DestDir $DestDir -Settings $settings }
    catch { Write-Verbose "Complete-DestDir: Write-GlobalBatch failed: $($_.Exception.Message)" }
}

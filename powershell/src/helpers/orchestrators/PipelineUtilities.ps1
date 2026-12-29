<#
.SYNOPSIS
    Shared orchestrator utility helpers for pipeline metadata and record handling.
.DESCRIPTION
    This file contains lightweight helpers used by orchestrator steps, including
    capability detection, step logging, batch record scoring, and temporary work
    directory allocation.
#>

# ---------------------------------------------------------------------------
# Get-PipelineCapabilities
#   Probes tool availability, computes pipeline capability flags, and emits the
#   AV-readiness log line — the three-step preamble every orchestrator repeats.
#   Throws if ExifTool is absent (hard requirement).  All other tools degrade
#   gracefully by returning $false on the corresponding capability flag.
# ---------------------------------------------------------------------------
function Get-PipelineCapabilities {
    <#
    .SYNOPSIS
        Returns a capabilities object for an orchestrator run and logs the AV status.
    .PARAMETER FunctionName
        The calling orchestrator name, used in the SecurityNotice log line.
    .PARAMETER SkipThumbnails
        When $true the CanEmbedThumbnails capability is forced to $false
        regardless of tool availability.
    .OUTPUTS
        PSCustomObject {
            CanConvertMov      : bool — ffmpeg present
            CanConvertStill    : bool — ImageMagick or ffmpeg present
            CanConvertRaw      : bool — RawTherapee present
            CanEmbedThumbnails : bool — exiftool + image/video tool + !SkipThumbnails
            DefenderAvailable  : bool — Windows Defender MpCmdRun usable
        }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FunctionName,
        [Parameter(Mandatory = $false)][bool]$SkipThumbnails = $false
    )

    if (-not (Test-ExifToolAvailable)) {
        throw 'ExifTool not available; run Install-MediaProcessing to install dependencies.'
    }

    $canConvertMov = [bool](Test-FFmpegAvailable)
    $canConvertStill = (Test-ImageMagickAvailable) -or $canConvertMov
    $canConvertRaw = [bool](Invoke-OptionalFunction -FunctionName 'Test-RawTherapeeAvailable')
    $canEmbedThumbnails = (-not $SkipThumbnails) -and ($canConvertStill -or (Test-LibVipsAvailable))

    Write-Verbose "Pipeline capabilities: ffmpeg=$canConvertMov; imagemagick=$(Test-ImageMagickAvailable); libvips=$(Test-LibVipsAvailable); rawtherapee=$canConvertRaw; thumbnails=$canEmbedThumbnails"

    $defenderAvailable = Test-DefenderAvailable
    if ($defenderAvailable) {
        Write-Verbose "${FunctionName}: [AV] Windows Defender scan step enabled for this run."
    }
    else {
        Write-Verbose "${FunctionName}: [AV] Windows Defender scan unavailable on this host; AV step skipped."
    }

    return [PSCustomObject]@{
        CanConvertMov      = $canConvertMov
        CanConvertStill    = $canConvertStill
        CanConvertRaw      = $canConvertRaw
        CanEmbedThumbnails = $canEmbedThumbnails
        DefenderAvailable  = $defenderAvailable
    }
}

function Get-PipelineStepCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][int]$BaseCount = 9,
        [Parameter(Mandatory = $false)][object]$SkipDedup = $false,
        [Parameter(Mandatory = $false)][object]$SkipIntegrity = $false,
        [Parameter(Mandatory = $false)][object]$CanConvertMov = $false,
        [Parameter(Mandatory = $false)][object]$CanConvertStill = $false,
        [Parameter(Mandatory = $false)][object]$CanEmbedThumbnails = $false,
        [Parameter(Mandatory = $false)][object]$CanDetectArt = $false,
        [Parameter(Mandatory = $false)][object]$CanClassifyScene = $false,
        [Parameter(Mandatory = $false)][object]$CanDetectOutfits = $false,
        [Parameter(Mandatory = $false)][object]$CanConvertRaw = $false,
        [Parameter(Mandatory = $false)][object]$DetectBlur = $false,
        [Parameter(Mandatory = $false)][object]$DefenderAvailable = $false,
        [Parameter(Mandatory = $false)][object]$SkipNsfwDetection = $false,
        # Post-chunk steps only present when a DestDir is active
        [Parameter(Mandatory = $false)][object]$HasDestDir = $false,
        [Parameter(Mandatory = $false)][object]$HasPrevLibBatch = $false
    )

    $count = [int]$BaseCount
    $SkipDedup = [bool]$SkipDedup
    $SkipIntegrity = [bool]$SkipIntegrity
    $CanConvertMov = [bool]$CanConvertMov
    $CanConvertStill = [bool]$CanConvertStill
    $CanEmbedThumbnails = [bool]$CanEmbedThumbnails
    $CanDetectArt = [bool]$CanDetectArt
    $CanClassifyScene = [bool]$CanClassifyScene
    $CanDetectOutfits = [bool]$CanDetectOutfits
    $CanConvertRaw = [bool]$CanConvertRaw
    $DetectBlur = [bool]$DetectBlur
    $DefenderAvailable = [bool]$DefenderAvailable
    $SkipNsfwDetection = [bool]$SkipNsfwDetection
    $HasDestDir = [bool]$HasDestDir
    $HasPrevLibBatch = [bool]$HasPrevLibBatch
    if (-not $SkipDedup) { $count++ }
    if (-not $SkipIntegrity) { $count += 2 }  # Repair-FileExtensions + Check-Integrity
    if ($CanConvertMov) { $count++ }
    if ($CanConvertStill) { $count++ }
    if ($CanEmbedThumbnails) { $count++ }
    if ($CanDetectArt) { $count++ }
    if ($CanClassifyScene) { $count++ }
    if ($CanDetectOutfits) { $count++ }
    if ($CanConvertRaw) { $count++ }
    if ($DetectBlur) { $count++ }
    if ($DefenderAvailable) { $count++ }
    if (-not $SkipNsfwDetection) { $count++ }
    if ($HasDestDir -and $HasPrevLibBatch) { $count++ }  # CrossLibraryDedup
    if ($HasDestDir) { $count++ }                        # FinalLayout
    return $count
}

function Invoke-OrchestratorStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FunctionName,
        [Parameter(Mandatory = $true)][ref]$StepIndex,
        [Parameter(Mandatory = $true)][int]$StepTotal,
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $false)][string]$Message,
        [Parameter(Mandatory = $false)][int]$BatchIndex,
        [Parameter(Mandatory = $false)][int]$BatchTotal,
        [Parameter(Mandatory = $false)][hashtable]$LogProperties,
        [Parameter(Mandatory = $false)][object]$ErrorReportHandle,
        [Parameter(Mandatory = $false)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string]$StepDescription,
        [Parameter(Mandatory = $false)][string]$Severity = 'Hard',
        [Parameter(Mandatory = $false)][bool]$ContinueOnError = $false,
        [Parameter(Mandatory = $false)][ScriptBlock]$ScriptBlock
    )

    if (-not $ScriptBlock) {
        throw 'Invoke-OrchestratorStep requires a script block. Supply a trailing { ... } block or the -ScriptBlock parameter.'
    }

    $StepIndex.Value++
    Advance-OrchestratorProgressBar

    if (-not $Message) {
        $Message = ('Step {0} of {1}: {2}' -f $StepIndex.Value, $StepTotal, $Action)
    }

    $logParams = [ordered]@{
        Level     = 'Info'
        EventType = 'StepStart'
        Function  = $FunctionName
        StepIndex = $StepIndex.Value
        StepTotal = $StepTotal
        Action    = $Action
        Message   = $Message
    }

    if ($null -ne $BatchIndex) { $logParams.BatchIndex = $BatchIndex }
    if ($null -ne $BatchTotal) { $logParams.BatchTotal = $BatchTotal }
    if ($LogProperties) {
        foreach ($key in $LogProperties.Keys) { $logParams[$key] = $LogProperties[$key] }
    }

    Write-ProcessingLog @logParams

    $stepStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        $result = & $ScriptBlock
        $stepStopwatch.Stop()
        $elapsedMs = [math]::Round($stepStopwatch.Elapsed.TotalMilliseconds, 2)
        Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function $FunctionName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action $Action -Outcome 'success' `
            -Message ("Completed step {0} of {1}: {2} ({3} ms)" -f $StepIndex.Value, $StepTotal, $Action, $elapsedMs)
        return $result
    }
    catch {
        $stepStopwatch.Stop()
        $elapsedMs = [math]::Round($stepStopwatch.Elapsed.TotalMilliseconds, 2)
        $errorText = $_.Exception.Message

        Write-ProcessingLog -Level 'Error' -EventType 'StepError' -Function $FunctionName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action $Action -Outcome 'error' `
            -Message ("Step failed ({0}/{1}): {2}. Error: {3}" -f $StepIndex.Value, $StepTotal, $Action, $errorText)

        Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function $FunctionName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action $Action -Outcome 'error' `
            -Message ("Completed step {0} of {1}: {2} ({3} ms, status=error)" -f $StepIndex.Value, $StepTotal, $Action, $elapsedMs)

        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity $Severity `
                -StepNumber $StepIndex.Value -StepDescription ($StepDescription ?? $Action) `
                -SourcePath $SourcePath -ErrorObject $_
        }

        if (-not $ContinueOnError) { throw }
    }
}

function Get-EstimatedProcessingBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][array]$FileRecords
    )

    [int64]$totalBytes = 0
    foreach ($record in $FileRecords) {
        if (-not $record) { continue }

        $usedBatchSize = $false
        if ($record.PSObject.Properties.Name -contains 'fileSizeBytes' -and $null -ne $record.fileSizeBytes) {
            try {
                $candidateBytes = [int64]$record.fileSizeBytes
                if ($candidateBytes -gt 0) {
                    $totalBytes += $candidateBytes
                    $usedBatchSize = $true
                }
            }
            catch { Write-Verbose "fileSizeBytes cast failed: $($_.Exception.Message)" }
        }

        if (-not $usedBatchSize -and $record.PSObject.Properties.Name -contains 'fileSizeInKb' -and $null -ne $record.fileSizeInKb) {
            try {
                $candidateKb = [double]$record.fileSizeInKb
                if ($candidateKb -gt 0) {
                    $totalBytes += [int64][math]::Ceiling($candidateKb * 1KB)
                    $usedBatchSize = $true
                }
            }
            catch { Write-Verbose "fileSizeInKb cast failed: $($_.Exception.Message)" }
        }

        if ($usedBatchSize) { continue }

        if ($record.PSObject.Properties.Name -contains 'resolvedPath' -and $record.resolvedPath -and (Test-Path -LiteralPath $record.resolvedPath)) {
            try {
                $totalBytes += (Get-Item -LiteralPath $record.resolvedPath -ErrorAction Stop).Length
            }
            catch { Write-Verbose "file size lookup failed for '$($record.resolvedPath)': $($_.Exception.Message)" }
        }
    }

    return $totalBytes
}

function Get-EffectiveGalleryName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Name,
        [Parameter(Mandatory = $true)][string]$InputPath
    )

    if (-not [string]::IsNullOrWhiteSpace($Name)) {
        return $Name
    }

    $pathToInspect = $InputPath
    try {
        $resolved = Resolve-Path -LiteralPath $InputPath -ErrorAction Stop
        if ($resolved) { $pathToInspect = $resolved.Path }
    }
    catch { Write-Verbose "Get-EffectiveGalleryName: Resolve-Path failed for '$InputPath': $($_.Exception.Message)" }

    if (-not [string]::IsNullOrWhiteSpace($pathToInspect) -and $pathToInspect.ToLower().EndsWith('.zip')) {
        return [System.IO.Path]::GetFileNameWithoutExtension($pathToInspect)
    }

    return Split-Path -Path $pathToInspect -Leaf
}

function Get-RecordKey {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object]$Rec)

    $meta = if ($Rec.PSObject.Properties.Name -contains 'originalMeta') { $Rec.originalMeta } else { $null }
    $make = if ($meta -and $meta.PSObject.Properties.Name -contains 'Make') { [string]$meta.Make } else { '' }
    $model = if ($meta -and $meta.PSObject.Properties.Name -contains 'Model') { [string]$meta.Model } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($make) -and -not [string]::IsNullOrWhiteSpace($model)) {
        return "device:$make|$model"
    }
    $source = Get-MediaSource -OriginalMeta $meta -FileName $Rec.originalFileName
    return "source:$source"
}

function Get-RecordDateTime {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object]$Rec)

    $ext = [System.IO.Path]::GetExtension($Rec.resolvedPath).TrimStart('.').ToLowerInvariant()
    try { return Get-BestExifDate -Rec $Rec -ExtLower $ext } catch { return $null }
}

function Get-FieldValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Rec,
        [Parameter(Mandatory = $true)][string]$Field
    )

    if ($Rec.PSObject.Properties.Name -contains 'pendingMeta' -and $Rec.pendingMeta) {
        if ($Rec.pendingMeta -is [System.Collections.IDictionary]) {
            if ($Rec.pendingMeta.Contains($Field)) { return $Rec.pendingMeta[$Field] }
        }
        elseif ($Rec.pendingMeta.PSObject.Properties.Match($Field).Count -gt 0) {
            return $Rec.pendingMeta.PSObject.Properties[$Field].Value
        }
    }

    if ($Rec.PSObject.Properties.Name -contains 'updatedMeta' -and $Rec.updatedMeta) {
        if ($Rec.updatedMeta -is [System.Collections.IDictionary]) {
            if ($Rec.updatedMeta.Contains($Field)) { return $Rec.updatedMeta[$Field] }
        }
        elseif ($Rec.updatedMeta.PSObject.Properties.Match($Field).Count -gt 0) {
            return $Rec.updatedMeta.PSObject.Properties[$Field].Value
        }
    }

    if ($Rec.PSObject.Properties.Name -contains 'originalMeta' -and $Rec.originalMeta) {
        if ($Rec.originalMeta -is [System.Collections.IDictionary]) {
            if ($Rec.originalMeta.Contains($Field)) { return $Rec.originalMeta[$Field] }
        }
        elseif ($Rec.originalMeta.PSObject.Properties.Match($Field).Count -gt 0) {
            return $Rec.originalMeta.PSObject.Properties[$Field].Value
        }
    }

    return $null
}

function Get-RecordRichnessScore {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object]$Rec)

    $fields = @(
        'DateTimeOriginal','CreateDate','MediaCreateDate','OffsetTimeOriginal',
        'GPSLatitude','GPSLongitude','XMP:Creator','IPTC:By-line',
        'XMP:Description','IPTC:Caption-Abstract','LensModel','FocalLengthIn35mmFormat'
    )
    $score = 0
    foreach ($field in $fields) {
        $value = Get-FieldValue -Rec $Rec -Field $field
        if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) { $score += 1 }
    }
    if ($Rec.PSObject.Properties.Name -contains 'pendingKeywords' -and $Rec.pendingKeywords) { $score += $Rec.pendingKeywords.Count }
    return $score
}

function Add-BackfilledField {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Rec,
        [Parameter(Mandatory = $true)][string]$FieldName
    )

    if ((-not ($Rec.PSObject.Properties.Name -contains 'backfilledFields')) -or $null -eq $Rec.backfilledFields) {
        $Rec | Add-Member -NotePropertyName 'backfilledFields' -NotePropertyValue ([System.Collections.Generic.List[string]]::new()) -Force
    }
    if (-not $Rec.backfilledFields.Contains($FieldName)) { $Rec.backfilledFields.Add($FieldName) | Out-Null }
}

function Allocate-OrchestratorTempWorkDir {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][PSCustomObject]$OuterTempAlloc,
        [Parameter(Mandatory = $false)][string]$SourcePath,
        [Parameter(Mandatory = $true)][long]$RequiredBytes,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $true)][string]$SectionName,
        [Parameter(Mandatory = $false)][bool]$AllowFallbackLocal = $true,
        [Parameter(Mandatory = $false)][long]$ModelReserveBytes = 0
    )

    $result = [PSCustomObject]@{
        TempWorkDir   = $null
        InnerTempAlloc = $null
        SrcOnRamDisk  = $false
    }

    if ($OuterTempAlloc -and $OuterTempAlloc.Success -and $OuterTempAlloc.TempPath) {
        if (-not [string]::IsNullOrWhiteSpace($SourcePath)) {
            try {
                $outerRoot = [System.IO.Path]::GetPathRoot($OuterTempAlloc.TempPath).TrimEnd('\', '/')
                $srcRoot = [System.IO.Path]::GetPathRoot($SourcePath).TrimEnd('\', '/')
                if ($outerRoot -and $srcRoot -and $outerRoot.Equals($srcRoot, [StringComparison]::OrdinalIgnoreCase)) {
                    $result.SrcOnRamDisk = $true
                }
            }
            catch { Write-Verbose "Allocate-OrchestratorTempWorkDir: root comparison failed: $_" }
        }
    }

    if (-not $result.SrcOnRamDisk -and $OuterTempAlloc -and $OuterTempAlloc.Success -and $OuterTempAlloc.TempPath) {
        try {
            $outerFree = Get-AvailableSpace -Path $OuterTempAlloc.TempPath
            if ($null -ne $outerFree -and $outerFree -ge ($RequiredBytes * 1.5)) {
                $result.TempWorkDir = [System.IO.Path]::Combine($OuterTempAlloc.TempPath, $SectionName)
                if (-not (Test-Path -LiteralPath $result.TempWorkDir)) {
                    New-Item -Path $result.TempWorkDir -ItemType Directory -Force | Out-Null
                }
            }
        }
        catch { Write-Verbose "Allocate-OrchestratorTempWorkDir: outer disk check failed: $_" }
    }

    if (-not $result.SrcOnRamDisk -and -not $result.TempWorkDir -and $AllowFallbackLocal) {
        try {
            # When an outer RAM disk is already active, never allocate a new RAM disk for this
            # section — the recycling logic in New-ProcessingTempFolder would destroy the outer
            # disk (which may hold the extracted source data) to reclaim space for the new one.
            # Force a local-disk fallback by passing the outer temp path root or $env:TEMP as
            # BaseTempPath; New-ProcessingTempFolder returns immediately for an explicit path
            # without touching any RAM disk.
            $safeFallbackBase = $null
            if ($OuterTempAlloc -and $OuterTempAlloc.Success -and $OuterTempAlloc.RamDiskCreated) {
                $localBase = if ($TempPath -and -not ($TempPath -match '^[A-Z]:\\MediaConverterTemp')) { $TempPath } else { $env:TEMP }
                $safeFallbackBase = Join-Path $localBase ("OrcTemp_${SectionName}_$PID")
                try { New-Item -Path $safeFallbackBase -ItemType Directory -Force | Out-Null }
                catch { Write-Verbose "Allocate-OrchestratorTempWorkDir: could not create local fallback dir '$safeFallbackBase': $_" }
            }
            $innerAlloc = Get-ProcessingTempAllocation -RequiredBytes $RequiredBytes -BaseTempPath $safeFallbackBase -AllowFallbackLocal -ModelReserveBytes $ModelReserveBytes
            if ($innerAlloc -and $innerAlloc.Success -and -not $innerAlloc.InPlace -and $innerAlloc.TempPath) {
                $result.InnerTempAlloc = $innerAlloc
                $result.TempWorkDir = $innerAlloc.TempPath
            }
        }
        catch { Write-Verbose "Allocate-OrchestratorTempWorkDir: inner allocation failed: $_" }
    }

    return $result
}

function Allocate-GalleryProcessingTemp {
    <#
    .SYNOPSIS
        Allocates a temp/RAM-disk working area for gallery chunk processing.
    .PARAMETER ExistingTempAlloc
        When non-null, returned unchanged — enables reuse across ZIP extraction + chunk loop.
    .PARAMETER EstimatedProcessingBytes
        Total estimated bytes to process. Used to size the RAM disk request.
    .PARAMETER TempPath
        Optional explicit override path (bypasses RAM disk selection).
    .OUTPUTS
        PSCustomObject { Success, TempPath, RamDiskCreated, InPlace, DiskType }.
    .NOTES
        Caps the RAM disk request at 4 GB regardless of dataset size.
        Falls back to in-place (InPlace=$true, TempPath=$null) when allocation fails.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $false)][pscustomobject]$ExistingTempAlloc,
        [Parameter(Mandatory = $true)][int64]$EstimatedProcessingBytes,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][long]$ModelReserveBytes = 0
    )

    if ($ExistingTempAlloc) { return $ExistingTempAlloc }

    $requestedBytes = [Math]::Min($EstimatedProcessingBytes, 4GB)
    if ($requestedBytes -le 0) { $requestedBytes = 512MB }

    $alloc = Allocate-OrchestratorTempWorkDir `
        -RequiredBytes $requestedBytes `
        -TempPath $TempPath `
        -SectionName 'gallery' `
        -AllowFallbackLocal $true `
        -ModelReserveBytes $ModelReserveBytes

    if ($alloc.TempWorkDir) {
        return [pscustomobject]@{
            Success = $true
            TempPath = $alloc.TempWorkDir
            RamDiskCreated = $false
            InPlace = $false
            DiskType = 'local temp'
        }
    }

    return [pscustomobject]@{
        Success = $true
        TempPath = $null
        RamDiskCreated = $false
        InPlace = $true
        DiskType = 'in-place'
    }
}

# ---------------------------------------------------------------------------
# New-PipelineBatch
#   Creates a new pipeline batch file at <DestDir>/batches/<pipeline>/<pipeline>-Batch.json
#   with the initial structure and writes it to disk.
# ---------------------------------------------------------------------------
function New-PipelineBatch {
    [CmdletBinding(SupportsShouldProcess=$true)]
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $true)][datetime]$RunAt,
        [Parameter(Mandatory = $true)][hashtable]$PipelineSettings,
        [Parameter(Mandatory = $true)][string]$LogFilePath,
        [Parameter(Mandatory = $true)][string]$ErrorJsonPath
    )

    $batchPath = script:Get-NextPipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline

    $batch = [PSCustomObject]@{
        schemaVersion  = '1.0'
        generatedAt    = script:Get-LocalTimestamp
        lastModifiedAt = script:Get-LocalTimestamp
        pipelineType   = $Pipeline
        runAt          = $RunAt.ToString('yyyy-MM-ddTHH:mm:ss') + (Get-Date -Date $RunAt).ToString('zzz').Replace(':', '')
        settings       = $PipelineSettings
        logs           = [PSCustomObject]@{
            logFile       = $LogFilePath
            errorJsonFile = $ErrorJsonPath
        }
        subBatches     = [System.Collections.ArrayList]::new()
        finalStats     = $null
    }

    if ($PSCmdlet.ShouldProcess($batchPath, 'Create new pipeline batch file')) {
        $null = Write-BatchJson -BatchObject $batch -Path $batchPath
    }

    return [PSCustomObject]@{
        BatchPath = $batchPath
        Batch     = $batch
    }
}

# ---------------------------------------------------------------------------
# Complete-PipelineBatch
#   Updates the pipeline batch with finishedAt and finalStats, then writes it.
# ---------------------------------------------------------------------------
function Complete-PipelineBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$PipelineBatchResult,
        [Parameter(Mandatory = $true)][datetime]$FinishedAt,
        [Parameter(Mandatory = $true)][hashtable]$FinalStats
    )

    $PipelineBatchResult.Batch | Add-Member -NotePropertyName 'finishedAt' -NotePropertyValue ($FinishedAt.ToString('yyyy-MM-ddTHH:mm:ss') + (Get-Date -Date $FinishedAt).ToString('zzz').Replace(':', '')) -Force
    $PipelineBatchResult.Batch | Add-Member -NotePropertyName 'finalStats' -NotePropertyValue $FinalStats -Force
    $PipelineBatchResult.Batch | Add-Member -NotePropertyName 'lastModifiedAt' -NotePropertyValue (script:Get-LocalTimestamp) -Force

    $null = Write-BatchJson -BatchObject $PipelineBatchResult.Batch -Path $PipelineBatchResult.BatchPath
}


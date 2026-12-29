<#
.SYNOPSIS
    Orchestrator pipeline engine and shared helper functions.
.DESCRIPTION
    Contains Invoke-MediaPipeline plus parameter resolution and utility helpers
    used by orchestrator pipelines such as Replay-SnapchatMedia and Repair-InstagramMedia.
#>

function Invoke-PipelineDedupAndIntegritySteps {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $true)][ref]$BatchJsonPath,
        [Parameter(Mandatory = $false)]$Batch = $null,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $true)][string]$CorruptFolder,
        [Parameter(Mandatory = $false)][hashtable]$ExistingHashes,
        [Parameter(Mandatory = $true)][bool]$SkipDedup,
        [Parameter(Mandatory = $true)][bool]$SkipIntegrity,
        [Parameter(Mandatory = $true)][ref]$StepIndex,
        [Parameter(Mandatory = $true)][int]$StepTotal,
        [Parameter(Mandatory = $true)][int]$StepBarTotal,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $true)][ref]$Cancelled,
        [Parameter(Mandatory = $false)][string]$CallerName = 'Invoke-MediaPipeline',
        [Parameter(Mandatory = $false)][pscustomobject]$ErrorReportHandle = $null
    )

    if (-not $SkipDedup) {
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Find-MediaDuplicates' `
            -Message ('Step {0} of {1}: Find-MediaDuplicates' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Find-MediaDuplicates' -Total $StepBarTotal
        try {
            $r = Find-MediaDuplicates -Path $WorkDir -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -DuplicatesFolder $DuplicatesFolder -ExistingHashes $ExistingHashes
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            if ($null -ne $ExistingHashes -and $r.PSObject.Properties.Name -contains 'HashMap' -and $r.HashMap) {
                $ExistingHashes.Clear()
                foreach ($kv in $r.HashMap.GetEnumerator()) { $ExistingHashes[$kv.Key] = $kv.Value }
            }
            $Stats['DuplicatesFound'] += $r.DuplicatesFound
            $Stats['Errors'] += $r.Errors
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Find-MediaDuplicates' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Find-MediaDuplicates failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Find-MediaDuplicates' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return }

    if (-not $SkipIntegrity) {
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Repair-FileExtensions' `
            -Message ('Step {0} of {1}: Repair-FileExtensions' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Repair-FileExtensions' -Total $StepBarTotal
        try {
            $r = Repair-FileExtensions -Path $WorkDir
            if ($r) {
                $Stats['ExtensionsFixed'] = ($Stats['ExtensionsFixed'] -as [int]) + ($r.Fixed -as [int])
                $Stats['Errors'] += $r.Errors
                if ($r.Fixed -gt 0 -and $BatchJsonPath.Value) {
                    # Filenames changed — invalidate the batch so downstream steps re-scan
                    $BatchJsonPath.Value = $null
                }
                if ($null -ne $ErrorReportHandle) {
                    Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                        -StepNumber $StepIndex.Value -StepDescription 'Repair-FileExtensions' `
                        -SourcePath $WorkDir -Result $r
                }
            }
        }
        catch {
            Write-Verbose "${CallerName}: Repair-FileExtensions failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Repair-FileExtensions' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }

        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Check-Integrity' `
            -Message ('Step {0} of {1}: Check-Integrity' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Check-Integrity' -Total $StepBarTotal
        try {
            $extFixed = if ($Stats -and $Stats.ContainsKey('ExtensionsFixed')) { [int]$Stats['ExtensionsFixed'] } else { 0 }
            $r = Check-Integrity -Path $WorkDir -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -CorruptFolder $CorruptFolder -ExtensionsFixed $extFixed
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['CorruptDetected'] += $r.CorruptFiles
            $Stats['Errors'] += $r.Errors
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Check-Integrity' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Check-Integrity failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Check-Integrity' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }
}

function Invoke-PipelineRenameSteps {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ref]$BatchJsonPath,
        [Parameter(Mandatory = $false)]$Batch = $null,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $true)][ref]$StepIndex,
        [Parameter(Mandatory = $true)][int]$StepTotal,
        [Parameter(Mandatory = $true)][int]$StepBarTotal,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $true)][ref]$Cancelled,
        [Parameter(Mandatory = $false)][string]$CallerName = 'Invoke-MediaPipeline',
        [Parameter(Mandatory = $false)][pscustomobject]$ErrorReportHandle = $null
    )

    $null = $Batch   # Rename steps use BatchJsonPath directly; Batch ref kept for API consistency.
    foreach ($renameStep in @(
        [PSCustomObject]@{ Action = 'Rename-Photos';      Label = 'Rename-Photos'      },
        [PSCustomObject]@{ Action = 'Rename-Screenshots'; Label = 'Rename-Screenshots' },
        [PSCustomObject]@{ Action = 'Rename-Videos';      Label = 'Rename-Videos'      },
        [PSCustomObject]@{ Action = 'Rename-LivePhotos';  Label = 'Rename-LivePhotos'  }
    )) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action $renameStep.Action `
            -Message ('Step {0} of {1}: {2}' -f $StepIndex.Value, $StepTotal, $renameStep.Action)
        Initialize-StepProgressBar -Label $renameStep.Label -Total $StepBarTotal

        try {
            switch ($renameStep.Action) {
                'Rename-Photos' {
                    $r = Rename-Photos -BatchJsonPath $BatchJsonPath.Value
                    if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
                    if ($null -ne $r -and $r.PSObject.Properties.Name -contains 'Renamed') { $Stats['PhotosRenamed'] += $r.Renamed }
                }
                'Rename-Screenshots' {
                    $r = Rename-Screenshots -BatchJsonPath $BatchJsonPath.Value -BasePath $WorkDir
                    if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
                    $Stats['ScreenshotsRenamed'] += $r.Renamed
                }
                'Rename-Videos' {
                    $r = Rename-Videos -BatchJsonPath $BatchJsonPath.Value -VideoSeqDigits 2
                    if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
                    if ($null -ne $r -and $r.PSObject.Properties.Name -contains 'Renamed') { $Stats['VideosRenamed'] += $r.Renamed }
                }
                'Rename-LivePhotos' {
                    $r = Rename-LivePhotos -BatchJsonPath $BatchJsonPath.Value -BasePath $WorkDir
                    if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
                    if ($null -ne $r -and $r.PSObject.Properties.Name -contains 'Renamed') { $Stats['LivePhotosRenamed'] += $r.Renamed }
                    $Stats['LivePhotosPaired'] += $r.Paired
                }
            }
            $Stats['Errors'] += $r.Errors
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription $renameStep.Action `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: $($renameStep.Action) failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription $renameStep.Action `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }
}

function Invoke-PipelineAnalysisSteps {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][ref]$BatchJsonPath,
        [Parameter(Mandatory = $false)]$Batch = $null,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $true)][ref]$StepIndex,
        [Parameter(Mandatory = $true)][int]$StepTotal,
        [Parameter(Mandatory = $true)][int]$StepBarTotal,
        [Parameter(Mandatory = $true)][ref]$Cancelled,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState,
        [Parameter(Mandatory = $false)][bool]$CanClassifyScene = $false,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$SceneProvider = 'auto',
        [Parameter(Mandatory = $false)][int]$SceneThrottleLimit = 0,
        [Parameter(Mandatory = $false)][bool]$DetectBlur = $false,
        [Parameter(Mandatory = $false)][bool]$SkipGeocoding = $false,
        [Parameter(Mandatory = $false)][bool]$CanDetectArt = $false,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$ArtProvider = 'auto',
        [Parameter(Mandatory = $false)][int]$ArtThrottleLimit = 0,
        [Parameter(Mandatory = $false)][bool]$CanDetectOutfits = $false,
        [Parameter(Mandatory = $false)][bool]$SkipNsfwDetection = $false,
        [Parameter(Mandatory = $false)][string]$FrameTempPath,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'gallery',
        [Parameter(Mandatory = $false)][pscustomobject]$ErrorReportHandle = $null,
        [Parameter(Mandatory = $false)][string]$CallerName = 'Invoke-MediaPipeline'
    )

    $enrichBatchPath = $BatchJsonPath.Value

    if ($DetectBlur) {
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Detect-BlurImages' `
            -Message ('Step {0} of {1}: Detect-BlurImages' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Detect-BlurImages' -Total $StepBarTotal
        try {
            $r = Detect-BlurImages -BatchJsonPath $BatchJsonPath.Value -Batch $Batch
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath; $enrichBatchPath = $r.BatchJsonPath }
            $Stats['BlurRejects'] = ($Stats['BlurRejects'] -as [int]) + ($r.Unrecoverable -as [int])
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-BlurImages' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Detect-BlurImages failed — $($_.Exception.Message)"
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-BlurImages' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Find-NearDuplicates' `
        -Message ('Step {0} of {1}: Find-NearDuplicates' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Find-NearDuplicates' -Total $StepBarTotal
    try {
        $r = Find-NearDuplicates -Path $WorkDir -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -DuplicatesFolder $DuplicatesFolder
        if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath; $enrichBatchPath = $r.BatchJsonPath }
        $Stats['NearDuplicatesFound'] = ($Stats['NearDuplicatesFound'] -as [int]) + ($r.NearDuplicatesFound -as [int])
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Find-NearDuplicates' `
                -SourcePath $WorkDir -Result $r
        }
    }
    catch {
        Write-Verbose "${CallerName}: Find-NearDuplicates failed — $($_.Exception.Message)"
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Find-NearDuplicates' `
                -SourcePath $WorkDir -ErrorObject $_
        }
    }

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }

    if ($CanClassifyScene) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }

        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Classify-SceneMedia' `
            -Message ('Step {0} of {1}: Classify-SceneMedia' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Classify-SceneMedia' -Total $stepBarTotal
        try {
            $r = Classify-SceneMedia -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -Provider $SceneProvider -ThrottleLimit $SceneThrottleLimit -ModelReadyState $ModelReadyState
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['SceneClassified'] = ($Stats['SceneClassified'] -as [int]) + ($r.Classified -as [int])
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Classify-SceneMedia' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Classify-SceneMedia failed — $($_.Exception.Message)"
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Classify-SceneMedia' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if ($CanDetectArt) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Detect-ArtMedia' `
            -Message ('Step {0} of {1}: Detect-ArtMedia' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Detect-ArtMedia' -Total $stepBarTotal
        try {
            $r = Detect-ArtMedia -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -Pipeline $Pipeline -Provider $ArtProvider -ThrottleLimit $ArtThrottleLimit -ModelReadyState $ModelReadyState
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['ArtDetected'] = ($Stats['ArtDetected'] ?? 0) + $r.Art
            $Stats['MemeDetected'] = ($Stats['MemeDetected'] ?? 0) + $r.Meme
            $Stats['BorderlineDetected'] = ($Stats['BorderlineDetected'] ?? 0) + $r.Borderline
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-ArtMedia' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Detect-ArtMedia failed — $($_.Exception.Message)"
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-ArtMedia' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if ($CanDetectOutfits) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Detect-OutfitMedia' `
            -Message ('Step {0} of {1}: Detect-OutfitMedia' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Detect-OutfitMedia' -Total $stepBarTotal
        try {
            $r = Detect-OutfitMedia -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -Pipeline $Pipeline -ModelReadyState $ModelReadyState
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['OutfitsDetected'] = ($Stats['OutfitsDetected'] ?? 0) + $r.Outfit
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-OutfitMedia' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Detect-OutfitMedia failed — $($_.Exception.Message)"
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-OutfitMedia' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if (-not $SkipNsfwDetection) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Detect-NsfwImages' `
            -Message ('Step {0} of {1}: Detect-NsfwImages' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Detect-NsfwImages' -Total $stepBarTotal
        try {
            $nsfwArgs = @{ Path = $WorkDir; BatchJsonPath = $BatchJsonPath.Value; Batch = $Batch }
            if ($null -ne $FrameTempPath -and -not [string]::IsNullOrWhiteSpace($FrameTempPath)) { $nsfwArgs.FrameTempPath = $FrameTempPath }
            if ($null -ne $ModelReadyState) { $nsfwArgs.ModelReadyState = $ModelReadyState }
            $r = Detect-NsfwImages @nsfwArgs
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-NsfwImages' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Detect-NsfwImages failed — $($_.Exception.Message)"
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-NsfwImages' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Enrich-MediaMetadata' `
        -Message ('Step {0} of {1}: Enrich-MediaMetadata' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Enrich-MediaMetadata' -Total $stepBarTotal
    $enrichBatchPath = $null
    try {
        $enrichArgs = @{ BatchJsonPath = $BatchJsonPath.Value; Path = $WorkDir; Batch = $Batch }
        if ($SkipGeocoding) { $enrichArgs.SkipGeocoding = $true }
        if ($null -ne $ErrorReportHandle) { $enrichArgs.ErrorReportHandle = $ErrorReportHandle }
        $r = Enrich-MediaMetadata @enrichArgs
        $Stats['MetadataEnriched'] += $r.Enriched
        $Stats['Errors'] += $r.Errors
        $enrichBatchPath = $r.BatchJsonPath
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Enrich-MediaMetadata' `
                -SourcePath $WorkDir -Result $r
        }
    }
    catch {
        Write-Verbose "${CallerName}: Enrich-MediaMetadata failed — $($_.Exception.Message)"
        $Stats['Errors']++
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Enrich-MediaMetadata' `
                -SourcePath $WorkDir -ErrorObject $_
        }
    }

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }

    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Invoke-AiEnrichment' `
        -Message ('Step {0} of {1}: Invoke-AiEnrichment' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Invoke-AiEnrichment' -Total $StepBarTotal
    try {
        $r = Invoke-AiEnrichment -Path $WorkDir -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -ModelReadyState $ModelReadyState
        if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath; $enrichBatchPath = $r.BatchJsonPath }
        $Stats['AiEnriched'] = ($Stats['AiEnriched'] -as [int]) + ($r.Enriched -as [int])
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Invoke-AiEnrichment' `
                -SourcePath $WorkDir -Result $r
        }
    }
    catch {
        Write-Verbose "${CallerName}: Invoke-AiEnrichment failed — $($_.Exception.Message)"
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Invoke-AiEnrichment' `
                -SourcePath $WorkDir -ErrorObject $_
        }
    }

    return [PSCustomObject]@{ BatchJsonPath = $BatchJsonPath.Value; EnrichBatchPath = $enrichBatchPath }
}

function Invoke-PipelineWriteAndConversionSteps {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ref]$BatchJsonPath,
        [Parameter(Mandatory = $false)]$Batch = $null,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $true)][ref]$StepIndex,
        [Parameter(Mandatory = $true)][int]$StepTotal,
        [Parameter(Mandatory = $true)][int]$StepBarTotal,
        [Parameter(Mandatory = $true)][ref]$Cancelled,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $false)][object]$GpuSettings,
        [Parameter(Mandatory = $false)][string]$WriteBackRoot,
        [Parameter(Mandatory = $false)][string[]]$VideoEncoderPreference,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit,
        [Parameter(Mandatory = $false)][bool]$SkipJpegReencode = $false,
        [Parameter(Mandatory = $false)][bool]$SkipWebPReencode = $false,
        [Parameter(Mandatory = $false)][bool]$SkipPngReencode = $false,
        [Parameter(Mandatory = $false)][bool]$CanEmbedThumbnails = $false,
        [Parameter(Mandatory = $false)][bool]$CanConvertMov = $false,
        [Parameter(Mandatory = $false)][bool]$CanConvertStill = $false,
        [Parameter(Mandatory = $false)][bool]$CanDetectArt = $false,
        [Parameter(Mandatory = $false)][bool]$SkipNsfwDetection = $false,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'gallery',
        [Parameter(Mandatory = $false)][string]$CallerName = 'Invoke-MediaPipeline',
        [Parameter(Mandatory = $false)][pscustomobject]$ErrorReportHandle = $null
    )

    $enrichBatchPath = $null

    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Write-MediaMetadata' `
        -Message ('Step {0} of {1}: Write-MediaMetadata' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Write-MediaMetadata' -Total $StepBarTotal
    $wmPath = if ($enrichBatchPath) { $enrichBatchPath } else { $BatchJsonPath.Value }
    if ($wmPath) {
        try {
            $r = Write-MediaMetadata -BatchJsonPath $wmPath -Batch $Batch -Path $WorkDir -BuildSidecar $false
            $Stats['Errors'] += $r.Errors
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Write-MediaMetadata' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Write-MediaMetadata failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Write-MediaMetadata' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }

    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Sync-StackMetadata' `
        -Message ('Step {0} of {1}: Sync-StackMetadata' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Sync-StackMetadata' -Total $StepBarTotal
    try {
        $r = Sync-StackMetadata -Path $WorkDir -BatchJsonPath $BatchJsonPath.Value -Batch $Batch
        if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
        $Stats['StackMetadataSynced'] = ($Stats['StackMetadataSynced'] -as [int]) + ($r.Synced -as [int])
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Sync-StackMetadata' `
                -SourcePath $WorkDir -Result $r
        }
    }
    catch {
        Write-Verbose "${CallerName}: Sync-StackMetadata failed — $($_.Exception.Message)"
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Sync-StackMetadata' `
                -SourcePath $WorkDir -ErrorObject $_
        }
    }

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }

    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Invoke-SessionBackfill' `
        -Message ('Step {0} of {1}: Invoke-SessionBackfill' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Invoke-SessionBackfill' -Total $StepBarTotal
    try {
        $r = Invoke-SessionBackfill -Path $WorkDir -BatchJsonPath $BatchJsonPath.Value -Batch $Batch
        if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
        $Stats['SessionBackfilled'] = ($Stats['SessionBackfilled'] -as [int]) + ($r.Backfilled -as [int])
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Invoke-SessionBackfill' `
                -SourcePath $WorkDir -Result $r
        }
    }
    catch {
        Write-Verbose "${CallerName}: Invoke-SessionBackfill failed — $($_.Exception.Message)"
        $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Invoke-SessionBackfill' `
                -SourcePath $WorkDir -ErrorObject $_
        }
    }

    if ($CanEmbedThumbnails) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Add-EmbeddedThumbnail' `
            -Message ('Step {0} of {1}: Add-EmbeddedThumbnail' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Add-EmbeddedThumbnail' -Total $StepBarTotal
        try {
            $thumbArgs = @{ Path = $WorkDir; BatchJsonPath = $BatchJsonPath.Value; Batch = $Batch }
            if ($null -ne $GpuSettings) { $thumbArgs.GpuSettings = $GpuSettings }
            if ($null -ne $ErrorReportHandle) { $thumbArgs.ErrorReportHandle = $ErrorReportHandle }
            $r = Add-EmbeddedThumbnail @thumbArgs
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['ThumbnailsEmbedded'] += $r.EmbeddedImages + $r.EmbeddedVideos
            $Stats['Errors'] += $r.Failed
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Add-EmbeddedThumbnail' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Add-EmbeddedThumbnail failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Add-EmbeddedThumbnail' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if ($CanConvertMov) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Convert-MovToMp4' `
            -Message ('Step {0} of {1}: Convert-MovToMp4' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Convert-MovToMp4' -Total $StepBarTotal
        try {
            $convArgs = @{ Path = $WorkDir; BatchJsonPath = $BatchJsonPath.Value; Batch = $Batch; DeleteOriginal = $true; SkipPassthrough = $true; SkipInternalCopy = $true }
            if ($WriteBackRoot) { $convArgs.DestDir = $WriteBackRoot }
            if ($null -ne $GpuSettings) { $convArgs.GpuSettings = $GpuSettings }
            if ($null -ne $VideoEncoderPreference -and $VideoEncoderPreference.Count -gt 0) {
                $convArgs.VideoEncoderPreference = $VideoEncoderPreference
            }
            $r = Convert-MovToMp4 @convArgs
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['Converted'] += $r.Converted
            if ($Stats.Contains('MovBytesSaved')) { $Stats['MovBytesSaved'] += $r.BytesSaved }
            $Stats['Errors'] += $r.Errors
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Convert-MovToMp4' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Convert-MovToMp4 failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Convert-MovToMp4' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if ($CanConvertStill) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Convert-StillMedia' `
            -Message ('Step {0} of {1}: Convert-StillMedia' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Convert-StillMedia' -Total $StepBarTotal
        try {
            $stillArgs = @{ Path = $WorkDir; BatchJsonPath = $BatchJsonPath.Value; Batch = $Batch; DeleteOriginal = $true; ThrottleLimit = $ThrottleLimit; SkipPassthrough = $true; SkipJpegReencode = $SkipJpegReencode; SkipWebPReencode = $SkipWebPReencode; SkipPngReencode = $SkipPngReencode }
            if ($WriteBackRoot) { $stillArgs.DestDir = $WriteBackRoot }
            $r = Convert-StillMedia @stillArgs
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['StillConverted'] += $r.Converted
            if ($Stats.Contains('StillBytesSaved')) { $Stats['StillBytesSaved'] += $r.BytesSaved }
            $Stats['Errors'] += $r.Errors
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Convert-StillMedia' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Convert-StillMedia failed — $($_.Exception.Message)"
            $Stats['Errors']++
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Convert-StillMedia' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    if ($CanDetectArt) {
        if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath.Value }
        $StepIndex.Value++
        Advance-OrchestratorProgressBar
        Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
            -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Detect-ArtMedia' `
            -Message ('Step {0} of {1}: Detect-ArtMedia' -f $StepIndex.Value, $StepTotal)
        Initialize-StepProgressBar -Label 'Detect-ArtMedia' -Total $StepBarTotal
        try {
            $r = Detect-ArtMedia -BatchJsonPath $BatchJsonPath.Value -Batch $Batch -Pipeline $Pipeline
            if ($r.BatchJsonPath) { $BatchJsonPath.Value = $r.BatchJsonPath }
            $Stats['ArtDetected']        = ($Stats['ArtDetected'] ?? 0) + $r.Art
            $Stats['MemeDetected']       = ($Stats['MemeDetected'] ?? 0) + $r.Meme
            $Stats['BorderlineDetected'] = ($Stats['BorderlineDetected'] ?? 0) + $r.Borderline
            $Stats['Errors']             = ($Stats['Errors'] -as [int]) + ($r.Errors -as [int])
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-ArtMedia' `
                    -SourcePath $WorkDir -Result $r
            }
        }
        catch {
            Write-Verbose "${CallerName}: Detect-ArtMedia failed — $($_.Exception.Message)"
            $Stats['Errors'] = ($Stats['Errors'] -as [int]) + 1
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                    -StepNumber $StepIndex.Value -StepDescription 'Detect-ArtMedia' `
                    -SourcePath $WorkDir -ErrorObject $_
            }
        }
    }

    $null = $SkipNsfwDetection  # reserved for future NSFW gating in this phase

    return $BatchJsonPath.Value
}

function Invoke-MediaPipeline {
    param(
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $false)][bool]$SkipDedup = $false,
        [Parameter(Mandatory = $false)][bool]$SkipIntegrity = $false,
        [Parameter(Mandatory = $false)][bool]$CanConvertMov = $false,
        [Parameter(Mandatory = $false)][bool]$CanConvertStill = $false,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder = 'Duplicates',
        [Parameter(Mandatory = $false)][string]$CorruptFolder = 'Corrupt',
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 1,
        [Parameter(Mandatory = $false)][bool]$SkipJpegReencode = $false,
        [Parameter(Mandatory = $false)][bool]$SkipWebPReencode = $false,
        [Parameter(Mandatory = $false)][bool]$SkipPngReencode = $false,
        [Parameter(Mandatory = $false)][bool]$SkipGeocoding = $false,
        [Parameter(Mandatory = $false)][bool]$CanEmbedThumbnails = $false,
        [Parameter(Mandatory = $false)][bool]$CanDetectArt = $false,
        [Parameter(Mandatory = $false)][bool]$CanClassifyScene = $false,
        [Parameter(Mandatory = $false)][bool]$CanDetectOutfits = $false,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$ArtProvider = 'auto',
        [Parameter(Mandatory = $false)][int]$ArtThrottleLimit = 0,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$SceneProvider = 'auto',
        [Parameter(Mandatory = $false)][int]$SceneThrottleLimit = 0,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'gallery',
        [Parameter(Mandatory = $false)][hashtable]$ExistingHashes = @{},
        [Parameter(Mandatory = $false)][hashtable]$Stats = @{},
        [Parameter(Mandatory = $false)][ref]$StepIndex,
        [Parameter(Mandatory = $false)][int]$StepTotal = 0,
        [Parameter(Mandatory = $false)][ref]$Cancelled,
        [Parameter(Mandatory = $false)][object]$GpuSettings = $null,
        [Parameter(Mandatory = $false)][string]$WriteBackRoot = $null,
        [Parameter(Mandatory = $false)][string[]]$VideoEncoderPreference = @(),
        [Parameter(Mandatory = $false)][bool]$SkipNsfwDetection = $false,
        [Parameter(Mandatory = $false)][bool]$DetectBlur = $false,
        [Parameter(Mandatory = $false)][string]$FrameTempPath = $null,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState = $null,
        [Parameter(Mandatory = $false)][string]$CallerName = 'Invoke-MediaPipeline',
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle = $null,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if ($StepIndex -is [System.Management.Automation.PSReference] -and $StepIndex.Value -is [System.Management.Automation.PSReference]) {
        $StepIndex = $StepIndex.Value
    }
    if ($Cancelled -is [System.Management.Automation.PSReference] -and $Cancelled.Value -is [System.Management.Automation.PSReference]) {
        $Cancelled = $Cancelled.Value
    }

    if ($Cancelled.Value) {
        Write-ProcessingLog -Level 'Error' -EventType 'PipelineSkipped' -Function $CallerName `
            -Message 'Invoke-MediaPipeline: pipeline steps skipped because cancellation was already signalled on entry.'
        return $BatchJsonPath
    }

    $stepBarTotal = 0
    $__pipelineBatch = $null
    $script:BatchCacheEnabled = $true
    try {
        try {
            if ($Batch -is [ref] -and $null -ne $Batch.Value) {
                $__pipelineBatch = $Batch.Value
            } else {
                $__pipelineBatch = Read-BatchJson -Path $BatchJsonPath
            }
            foreach ($__sf in $__pipelineBatch.folders) { if ($__sf -and $__sf.files) { $stepBarTotal += @($__sf.files).Count } }
        }
        catch { Write-Verbose "${CallerName}: Could not read batch for progress bar total — $($_.Exception.Message)" }
        if ($stepBarTotal -le 0 -and $__pipelineBatch -and @($__pipelineBatch.folders).Count -gt 0) {
            Write-ProcessingLog -Level 'Warning' -EventType 'SanityCheckWarning' -Function $CallerName `
                -Message "Invoke-MediaPipeline: batch has folders but 0 files — all pipeline steps will no-op. Check batch generation upstream."
        }
        if ($stepBarTotal -le 0) { $stepBarTotal = 1 }

        if ($null -ne $__pipelineBatch) {
            $__allPipelineFiles = [System.Collections.ArrayList]::new()
            foreach ($__sf in $__pipelineBatch.folders) {
                if ($__sf -and $__sf.files) { foreach ($__ff in $__sf.files) { [void]$__allPipelineFiles.Add($__ff) } }
            }
            $__needsMeta = @($__allPipelineFiles | Where-Object { $_ -and $null -eq $_.originalMeta })
            if ($__needsMeta.Count -gt 0) {
                Write-Verbose "${CallerName}: pre-populating metadata for $($__needsMeta.Count) file(s) before pipeline steps."
                try { Read-BatchChunkMetadata -BatchJsonPath $BatchJsonPath -Files $__needsMeta -Batch $__pipelineBatch | Out-Null }
                catch { Write-Verbose "${CallerName}: metadata pre-population failed — $($_.Exception.Message)" }
            }
        }

    Invoke-PipelineDedupAndIntegritySteps `
        -WorkDir $WorkDir `
        -BatchJsonPath ([ref]$BatchJsonPath) `
        -Batch ([ref]$__pipelineBatch) `
        -DuplicatesFolder $DuplicatesFolder `
        -CorruptFolder $CorruptFolder `
        -ExistingHashes $ExistingHashes `
        -SkipDedup:$SkipDedup `
        -SkipIntegrity:$SkipIntegrity `
        -StepIndex $StepIndex `
        -StepTotal $StepTotal `
        -StepBarTotal $stepBarTotal `
        -Stats $Stats `
        -Cancelled $Cancelled `
        -CallerName $CallerName `
        -ErrorReportHandle $ErrorReportHandle

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath }

    $StepIndex.Value++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function $CallerName `
        -StepIndex $StepIndex.Value -StepTotal $StepTotal -Action 'Repair-ExifMetadata' `
        -Message ('Step {0} of {1}: Repair-ExifMetadata' -f $StepIndex.Value, $StepTotal)
    Initialize-StepProgressBar -Label 'Repair-ExifMetadata' -Total $stepBarTotal
    try {
        $r = Repair-ExifMetadata -BatchJsonPath $BatchJsonPath -Batch ([ref]$__pipelineBatch) -Path $WorkDir -ThrottleLimit $ThrottleLimit
        $Stats['ExifRepaired'] += $r.Fixed
        $Stats['Errors'] += $r.Errors
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntriesFromResult -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Repair-ExifMetadata' `
                -SourcePath $WorkDir -Result $r
        }
    }
    catch {
        Write-Verbose "${CallerName}: Repair-ExifMetadata failed — $($_.Exception.Message)"
        $Stats['Errors']++
        if ($null -ne $ErrorReportHandle) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                -StepNumber $StepIndex.Value -StepDescription 'Repair-ExifMetadata' `
                -SourcePath $WorkDir -ErrorObject $_
        }
    }

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath }

    Invoke-PipelineRenameSteps `
        -BatchJsonPath ([ref]$BatchJsonPath) `
        -Batch ([ref]$__pipelineBatch) `
        -WorkDir $WorkDir `
        -StepIndex $StepIndex `
        -StepTotal $StepTotal `
        -StepBarTotal $stepBarTotal `
        -Stats $Stats `
        -Cancelled $Cancelled `
        -CallerName $CallerName `
        -ErrorReportHandle $ErrorReportHandle

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath }

    $analysisResult = Invoke-PipelineAnalysisSteps `
        -BatchJsonPath ([ref]$BatchJsonPath) `
        -Batch ([ref]$__pipelineBatch) `
        -WorkDir $WorkDir `
        -DuplicatesFolder $DuplicatesFolder `
        -StepIndex $StepIndex `
        -StepTotal $StepTotal `
        -StepBarTotal $stepBarTotal `
        -Cancelled $Cancelled `
        -Stats $Stats `
        -ModelReadyState $ModelReadyState `
        -CanClassifyScene:$CanClassifyScene `
        -SceneProvider $SceneProvider `
        -SceneThrottleLimit $SceneThrottleLimit `
        -CanDetectArt:$CanDetectArt `
        -ArtProvider $ArtProvider `
        -ArtThrottleLimit $ArtThrottleLimit `
        -CanDetectOutfits:$CanDetectOutfits `
        -SkipNsfwDetection:$SkipNsfwDetection `
        -FrameTempPath $FrameTempPath `
        -Pipeline $Pipeline `
        -DetectBlur:$DetectBlur `
        -SkipGeocoding:$SkipGeocoding `
        -ErrorReportHandle $ErrorReportHandle `
        -CallerName $CallerName

    if ($analysisResult -and $analysisResult.BatchJsonPath) { $BatchJsonPath = $analysisResult.BatchJsonPath }
    if ($analysisResult -and $analysisResult.EnrichBatchPath) { $enrichBatchPath = $analysisResult.EnrichBatchPath }

    if (Test-ProcessingCancellationRequested) { $Cancelled.Value = $true; return $BatchJsonPath }

    $writeResult = Invoke-PipelineWriteAndConversionSteps `
        -BatchJsonPath ([ref]$BatchJsonPath) `
        -Batch ([ref]$__pipelineBatch) `
        -WorkDir $WorkDir `
        -StepIndex $StepIndex `
        -StepTotal $StepTotal `
        -StepBarTotal $stepBarTotal `
        -Cancelled $Cancelled `
        -Stats $Stats `
        -GpuSettings $GpuSettings `
        -WriteBackRoot $WriteBackRoot `
        -VideoEncoderPreference $VideoEncoderPreference `
        -ThrottleLimit $ThrottleLimit `
        -SkipJpegReencode:$SkipJpegReencode `
        -SkipWebPReencode:$SkipWebPReencode `
        -SkipPngReencode:$SkipPngReencode `
        -CanEmbedThumbnails:$CanEmbedThumbnails `
        -CanConvertMov:$CanConvertMov `
        -CanConvertStill:$CanConvertStill `
        -CallerName $CallerName `
        -ErrorReportHandle $ErrorReportHandle

    if ($writeResult -and $writeResult.BatchJsonPath) { $BatchJsonPath = $writeResult.BatchJsonPath }

    return $BatchJsonPath

    } # end try
    finally {
        Clear-BatchCache
        $script:BatchCacheEnabled = $false
    }
}
# ---------------------------------------------------------------------------
# Resolve-PipelineParameters
#   Resolves shared orchestrator parameters using explicit bound params first,
#   then falling back to global processing settings, and finally defaults.
# ---------------------------------------------------------------------------
function Resolve-PipelineParameters {
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)][hashtable]$BoundParameters,
        [Parameter(Mandatory = $false)][object]$GlobalProcessing = $null,
        [Parameter(Mandatory = $false)][object]$GlobalSettings = $null
    )

    function script:Resolve-BoolParam {
        param(
            [string]$Name,
            [hashtable]$Bound,
            [object]$Global,
            [bool]$Default = $false
        )

        if ($Bound.ContainsKey($Name)) { return [bool]$Bound[$Name] }

        $camel = $Name.Substring(0,1).ToLower() + $Name.Substring(1)
        if ($Global -and $Global.PSObject.Properties.Name -contains $camel) {
            return [bool]$Global.$camel
        }

        return $Default
    }

    function script:Resolve-IntParam {
        param(
            [string]$Name,
            [hashtable]$Bound,
            [object]$Global,
            [int]$Default = 1
        )

        $camel = $Name.Substring(0,1).ToLower() + $Name.Substring(1)
        if ($Bound.ContainsKey($Name)) { return [int]$Bound[$Name] }
        if ($Global -and $Global.PSObject.Properties.Name -contains $camel) { return [int]$Global.$camel }
        return $Default
    }

    # Reads steps.<StepKey> from GlobalSettings (new schema) — bound param always wins.
    function script:Resolve-StepEnabledParam {
        param(
            [string]$StepKey,
            [hashtable]$Bound,
            [string]$BoundSkipName,
            [object]$GlobalSettings,
            [bool]$DefaultEnabled = $true
        )
        if ($Bound.ContainsKey($BoundSkipName)) { return [bool]$Bound[$BoundSkipName] }
        $steps = if ($null -ne $GlobalSettings -and $GlobalSettings.PSObject.Properties.Name -contains 'steps') { $GlobalSettings.steps } else { $null }
        if ($null -ne $steps -and $steps.PSObject.Properties.Name -contains $StepKey) {
            return ([string]$steps.$StepKey -eq 'disabled')
        }
        return (-not $DefaultEnabled)
    }

    # Reads steps.reencode.<ReencodeKey> from GlobalSettings.
    function script:Resolve-ReencodeStepParam {
        param(
            [string]$ReencodeKey,
            [hashtable]$Bound,
            [string]$BoundSkipName,
            [object]$GlobalSettings,
            [bool]$DefaultEnabled = $true
        )
        if ($Bound.ContainsKey($BoundSkipName)) { return [bool]$Bound[$BoundSkipName] }
        $steps = if ($null -ne $GlobalSettings -and $GlobalSettings.PSObject.Properties.Name -contains 'steps') { $GlobalSettings.steps } else { $null }
        $reencode = if ($null -ne $steps -and $steps.PSObject.Properties.Name -contains 'reencode') { $steps.reencode } else { $null }
        if ($null -ne $reencode -and $reencode.PSObject.Properties.Name -contains $ReencodeKey) {
            return ([string]$reencode.$ReencodeKey -eq 'disabled')
        }
        return (-not $DefaultEnabled)
    }

    # Reads steps.detections.<DetectionKey> from GlobalSettings.
    function script:Resolve-DetectionEnabledParam {
        param(
            [string]$DetectionKey,
            [hashtable]$Bound,
            [string]$BoundName,
            [object]$GlobalSettings,
            [bool]$DefaultEnabled,
            [bool]$IsSkip = $true
        )
        if ($Bound.ContainsKey($BoundName)) { return [bool]$Bound[$BoundName] }
        $steps = if ($null -ne $GlobalSettings -and $GlobalSettings.PSObject.Properties.Name -contains 'steps') { $GlobalSettings.steps } else { $null }
        $detections = if ($null -ne $steps -and $steps.PSObject.Properties.Name -contains 'detections') { $steps.detections } else { $null }
        if ($null -ne $detections -and $detections.PSObject.Properties.Name -contains $DetectionKey) {
            $isEnabled = ([string]$detections.$DetectionKey -eq 'enabled')
            return $IsSkip ? (-not $isEnabled) : $isEnabled
        }
        return $IsSkip ? (-not $DefaultEnabled) : $DefaultEnabled
    }

    # Reads software.ffmpegSettings.videoEncoderArgs from GlobalSettings (new schema),
    # falling back to processing.videoEncoderPreference (old schema).
    function script:Resolve-VideoEncoderParam {
        param([hashtable]$Bound, [object]$GlobalSettings, [object]$GlobalProcessing)
        if ($Bound.ContainsKey('VideoEncoderPreference')) { return @($Bound['VideoEncoderPreference']) }
        $sw = if ($null -ne $GlobalSettings -and $GlobalSettings.PSObject.Properties.Name -contains 'software') { $GlobalSettings.software } else { $null }
        $ffmpeg = if ($null -ne $sw -and $sw.PSObject.Properties.Name -contains 'ffmpegSettings') { $sw.ffmpegSettings } else { $null }
        if ($null -ne $ffmpeg -and $ffmpeg.PSObject.Properties.Name -contains 'videoEncoderArgs' -and $ffmpeg.videoEncoderArgs) {
            return @($ffmpeg.videoEncoderArgs)
        }
        if ($GlobalProcessing -and $GlobalProcessing.PSObject.Properties.Name -contains 'videoEncoderPreference') {
            return @($GlobalProcessing.videoEncoderPreference)
        }
        return @()
    }

    # Legacy helpers kept for old-schema GlobalProcessing fallback
    function script:Resolve-SkipNsfwDetectionParam {
        param([hashtable]$Bound, [object]$Global)
        if ($Bound.ContainsKey('SkipNsfwDetection')) { return [bool]$Bound['SkipNsfwDetection'] }
        if ($Global -and $Global.PSObject.Properties.Name -contains 'nsfwDetector' -and $null -ne $Global.nsfwDetector) {
            $nsfwCfg = $Global.nsfwDetector
            if ($nsfwCfg.PSObject.Properties.Name -contains 'enabled') { return (-not [bool]$nsfwCfg.enabled) }
        }
        return $false
    }

    function script:Resolve-CanDetectOutfitsParam {
        param([hashtable]$Bound, [object]$Global)
        if ($Bound.ContainsKey('CanDetectOutfits')) { return [bool]$Bound['CanDetectOutfits'] }
        if ($Global -and $Global.PSObject.Properties.Name -contains 'outfitClassification' -and $null -ne $Global.outfitClassification) {
            $outfitCfg = $Global.outfitClassification
            if ($outfitCfg.PSObject.Properties.Name -contains 'enabled') { return [bool]$outfitCfg.enabled }
        }
        return $false
    }

    # When GlobalSettings is provided use new steps.* schema; otherwise fall back to old GlobalProcessing.
    $hasNewSchema = $null -ne $GlobalSettings

    if ($hasNewSchema) {
        return [ordered]@{
            SkipGeocoding          = script:Resolve-StepEnabledParam      -StepKey 'geocoding'  -Bound $BoundParameters -BoundSkipName 'SkipGeocoding'    -GlobalSettings $GlobalSettings
            SkipDedup              = script:Resolve-StepEnabledParam      -StepKey 'dedup'      -Bound $BoundParameters -BoundSkipName 'SkipDedup'        -GlobalSettings $GlobalSettings
            SkipIntegrity          = script:Resolve-StepEnabledParam      -StepKey 'integrity'  -Bound $BoundParameters -BoundSkipName 'SkipIntegrity'    -GlobalSettings $GlobalSettings
            SkipJpegReencode       = script:Resolve-ReencodeStepParam     -ReencodeKey 'jpegReencode' -Bound $BoundParameters -BoundSkipName 'SkipJpegReencode' -GlobalSettings $GlobalSettings
            SkipWebPReencode       = script:Resolve-ReencodeStepParam     -ReencodeKey 'webPReencode' -Bound $BoundParameters -BoundSkipName 'SkipWebPReencode' -GlobalSettings $GlobalSettings
            SkipPngReencode        = script:Resolve-ReencodeStepParam     -ReencodeKey 'pngReencode'  -Bound $BoundParameters -BoundSkipName 'SkipPngReencode'  -GlobalSettings $GlobalSettings
            SkipThumbnails         = script:Resolve-StepEnabledParam      -StepKey 'thumbnails' -Bound $BoundParameters -BoundSkipName 'SkipThumbnails'   -GlobalSettings $GlobalSettings
            SkipNsfwDetection      = script:Resolve-DetectionEnabledParam -DetectionKey 'nsfwDetection'       -Bound $BoundParameters -BoundName 'SkipNsfwDetection' -GlobalSettings $GlobalSettings -DefaultEnabled $true  -IsSkip $true
            CanDetectOutfits       = script:Resolve-DetectionEnabledParam -DetectionKey 'outfitClassification' -Bound $BoundParameters -BoundName 'CanDetectOutfits' -GlobalSettings $GlobalSettings -DefaultEnabled $false -IsSkip $false
            DetectBlur             = script:Resolve-DetectionEnabledParam -DetectionKey 'blurDetection'        -Bound $BoundParameters -BoundName 'DetectBlur'        -GlobalSettings $GlobalSettings -DefaultEnabled $false -IsSkip $false
            DeleteOriginal         = script:Resolve-BoolParam             -Name 'DeleteOriginal' -Bound $BoundParameters -Global $GlobalProcessing
            VideoEncoderPreference = script:Resolve-VideoEncoderParam     -Bound $BoundParameters -GlobalSettings $GlobalSettings -GlobalProcessing $GlobalProcessing
            ThrottleLimit          = script:Resolve-IntParam              -Name 'ThrottleLimit'  -Bound $BoundParameters -Global $GlobalProcessing -Default ([Math]::Max(1, [Environment]::ProcessorCount - 1))
        }
    }

    return [ordered]@{
        SkipGeocoding          = script:Resolve-BoolParam             -Name 'SkipGeocoding'    -Bound $BoundParameters -Global $GlobalProcessing
        SkipDedup              = script:Resolve-BoolParam             -Name 'SkipDedup'        -Bound $BoundParameters -Global $GlobalProcessing
        SkipIntegrity          = script:Resolve-BoolParam             -Name 'SkipIntegrity'    -Bound $BoundParameters -Global $GlobalProcessing
        SkipJpegReencode       = script:Resolve-BoolParam             -Name 'SkipJpegReencode' -Bound $BoundParameters -Global $GlobalProcessing
        SkipWebPReencode       = script:Resolve-BoolParam             -Name 'SkipWebPReencode' -Bound $BoundParameters -Global $GlobalProcessing
        SkipPngReencode        = script:Resolve-BoolParam             -Name 'SkipPngReencode'  -Bound $BoundParameters -Global $GlobalProcessing
        SkipThumbnails         = script:Resolve-BoolParam             -Name 'SkipThumbnails'   -Bound $BoundParameters -Global $GlobalProcessing
        SkipNsfwDetection      = script:Resolve-SkipNsfwDetectionParam -Bound $BoundParameters -Global $GlobalProcessing
        CanDetectOutfits       = script:Resolve-CanDetectOutfitsParam  -Bound $BoundParameters -Global $GlobalProcessing
        DetectBlur             = script:Resolve-BoolParam             -Name 'DetectBlur'       -Bound $BoundParameters -Global $GlobalProcessing
        DeleteOriginal         = script:Resolve-BoolParam             -Name 'DeleteOriginal'   -Bound $BoundParameters -Global $GlobalProcessing
        VideoEncoderPreference = script:Resolve-VideoEncoderParam     -Bound $BoundParameters -GlobalSettings $null   -GlobalProcessing $GlobalProcessing
        ThrottleLimit          = script:Resolve-IntParam              -Name 'ThrottleLimit'    -Bound $BoundParameters -Global $GlobalProcessing -Default ([Math]::Max(1, [Environment]::ProcessorCount - 1))
    }
}

# ---------------------------------------------------------------------------
# Get-EligibleBatchRecords
#   Returns non-corrupt, non-duplicate batch records with valid resolved paths.
#   Optionally skips extensionless files when -RequireExtension is provided.
# ---------------------------------------------------------------------------
function Get-EligibleBatchRecords {
    [CmdletBinding()]
    [OutputType([System.Collections.ArrayList])]
    param(
        [Parameter(Mandatory = $true)][object]$Batch,
        [Parameter(Mandatory = $false)][switch]$RequireExtension
    )

    $records = [System.Collections.ArrayList]::new()
    foreach ($folder in $Batch.folders) {
        if ($null -eq $folder -or $null -eq $folder.files) { continue }
        foreach ($rec in $folder.files) {
            if ($null -eq $rec -or $rec.corrupt -or $rec.duplicate) { continue }
            if (-not $rec.resolvedPath -or -not (Test-Path -LiteralPath $rec.resolvedPath)) { continue }
            if ($RequireExtension -and -not [System.IO.Path]::GetExtension($rec.resolvedPath)) { continue }
            [void]$records.Add($rec)
        }
    }

    Write-Output -NoEnumerate -InputObject $records
}

# ---------------------------------------------------------------------------
# Resolve-FileCollision
#   Returns a non-colliding full path for a destination file by appending a
#   numeric suffix until an unused name is found.
# ---------------------------------------------------------------------------
function Resolve-FileCollision {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$FileName,
        [Parameter(Mandatory = $false)][string]$Format = '-{0}'
    )

    $candidate = [System.IO.Path]::Combine($DestDir, $FileName)
    if (-not [System.IO.File]::Exists($candidate)) { return $candidate }

    $base = [System.IO.Path]::GetFileNameWithoutExtension($FileName)
    $ext  = [System.IO.Path]::GetExtension($FileName)
    $counter = 1
    do {
        $candidate = [System.IO.Path]::Combine($DestDir, "${base}$($Format -f $counter)${ext}")
        $counter++
    } while ([System.IO.File]::Exists($candidate))

    return $candidate
}

# ---------------------------------------------------------------------------
# Expand-ZipEntriesToDest
#   Extract ZIP entries while preserving folder structure, optional prefix
#   filtering, optional entry-name filtering, and collision-safe destination
#   naming.
#   Designed to be callable from a background runspace (no module dependencies).
# ---------------------------------------------------------------------------
function Expand-ZipEntriesToDest {
    param(
        $ZipFiles,                      # [System.IO.FileInfo[]] or [string[]]
        [string]$DestPath,
        [string[]]$PrefixFilter = @(),
        [System.Collections.Generic.HashSet[string]]$EntryNameFilter = $null   # when set, only extract entries whose FullName is in this set (overrides PrefixFilter)
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath $DestPath)) {
        New-Item -Path $DestPath -ItemType Directory -Force | Out-Null
    }
    foreach ($zipItem in $ZipFiles) {
        $zipPath = if ($zipItem -is [System.IO.FileInfo]) { $zipItem.FullName } else { [string]$zipItem }
        try {
            $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                foreach ($entry in $archive.Entries) {
                    if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                    $entryFwd = $entry.FullName
                    if ($null -ne $EntryNameFilter) {
                        if (-not $EntryNameFilter.Contains($entryFwd)) { continue }
                    }
                    elseif ($PrefixFilter.Count -gt 0) {
                        $matched = $false
                        foreach ($pf in $PrefixFilter) {
                            if ($entryFwd.StartsWith($pf, [StringComparison]::OrdinalIgnoreCase)) { $matched = $true; break }
                        }
                        if (-not $matched) { continue }
                    }
                    $destRelative = $entryFwd -replace '/', [System.IO.Path]::DirectorySeparatorChar
                    $destFile = Join-Path $DestPath $destRelative
                    $destDir2 = Split-Path $destFile -Parent
                    if (-not (Test-Path -LiteralPath $destDir2)) {
                        New-Item -Path $destDir2 -ItemType Directory -Force | Out-Null
                    }
                    $destFile = Resolve-FileCollision -DestDir $destDir2 -FileName (Split-Path $destFile -Leaf)
                    $es = $entry.Open()
                    try {
                        $fs = [System.IO.File]::Create($destFile)
                        try { $es.CopyTo($fs) }
                        finally { $fs.Dispose() }
                    }
                    finally { $es.Dispose() }
                }
            }
            finally { $archive.Dispose() }
        }
        catch {
            Write-Verbose "Expand-ZipEntriesToDest: error with '$zipPath': $($_.Exception.Message)"
        }
    }
}



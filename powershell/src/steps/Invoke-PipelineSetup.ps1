<#
.SYNOPSIS
    Step 0 — one-time pipeline setup: model preflight, temp allocation,
    indexing suspension, and AV exclusion.
.PARAMETER SourcePath
    Absolute path to the gallery source folder (or ZIP).
.PARAMETER OrchContext
    The orchestrator context object. TempAlloc, ModelReadyState,
    ModelReserveBytes, Caps, ResolvedParams, IndexStates, and
    DefenderExclusionPaths are written back here.
.PARAMETER BoundParameters
    PSBoundParameters from the calling orchestrator — forwarded to
    Resolve-PipelineParameters.
.PARAMETER ZipEstimatedBytes
    Uncompressed size estimate from ZIP detection, used to size temp
    allocation. Pass 0 when no ZIPs are present.
.PARAMETER TempPath
    Optional explicit temp path override.
.OUTPUTS
    Nothing. All results are written back to OrchContext.
#>
function Invoke-PipelineSetup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][PSCustomObject]$OrchContext,
        [Parameter(Mandatory = $true)][hashtable]$BoundParameters,
        [Parameter(Mandatory = $false)][long]$ZipEstimatedBytes = 0L,
        [Parameter(Mandatory = $false)][int]$ZipCount = 0,
        [Parameter(Mandatory = $false)][string]$GalleryName,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][int]$StepTotal = 0,
        # Effective destination path (e.g. DestDir/library) to also suspend indexing and add AV exclusion for.
        [Parameter(Mandatory = $false)][string]$EffectiveDestPath
    )

    $__pipeline = if ($OrchContext -and $OrchContext.Pipeline) { $OrchContext.Pipeline } else { 'Gallery' }
    $__stepPrefix = if ($StepTotal -gt 0) { "Step 0 of ${StepTotal}: " } else { '' }
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Invoke-PipelineSetup' `
        -Message "${__stepPrefix}Starting $__pipeline pipeline setup."

    # Code path label — matches launch config naming convention
    $__isExplicitSubGallery = $BoundParameters.ContainsKey('GalleryName') -and -not [string]::IsNullOrWhiteSpace($GalleryName)
    $__codePath = if ($__isExplicitSubGallery) {
        "sub-gallery: $GalleryName"
    } elseif ($ZipCount -gt 1) {
        "multi-zip sub-galleries ($ZipCount archives, ~$([math]::Round($ZipEstimatedBytes/1MB,0)) MB)"
    } elseif ($ZipCount -eq 1) {
        "zip extraction (~$([math]::Round($ZipEstimatedBytes/1MB,0)) MB)"
    } else {
        'main'
    }
    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Invoke-PipelineSetup' `
        -Message "Mode: $__codePath"

    # Passed Arguments — write directly to console for yellow key coloring
    $paramRows = [System.Collections.ArrayList]::new()
    foreach ($key in ($BoundParameters.Keys | Sort-Object)) {
        $val = $BoundParameters[$key]
        if ($null -ne $val -and "$val" -ne '' -and $val -isnot [switch]) {
            $displayKey = if ($key -eq 'SourcePath') { 'Path' } else { $key }
            [void]$paramRows.Add([PSCustomObject]@{ Parameter = $displayKey; Value = "$val" })
        }
    }
    if ($paramRows.Count -gt 0) {
        $colW = ($paramRows | ForEach-Object { $_.Parameter.Length } | Measure-Object -Maximum).Maximum
        Write-Host '  Passed Arguments:' -ForegroundColor White
        foreach ($row in $paramRows) {
            Write-Host ('  {0}' -f $row.Parameter.PadRight($colW)) -ForegroundColor Yellow -NoNewline
            Write-Host ('  {0}' -f $row.Value)
        }
    }

    # 1. Resolve pipeline parameters from global settings
    try {
        $destCtx = $OrchContext.DestCtx
        $globalProcessing = if ($destCtx -and $destCtx.Settings -and $destCtx.Settings.processing) { $destCtx.Settings.processing } else { $null }
        $globalSettings   = if ($destCtx -and $destCtx.Settings) { $destCtx.Settings } else { $null }
        $OrchContext.ResolvedParams = Resolve-PipelineParameters `
            -BoundParameters $BoundParameters `
            -GlobalProcessing $globalProcessing `
            -GlobalSettings $globalSettings
    }
    catch {
        Write-Verbose "Invoke-PipelineSetup: Resolve-PipelineParameters failed: $($_.Exception.Message)"
    }

    # 2. Get pipeline capabilities (tool availability, model availability)
    # Only resolve if the orchestrator hasn't already populated Caps (Start-OrchestratorRun does this).
    if ($null -eq $OrchContext.Caps) {
        try {
            $OrchContext.Caps = Get-PipelineCapabilities -FunctionName 'Invoke-PipelineSetup'
        }
        catch {
            Write-Verbose "Invoke-PipelineSetup: Get-PipelineCapabilities failed: $($_.Exception.Message)"
        }
    }
    if ($OrchContext.Caps) {
        $caps = $OrchContext.Caps
        Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Invoke-PipelineSetup' `
            -Message ("Tool availability: ffmpeg=$($caps.CanConvertMov); imagemagick/libvips=$($caps.CanConvertStill); thumbnails=$($caps.CanEmbedThumbnails); rawtherapee=$($caps.CanConvertRaw)")
    }

    # 3. Model preflight — download/verify models, compute memory reserve
    # Only resolve if not already populated by Start-OrchestratorRun.
    if ($null -eq $OrchContext.ModelReadyState) {
        try {
            $OrchContext.ModelReadyState = Invoke-ModelPreflight
        }
        catch {
            Write-Verbose "Invoke-PipelineSetup: Invoke-ModelPreflight failed: $($_.Exception.Message)"
        }
    }
    if ($OrchContext.ModelReserveBytes -eq 0) {
        try {
            $OrchContext.ModelReserveBytes = Get-ModelMemoryReserveBytes
        }
        catch {
            Write-Verbose "Invoke-PipelineSetup: Get-ModelMemoryReserveBytes failed: $($_.Exception.Message)"
        }
    }

    # 4. Temp allocation — use ZIP size estimate when available
    $requiredBytes = if ($ZipEstimatedBytes -gt 0L) { $ZipEstimatedBytes } else { 536870912L }
    $tempPathOverride = if (-not [string]::IsNullOrWhiteSpace($TempPath)) { $TempPath } else { $null }
    try {
        $allocArgs = @{ RequiredBytes = $requiredBytes; AllowFallbackLocal = $true; ModelReserveBytes = $OrchContext.ModelReserveBytes }
        if ($tempPathOverride) { $allocArgs.TempPath = $tempPathOverride }
        $OrchContext.TempAlloc = Get-ProcessingTempAllocation @allocArgs
    }
    catch {
        Write-Verbose "Invoke-PipelineSetup: Get-ProcessingTempAllocation failed: $($_.Exception.Message)"
        $OrchContext.TempAlloc = [PSCustomObject]@{ Success = $true; TempPath = $null; InPlace = $true; RamDiskCreated = $false; DiskType = 'in-place' }
    }
    $tempRoot = if ($OrchContext.TempAlloc -and $OrchContext.TempAlloc.TempPath) { $OrchContext.TempAlloc.TempPath } else { $null }

    # 5. Suspend Windows Search indexing on source path, temp root, and dest path
    foreach ($indexEntry in @(
        [PSCustomObject]@{ Path = $SourcePath;         Label = 'source media' }
        [PSCustomObject]@{ Path = $tempRoot;            Label = 'temp folder'  }
        [PSCustomObject]@{ Path = $EffectiveDestPath;   Label = 'dest path'    }
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Path) }) {
        try {
            [void]$OrchContext.IndexStates.Add((Suspend-FolderIndexing -Path $indexEntry.Path -Label $indexEntry.Label))
        }
        catch {
            Write-Verbose "Invoke-PipelineSetup: Suspend-FolderIndexing failed for '$($indexEntry.Path)': $($_.Exception.Message)"
        }
    }

    # 6. Add Defender exclusions on source path, temp root, and dest path
    $defenderAvailable = $OrchContext.Caps -and $OrchContext.Caps.DefenderAvailable
    if ($defenderAvailable) {
        foreach ($exclPath in @($SourcePath, $tempRoot, $EffectiveDestPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique) {
            try {
                Add-DefenderExclusion -Path $exclPath -ExclusionList $OrchContext.DefenderExclusionPaths | Out-Null
            }
            catch {
                Write-Verbose "Invoke-PipelineSetup: Add-DefenderExclusion failed for '$exclPath': $($_.Exception.Message)"
            }
        }
    }

    $tempDesc  = if ($tempRoot) { $tempRoot } else { 'in-place' }
    $indexDesc = "$($OrchContext.IndexStates.Count) path(s) suspended"
    $avDesc    = if ($defenderAvailable) { "$($OrchContext.DefenderExclusionPaths.Count) path(s) excluded" } else { 'not available' }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-PipelineSetup' -Outcome 'success' `
        -Message "Pipeline setup complete. temp=$tempDesc; indexing=$indexDesc; av=$avDesc"
}

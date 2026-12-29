function Classify-SceneMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$Provider = 'auto',
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 0,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    $explicitBatchPath = -not [string]::IsNullOrWhiteSpace($BatchJsonPath)
    if ([string]::IsNullOrWhiteSpace($BatchJsonPath) -and -not [string]::IsNullOrWhiteSpace($Path)) {
        try {
            $BatchJsonPath = Find-BatchJson -Path $Path
        }
        catch {
            $BatchJsonPath = $null
        }
    }

    if (-not $explicitBatchPath -and ([string]::IsNullOrWhiteSpace($BatchJsonPath) -or -not (Test-Path -LiteralPath $BatchJsonPath))) {
        if (-not [string]::IsNullOrWhiteSpace($Path)) {
            $BatchJsonPath = Get-FileListBatch -Path $Path
        }
    }

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        throw 'Classify-SceneMedia requires -BatchJsonPath.'
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
    $modelIdentity = Get-ModelIdentityString -ModelPath (Get-SceneModelPath)
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Classify-SceneMedia' `
        -Message "Starting scene classification. model=$modelIdentity"

    if (-not $batch -or -not $batch.folders) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Classify-SceneMedia' `
            -Outcome 'success' -Message "Scene classification complete. model=$modelIdentity; totalImages=0; classified=0; errors=0."
        return [PSCustomObject]@{ TotalImages = 0; Classified = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
    }

    if ($PSBoundParameters.ContainsKey('ModelReadyState') -and $null -ne $ModelReadyState) {
        Wait-ModelReady -ModelName 'sceneClassifier' -State $ModelReadyState
    }

    if (-not (Test-SceneModelAvailable)) {
        Write-ProcessingLog -Level 'Warning' -EventType 'ModelUnavailable' -Function 'Classify-SceneMedia' `
            -Message 'Scene model is not available; skipping scene classification.'
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Classify-SceneMedia' `
            -Outcome 'success' -Message "Scene classification complete. model=$modelIdentity; totalImages=0; classified=0; errors=0."
        return [PSCustomObject]@{ TotalImages = 0; Classified = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
    }

    $imgExtPat  = Get-ImageExtensionPattern
    $imageRegex = [regex]::new("^($imgExtPat)$", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $candidates = [System.Collections.ArrayList]::new()

    foreach ($folder in $batch.folders) {
        if (-not $folder -or -not $folder.files) { continue }
        foreach ($rec in $folder.files) {
            if (-not $rec -or $rec.corrupt -or $rec.duplicate) { continue }
            if ($rec.PSObject.Properties.Name -contains 'sceneGroup' -and -not [string]::IsNullOrWhiteSpace([string]$rec.sceneGroup)) {
                continue
            }
            $ext = [System.IO.Path]::GetExtension($rec.originalFileName)
            if (-not $imageRegex.IsMatch($ext.ToLowerInvariant())) { continue }
            [void]$candidates.Add($rec)
        }
    }

    $stats = @{ Classified = 0; Errors = 0 }
    $modelPath = Get-SceneModelPath
    $recordsByPath = @{}
    $candidatePaths = [System.Collections.ArrayList]::new()

    foreach ($rec in $candidates) {
        $resolvedPath = [string]$rec.resolvedPath
        if ([string]::IsNullOrWhiteSpace($resolvedPath)) {
            Write-ProcessingLog -Level 'Warning' -EventType 'ClassificationSkipped' -Function 'Classify-SceneMedia' `
                -Message "Skipping classification — resolvedPath is empty. file=$($rec.originalFileName)"
            $rec | Add-Member -NotePropertyName 'sceneGroup' -NotePropertyValue 'general' -Force
            $rec | Add-Member -NotePropertyName 'sceneLabels' -NotePropertyValue @() -Force
            $stats.Errors++
            continue
        }

        if (-not $recordsByPath.ContainsKey($resolvedPath)) {
            $recordsByPath[$resolvedPath] = [System.Collections.ArrayList]::new()
            [void]$candidatePaths.Add($resolvedPath)
        }
        [void]$recordsByPath[$resolvedPath].Add($rec)
    }

    Initialize-StepProgressBar -Label 'Classify-SceneMedia' -Total $candidatePaths.Count

    $sceneResults = Invoke-OnnxSceneInferenceBatch -ImagePaths ([string[]]$candidatePaths.ToArray()) -ModelPath $modelPath -ThrottleLimit $ThrottleLimit
    $processedPaths = @{}

    for ($i = 0; $i -lt $sceneResults.Count; $i++) {
        if ($i % 50 -eq 0) { Update-StepProgressBar -Current $i }

        $item = $sceneResults[$i]
        $path = [string]$item.Path
        if ([string]::IsNullOrWhiteSpace($path) -or -not $recordsByPath.ContainsKey($path)) { continue }

        $processedPaths[$path] = $true
        $isError = [bool]$item.Error
        $group = if ($isError) { 'general' } else { [string]$item.SceneGroup }
        $labels = if ($isError) { @() } else { [string[]]$item.SceneLabels }

        foreach ($rec in $recordsByPath[$path]) {
            $rec | Add-Member -NotePropertyName 'sceneGroup' -NotePropertyValue $group -Force
            $rec | Add-Member -NotePropertyName 'sceneLabels' -NotePropertyValue $labels -Force
            if ($isError) {
                Write-ProcessingLog -Level 'Warning' -EventType 'ClassificationError' -Function 'Classify-SceneMedia' `
                    -Message "Inference error for file. path=$path error=$([string]$item.Error)"
                $stats.Errors++
            } else { $stats.Classified++ }
        }
    }

    foreach ($path in $recordsByPath.Keys) {
        if ($processedPaths.ContainsKey($path)) { continue }
        foreach ($rec in $recordsByPath[$path]) {
            Write-ProcessingLog -Level 'Warning' -EventType 'ClassificationMissing' -Function 'Classify-SceneMedia' `
                -Message "No inference result returned for file. path=$path"
            $rec | Add-Member -NotePropertyName 'sceneGroup' -NotePropertyValue 'general' -Force
            $rec | Add-Member -NotePropertyName 'sceneLabels' -NotePropertyValue @() -Force
            $stats.Errors++
        }
    }

    Complete-StepProgressBar

    Write-BatchJson -BatchObject $batch -Path $BatchJsonPath

    $outcome = if ($stats.Errors -gt 0) { 'success-with-warnings' } else { 'success' }
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Classify-SceneMedia' `
        -Outcome $outcome `
        -Message ("Scene classification complete. model={0}; total={1}; classified={2}; errors={3}" -f $modelIdentity, $candidates.Count, $stats.Classified, $stats.Errors)

    return [PSCustomObject]@{
        TotalImages   = $candidates.Count
        Classified    = $stats.Classified
        Errors        = $stats.Errors
        BatchJsonPath = $BatchJsonPath
    }
}

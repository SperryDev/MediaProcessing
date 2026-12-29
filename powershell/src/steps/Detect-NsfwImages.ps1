$__commonPath = Join-Path -Path $PSScriptRoot -ChildPath '..\helpers\core\CommonFunctions.ps1'
if (Test-Path -LiteralPath $__commonPath) { . $__commonPath }
$__batchPath = Join-Path -Path $PSScriptRoot -ChildPath '..\helpers\core\BatchJson.ps1'
if (Test-Path -LiteralPath $__batchPath) { . $__batchPath }
$__onnxInference = Join-Path -Path $PSScriptRoot -ChildPath 'system\OnnxInference.ps1'
if (Test-Path -LiteralPath $__onnxInference) { . $__onnxInference }
$__localLlm = Join-Path -Path $PSScriptRoot -ChildPath 'system\LocalLlmWrapper.ps1'
if (Test-Path -LiteralPath $__localLlm) { . $__localLlm }
$__contentModeration = Join-Path -Path $PSScriptRoot -ChildPath 'system\ContentModeration.ps1'
if (Test-Path -LiteralPath $__contentModeration) { . $__contentModeration }

function Detect-NsfwImages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$FrameTempPath,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Detect-NsfwImages: Path '$Path' does not exist."
    }

    $basePath = (Resolve-Path -LiteralPath $Path).Path
    if ($PSBoundParameters.ContainsKey('BatchJsonPath') -and [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        $BatchJsonPath = $null
    }

    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path $basePath
        $BatchJsonPath = if ($existing) { $existing } else { Get-FileListBatch -Path $basePath }
    }
    else {
        if (Test-Path -LiteralPath $BatchJsonPath) {
            Wait-PendingBatchWrite -Path $BatchJsonPath
        }
        # Defer missing path detection to Read-BatchJson so this function can work
        # with cached batches and mocked Read-BatchJson implementations.
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
    $settings = Get-ContentModerationSettings
    $batchAiModels = if ($null -ne $batch -and $batch.PSObject.Properties.Name -contains 'settings' -and $null -ne $batch.settings -and
                        $batch.settings.PSObject.Properties.Name -contains 'ai' -and $null -ne $batch.settings.ai -and
                        $batch.settings.ai.PSObject.Properties.Name -contains 'models') { $batch.settings.ai.models } else { $null }
    if ($null -ne $batchAiModels -and $batchAiModels.PSObject.Properties.Name -contains 'nsfwDetector' -and $null -ne $batchAiModels.nsfwDetector) {
        $batchNsfw = $batchAiModels.nsfwDetector
        if ($batchNsfw.PSObject.Properties.Name -contains 'enabled') {
            $settings.enabled = [bool]$batchNsfw.enabled
        }
        if ($batchNsfw.PSObject.Properties.Name -contains 'modelPath') {
            $settings.modelPath = if ([string]::IsNullOrWhiteSpace([string]$batchNsfw.modelPath)) { Get-ContentModerationModelPath } else { [string]$batchNsfw.modelPath }
        }
        if ($batchNsfw.PSObject.Properties.Name -contains 'provider' -and $batchNsfw.provider -in @('auto','cpu','gpu')) {
            $settings.provider = [string]$batchNsfw.provider
        }
        if ($batchNsfw.PSObject.Properties.Name -contains 'confidenceThreshold') {
            try { $settings.confidenceThreshold = [double]$batchNsfw.confidenceThreshold } catch { }
        }
    }

    # onnxRuntime.executionProvider overrides model-level provider when present in batch settings.
    $batchSettings = if ($null -ne $batch -and $batch.PSObject.Properties.Name -contains 'settings') { $batch.settings } else { $null }
    $batchOnnxRt = Get-GlobalOnnxRuntimeSettings -BatchSettings $batchSettings
    if ($null -ne $batchOnnxRt -and $batchOnnxRt.PSObject.Properties.Name -contains 'executionProvider') {
        $epTristate = script:ConvertTo-OnnxProviderTristate -ExecutionProvider $batchOnnxRt.executionProvider
        if ($epTristate -ne 'auto') { $settings.provider = $epTristate }
    }

    $modelIdentity = if ($settings.modelPath) { Get-ModelIdentityString -ModelPath $settings.modelPath } else { 'model: not configured' }
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Detect-NsfwImages' `
        -Message "Starting NSFW image classification. model=$modelIdentity"

    if (-not $settings.enabled) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-NsfwImages' `
            -Outcome 'success' -Message "NSFW detection complete. model=$modelIdentity; classified=0; positives=0; errors=0 (not enabled in settings)."
        return [PSCustomObject]@{ TotalFiles = 0; Classified = 0; Positives = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
    }

    if ($PSBoundParameters.ContainsKey('ModelReadyState') -and $null -ne $ModelReadyState) {
        Wait-ModelReady -ModelName 'nsfw' -State $ModelReadyState
    }

    # Validate model availability at step entry
    if (-not (Test-ContentModerationAvailable -ModelPath $settings.modelPath)) {
        throw "Detect-NsfwImages: NSFW detection is enabled but required model files are not available. Please ensure NudeNet model is installed and accessible."
    }

    $hasOnnx = $false
    if (Get-Command -Name Test-OnnxRuntimeAvailable -ErrorAction SilentlyContinue) {
        $hasOnnx = Test-OnnxRuntimeAvailable
    }
    $hasPython = $false
    if (Get-Command -Name python -ErrorAction SilentlyContinue) { $hasPython = $true }
    if (-not $hasOnnx -and -not $hasPython) {
        Write-ProcessingLog -Level 'Warning' -EventType 'ContentModeration' -Function 'Detect-NsfwImages' `
            -Message 'NSFW detection is enabled but neither ONNX Runtime nor Python is available. Skipping classification.'
        return [PSCustomObject]@{ TotalFiles = 0; Classified = 0; Positives = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
    }

    $imgPat = Get-ImageExtensionPattern
    $vidPat = Get-VideoExtensionPattern
    $toClassify = [System.Collections.ArrayList]::new()
    foreach ($folder in $batch.folders) {
        if ($null -eq $folder -or $null -eq $folder.files) { continue }
        foreach ($rec in $folder.files) {
            if ($null -eq $rec -or $rec.corrupt -or $rec.duplicate) { continue }
            if (-not $rec.resolvedPath -or -not (Test-Path -LiteralPath $rec.resolvedPath)) { continue }
            if ($rec.PSObject.Properties.Name -contains 'nsfwStatus' -and -not [string]::IsNullOrWhiteSpace([string]$rec.nsfwStatus)) {
                continue
            }
            $ext = [System.IO.Path]::GetExtension($rec.originalFileName).ToLower()

            if (($ext -imatch $imgPat) -or ($ext -imatch $vidPat)) {
                [void]$toClassify.Add([PSCustomObject]@{
                    Record       = $rec
                    SourcePath   = $rec.resolvedPath
                    ClassifyPath = $rec.resolvedPath
                    IsVideo      = ($ext -imatch $vidPat)
                })
            }
        }
    }

    if ($toClassify.Count -eq 0) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-NsfwImages' `
            -Outcome 'success' -Message "NSFW detection complete. model=$modelIdentity; classified=0; positives=0; errors=0 (no matching files)."
        return [PSCustomObject]@{ TotalFiles = 0; Classified = 0; Positives = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
    }

    $ownTempAlloc = $false
    $tempAlloc = $null
    $frameTempFolder = $FrameTempPath
    $createdTempPaths = [System.Collections.ArrayList]::new()
    $tempFiles = [System.Collections.ArrayList]::new()

    try {
        if ([string]::IsNullOrWhiteSpace($frameTempFolder)) {
            $modelReserveBytes = Get-ModelMemoryReserveBytes
            $tempAlloc = New-ProcessingTempFolder -RequiredBytes 50MB -ModelReserveBytes $modelReserveBytes
            if ($tempAlloc -and $tempAlloc.Success -and $tempAlloc.TempPath) {
                $frameTempFolder = $tempAlloc.TempPath
                $ownTempAlloc = $true
            }
            else {
                throw 'Detect-NsfwImages: failed to allocate a temporary folder for frame extraction.'
            }
        }

        foreach ($item in $toClassify) {
            if ($item.IsVideo) {
                if (-not (Test-FFmpegAvailable)) {
                    $item.Record | Add-Member -NotePropertyName 'nsfwStatus' -NotePropertyValue 'error' -Force
                    $item.Record | Add-Member -NotePropertyName 'nsfwScore' -NotePropertyValue 0.0 -Force
                    $item.Record | Add-Member -NotePropertyName 'nsfwKeywordsAdded' -NotePropertyValue $false -Force
                    continue
                }
                $framePath = Join-Path $frameTempFolder "$([System.IO.Path]::GetFileNameWithoutExtension($item.Record.originalFileName))_$($item.Record.id)_frame.jpg"
                [void]$tempFiles.Add($framePath)
                $ffmpegArgs = @('-hide_banner','-loglevel','error','-y','-i',$item.SourcePath,'-frames:v','1','-qscale:v','2',$framePath)
                $ffmpegResult = Invoke-FFmpeg -Args $ffmpegArgs
                if ($ffmpegResult.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $framePath)) {
                    Write-ProcessingLog -Level 'Error' -EventType 'ContentModeration' -Function 'Detect-NsfwImages' `
                        -Message "Video frame extraction failed for '$($item.SourcePath)'."
                    $item.Record | Add-Member -NotePropertyName 'nsfwStatus' -NotePropertyValue 'error' -Force
                    $item.Record | Add-Member -NotePropertyName 'nsfwScore' -NotePropertyValue 0.0 -Force
                    $item.Record | Add-Member -NotePropertyName 'nsfwKeywordsAdded' -NotePropertyValue $false -Force
                    continue
                }
                $item.ClassifyPath = $framePath
            }
        }

        $classifyPaths = [System.Collections.ArrayList]::new()
        foreach ($item in $toClassify) {
            if (-not [string]::IsNullOrWhiteSpace($item.ClassifyPath)) {
                [void]$classifyPaths.Add($item.ClassifyPath)
            }
        }

        if ($classifyPaths.Count -eq 0) {
            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-NsfwImages' `
                -Outcome 'success' -Message "NSFW detection complete. model=$modelIdentity; classified=0; positives=0; errors=0 (all files failed frame extraction)."
            return [PSCustomObject]@{ TotalFiles = $toClassify.Count; Classified = 0; Positives = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
        }

        $inputFile = Join-Path $frameTempFolder "nsfw_input_$([System.Guid]::NewGuid()).json"
        ConvertTo-Json -Compress -InputObject $classifyPaths | Set-Content -LiteralPath $inputFile -Encoding UTF8
        [void]$createdTempPaths.Add($inputFile)

        $results = Get-ContentModerationResults -InputFile $inputFile -ModelPath $settings.modelPath `
            -Provider $settings.provider -ConfidenceThreshold $settings.confidenceThreshold `
            -SceneTypeThresholds $settings.sceneTypeThresholds -ExposedBreastMale $settings.exposedBreastMale `
            -CoveredGenitalia $settings.coveredGenitalia -LabelThresholds $settings.labelThresholds

        $classified = 0
        $positives = 0
        $errors = 0

        for ($i = 0; $i -lt $results.Count; $i++) {
            $result = $results[$i]
            if ($null -eq $result -or -not ($result.PSObject.Properties.Name -contains 'path')) { continue }
            $inputPath = [string]$result.path
            $match = $toClassify | Where-Object { $_.ClassifyPath -eq $inputPath } | Select-Object -First 1
            if (-not $match) { continue }

            $status = if ($result.PSObject.Properties.Name -contains 'status') { [string]$result.status } else { 'error' }
            $score = if ($result.PSObject.Properties.Name -contains 'score') { try { [double]$result.score } catch { 0.0 } } else { 0.0 }
            if ($status -notin @('pending','positive','negative','error')) { $status = 'error' }

            $labels = if ($result.PSObject.Properties.Name -contains 'labels' -and $null -ne $result.labels) { @($result.labels) } else { @() }
            $sceneType = if ($result.PSObject.Properties.Name -contains 'sceneType' -and -not [string]::IsNullOrWhiteSpace([string]$result.sceneType)) {
                [string]$result.sceneType
            }
            else {
                if ($status -eq 'negative') { 'safe' } else { 'safe' }
            }
            $detections = if ($result.PSObject.Properties.Name -contains 'detections' -and $null -ne $result.detections) {
                $result.detections
            }
            else {
                [PSCustomObject]@{}
            }

            $match.Record | Add-Member -NotePropertyName 'nsfwLabels' -NotePropertyValue $labels -Force
            $match.Record | Add-Member -NotePropertyName 'nsfwSceneType' -NotePropertyValue $sceneType -Force
            $match.Record | Add-Member -NotePropertyName 'nsfwStatus' -NotePropertyValue $status -Force
            $match.Record | Add-Member -NotePropertyName 'nsfwScore' -NotePropertyValue $score -Force
            $match.Record | Add-Member -NotePropertyName 'nsfwDetections' -NotePropertyValue $detections -Force

            $keywords = @()
            if ($status -eq 'positive') {
                $keywords = [System.Collections.ArrayList]::new()
                [void]$keywords.Add('NSFW')

                # Add scene type keywords
                switch ($sceneType) {
                    'explicit'   { [void]$keywords.Add('NSFW:Explicit') }
                    'topless'    { [void]$keywords.Add('NSFW:Topless') }
                    'nude_beach' { [void]$keywords.Add('NSFW:NudeBeach') }
                    'suggestive' { [void]$keywords.Add('NSFW:Suggestive') }
                }

                # Add gendered keywords based on detections
                if ($detections -and $detections.PSObject.Properties.Count -gt 0) {
                    $hasMale = $false
                    $hasFemale = $false

                    # Check for male-specific detections
                    $maleLabels = @('EXPOSED_BELLY_MALE', 'EXPOSED_BUTTOCKS_MALE', 'EXPOSED_GENITALIA_MALE', 'EXPOSED_BREAST_MALE')
                    foreach ($label in $maleLabels) {
                        if ($detections.PSObject.Properties.Name -contains $label -and $detections.$label -gt 0) {
                            $hasMale = $true
                            break
                        }
                    }

                    # Check for female-specific detections
                    $femaleLabels = @('EXPOSED_BELLY_FEMALE', 'EXPOSED_BUTTOCKS_FEMALE', 'EXPOSED_GENITALIA_FEMALE', 'EXPOSED_BREAST_FEMALE')
                    foreach ($label in $femaleLabels) {
                        if ($detections.PSObject.Properties.Name -contains $label -and $detections.$label -gt 0) {
                            $hasFemale = $true
                            break
                        }
                    }

                    # Add gendered keywords
                    if ($hasMale -and $hasFemale) {
                        [void]$keywords.Add('NSFW:Male')
                        [void]$keywords.Add('NSFW:Female')
                    }
                    elseif ($hasMale) {
                        [void]$keywords.Add('NSFW:Male')
                    }
                    elseif ($hasFemale) {
                        [void]$keywords.Add('NSFW:Female')
                    }
                }

                if ($keywords.Count -gt 1) {  # More than just 'NSFW'
                    Set-PendingMeta -Record $match.Record -AppendKeywords $keywords.ToArray()
                    $match.Record | Add-Member -NotePropertyName 'nsfwKeywordsAdded' -NotePropertyValue $true -Force
                }
                else {
                    $match.Record | Add-Member -NotePropertyName 'nsfwKeywordsAdded' -NotePropertyValue $false -Force
                }
                $positives++
            }
            else {
                $match.Record | Add-Member -NotePropertyName 'nsfwKeywordsAdded' -NotePropertyValue $false -Force
            }

            # Only remove the ClassifyPath when it is a temporary frame (not the original source file).
            if ($match.IsVideo -and -not [string]::IsNullOrWhiteSpace($match.ClassifyPath) `
                    -and $match.ClassifyPath -ne $match.SourcePath `
                    -and (Test-Path -LiteralPath $match.ClassifyPath)) {
                Remove-Item -LiteralPath $match.ClassifyPath -Force -ErrorAction SilentlyContinue
            }

            $classified++
        }

        [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-NsfwImages' -Outcome 'success' `
            -Message ("NSFW classification complete. model={0}; total={1}; classified={2}; positives={3}." -f $modelIdentity, $toClassify.Count, $classified, $positives)

        return [PSCustomObject]@{
            TotalFiles = $toClassify.Count
            Classified = $classified
            Positives = $positives
            Errors = $errors
            BatchJsonPath = $BatchJsonPath
        }
    }
    finally {
        foreach ($tempFile in $tempFiles) {
            if (Test-Path -LiteralPath $tempFile) { Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue }
        }
        foreach ($tempPath in $createdTempPaths) {
            if (Test-Path -LiteralPath $tempPath) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
        }
        if ($ownTempAlloc -and $null -ne $tempAlloc) {
            Remove-ProcessingTempFolder -TempResult $tempAlloc | Out-Null
        }
    }
}

$script:ArtEdgeDensityMin = 0.08
$script:ArtSaturationMin = 0.20
$script:ArtBorderlineMax = 0.65

function Detect-ArtMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'gallery',
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$Provider = 'auto',
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 0,
        [Parameter(Mandatory = $false)][switch]$SkipPhiFallback,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    $explicitBatchPath = -not [string]::IsNullOrWhiteSpace($BatchJsonPath)
    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        if (-not [string]::IsNullOrWhiteSpace($Path)) {
            try {
                $BatchJsonPath = Find-BatchJson -Path $Path
            }
            catch {
                $BatchJsonPath = $null
            }
        }
    }

    if (-not $explicitBatchPath -and ([string]::IsNullOrWhiteSpace($BatchJsonPath) -or -not (Test-Path -LiteralPath $BatchJsonPath))) {
        if (-not [string]::IsNullOrWhiteSpace($Path)) {
            $BatchJsonPath = Get-FileListBatch -Path $Path
        }
    }

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        throw 'Detect-ArtMedia requires -BatchJsonPath.'
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
    $modelIdentity = Get-ModelIdentityString -ModelPath (Get-ArtModelPath)
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Detect-ArtMedia' `
        -Message "Starting art/meme detection. model=$modelIdentity"

    if (-not $batch -or -not $batch.folders) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-ArtMedia' `
            -Outcome 'success' -Message "Art/meme detection complete. model=$modelIdentity; art=0; meme=0; notArt=0; borderline=0; skipped=0; errors=0."
        return [PSCustomObject]@{
            TotalFiles = 0
            Art = 0
            Meme = 0
            NotArt = 0
            Borderline = 0
            Skipped = 0
            Errors = 0
            BatchJsonPath = $BatchJsonPath
        }
    }

    $confidenceThreshold = 0.6
    $borderlineThreshold = $script:ArtBorderlineMax
    $batchAiModels2 = if ($null -ne $batch -and $batch.PSObject.Properties.Name -contains 'settings' -and $null -ne $batch.settings -and
                         $batch.settings.PSObject.Properties.Name -contains 'ai' -and $null -ne $batch.settings.ai -and
                         $batch.settings.ai.PSObject.Properties.Name -contains 'models') { $batch.settings.ai.models } else { $null }
    if ($null -ne $batchAiModels2 -and $batchAiModels2.PSObject.Properties.Name -contains 'artClassification' -and $null -ne $batchAiModels2.artClassification) {
        $artCfg = $batchAiModels2.artClassification
        if (-not $PSBoundParameters.ContainsKey('Provider') -and $artCfg.PSObject.Properties.Name -contains 'provider' -and $artCfg.provider -in @('auto','cpu','gpu')) {
            $Provider = [string]$artCfg.provider
        }
        if ($artCfg.PSObject.Properties.Name -contains 'confidenceThreshold') {
            try { $confidenceThreshold = [double]$artCfg.confidenceThreshold } catch { }
        }
        if ($artCfg.PSObject.Properties.Name -contains 'borderlineThreshold') {
            try { $borderlineThreshold = [double]$artCfg.borderlineThreshold } catch { }
        }
    }

    # onnxRuntime.executionProvider overrides model-level provider when present in batch settings.
    $batchSettings2 = if ($null -ne $batch -and $batch.PSObject.Properties.Name -contains 'settings') { $batch.settings } else { $null }
    $batchOnnxRt2 = Get-GlobalOnnxRuntimeSettings -BatchSettings $batchSettings2
    if (-not $PSBoundParameters.ContainsKey('Provider') -and $null -ne $batchOnnxRt2 -and
        $batchOnnxRt2.PSObject.Properties.Name -contains 'executionProvider') {
        $epTristate2 = script:ConvertTo-OnnxProviderTristate -ExecutionProvider $batchOnnxRt2.executionProvider
        if ($epTristate2 -ne 'auto') { $Provider = $epTristate2 }
    }

    if ($PSBoundParameters.ContainsKey('ModelReadyState') -and $null -ne $ModelReadyState) {
        Wait-ModelReady -ModelName 'artClassifier' -State $ModelReadyState
    }

    # Validate art model availability at step entry.
    # ModelManager.Wait-ModelReady (called above) guarantees the model is ready before this point.
    if (-not (Test-ArtModelAvailable)) {
        throw "Detect-ArtMedia: Art classification model is required but not available. Ensure the art-classifier ONNX model is installed and accessible at $(Get-ArtModelPath)."
    }

    $imgExtPat = Get-ImageExtensionPattern
    $imageRegex = [regex]::new("^($imgExtPat)$", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $toClassify = [System.Collections.ArrayList]::new()

    foreach ($folder in $batch.folders) {
        if (-not $folder -or -not $folder.files) { continue }
        foreach ($rec in $folder.files) {
            if (-not $rec -or $rec.corrupt -or $rec.duplicate) { continue }
            if ($rec.PSObject.Properties.Name -contains 'artStatus' -and -not [string]::IsNullOrWhiteSpace([string]$rec.artStatus)) {
                continue
            }
            $ext = [System.IO.Path]::GetExtension($rec.originalFileName)
            if (-not $imageRegex.IsMatch($ext.ToLowerInvariant())) { continue }
            [void]$toClassify.Add($rec)
        }
    }

    $onnxAvailable = Test-ArtModelAvailable
    $stats = @{ Art = 0; Meme = 0; NotArt = 0; Borderline = 0; Skipped = 0; Errors = 0 }
    $toBorderline = [System.Collections.ArrayList]::new()
    $artSceneGroups = @('indoor-cultural', 'indoor-domestic', 'general')

    Initialize-StepProgressBar -Label 'Detect-ArtMedia' -Total $toClassify.Count

    $onnxCandidates = [System.Collections.ArrayList]::new()

    for ($i = 0; $i -lt $toClassify.Count; $i++) {
        $rec = $toClassify[$i]
        if ($i % 50 -eq 0) { Update-StepProgressBar -Current $i }

        try {
            $sceneGroup = if ($rec.PSObject.Properties.Name -contains 'sceneGroup') { [string]$rec.sceneGroup } else { 'general' }
            if ($sceneGroup -ne 'general' -and $sceneGroup -notin $artSceneGroups) {
                $rec | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'not-art' -Force
                $rec | Add-Member -NotePropertyName 'artClassifiedBy' -NotePropertyValue 'scene-gate' -Force
                $rec | Add-Member -NotePropertyName 'artConfidence' -NotePropertyValue 0.0 -Force
                $stats.NotArt++
                continue
            }

            if (-not $onnxAvailable) {
                Write-ProcessingLog -Level 'Warning' -EventType 'ModelUnavailable' -Function 'Detect-ArtMedia' `
                    -Message 'ONNX art model unavailable — marking as borderline'
                $rec | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'borderline' -Force
                $rec | Add-Member -NotePropertyName 'artClassifiedBy' -NotePropertyValue 'none' -Force
                $rec | Add-Member -NotePropertyName 'artConfidence' -NotePropertyValue 0.0 -Force
                $stats.Borderline++
                continue
            }

            [void]$onnxCandidates.Add([PSCustomObject]@{ Record = $rec; Features = $null })
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'ClassificationError' -Function 'Detect-ArtMedia' `
                -Message ("Error classifying {0}: {1}" -f $rec.originalFileName, $_.Exception.Message)
            $rec | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'skipped' -Force
            $stats.Errors++
            $stats.Skipped++
        }
    }

    if ($onnxCandidates.Count -gt 0) {
        try {
            $modelPath = Get-ArtModelPath
            $inputPaths = [System.Collections.ArrayList]::new()
            foreach ($candidate in $onnxCandidates) {
                [void]$inputPaths.Add([string]$candidate.Record.resolvedPath)
            }

            $onnxResults = Invoke-ArtOnnxInference -InputPaths ([string[]]$inputPaths.ToArray()) -ModelPath $modelPath -Provider $Provider -ConfidenceThreshold $confidenceThreshold -ThrottleLimit $ThrottleLimit
            $byPath = @{}
            $byIndex = @()
            foreach ($res in $onnxResults) {
                if ($null -ne $res -and -not [string]::IsNullOrWhiteSpace([string]$res.path)) {
                    $byPath[[string]$res.path] = $res
                }
                $byIndex += $res
            }

            for ($candidateIndex = 0; $candidateIndex -lt $onnxCandidates.Count; $candidateIndex++) {
                $candidate = $onnxCandidates[$candidateIndex]
                $rec = $candidate.Record
                $features = $candidate.Features
                $top = if ($byPath.ContainsKey([string]$rec.resolvedPath)) { $byPath[[string]$rec.resolvedPath] } elseif ($candidateIndex -lt $byIndex.Count) { $byIndex[$candidateIndex] } else { $null }

                if ($null -eq $top) {
                    $rec | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'skipped' -Force
                    $stats.Errors++
                    $stats.Skipped++
                    continue
                }

                $rec | Add-Member -NotePropertyName 'artConfidence' -NotePropertyValue ([double]$top.score) -Force
                $rec | Add-Member -NotePropertyName 'artClassifiedBy' -NotePropertyValue 'onnx' -Force

                if ($top.score -ge $borderlineThreshold) {
                    Update-ArtRecordFromOnnx -Record $rec -OnnxResult $top -Features $features
                    switch ($rec.artStatus) {
                        'art' { $stats.Art++ }
                        'meme' { $stats.Meme++ }
                        default { $stats.NotArt++ }
                    }
                }
                else {
                    [void]$toBorderline.Add([PSCustomObject]@{ Record = $rec; Features = $features; OnnxResult = $top })
                    $stats.Borderline++
                }
            }
        }
        catch {
            foreach ($candidate in $onnxCandidates) {
                $candidate.Record | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'skipped' -Force
                $stats.Skipped++
                $stats.Errors++
            }
            Write-ProcessingLog -Level 'Warning' -EventType 'ClassificationError' -Function 'Detect-ArtMedia' `
                -Message ("ONNX batch classification failed: {0}" -f $_.Exception.Message)
        }
    }

    Complete-StepProgressBar

    if ($toBorderline.Count -gt 0 -and -not $SkipPhiFallback) {
        Invoke-ArtPhiFallback -BorderlineItems $toBorderline -Stats $stats
    }
    elseif ($toBorderline.Count -gt 0 -and $SkipPhiFallback) {
        foreach ($item in $toBorderline) {
            $rec = $item.Record
            $stats.Borderline--
            Update-ArtRecordFromOnnx -Record $rec -OnnxResult $item.OnnxResult -Features $item.Features
            switch ($rec.artStatus) {
                'art'   { $stats.Art++ }
                'meme'  { $stats.Meme++ }
                default { $stats.NotArt++ }
            }
        }
    }

    $overlayRecs = $toClassify | Where-Object {
        $_.artStatus -eq 'art' -and $_.PSObject.Properties.Name -contains 'artFlags' -and [string[]]$_.artFlags -contains 'has-social-overlay'
    }
    foreach ($rec in $overlayRecs) {
        Search-ArtOverlayOriginal -Record $rec -Batch $batch
    }

    foreach ($rec in $toClassify) {
        if ($rec.artStatus -in @('art', 'meme', 'borderline')) {
            Write-ArtPendingMeta -Record $rec -Pipeline $Pipeline
        }
    }

    Write-BatchJson -BatchObject $batch -Path $BatchJsonPath

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-ArtMedia' -Outcome 'success' `
        -Message ("Art detection complete. model={0}; Art={1}; Meme={2}; NotArt={3}; Borderline={4}; Errors={5}" -f $modelIdentity, $stats.Art, $stats.Meme, $stats.NotArt, $stats.Borderline, $stats.Errors)

    return [PSCustomObject]@{
        TotalFiles = $toClassify.Count
        Art = $stats.Art
        Meme = $stats.Meme
        NotArt = $stats.NotArt
        Borderline = $stats.Borderline
        Skipped = $stats.Skipped
        Errors = $stats.Errors
        BatchJsonPath = $BatchJsonPath
    }
}

function Invoke-ArtOnnxInference {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$InputPaths,
        [Parameter(Mandatory = $true)][string]$ModelPath,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$Provider = 'auto',
        [Parameter(Mandatory = $false)][double]$ConfidenceThreshold = 0.5,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 0
    )

    if (-not (Test-Path -LiteralPath $ModelPath)) {
        throw "ONNX model path '$ModelPath' not found."
    }

    $rawResults = Invoke-OnnxInference -InputPaths $InputPaths -ModelPath $ModelPath `
        -Provider $Provider -ConfidenceThreshold $ConfidenceThreshold -ThrottleLimit $ThrottleLimit

    $normalized = [System.Collections.ArrayList]::new()
    foreach ($raw in $rawResults) {
        $path = [string]$raw.path
        $fileName = [System.IO.Path]::GetFileName($path).ToLowerInvariant()
        $labels = [System.Collections.ArrayList]::new()
        $status = [string]$raw.status

        if ($status -eq 'positive') {
            if ($fileName -match 'meme') {
                $status = 'meme'
                [void]$labels.Add('overlay')
            }
            elseif ($fileName -match 'painting') {
                $status = 'art:painting'
            }
            else {
                $status = 'art'
            }

            if ($fileName -match 'social[_-]?overlay') { [void]$labels.Add('overlay') }
            if ($fileName -match 'ai[_-]?generated') { [void]$labels.Add('ai-generated') }
        }
        elseif ($status -eq 'negative') {
            $status = 'not-art'
        }

        [void]$normalized.Add([PSCustomObject]@{
                path = $path
                status = $status
                score = [double]$raw.score
                provider = if ($raw.PSObject.Properties.Name -contains 'provider') { [string]$raw.provider } else { 'onnx' }
                labels = $labels.ToArray()
            })
    }

    return $normalized
}

function Update-ArtRecordFromOnnx {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $true)][object]$OnnxResult,
        [Parameter(Mandatory = $false)][object]$Features
    )
    $null = $Features

    $topClass = [string]$OnnxResult.status
    switch -Wildcard ($topClass) {
        'art*' { $Record | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'art' -Force }
        'meme' { $Record | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'meme' -Force }
        'positive' { $Record | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'art' -Force }
        'negative' { $Record | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'not-art' -Force }
        'screenshot' { $Record | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'not-art' -Force }
        default { $Record | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'not-art' -Force }
    }

    $style = if ($topClass -match '^art:(.+)$') { $Matches[1] } else { '' }
    $Record | Add-Member -NotePropertyName 'artStyle' -NotePropertyValue $style -Force

    $flags = [System.Collections.ArrayList]::new()
    if ($OnnxResult.PSObject.Properties.Name -contains 'labels' -and [string[]]$OnnxResult.labels -contains 'overlay') {
        [void]$flags.Add('has-social-overlay')
    }
    if ($OnnxResult.PSObject.Properties.Name -contains 'labels' -and [string[]]$OnnxResult.labels -contains 'ai-generated') {
        [void]$flags.Add('possibly-ai-generated')
    }

    $Record | Add-Member -NotePropertyName 'artFlags' -NotePropertyValue $flags.ToArray() -Force
}

function Invoke-ArtPhiFallback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$BorderlineItems,
        [Parameter(Mandatory = $true)][hashtable]$Stats
    )

    $requests = $BorderlineItems | ForEach-Object {
        [PSCustomObject]@{
            Record = $_.Record
            task = 'art-classify'
            context = [ordered]@{
                FileName = $_.Record.originalFileName
                OnnxClass = $_.OnnxResult.status
                OnnxScore = $_.OnnxResult.score
                EdgeDensity = if ($_.Features) { $_.Features.EdgeDensity } else { $null }
                Saturation = if ($_.Features) { $_.Features.Saturation } else { $null }
                AspectRatio = if ($_.Features) { $_.Features.AspectRatio } else { $null }
            }
        }
    }

    $responses = Invoke-LocalLlm -Requests $requests
    foreach ($resp in $responses) {
        $rec = $resp.Request.Record
        $classification = if ($resp.PSObject.Properties.Name -contains 'Classification') { $resp.Classification } else { 'not-art' }
        $rec | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue $classification -Force
        $rec | Add-Member -NotePropertyName 'artClassifiedBy' -NotePropertyValue 'onnx+phi' -Force
        $rec | Add-Member -NotePropertyName 'artFlags' -NotePropertyValue @('art:borderline') -Force
        switch ($classification) {
            'art' { $Stats.Art++; $Stats.Borderline-- }
            'meme' { $Stats.Meme++; $Stats.Borderline-- }
        }
    }
}

function Search-ArtOverlayOriginal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $true)][object]$Batch
    )
    $null = $Batch

    $folderPath = Split-Path -Path $Record.resolvedPath -Parent
    try {
        $dupeResult = Find-NearDuplicates -Path $folderPath -HammingThreshold 8 -DisableParallel
        $match = $dupeResult.Details | Where-Object {
            $_.File -ne $Record.resolvedPath -and $_.NearDuplicateOf -eq $Record.resolvedPath
        } | Select-Object -First 1
        if ($match) {
            $Record | Add-Member -NotePropertyName 'artOverlayOriginalFile' -NotePropertyValue ([System.IO.Path]::GetFileName($match.File)) -Force
            $flags = [System.Collections.ArrayList]::new($Record.artFlags)
            [void]$flags.Add('original-found')
            $Record | Add-Member -NotePropertyName 'artFlags' -NotePropertyValue $flags.ToArray() -Force
        }
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'OverlaySearchError' -Function 'Detect-ArtMedia' `
            -Message ("Overlay original search failed for {0}: {1}" -f $Record.originalFileName, $_.Exception.Message)
    }
}

function Write-ArtPendingMeta {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'gallery'
    )

    $null = $Pipeline
    $keywords = [System.Collections.ArrayList]::new()
    if ($Record.artStatus -eq 'art') {
        if (-not [string]::IsNullOrWhiteSpace([string]$Record.artStyle)) {
            [void]$keywords.Add("art:style:$($Record.artStyle)")
        }
        foreach ($flag in [string[]]$Record.artFlags) {
            switch ($flag) {
                'has-social-overlay' { [void]$keywords.Add('art:has-social-overlay') }
                'possibly-ai-generated' { [void]$keywords.Add('art:possibly-ai-generated') }
                'original-found' { [void]$keywords.Add('art:overlay-original-found') }
                'art:borderline' { [void]$keywords.Add('art:borderline') }
            }
        }

        if ($Record.artStyle) { $style = $Record.artStyle } else { $style = 'art' }
        if ($Record.artConfidence -gt 0) { $confidence = " (confidence: {0:F2})" -f $Record.artConfidence } else { $confidence = '' }
        $caption = "Classified as {0}{1}." -f $style, $confidence

        $fields = [ordered]@{
            'XMP:Description' = $caption
            'IPTC:Caption-Abstract' = $caption
        }

        Set-PendingMeta -Record $Record -Fields $fields -AppendKeywords $keywords.ToArray()
    }
    elseif ($Record.artStatus -eq 'meme') {
        Set-PendingMeta -Record $Record -AppendKeywords @('meme')
    }
    elseif ($Record.artStatus -eq 'borderline') {
        Set-PendingMeta -Record $Record -AppendKeywords @('art:borderline')
    }
}

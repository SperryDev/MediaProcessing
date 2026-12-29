# ---------------------------------------------------------------------------
# Public: Invoke-AiEnrichment
# ---------------------------------------------------------------------------
function Invoke-AiEnrichment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][scriptblock]$LlmInvoke,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $basePath = (Resolve-Path -LiteralPath $Path).Path

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Invoke-AiEnrichment' `
        -Message "Starting AI enrichment for path: $basePath"

    if ($PSBoundParameters.ContainsKey('BatchJsonPath') -and [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        $BatchJsonPath = $null
    }

    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path $basePath
        $BatchJsonPath = if ($existing) { $existing } else { Get-FileListBatch -Path $basePath }
    }
    elseif (-not (Test-Path -LiteralPath $BatchJsonPath)) {
        throw "Batch JSON path '$BatchJsonPath' does not exist."
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
    $settings = Get-AiEnrichmentSettings -Settings $batch.settings

    if (-not $settings.enabled) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-AiEnrichment' `
            -Outcome 'success' -Message 'AI enrichment complete. enriched=0; errors=0 (not enabled in settings).'
        return [PSCustomObject]@{ Enriched = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
    }

    if ($PSBoundParameters.ContainsKey('ModelReadyState') -and $null -ne $ModelReadyState) {
        Wait-ModelReady -ModelName 'llm' -State $ModelReadyState
    }

    if (-not (Test-LocalLlmAvailable)) {
        Write-ProcessingLog -Level 'Warning' -EventType 'FunctionSummary' -Function 'Invoke-AiEnrichment' `
            -Outcome 'success' -Message 'AI enrichment complete. enriched=0; errors=0 (local LLM unavailable).'
        return [PSCustomObject]@{ Enriched = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
    }

    if ($null -eq $LlmInvoke) {
        $LlmInvoke = {
            param($Requests)
            Invoke-LocalLlm -Requests $Requests
        }
    }

    $records = Get-EligibleBatchRecords -Batch $batch -RequireExtension
    Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Invoke-AiEnrichment' `
        -Message "Starting AI enrichment for $($records.Count) file(s)."

    $stats = [ordered]@{
        TotalFiles = $records.Count
        Enriched = 0
        KeywordsAdded = 0
        CaptionsGenerated = 0
        NsfwFlagged = 0
        QualityAssessed = 0
        SceneClassified = 0
        ScanDetected = 0
        SemanticCorruptDetected = 0
        OcrExtracted = 0
        Errors = 0
    }

    if ($records.Count -eq 0) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-AiEnrichment' `
            -Outcome 'success' -Message 'AI enrichment complete. enriched=0; errors=0 (no matching files).'
        $result = [ordered]@{}
        foreach ($kv in $stats.GetEnumerator()) { $result[$kv.Key] = $kv.Value }
        $result.BatchJsonPath = $BatchJsonPath
        return [PSCustomObject]$result
    }

    $requests = [System.Collections.ArrayList]::new()
    foreach ($rec in $records) {
        $source = Get-MediaSource -OriginalMeta $rec.originalMeta -FileName $rec.originalFileName
        $requests.Add([PSCustomObject]@{
            Record    = $rec
            Task      = 'multi-task'
            ImagePath = $rec.resolvedPath
            Context   = [ordered]@{
                FileName      = $rec.originalFileName
                Source        = $source
                Path          = $rec.resolvedPath
                IsScannedPrint = if ($rec.PSObject.Properties.Name -contains 'isScannedPrint') { [bool]$rec.isScannedPrint } else { $false }
            }
        }) | Out-Null

        $isImage = $false
        try { $isImage = [System.IO.Path]::GetExtension($rec.resolvedPath).ToLowerInvariant() -in @('.jpg','.jpeg','.png','.webp','.heic') } catch { Write-Verbose "Invoke-AiEnrichment: failed to inspect '$($rec.resolvedPath)' — $($_.Exception.Message)"; $isImage = $false }

        if ($isImage) {
            $requests.Add([PSCustomObject]@{
                Record    = $rec
                Task      = 'scene-classify'
                ImagePath = $rec.resolvedPath
                Context   = [ordered]@{
                    FileName = $rec.originalFileName
                    Source   = $source
                    Path     = $rec.resolvedPath
                }
            }) | Out-Null

                $requests.Add([PSCustomObject]@{
                    Record    = $rec
                    Task      = 'quality-assess'
                    ImagePath = $rec.resolvedPath
                    Context   = [ordered]@{
                        FileName = $rec.originalFileName
                        Source   = $source
                        Path     = $rec.resolvedPath
                    }
                }) | Out-Null


            if ($rec.PSObject.Properties.Name -contains 'isScannedPrint' -and $rec.isScannedPrint) {
                $requests.Add([PSCustomObject]@{
                    Record    = $rec
                    Task      = 'ocr-extract'
                    ImagePath = $rec.resolvedPath
                    Context   = [ordered]@{
                        FileName = $rec.originalFileName
                        Source   = $source
                        Path     = $rec.resolvedPath
                    }
                }) | Out-Null
            }
        }

        $requests.Add([PSCustomObject]@{
            Record    = $rec
            Task      = 'semantic-corrupt'
            ImagePath = $rec.resolvedPath
            Context   = [ordered]@{
                FileName = $rec.originalFileName
                Source   = $source
                Path     = $rec.resolvedPath
            }
        }) | Out-Null

        if (-not ($rec.originalMeta -and ($rec.originalMeta.'IPTC:Caption-Abstract' -or $rec.originalMeta.'XMP:Description'))) {
            $requests.Add([PSCustomObject]@{
                Record    = $rec
                Task      = 'caption-generate'
                ImagePath = $rec.resolvedPath
                Context   = [ordered]@{
                    FileName = $rec.originalFileName
                    Source   = $source
                }
            }) | Out-Null
        }
    }

    $responses = & $LlmInvoke -Requests $requests
    if (-not $responses) {
        Write-ProcessingLog -Level 'Warning' -EventType 'FunctionSummary' -Function 'Invoke-AiEnrichment' `
            -Message 'AI enrichment returned no results.'
        $result = [ordered]@{}
        foreach ($kv in $stats.GetEnumerator()) { $result[$kv.Key] = $kv.Value }
        $result.BatchJsonPath = $BatchJsonPath
        return [PSCustomObject]$result
    }

    foreach ($response in $responses) {
        if ($response.Status -ne 'ok') {
            $stats.Errors++ ; continue
        }

        $rec = $response.Request.Record
        if (-not $rec) { $stats.Errors++; continue }

        if ($response.Task -eq 'multi-task') {
            if ($response.Keywords -and $response.Keywords.Count -gt 0) {
                Set-PendingMeta -Record $rec -AppendKeywords $response.Keywords
                Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:ai-tagged')
                $stats.KeywordsAdded++
            }

            # Quality flags may include blur and exposure issues as well as intentional stylized effects
            # such as filters. These are mapped to pipeline keywords like pipeline:quality:filter.
            if ($response.QualityFlags -and $response.QualityFlags.Count -gt 0) {
                $qualityKeywords = $response.QualityFlags | ForEach-Object { "pipeline:quality:$($_)" }
                Set-PendingMeta -Record $rec -AppendKeywords $qualityKeywords
            }

            if ($response.PlaceCategory) {
                Set-PendingMeta -Record $rec -AppendKeywords @("pipeline:place:$($response.PlaceCategory)")
            }

            if ($response.PSObject.Properties.Name -contains 'IsNsfw') {
                $rec | Add-Member -NotePropertyName 'aiNsfw' -NotePropertyValue ([bool]$response.IsNsfw) -Force
                if ($response.IsNsfw) {
                    Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:ai-nsfw','NSFW')
                    if (-not $settings.nsfwEnabled) {
                        $stats.NsfwFlagged++
                    }
                }
            }
        }
        elseif ($response.Task -eq 'caption-generate' -and -not [string]::IsNullOrWhiteSpace($response.Caption)) {
            $fields = [ordered]@{
                'IPTC:Caption-Abstract' = $response.Caption
                'XMP:Description'        = $response.Caption
            }
            Set-PendingMeta -Record $rec -Fields $fields
            Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:ai-captioned')
            $stats.CaptionsGenerated++
        }
        elseif ($response.Task -eq 'scan-detect') {
            if ($response.IsScannedPrint) {
                Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:ai-scanned-print')
                $rec | Add-Member -NotePropertyName 'aiScannedPrint' -NotePropertyValue $true -Force
                $stats.ScanDetected++
            }
            if ($response.PSObject.Properties.Name -contains 'EraEstimate' -and -not [string]::IsNullOrWhiteSpace($response.EraEstimate)) {
                $rec | Add-Member -NotePropertyName 'aiScanEraEstimate' -NotePropertyValue $response.EraEstimate -Force
            }
        }
        elseif ($response.Task -eq 'scene-classify' -and $response.PlaceCategory) {
            Set-PendingMeta -Record $rec -AppendKeywords @("pipeline:place:$($response.PlaceCategory)")
            if ($response.Keywords -and $response.Keywords.Count -gt 0) {
                Set-PendingMeta -Record $rec -AppendKeywords $response.Keywords
            }
            $rec | Add-Member -NotePropertyName 'aiSceneCategory' -NotePropertyValue $response.PlaceCategory -Force
            $stats.SceneClassified++
        }
        elseif ($response.Task -eq 'quality-assess') {
            # Quality flags may include blur, focus, exposure, noise, obstruction, or filter effects.
            # Any flag is converted to a pipeline keyword for filtering and downstream logic.
            if ($response.QualityFlags -and $response.QualityFlags.Count -gt 0) {
                $qualityKeywords = $response.QualityFlags | ForEach-Object { "pipeline:quality:$($_)" }
                Set-PendingMeta -Record $rec -AppendKeywords $qualityKeywords
                $stats.KeywordsAdded += $qualityKeywords.Count
            }
            if ($response.Keywords -and $response.Keywords.Count -gt 0) {
                Set-PendingMeta -Record $rec -AppendKeywords $response.Keywords
                $stats.KeywordsAdded += $response.Keywords.Count
            }
            if ($response.PSObject.Properties.Name -contains 'IsMeme' -and $response.IsMeme) {
                Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:quality:meme','meme')
                $stats.KeywordsAdded += 2
            }
            $rec | Add-Member -NotePropertyName 'aiQualityAssessed' -NotePropertyValue $true -Force
            $stats.QualityAssessed++
        }
        elseif ($response.Task -eq 'semantic-corrupt') {
            if ($response.IsCorrupt) {
                Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:ai-corrupt')
                $rec | Add-Member -NotePropertyName 'aiSemanticCorrupt' -NotePropertyValue $true -Force
                if ($response.PSObject.Properties.Name -contains 'Reason' -and -not [string]::IsNullOrWhiteSpace($response.Reason)) {
                    $rec | Add-Member -NotePropertyName 'aiSemanticCorruptReason' -NotePropertyValue $response.Reason -Force
                }
                $stats.SemanticCorruptDetected++
            }
        }
        elseif ($response.Task -eq 'ocr-extract' -and -not [string]::IsNullOrWhiteSpace($response.OcrText)) {
            $rec | Add-Member -NotePropertyName 'aiOcrText' -NotePropertyValue $response.OcrText -Force
            Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:ai-ocr')
            $stats.OcrExtracted++
        }

        if ($response.Task -eq 'multi-task' -or $response.Task -eq 'caption-generate') {
            $stats.Enriched++
        }
        elseif ($response.Task -in @('scan-detect','scene-classify','semantic-corrupt','ocr-extract')) {
            $stats.Enriched++
        }
    }

    if ($settings.nsfwEnabled) {
        try {
            $nsfwMap = @{}
            foreach ($rec in $records) {
                if ($rec.resolvedPath) { $nsfwMap[$rec.resolvedPath] = $rec }
            }

            $nsfwCandidates = @{}
            foreach ($path in $nsfwMap.Keys) {
                $rec = $nsfwMap[$path]
                if ($rec.PSObject.Properties.Name -contains 'aiNsfw') {
                    if ([bool]$rec.aiNsfw) { $nsfwCandidates[$path] = $rec }
                }
                else {
                    $nsfwCandidates[$path] = $rec
                }
            }

            if ($nsfwCandidates.Count -gt 0) {
                $nsfwInputFile = Join-Path $env:TEMP ("nsfw_input_{0}.json" -f ([guid]::NewGuid()))
                $nsfwCandidates.Keys | ConvertTo-Json -Compress | Set-Content -LiteralPath $nsfwInputFile -Encoding UTF8
                try {
                    $nsfwResults = Get-ContentModerationResults -InputFile $nsfwInputFile -ModelPath $settings.nsfwModelPath -Provider $settings.nsfwProvider -ConfidenceThreshold $settings.nsfwConfidenceThreshold `
                        -SceneTypeThresholds $settings.sceneTypeThresholds
                    foreach ($result in $nsfwResults) {
                        if (-not $result -or -not ($result.PSObject.Properties.Name -contains 'path')) { continue }
                        $path = [string]$result.path
                        if (-not $nsfwCandidates.ContainsKey($path)) { continue }
                        $rec = $nsfwCandidates[$path]
                        $status = if ($result.PSObject.Properties.Name -contains 'status') { [string]$result.status } else { 'error' }
                        if ($status -eq 'positive') {
                            Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:ai-nsfw','NSFW')
                            $rec | Add-Member -NotePropertyName 'aiNsfw' -NotePropertyValue $true -Force
                            $stats.NsfwFlagged++
                        }
                    }
                }
                finally {
                    if (Test-Path -LiteralPath $nsfwInputFile) { Remove-Item -LiteralPath $nsfwInputFile -Force -ErrorAction SilentlyContinue }
                }
            }
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'FunctionSummary' -Function 'Invoke-AiEnrichment' `
                -Message ("NSFW classification failed: {0}" -f $_.Exception.Message)
            $stats.Errors++
        }
    }

    [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-AiEnrichment' `
        -Outcome 'success' `
        -Message ('AI enrichment complete. files={0}; enriched={1}; captions={2}; nsfw={3}; qualityAssessed={4}; sceneClassified={5}; scanDetected={6}; ocrExtracted={7}; errors={8}' -f $stats.TotalFiles, $stats.Enriched, $stats.CaptionsGenerated, $stats.NsfwFlagged, $stats.QualityAssessed, $stats.SceneClassified, $stats.ScanDetected, $stats.OcrExtracted, $stats.Errors)

    $result = [ordered]@{}
    foreach ($kv in $stats.GetEnumerator()) { $result[$kv.Key] = $kv.Value }
    $result.BatchJsonPath = $BatchJsonPath
    return [PSCustomObject]$result
}

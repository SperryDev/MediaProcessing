# ---------------------------------------------------------------------------
# Public: Find-NearDuplicates
# ---------------------------------------------------------------------------
function Find-NearDuplicates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder = 'Duplicates',
        [Parameter(Mandatory = $false)][int]$HammingThreshold = 10,
        [Parameter(Mandatory = $false)][double]$HistogramCorrelationMin = 0.85,
        [Parameter(Mandatory = $false)][int]$LargeBucketThreshold = 500,
        [Parameter(Mandatory = $false)][switch]$DisableParallel,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $basePath = (Resolve-Path -LiteralPath $Path).Path

    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path $basePath
        $BatchJsonPath = if ($existing) { $existing } else { Get-FileListBatch -Path $basePath }
    }
    elseif (-not (Test-Path -LiteralPath $BatchJsonPath)) {
        throw "Batch JSON path '$BatchJsonPath' does not exist."
    }

    if (-not (Initialize-PHashLibrary)) {
        Write-ProcessingLog -Level 'Warning' -EventType 'FunctionStart' -Function 'Find-NearDuplicates' `
            -Message 'Perceptual hash library unavailable; skipping near-duplicate detection.'
        return [PSCustomObject]@{
            TotalFiles = 0
            NearDuplicatesFound = 0
            NearDuplicateGroups = 0
            DuplicatesMoved = 0
            Errors = 0
            Details = @()
            BatchJsonPath = (Get-Item -LiteralPath $BatchJsonPath).FullName
        }
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath -IncludeDuplicates }
    $sourceRoot = if ($batch.sourcePath) { [string]$batch.sourcePath } else { $basePath }
    $imgExtPat = Get-ImageExtensionPattern
    if (-not $imgExtPat) { $imgExtPat = '\.jpg|\.jpeg|\.png|\.webp|\.bmp|\.tif|\.tiff' }
    $imageRegex = if ($imgExtPat -is [string]) { [regex]::new("^($imgExtPat)$", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) } else { $imgExtPat }

    $records = [System.Collections.ArrayList]::new()
    foreach ($folder in $batch.folders) {
        if (-not $folder) { continue }
        foreach ($f in $folder.files) {
            if (-not $f -or $f.corrupt -or $f.duplicate -or $f.blurMoved) { continue }
            if (-not $f.resolvedPath -or -not (Test-Path -LiteralPath $f.resolvedPath)) { continue }
            $ext = [System.IO.Path]::GetExtension($f.resolvedPath)
            if (-not $ext) { continue }
            if (-not $imageRegex.IsMatch($ext.ToLowerInvariant())) { continue }
            [void]$records.Add($f)
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Find-NearDuplicates' `
        -Message "Starting near-duplicate detection (Find-NearDuplicates) for $($records.Count) image file(s) in '$basePath'."

    $bucketMap = [ordered]@{}
    $stats = @{ TotalFiles = $records.Count; CandidateFiles = 0; SkippedNoResolution = 0; LargeBucketsSearched = 0; NearDuplicatesFound = 0; NearDuplicateGroups = 0; DuplicatesMoved = 0; Errors = 0; Details = [System.Collections.ArrayList]::new() }

    $contentHashScriptPath = Join-Path -Path $PSScriptRoot -ChildPath '..\helpers\core\ContentHash.ps1'
    . $contentHashScriptPath
    Initialize-PHashLibrary | Out-Null

    $batchContentHashes = @{}
    if ($DisableParallel) {
        $preferredHashAlgorithm = Get-PreferredHashAlgorithm
        $candidatePaths = [System.Collections.ArrayList]::new()
        foreach ($rec in $records) {
            if ($rec.resolvedPath -and (Test-Path -LiteralPath $rec.resolvedPath)) {
                [void]$candidatePaths.Add($rec.resolvedPath)
            }
        }
        if ($candidatePaths.Count -gt 0) {
            $batchContentHashes = Get-ContentHashBatch -FilePaths ([string[]]$candidatePaths.ToArray()) -Algorithm $preferredHashAlgorithm
        }
    }

    $phaseOneResults = [System.Collections.ArrayList]::new()
    if ($DisableParallel) {
        Write-Verbose 'DisableParallel flag set; using sequential pHash computation.'
    }
    foreach ($rec in $records) {
        if (-not $rec.id -or [string]::IsNullOrWhiteSpace([string]$rec.id)) {
            $rec | Add-Member -NotePropertyName 'id' -NotePropertyValue ([guid]::NewGuid().ToString()) -Force
        }
    }

    Set-StepProgress -Label 'Find-NearDuplicates' -Current 0 -Total $records.Count
    $phaseOneIndex = 0
    foreach ($rec in $records) {
        $phaseOneIndex++
        if ($phaseOneIndex % 50 -eq 0) {
            Set-StepProgress -Label 'Find-NearDuplicates' -Current $phaseOneIndex -Total $records.Count
        }
        try {
            $result = [PSCustomObject]@{
                Id               = $rec.id
                OriginalFileName = $rec.originalFileName
                ResolvedPath     = $rec.resolvedPath
                Outcome          = 'ok'
                SkipReason       = $null
                ErrorMessage     = $null
                PHash            = $null
                PHashMetric      = $null
                ContentHash      = $null
                DimensionMismatch = $false
                BucketKey        = $null
            }

            if (-not $rec.resolvedPath -or -not (Test-Path -LiteralPath $rec.resolvedPath)) {
                $result.Outcome = 'skipped'
                $result.SkipReason = 'no-resolution'
                [void]$phaseOneResults.Add($result)
                continue
            }

            if ($DisableParallel) {
                $result.ContentHash = if ($batchContentHashes.ContainsKey($rec.resolvedPath)) { $batchContentHashes[$rec.resolvedPath] } else { $null }
            }

            $openedImage = $null
            $decodedW = 0.0
            $decodedH = 0.0
            try {
                $openedImage = [System.Drawing.Image]::FromFile($rec.resolvedPath)
                $decodedW = [double]$openedImage.Width
                $decodedH = [double]$openedImage.Height
            }
            catch {
                $result.Outcome = 'skipped'
                $result.SkipReason = 'image-open-failed'
                $result.ErrorMessage = "Image open failed: $($_.Exception.Message)"
                [void]$phaseOneResults.Add($result)
                continue
            }

            try {
                $metric = Get-RecordResolutionMetric -Record $rec -DecodedWidth $decodedW -DecodedHeight $decodedH
                if (-not $metric.HasResolution) {
                    $result.Outcome = 'skipped'
                    $result.SkipReason = 'no-resolution'
                    [void]$phaseOneResults.Add($result)
                    continue
                }

                $result.PHashMetric = $metric
                $result.DimensionMismatch = $metric.DimensionMismatch
                $result.BucketKey = ([math]::Round($metric.Value * 2.0) / 2.0).ToString('F1')

                if (($rec.PSObject.Properties.Match('pHash').Count -gt 0) -and $rec.pHash) {
                    $result.PHash = $rec.pHash
                    [void]$phaseOneResults.Add($result)
                    continue
                }

                try {
                    $result.PHash = Get-PerceptualHash -FilePath $rec.resolvedPath -Image $openedImage
                }
                catch {
                    $result.Outcome = 'skipped'
                    $result.SkipReason = 'pHash-failed'
                    $result.ErrorMessage = "pHash failed: $($_.Exception.Message)"
                    [void]$phaseOneResults.Add($result)
                    continue
                }

                if ($null -eq $result.PHash) {
                    $result.Outcome = 'skipped'
                    $result.SkipReason = 'pHash-unavailable'
                    [void]$phaseOneResults.Add($result)
                    continue
                }

                [void]$phaseOneResults.Add($result)
            }
            finally {
                if ($null -ne $openedImage) { $openedImage.Dispose() }
            }
        }
        catch {
            [void]$phaseOneResults.Add([PSCustomObject]@{
                Id = $rec.id
                OriginalFileName = $rec.originalFileName
                ResolvedPath = $rec.resolvedPath
                Outcome = 'error'
                SkipReason = $null
                ErrorMessage = $_.Exception.Message
                PHash = $null
                PHashMetric = $null
                DimensionMismatch = $false
                BucketKey = $null
            })
        }
    }

    $recordById = @{}
    foreach ($rec in $records) {
        if (-not $rec.id -or [string]::IsNullOrWhiteSpace([string]$rec.id)) {
            $rec | Add-Member -NotePropertyName 'id' -NotePropertyValue ([guid]::NewGuid().ToString()) -Force
        }
        $recordById[$rec.id] = $rec
    }
    foreach ($result in $phaseOneResults) {
        if (-not $result.Id -or -not $recordById.ContainsKey($result.Id)) { continue }
        $rec = $recordById[$result.Id]
        switch ($result.Outcome) {
            'skipped' {
                $rec | Add-Member -NotePropertyName 'pHashSkipped' -NotePropertyValue $result.SkipReason -Force
                $stats.SkippedNoResolution++
            }
            'error' {
                if ($result.ErrorMessage) {
                    Write-ProcessingLog -Level 'Warning' -EventType 'PHashFailed' -Function 'Find-NearDuplicates' `
                        -FileName $result.OriginalFileName -Message $result.ErrorMessage
                }
                $rec | Add-Member -NotePropertyName 'pHashError' -NotePropertyValue $true -Force
                $stats.Errors++
            }
            'ok' {
                $rec | Add-Member -NotePropertyName 'pHashMetric' -NotePropertyValue $result.PHashMetric -Force
                if ($result.DimensionMismatch) {
                    $rec | Add-Member -NotePropertyName 'dimensionMismatch' -NotePropertyValue $true -Force
                }
                $rec | Add-Member -NotePropertyName 'pHash' -NotePropertyValue $result.PHash -Force
                $stats.CandidateFiles++
                if (-not $bucketMap.Contains($result.BucketKey)) { $bucketMap[$result.BucketKey] = [System.Collections.ArrayList]::new() }
                [void]$bucketMap[$result.BucketKey].Add($rec)
            }
        }
    }

    Set-StepProgress -Label 'Find-NearDuplicates' -Current $records.Count -Total $records.Count

    $processedPairs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $groupIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $histogramCache = [hashtable]::Synchronized(@{})

    foreach ($bucketKey in @($bucketMap.Keys)) {
        $bucketFiles = @($bucketMap[$bucketKey])
        $adjacentKey = ([double]$bucketKey + 0.5).ToString('F1')
        $adjacentFiles = if ($bucketMap.Contains($adjacentKey)) { @($bucketMap[$adjacentKey]) } else { @() }

        if ($bucketFiles.Count -gt $LargeBucketThreshold) {
            Write-Verbose "Find-NearDuplicates: using BK-tree search for bucket $bucketKey ($($bucketFiles.Count) files)"
            $stats.LargeBucketsSearched++
            $tree = Build-PHashBKTree -Records $bucketFiles
            foreach ($a in $bucketFiles) {
                $neighbors = Search-PHashBKTree -Root $tree -Hash $a.pHash -Threshold $HammingThreshold
                foreach ($b in $neighbors) {
                    if ($b.id -eq $a.id) { continue }
                    Process-PHashPair -RecordA $a -RecordB $b -ProcessedPairs $processedPairs -GroupIds $groupIds -SourceRoot $sourceRoot -BasePath $basePath -DuplicatesFolder $DuplicatesFolder -HammingThreshold $HammingThreshold -HistogramCorrelationMin $HistogramCorrelationMin -Stats $stats -HistogramCache $histogramCache
                }
            }
        }
        else {
            for ($i = 0; $i -lt $bucketFiles.Count; $i++) {
                $a = $bucketFiles[$i]
                for ($j = $i + 1; $j -lt $bucketFiles.Count; $j++) {
                    $b = $bucketFiles[$j]
                    Process-PHashPair -RecordA $a -RecordB $b -ProcessedPairs $processedPairs -GroupIds $groupIds -SourceRoot $sourceRoot -BasePath $basePath -DuplicatesFolder $DuplicatesFolder -HammingThreshold $HammingThreshold -HistogramCorrelationMin $HistogramCorrelationMin -Stats $stats -HistogramCache $histogramCache
                }
            }
        }

        foreach ($a in $bucketFiles) {
            foreach ($b in $adjacentFiles) {
                Process-PHashPair -RecordA $a -RecordB $b -ProcessedPairs $processedPairs -GroupIds $groupIds -SourceRoot $sourceRoot -BasePath $basePath -DuplicatesFolder $DuplicatesFolder -HammingThreshold $HammingThreshold -HistogramCorrelationMin $HistogramCorrelationMin -Stats $stats -HistogramCache $histogramCache
            }
        }
    }

    $stats.NearDuplicateGroups = $groupIds.Count

    [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)
    $resolvedBatchPath = [System.IO.Path]::GetFullPath($BatchJsonPath)

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Find-NearDuplicates' -Outcome 'success' `
        -Message ("Near-duplicate detection complete. files=$($stats.TotalFiles); candidates=$($stats.CandidateFiles); " +
                 "skippedNoResolution=$($stats.SkippedNoResolution); largeBuckets=$($stats.LargeBucketsSearched); groups=$($stats.NearDuplicateGroups); " +
                 "matches=$($stats.NearDuplicatesFound); moved=$($stats.DuplicatesMoved); errors=$($stats.Errors)")

    return [PSCustomObject]@{
        TotalFiles = $stats.TotalFiles
        CandidateFiles = $stats.CandidateFiles
        SkippedNoResolution = $stats.SkippedNoResolution
        LargeBucketsSearched = $stats.LargeBucketsSearched
        NearDuplicatesFound = $stats.NearDuplicatesFound
        NearDuplicateGroups = $stats.NearDuplicateGroups
        DuplicatesMoved = $stats.DuplicatesMoved
        Errors = $stats.Errors
        Details = $stats.Details.ToArray()
        BatchJsonPath = $resolvedBatchPath
    }
}

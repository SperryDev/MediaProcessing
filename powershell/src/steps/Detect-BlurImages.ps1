function Detect-BlurImages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][double]$UnrecoverableThreshold = 15.0,
        [Parameter(Mandatory = $false)][double]$BorderlineThreshold = 60.0,
        [Parameter(Mandatory = $false)][switch]$SkipLlmConfirmation,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-ImageMagickAvailable)) {
        throw 'ImageMagick is required for blur detection. Install from https://imagemagick.org/'
    }

    $explicitBatchPath = -not [string]::IsNullOrWhiteSpace($BatchJsonPath)

    if (-not $explicitBatchPath) {
        $BatchJsonPath = Find-BatchJson -Path $Path
    }

    if (-not $explicitBatchPath -and ([string]::IsNullOrWhiteSpace($BatchJsonPath) -or -not (Test-Path -LiteralPath $BatchJsonPath))) {
        $BatchJsonPath = Get-FileListBatch -Path $Path
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
    $imgExtPat = Get-ImageExtensionPattern
    $imageRegex = if ($imgExtPat -is [string]) {
        [regex]::new("^($imgExtPat)$", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    else {
        $imgExtPat
    }

    function Get-RecordKeywords {
        param([Parameter(Mandatory=$true)][object]$Rec)

        $keywords = [System.Collections.ArrayList]::new()
        if ($Rec.PSObject.Properties.Name -contains 'pendingKeywords' -and $Rec.pendingKeywords) {
            foreach ($kw in $Rec.pendingKeywords) {
                if (-not [string]::IsNullOrWhiteSpace($kw) -and -not $keywords.Contains([string]$kw)) { [void]$keywords.Add([string]$kw) }
            }
        }
        if ($Rec.PSObject.Properties.Name -contains 'updatedMeta' -and $Rec.updatedMeta) {
            if ($Rec.updatedMeta -is [System.Collections.IDictionary] -and $Rec.updatedMeta.Contains('_keywords')) {
                foreach ($kw in @($Rec.updatedMeta['_keywords'])) {
                    if (-not [string]::IsNullOrWhiteSpace($kw)) { [void]$keywords.Add([string]$kw) }
                }
            }
            elseif ($Rec.updatedMeta -and $Rec.updatedMeta.PSObject.Properties.Match('_keywords').Count -gt 0) {
                foreach ($kw in @($Rec.updatedMeta._keywords)) {
                    if (-not [string]::IsNullOrWhiteSpace($kw)) { [void]$keywords.Add([string]$kw) }
                }
            }
        }
        if ($Rec.PSObject.Properties.Name -contains 'originalMeta' -and $Rec.originalMeta) {
            if ($Rec.originalMeta -is [System.Collections.IDictionary] -and $Rec.originalMeta.Contains('_keywords')) {
                foreach ($kw in @($Rec.originalMeta['_keywords'])) {
                    if (-not [string]::IsNullOrWhiteSpace($kw)) { [void]$keywords.Add([string]$kw) }
                }
            }
            elseif ($Rec.originalMeta -and $Rec.originalMeta.PSObject.Properties.Match('_keywords').Count -gt 0) {
                foreach ($kw in @($Rec.originalMeta._keywords)) {
                    if (-not [string]::IsNullOrWhiteSpace($kw)) { [void]$keywords.Add([string]$kw) }
                }
            }
        }
        return $keywords
    }

    function Should-SkipBlurDetection {
        param([Parameter(Mandatory=$true)][object]$Rec)
        $keywords = Get-RecordKeywords -Rec $Rec
        if (-not $keywords) { return $false }
        if ($keywords.Contains('pipeline:quality:filter-effects') -or $keywords.Contains('pipeline:quality:intentional-blur')) {
            return $true
        }
        return $false
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Detect-BlurImages' `
        -Message 'Starting blur detection.'

    $toScore = [System.Collections.ArrayList]::new()
    foreach ($folder in $batch.folders) {
        if (-not $folder -or -not $folder.files) { continue }
        foreach ($rec in $folder.files) {
            if (-not $rec -or $rec.corrupt -or $rec.duplicate -or $rec.blurMoved) { continue }
            if (Should-SkipBlurDetection -Rec $rec) { continue }
            if ($rec.PSObject.Properties.Match('blurStatus').Count -gt 0 -and -not [string]::IsNullOrWhiteSpace([string]$rec.blurStatus)) { continue }
            $ext = [System.IO.Path]::GetExtension($rec.originalFileName)
            if (-not $ext) { continue }
            if (-not $imageRegex.IsMatch($ext.ToLowerInvariant())) { continue }
            [void]$toScore.Add($rec)
        }
    }

    $usable = 0
    $mild = 0
    $borderline = 0
    $unrecoverable = 0
    $errors = 0
    $toBorderlineCheck = [System.Collections.ArrayList]::new()

    if ($toScore.Count -gt 0) {
        Initialize-StepProgressBar -Label 'Blur scoring' -Total $toScore.Count
    }

    $count = 0
    foreach ($rec in $toScore) {
        $count++
        if ($count % 50 -eq 0) { Update-StepProgressBar -Current $count }

        try {
            $magickArgs = @(
                $rec.resolvedPath,
                '-colorspace', 'Gray',
                '-define', 'convolve:scale=1',
                '-morphology', 'Convolve', 'Laplacian:0',
                '-format', '%[fx:u.variance]',
                'info:'
            )
            $result = Invoke-ImageMagick -Args $magickArgs
            if ($result.ExitCode -ne 0) {
                $magickArgs[-2] = '%[fx:standard_deviation^2*255*255]'
                $result = Invoke-ImageMagick -Args $magickArgs
            }
            if ($result.ExitCode -ne 0) { throw "ImageMagick exited $($result.ExitCode)" }

            $outputLines = @($result.Output)
            $varianceText = if ($outputLines.Count -gt 0) { $outputLines[0].ToString().Trim() } else { '' }
            $variance = 0.0
            if (-not [double]::TryParse($varianceText, [ref]$variance)) {
                throw "Unable to parse blur variance from ImageMagick output: '$varianceText'"
            }

            $rec | Add-Member -NotePropertyName 'blurVariance' -NotePropertyValue $variance -Force
            $rec | Add-Member -NotePropertyName 'blurLlmConfirmed' -NotePropertyValue $false -Force
            $rec | Add-Member -NotePropertyName 'blurMoved' -NotePropertyValue $false -Force

            if ($variance -ge $BorderlineThreshold) {
                $rec | Add-Member -NotePropertyName 'blurStatus' -NotePropertyValue 'usable' -Force
                $usable++
            }
            elseif ($variance -ge $UnrecoverableThreshold) {
                $rec | Add-Member -NotePropertyName 'blurStatus' -NotePropertyValue 'borderline' -Force
                [void]$toBorderlineCheck.Add($rec)
                $borderline++
            }
            else {
                $rec | Add-Member -NotePropertyName 'blurStatus' -NotePropertyValue 'unrecoverable' -Force
                $unrecoverable++
            }
        }
        catch {
            $rec | Add-Member -NotePropertyName 'blurStatus' -NotePropertyValue 'error' -Force
            $rec | Add-Member -NotePropertyName 'blurVariance' -NotePropertyValue 0.0 -Force
            $rec | Add-Member -NotePropertyName 'blurLlmConfirmed' -NotePropertyValue $false -Force
            $rec | Add-Member -NotePropertyName 'blurMoved' -NotePropertyValue $false -Force
            Write-ProcessingLog -Level 'Warning' -EventType 'ProcessingError' -Function 'Detect-BlurImages' `
                -Message ("Laplacian score failed for {0}: {1}" -f $rec.originalFileName, $_.Exception.Message)
            $errors++
        }
    }

    if ($toScore.Count -gt 0) { Complete-StepProgressBar }

    if ($toBorderlineCheck.Count -gt 0 -and -not $SkipLlmConfirmation) {
        Write-ProcessingLog -Level 'Info' -EventType 'LlmBorderlineCheck' -Function 'Detect-BlurImages' `
            -Message ("Sending {0} borderline images to LLM for intentional-blur disambiguation" -f $toBorderlineCheck.Count)

        $llmRequests = $toBorderlineCheck | ForEach-Object {
            [PSCustomObject]@{
                Record  = $_
                task    = 'quality-assess'
                ImagePath = $_.resolvedPath
                context = [ordered]@{
                    FileName     = $_.originalFileName
                    BlurVariance = $_.blurVariance
                    CheckFor     = 'intentional-blur'
                }
            }
        }

        $llmResponses = Invoke-LocalLlm -Requests $llmRequests
        foreach ($response in $llmResponses) {
            $rec = $response.Request.Record
            $qualityFlags = if ($response.PSObject.Properties.Match('QualityFlags').Count -gt 0) { $response.QualityFlags } else { @() }
            if ($qualityFlags -contains 'intentional-blur') {
                $rec | Add-Member -NotePropertyName 'blurStatus' -NotePropertyValue 'mild' -Force
                $mild++
                $borderline--
            }
            else {
                $rec | Add-Member -NotePropertyName 'blurStatus' -NotePropertyValue 'unrecoverable' -Force
                $rec | Add-Member -NotePropertyName 'blurLlmConfirmed' -NotePropertyValue $true -Force
                $unrecoverable++
                $borderline--
            }
        }
    }
    elseif ($SkipLlmConfirmation -and $toBorderlineCheck.Count -gt 0) {
        foreach ($rec in $toBorderlineCheck) {
            $rec | Add-Member -NotePropertyName 'blurStatus' -NotePropertyValue 'unrecoverable' -Force
            $unrecoverable++
            $borderline--
        }
    }

    $unrecoverableRecs = $toScore | Where-Object { $_.blurStatus -eq 'unrecoverable' }
    foreach ($rec in $unrecoverableRecs) {
        Write-Verbose ("Detect-BlurImages: queuing unrecoverable blur metadata for resolvedPath={0} type={1}" -f $rec.resolvedPath, ($rec.resolvedPath.GetType().FullName))
        Set-PendingMeta -Record $rec -AppendKeywords @('pipeline:quality:unrecoverable-blur')
    }

    $rejectsFolder = $null
    $movedPaths = [System.Collections.ArrayList]::new()
    foreach ($rec in $unrecoverableRecs) {
        if (-not $rec.resolvedPath -or [string]::IsNullOrWhiteSpace([string]$rec.resolvedPath)) {
            Write-ProcessingLog -Level 'Warning' -EventType 'FunctionWarning' -Function 'Detect-BlurImages' `
                -Message ('Skipping move for unrecoverable blur record with missing resolvedPath: {0}' -f $rec.originalFileName)
            continue
        }
        $resolvedPath = [string]$rec.resolvedPath
        if (-not (Test-Path -LiteralPath $resolvedPath)) {
            Write-ProcessingLog -Level 'Warning' -EventType 'FunctionWarning' -Function 'Detect-BlurImages' `
                -Message ('Skipping move for unrecoverable blur record because resolvedPath does not exist: {0}' -f $resolvedPath)
            continue
        }
        try {
            $srcDir = Split-Path -Path $resolvedPath -Parent
            $thisRejectsFolder = Join-Path $srcDir 'Rejects'
            if (-not (Test-Path -LiteralPath $thisRejectsFolder)) {
                New-Item -Path $thisRejectsFolder -ItemType Directory -Force | Out-Null
            }
            if (-not $rejectsFolder) { $rejectsFolder = $thisRejectsFolder }

            $destPath = [string](Join-Path $thisRejectsFolder (Split-Path -Path $resolvedPath -Leaf))
            if ([System.IO.File]::Exists($destPath)) {
                [System.IO.File]::Delete($destPath)
            }
            [System.IO.File]::Move($resolvedPath, $destPath)
            $rec | Add-Member -NotePropertyName 'blurMoved' -NotePropertyValue $true -Force
            $rec.resolvedPath = $destPath
            [void]$movedPaths.Add([PSCustomObject]@{
                OriginalName = $rec.originalFileName
                Variance     = $rec.blurVariance
                LlmConfirmed = [bool]$rec.blurLlmConfirmed
            })
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'ProcessingError' -Function 'Detect-BlurImages' `
                -Message ("Failed to move {0} to Rejects: {1}" -f $rec.originalFileName, $_.Exception.Message)
            continue
        }
    }

    $reportPath = $null
    $timestamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $reportFolder = if ($rejectsFolder) {
        Split-Path -Path $rejectsFolder -Parent
    } elseif (-not [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        $batchParent = Split-Path -Path $BatchJsonPath -Parent
        if ([System.IO.Path]::IsPathRooted($batchParent)) { $batchParent } else { $env:TEMP }
    } else {
        (Resolve-Path -LiteralPath $Path).Path
    }
    $reportPath = Join-Path $reportFolder ("blur-rejects-{0}.md" -f $timestamp)

    $rejectedPct = if ($toScore.Count -gt 0) { [math]::Round($unrecoverable / $toScore.Count * 100, 1) } else { 0 }
    $llmConfirmedCount = ($movedPaths | Where-Object { $_.LlmConfirmed }).Count

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine("# Blur Reject Report — $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Summary')
    [void]$sb.AppendLine("- Total scanned: $($toScore.Count)")
    [void]$sb.AppendLine("- Unrecoverable (moved to Rejects/): $unrecoverable ($rejectedPct%)")
    [void]$sb.AppendLine("- Borderline: $borderline")
    [void]$sb.AppendLine("- Mild: $mild")
    [void]$sb.AppendLine("- Usable: $usable")
    [void]$sb.AppendLine("- Errors: $errors")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Rejected Files')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| File | Blur Score | LLM Confirmed |')
    [void]$sb.AppendLine('| ---- | ---------- | ------------- |')
    foreach ($entry in $movedPaths) {
        $llmCol = if ($entry.LlmConfirmed) { 'Yes' } else { 'No' }
        [void]$sb.AppendLine("| $($entry.OriginalName) | $($entry.Variance.ToString('F1')) | $llmCol |")
    }

    [System.IO.File]::WriteAllText($reportPath, $sb.ToString(), [System.Text.Encoding]::UTF8)

    Write-BatchJson -BatchObject $batch -Path $BatchJsonPath

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-BlurImages' `
        -Outcome 'success' `
        -Message ("Blur detection complete. Unrecoverable: {0}, Mild: {1}, Usable: {2}, Errors: {3}. Report: {4}" -f $unrecoverable, $mild, $usable, $errors, $reportPath)

    return [PSCustomObject]@{
        TotalFiles    = $toScore.Count
        Unrecoverable = $unrecoverable
        Borderline    = $borderline
        Mild          = $mild
        Usable        = $usable
        Errors        = $errors
        RejectsFolder = $rejectsFolder
        ReportPath    = $reportPath
        BatchJsonPath = $BatchJsonPath
    }
}

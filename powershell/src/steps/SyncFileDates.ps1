function Sync-FileDates {
    <#
    .SYNOPSIS
    Synchronizes filesystem timestamps to EXIF dates using a MediaProcessing JSON batch (preferred) or by scanning the folder.
    .OUTPUTS
    PSCustomObject with statistics: TotalFiles, UpdatedFiles, SkippedFiles, Errors, Details
    #>
    [CmdletBinding()]
    param(
        [Alias('Path')][Parameter(Mandatory = $false)][object]$BasePath = ".",
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    # Backwards-compatible local variable for legacy code paths
    $Path = [string]$BasePath

    $fallbackDate = Get-FallbackDate

    # Track statistics
    $stats = @{
        TotalFiles   = 0
        UpdatedFiles = 0
        SkippedFiles = 0
        Errors       = 0
        Details      = [System.Collections.ArrayList]::new()
    }

    # Build exif data map — case-insensitive comparer handles Windows path casing differences
    $exif = [System.Collections.Generic.Dictionary[string,object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($BatchJsonPath) {
        # Drain any in-flight async Write-BatchJson before checking file existence.
        if (-not ($Batch -is [ref] -and $null -ne $Batch.Value)) { Wait-PendingBatchWrite -Path $BatchJsonPath }
        if (-not (Test-Path -LiteralPath $BatchJsonPath) -and (-not ($Batch -is [ref] -and $null -ne $Batch.Value))) { throw "Batch JSON path '$BatchJsonPath' not found." }
        $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
        foreach ($r in ($batch.folders | ForEach-Object { $_.files })) {
            if ($null -eq $r -or -not $r.resolvedPath) { continue }
            if (Test-Path -LiteralPath $r.resolvedPath) {
                $exif[[System.IO.Path]::GetFullPath($r.resolvedPath)] = if ($r.PSObject.Properties['updatedMeta'] -and $r.updatedMeta) { $r.updatedMeta } else { $r.originalMeta }
            }
        }
    }
    else {
        $tmp = Get-FileListBatch -Path $Path
        if ($tmp) {
            # only attempt to read when we actually got a path back
            $batch = Read-BatchJson -Path $tmp
            foreach ($r in ($batch.folders | ForEach-Object { $_.files })) {
                if ($null -eq $r -or -not $r.resolvedPath) { continue }
                if (Test-Path -LiteralPath $r.resolvedPath) {
                    $exif[[System.IO.Path]::GetFullPath($r.resolvedPath)] = if ($r.PSObject.Properties['updatedMeta'] -and $r.updatedMeta) { $r.updatedMeta } else { $r.originalMeta }
                }
            }
            if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }
    }

    # When a batch is provided, restrict sync to only those files rather than rescanning the
    # entire destination folder (which grows unboundedly across runs).
    $allFiles = if ($BatchJsonPath -and $exif.Count -gt 0) {
        @($exif.Keys | ForEach-Object { [System.IO.FileInfo]::new($_) } | Where-Object { $_.Exists })
    } else {
        @(Get-ChildItem -LiteralPath $Path -File -Recurse | Where-Object { $_.Extension -match '\.(jpg|jpeg|png|heic|dng|webp|mp4|mov)$' })
    }
    $stats.TotalFiles = $allFiles.Count
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Sync-FileDates' -Message "Starting date sync for $($stats.TotalFiles) file(s)."
    Set-StepProgress -Label 'Sync-FileDates' -Current 0 -Total $stats.TotalFiles

    $syncIndex = 0
    foreach ($file in $allFiles) {
        $syncIndex++
        if ($syncIndex % 50 -eq 0 -or $syncIndex -eq $stats.TotalFiles) { Set-StepProgress -Label 'Sync-FileDates' -Current $syncIndex -Total $stats.TotalFiles }
        try {
            $row = $exif[$file.FullName]
            $dateTaken = $null
            if ($row) {
                # prefer the shared helper which understands HEIC sub-second + offset,
                # MOV TrackCreateDate, and the usual priority chain.
                $ext = $file.Extension.TrimStart('.').ToLower()
                $dateTaken = Get-BestExifDate -Rec $row -ExtLower $ext
            }

            $oldDate = $file.LastWriteTime
            if (-not $dateTaken) { $dateTaken = $fallbackDate }

            # Check if update is needed
            if ($oldDate -eq $dateTaken) {
                $stats.SkippedFiles++
                [void]$stats.Details.Add([PSCustomObject]@{ File = $file.FullName; Action = 'Skipped'; Reason = 'AlreadySet'; OldDate = $null; NewDate = $null })
                Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Sync-FileDates' -FileName $file.FullName -Action 'SyncDate' -Outcome 'Skipped' -Reason 'AlreadySet'
                continue
            }

            # convert to local using shared helper
            $dateTaken = script:Ensure-DateLocal $dateTaken

            [System.IO.File]::SetCreationTime($file.FullName, $dateTaken)
            [System.IO.File]::SetLastWriteTime($file.FullName, $dateTaken)
            [System.IO.File]::SetLastAccessTime($file.FullName, $dateTaken)
            $stats.UpdatedFiles++
            [void]$stats.Details.Add([PSCustomObject]@{ File = $file.FullName; Action = 'Updated'; Reason = $null; OldDate = $oldDate; NewDate = $dateTaken })
            Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Sync-FileDates' -FileName $file.FullName -Action 'SyncDate' -Outcome 'Processed'
        }
        catch {
            $stats.Errors++
            [void]$stats.Details.Add([PSCustomObject]@{ File = $file.FullName; Action = 'Error'; Reason = $_.Exception.Message; OldDate = $null; NewDate = $null })
            Write-ProcessingLog -Level 'Error' -EventType 'FileAction' -Function 'Sync-FileDates' -FileName $file.FullName -Action 'SyncDate' -Outcome 'Failed' -Reason $_.Exception.Message
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Sync-FileDates' -Outcome 'success' -Message "Summary: total=$($stats.TotalFiles); updated=$($stats.UpdatedFiles); skipped=$($stats.SkippedFiles); errors=$($stats.Errors)"

    return [PSCustomObject]@{
        TotalFiles   = $stats.TotalFiles
        UpdatedFiles = $stats.UpdatedFiles
        SkippedFiles = $stats.SkippedFiles
        Errors       = $stats.Errors
        Details      = $stats.Details.ToArray()
    }
}

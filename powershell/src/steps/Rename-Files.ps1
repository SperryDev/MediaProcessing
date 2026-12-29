<#
.SYNOPSIS
    Consolidated rename implementations for images, videos and Live Photo pairs.
    Each command now generates and returns a persistent `BatchJsonPath` when run
    against a folder; the batch JSON file is left in place for downstream use.

.DESCRIPTION
    This file combines the previous `RenameImageFiles.ps1`, `RenameLivePhotos.ps1` and
    `RenameVideosFromJson.ps1` implementations into a single, canonical source file.

    Exported/available functions (same names preserved for backwards compatibility):
      - Rename-Videos  (JSON-first implementation — videos)
      - Rename-Photos  (JSON-first implementation — images; skips Live Photos)
      - Rename-LivePhotos      (detects and renames Live Photo pairs)
      - Rename-Videos  (JSON-first, videos)
      - Rename-Photos  (JSON-first, handles Images)

.NOTES
    Keeping original function names avoids breaking external callers; callers should
    import the module and call the same functions as before.
#>

# ---------------------------------------------------------------------------
# Backfill-LegacyResolvedPaths, Resolve-BatchInput moved to src/helpers/BatchJson.ps1
# ---------------------------------------------------------------------------

function Get-RenameRecord {
    param(
        [Parameter(Mandatory = $true)][object]$Rec,
        [Parameter(Mandatory = $false)][bool]$AllowSourceFallback = $false
    )

    $source = $null
    if ($Rec.PSObject.Properties.Name -contains 'source' -and $Rec.source) {
        $source = [string]$Rec.source
    }
    elseif ($AllowSourceFallback -and $Rec.PSObject.Properties.Name -contains 'originalMeta' -and $Rec.originalMeta) {
        $source = Get-MediaSource -OriginalMeta $Rec.originalMeta -FileName $Rec.originalFileName
    }

    return [PSCustomObject]@{
        SourceFile        = if ($Rec.resolvedPath) { [string]$Rec.resolvedPath } else { $null }
        DateTimeOriginal  = Get-FieldValue -Rec $Rec -Field 'DateTimeOriginal'
        CreateDate        = Get-FieldValue -Rec $Rec -Field 'CreateDate'
        MediaCreateDate   = Get-FieldValue -Rec $Rec -Field 'MediaCreateDate'
        AllDates          = Get-FieldValue -Rec $Rec -Field 'AllDates'
        ModifyDate        = Get-FieldValue -Rec $Rec -Field 'ModifyDate'
        'XMP:CreateDate'  = Get-FieldValue -Rec $Rec -Field 'XMP:CreateDate'
        'XMP:DateCreated' = Get-FieldValue -Rec $Rec -Field 'XMP:DateCreated'
        FileModifyDate    = Get-FieldValue -Rec $Rec -Field 'FileModifyDate'
        UserComment       = Get-FieldValue -Rec $Rec -Field 'UserComment'
        Make              = Get-FieldValue -Rec $Rec -Field 'Make'
        Source            = $source
        InstagramBatch    = if ($Rec.PSObject.Properties.Name -contains 'instagramBatch') { [string]$Rec.instagramBatch } else { $null }
        PHashRole         = if ($Rec.PSObject.Properties.Name -contains 'pHashRole') { [string]$Rec.pHashRole } else { $null }
        PHashGroup        = if ($Rec.PSObject.Properties.Name -contains 'pHashGroup') { [string]$Rec.pHashGroup } else { $null }
        metaDate          = if ($Rec.PSObject.Properties.Name -contains 'metaDate') { [string]$Rec.metaDate } else { $null }
        originalFileDate  = if ($Rec.PSObject.Properties.Name -contains 'originalFileDate') { [string]$Rec.originalFileDate } else { $null }
        captureMode       = if ($Rec.PSObject.Properties.Name -contains 'captureMode') { [string]$Rec.captureMode } else { '' }
        artStatus         = if ($Rec.PSObject.Properties.Name -contains 'artStatus') { [string]$Rec.artStatus } else { '' }
    }
}

function Get-PHashFilenameSuffix {
    param(
        [Parameter(Mandatory = $false)][string]$PHashRole,
        [Parameter(Mandatory = $false)][string]$PHashGroup,
        [Parameter(Mandatory = $true)][hashtable]$EditCountByGroup,
        [Parameter(Mandatory = $true)][hashtable]$EditIndexByGroup
    )

    if ($PHashRole -eq 'original') { return '-original' }

    if ($PHashRole -eq 'edit') {
        $editTotal = if ($PHashGroup -and $EditCountByGroup.ContainsKey($PHashGroup)) { $EditCountByGroup[$PHashGroup] } else { 1 }
        if ($editTotal -gt 1) {
            if (-not $EditIndexByGroup.ContainsKey($PHashGroup)) { $EditIndexByGroup[$PHashGroup] = 0 }
            $EditIndexByGroup[$PHashGroup]++
            return "-edit-$($EditIndexByGroup[$PHashGroup])"
        }
        return '-edit'
    }

    return ''
}

# ----------------------------
# Rename-Videos
# ----------------------------
function Rename-Videos {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BasePath = '.',
        [int]$VideoSeqDigits = 2
    )

    try {
        $bsrc = Resolve-BatchInput -BatchJsonPath $BatchJsonPath -Path $Path -DefaultBasePath $BasePath
        $jsonToUse = $bsrc.JsonPath
        $BasePath = $bsrc.BasePath
        $batch = $bsrc.Batch
        $allBatchFiles = $bsrc.AllFiles
        $fileToRecord = $bsrc.FileToRecord

        # Lazy metadata guard: populate EXIF for records without metadata (Phase 1 batch).
        if (Test-ExifToolAvailable) {
            $needsMeta = @($allBatchFiles | Where-Object { $null -eq $_.originalMeta })
            if ($needsMeta.Count -gt 0) {
                try { Read-BatchChunkMetadata -BatchJsonPath $jsonToUse -Files $needsMeta -Batch $batch | Out-Null }
                catch { Write-Verbose "Lazy metadata load failed: $($_.Exception.Message)" }
            }
        }

        $imageExtPattern = Get-ImageExtensionPattern
        $videoExtPattern = Get-VideoExtensionPattern

        # Build normalized rows array (resolve relative paths against BasePath)
        $rows = [System.Collections.ArrayList]::new()
        foreach ($f in $allBatchFiles) {
            $candidate = $f.resolvedPath
            if (-not $candidate) { continue }
            if ($candidate.StartsWith('./') -or $candidate.StartsWith('.\')) { $candidate = Join-Path -Path $BasePath -ChildPath $candidate.Substring(2) }
            elseif (-not [System.IO.Path]::IsPathRooted($candidate) -and (Test-Path -LiteralPath $BasePath)) { $candidate = Join-Path -Path $BasePath -ChildPath $candidate }
            if (-not (Test-Path -LiteralPath $candidate)) { continue }

            $abs = (Resolve-Path -LiteralPath $candidate).Path
            $f | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $abs -Force
            [void]$rows.Add((Get-RenameRecord -Rec $f -AllowSourceFallback:$true))
        }

        # Rebuild fileToRecord with normalised absolute paths (Resolve-Path above may have
        # expanded '..' segments that were present in the batch sourcePath, so the original
        # keys built in Resolve-BatchInput no longer match $file.FullName).
        $fileToRecord = @{}
        foreach ($f in $allBatchFiles) { if ($f.resolvedPath) { $fileToRecord[$f.resolvedPath] = $f } }

        # Detect Live Photo pairs using UUID + filename matching so we skip them here.
        $liveResult = Get-LivePhotoPairs -FileRecords @($allBatchFiles)
        $livePairedPaths = $liveResult.PairedPaths

        $items = [System.Collections.ArrayList]::new()
        foreach ($r in $rows) {
            $fi = [System.IO.FileInfo]::new($r.SourceFile)
            $isImage = $imageExtPattern.IsMatch($fi.Extension)
            $isVideo = $videoExtPattern.IsMatch($fi.Extension)

            # Only process videos in this function
            if (-not $isVideo) { continue }

            if ($livePairedPaths.ContainsKey($r.SourceFile)) { continue }

            $date = Get-ExifDateFromRow -Row $r -IsVideo:$isVideo -FallbackDate:(Get-FallbackDate)
            if (-not $date) { $date = Get-FallbackDate }

            $capMode = if ($r.PSObject.Properties.Name -contains 'captureMode') { $r.captureMode } else { '' }
            [void]$items.Add([PSCustomObject]@{ File = $fi; IsImage = $isImage; IsVideo = $isVideo; DateTaken = $date; DateString = $date.ToString('yyyy-MM-dd'); Software = $r.Software; Source = $r.Source; CaptureMode = $capMode; InstagramBatch = $r.InstagramBatch; PHashRole = $r.PHashRole; PHashGroup = $r.PHashGroup })
        }

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Rename-Videos' -Message "Starting video rename for $($items.Count) file(s)."

        if ($items.Count -eq 0) {
            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Videos' -Outcome 'success' -Message 'Video rename complete. renamed=0; skipped=0; errors=0; total=0.'
            return [PSCustomObject]@{ Renamed = 0; Skipped = 0; Errors = 0; Details = @(); BatchJsonPath = $jsonToUse }
        }

        $editCountByGroup = @{}
        foreach ($__i in $items) {
            if ($__i.PHashRole -eq 'edit' -and $__i.PHashGroup) {
                if (-not $editCountByGroup.ContainsKey($__i.PHashGroup)) {
                    $editCountByGroup[$__i.PHashGroup] = 0
                }
                $editCountByGroup[$__i.PHashGroup]++
            }
        }
        $editIndexByGroup = @{}

        $grouped = $items | Group-Object -Property DateString | Sort-Object Name
        $total = ($items | Measure-Object).Count
        $processed = 0
        $renamed = 0

        $skipped = 0
        $errors = 0
        $details = [System.Collections.ArrayList]::new()

        Write-ProcessingLog -Level 'Info' -EventType 'PreActionCount' -Function 'Rename-Videos' -Message ('Starting video rename for {0} file(s).' -f $total)

        foreach ($group in $grouped) {
            $date = $group.Name
            $files = $group.Group | Sort-Object DateTaken
            $videoSeq = 1
            foreach ($it in $files) {
                $processed++
                Write-ProgressBatch -Current $processed -Total $total -Message 'Renaming files' -BatchSize 50
                try {
                    $file = $it.File

                    # videos-only renaming — prefix and base name via shared helpers
                    $artStatus = if ($it.PSObject.Properties.Name -contains 'artStatus') { $it.artStatus } else { '' }
                    $pipelineHint = if ($artStatus -eq 'art' -and $it.Source -in @('Snapchat','TikTok','Instagram')) { $it.Source } else { 'gallery' }
                    $vidPrefix = Get-MediaFilePrefix -FileType 'video' -Source $it.Source -Software $it.Software -CaptureMode $it.CaptureMode -ArtStatus $artStatus -Pipeline $pipelineHint
                    if ($it.Source -eq 'Instagram' -and -not [string]::IsNullOrWhiteSpace($it.InstagramBatch)) {
                        $vidPrefix = "$(Get-InstagramBatchPrefix -BatchName $it.InstagramBatch)_VID"
                    }
                    $ext = $file.Extension.ToUpper()
                    $newBase = New-MediaFileName -Prefix $vidPrefix -DateString $date -Sequence $videoSeq -SeqDigits $VideoSeqDigits
                    $pHashSuffix = Get-PHashFilenameSuffix -PHashRole $it.PHashRole -PHashGroup $it.PHashGroup -EditCountByGroup $editCountByGroup -EditIndexByGroup $editIndexByGroup
                    $newName = "$newBase$pHashSuffix$ext"
                    $newPath = Join-Path $file.DirectoryName $newName

                    if ($file.FullName -eq $newPath) {
                        $videoSeq++
                        $skipped++
                        [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $newPath; Action = 'Skipped'; Reason = 'AlreadyNamed' })
                        Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-Videos' -FileName $file.FullName -Action 'Rename' -Outcome 'skipped' -Reason 'AlreadyNamed' -Message 'Skipped rename because filename already matches target pattern.'
                        continue
                    }

                    $finalPath = $newPath
                    $counter = 1
                    while (Test-Path -LiteralPath $finalPath) {
                        $finalName = "${newBase}$pHashSuffix ($counter)$ext"
                        $finalPath = Join-Path $file.DirectoryName $finalName
                        $counter++
                    }

                    $renamed++
                    [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $finalPath; Action = 'Renamed'; Reason = $null })
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-Videos' -FileName $file.FullName -Action 'Rename' -Outcome 'success' -Message ("Planned rename to '{0}'." -f $finalPath)

                    # Record the intended target filename in the batch record only.
                    $batchRec = $fileToRecord[$file.FullName]
                    if ($batchRec) {
                        $newFn = [System.IO.Path]::GetFileName($finalPath)
                        $batchRec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue $newFn -Force
                        $eSteps = if ($batchRec.steps) { @($batchRec.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($eSteps -notcontains 'renamed') { $batchRec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($eSteps + 'renamed') -join ',') -Force }
                    }

                    $videoSeq++

                }
                catch {
                    $errors++
                    [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $null; Action = 'Error'; Reason = $_.Exception.Message })
                    Write-ProcessingLog -Level 'Error' -EventType 'FileAction' -Function 'Rename-Videos' -FileName $file.FullName -Action 'Rename' -Outcome 'error' -Reason $_.Exception.Message -Message 'Video rename failed.'
                }
            }
        }

        if ($renamed -gt 0) {
            try { [void](Write-BatchJson -BatchObject $batch -Path $jsonToUse) } catch { Write-Verbose "Failed to persist rename updates to batch: $($_.Exception.Message)" }
        }
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Videos' -Outcome 'success' -Message ('Video rename completed. renamed={0}; skipped={1}; errors={2}; total={3}.' -f $renamed, $skipped, $errors, $total)
        return [PSCustomObject]@{ Renamed = $renamed; Skipped = $skipped; Errors = $errors; Details = $details.ToArray(); BatchJsonPath = $jsonToUse }
    }
    finally {
        # keep generated batch file around for caller
    }
}

# ----------------------------
# Rename-Photos
# ----------------------------
function Rename-Photos {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BasePath = '.',
        [int]$ImageSeqDigits = 3
    )

    try {
        $bsrc = Resolve-BatchInput -BatchJsonPath $BatchJsonPath -Path $Path -DefaultBasePath $BasePath
        $jsonToUse = $bsrc.JsonPath
        $BasePath = $bsrc.BasePath
        $batch = $bsrc.Batch
        $allBatchFiles = $bsrc.AllFiles
        $fileToRecord = $bsrc.FileToRecord

        # Lazy metadata guard: populate EXIF for records without metadata (Phase 1 batch).
        if (Test-ExifToolAvailable) {
            $needsMeta = @($allBatchFiles | Where-Object { $null -eq $_.originalMeta })
            if ($needsMeta.Count -gt 0) {
                try { Read-BatchChunkMetadata -BatchJsonPath $jsonToUse -Files $needsMeta -Batch $batch | Out-Null }
                catch { Write-Verbose "Lazy metadata load failed: $($_.Exception.Message)" }
            }
        }

        $imageExtPattern = Get-ImageExtensionPattern

        # Build simple rows array (only the fields we need)
        $rows = [System.Collections.ArrayList]::new()
        foreach ($f in $allBatchFiles) {
            $candidate = $f.resolvedPath
            if (-not $candidate) { continue }
            if ($candidate.StartsWith('./') -or $candidate.StartsWith('.\')) { $candidate = Join-Path -Path $BasePath -ChildPath $candidate.Substring(2) }
            elseif (-not [System.IO.Path]::IsPathRooted($candidate) -and (Test-Path -LiteralPath $BasePath)) { $candidate = Join-Path -Path $BasePath -ChildPath $candidate }
            if (-not (Test-Path -LiteralPath $candidate)) { continue }
            $abs = (Resolve-Path -LiteralPath $candidate).Path
            $f | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $abs -Force
            [void]$rows.Add((Get-RenameRecord -Rec $f -AllowSourceFallback:$true))
        }

        # Rebuild fileToRecord with normalised absolute paths (Resolve-Path above may have
        # expanded '..' segments that were present in the batch sourcePath, so the original
        # keys built in Resolve-BatchInput no longer match $file.FullName).
        $fileToRecord = @{}
        foreach ($f in $allBatchFiles) { if ($f.resolvedPath) { $fileToRecord[$f.resolvedPath] = $f } }

        # Detect Live Photo pairs using UUID + filename matching so we skip them here.
        $liveResult = Get-LivePhotoPairs -FileRecords @($allBatchFiles)
        $livePairedPaths = $liveResult.PairedPaths

        $items = [System.Collections.ArrayList]::new()
        foreach ($r in $rows) {
            $fi = [System.IO.FileInfo]::new($r.SourceFile)
            if (-not $imageExtPattern.IsMatch($fi.Extension)) { continue }

            # Skip Live Photo pairs from the photo renaming
            if ($livePairedPaths.ContainsKey($r.SourceFile)) { continue }

            # Skip screenshots — handled by Rename-Screenshots
            if ($r.UserComment -eq 'Screenshot') { continue }

            $date = Get-ExifDateFromRow -Row $r -IsVideo:$false -FallbackDate:(Get-FallbackDate)
            if (-not $date) { $date = Get-FallbackDate }

            $capMode = if ($r.PSObject.Properties.Name -contains 'captureMode') { $r.captureMode } else { '' }
            $artStatus = if ($r.PSObject.Properties.Name -contains 'artStatus') { $r.artStatus } else { '' }
            $pipelineHint = if ($artStatus -eq 'art' -and $r.Source -in @('Snapchat','TikTok','Instagram')) { $r.Source } else { 'gallery' }
            $prefix = Get-MediaFilePrefix -FileType 'image' -Extension $fi.Extension -Source $r.Source -Make $r.Make -CaptureMode $capMode -ArtStatus $artStatus -Pipeline $pipelineHint
            if ($r.Source -eq 'Instagram' -and -not [string]::IsNullOrWhiteSpace($r.InstagramBatch)) {
                $prefix = "$(Get-InstagramBatchPrefix -BatchName $r.InstagramBatch)_IMG"
            }
            [void]$items.Add([PSCustomObject]@{ File = $fi; DateTaken = $date; DateString = $date.ToString('yyyy-MM-dd'); Prefix = $prefix; PHashRole = $r.PHashRole; PHashGroup = $r.PHashGroup })
        }

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Rename-Photos' -Message "Starting photo rename for $($items.Count) file(s)."

        if ($items.Count -eq 0) {
            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Photos' -Outcome 'success' -Message 'Photo rename complete. renamed=0; skipped=0; errors=0; total=0.'
            return [PSCustomObject]@{ Renamed = 0; Skipped = 0; Errors = 0; Details = @(); BatchJsonPath = $jsonToUse }
        }

        $editCountByGroup = @{}
        foreach ($__i in $items) {
            if ($__i.PHashRole -eq 'edit' -and $__i.PHashGroup) {
                if (-not $editCountByGroup.ContainsKey($__i.PHashGroup)) { $editCountByGroup[$__i.PHashGroup] = 0 }
                $editCountByGroup[$__i.PHashGroup]++
            }
        }
        $editIndexByGroup = @{}

        $grouped = $items | Group-Object -Property DateString, Prefix | Sort-Object Name
        $total = ($items | Measure-Object).Count
        $processed = 0
        $renamed = 0
        $skipped = 0
        $errors = 0
        $details = [System.Collections.ArrayList]::new()

        Write-ProcessingLog -Level 'Info' -EventType 'PreActionCount' -Function 'Rename-Photos' -Message ('Starting photo rename for {0} file(s).' -f $total)

        foreach ($group in $grouped) {
            $files = $group.Group | Sort-Object DateTaken
            $imageSeq = 1
            foreach ($it in $files) {
                $processed++
                Write-ProgressBatch -Current $processed -Total $total -Message 'Renaming photos' -BatchSize 50
                try {
                    $file = $it.File
                    $date = $it.DateString
                    $ext = $file.Extension.ToUpper()
                    $newBase = New-MediaFileName -Prefix $it.Prefix -DateString $date -Sequence $imageSeq -SeqDigits $ImageSeqDigits
                    $pHashSuffix = Get-PHashFilenameSuffix -PHashRole $it.PHashRole -PHashGroup $it.PHashGroup -EditCountByGroup $editCountByGroup -EditIndexByGroup $editIndexByGroup
                    $newName = "$newBase$pHashSuffix$ext"
                    $newPath = Join-Path $file.DirectoryName $newName

                    if ($file.FullName -eq $newPath) {
                        $imageSeq++
                        $skipped++
                        [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $newPath; Action = 'Skipped'; Reason = 'AlreadyNamed' })
                        Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-Photos' -FileName $file.FullName -Action 'Rename' -Outcome 'skipped' -Reason 'AlreadyNamed' -Message 'Skipped rename because filename already matches target pattern.'
                        continue
                    }

                    $finalPath = $newPath
                    $counter = 1
                    while (Test-Path -LiteralPath $finalPath) {
                        $finalName = "${newBase}$pHashSuffix ($counter)$ext"
                        $finalPath = Join-Path $file.DirectoryName $finalName
                        $counter++
                    }

                    $renamed++
                    [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $finalPath; Action = 'Renamed'; Reason = $null })
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-Photos' -FileName $file.FullName -Action 'Rename' -Outcome 'success' -Message ("Planned rename to '{0}'." -f $finalPath)

                    # Record the intended target filename in the batch record only.
                    $batchRec = $fileToRecord[$file.FullName]
                    if ($batchRec) {
                        $newFn = [System.IO.Path]::GetFileName($finalPath)
                        $batchRec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue $newFn -Force
                        $eSteps = if ($batchRec.steps) { @($batchRec.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($eSteps -notcontains 'renamed') { $batchRec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($eSteps + 'renamed') -join ',') -Force }
                    }

                    $imageSeq++
                }
                catch {
                    $errors++
                    [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $null; Action = 'Error'; Reason = $_.Exception.Message })
                    Write-ProcessingLog -Level 'Error' -EventType 'FileAction' -Function 'Rename-Photos' -FileName $file.FullName -Action 'Rename' -Outcome 'error' -Reason $_.Exception.Message -Message 'Photo rename failed.'
                }
            }
        }

        if ($renamed -gt 0) {
            try { [void](Write-BatchJson -BatchObject $batch -Path $jsonToUse) } catch { Write-Verbose "Failed to persist rename updates to batch: $($_.Exception.Message)" }
        }
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Photos' -Outcome 'success' -Message ('Photo rename completed. renamed={0}; skipped={1}; errors={2}; total={3}.' -f $renamed, $skipped, $errors, $total)
        return [PSCustomObject]@{ Renamed = $renamed; Skipped = $skipped; Errors = $errors; Details = $details.ToArray(); BatchJsonPath = $jsonToUse }
    }
    finally {
        # leave temp batch intact
    }
}

# ----------------------------
# Rename-Screenshots
# ----------------------------
function Rename-Screenshots {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BasePath = '.',
        [int]$ImageSeqDigits = 3
    )

    try {
        $bsrc = Resolve-BatchInput -BatchJsonPath $BatchJsonPath -Path $Path -DefaultBasePath $BasePath
        $jsonToUse = $bsrc.JsonPath
        $BasePath = $bsrc.BasePath
        $batch = $bsrc.Batch
        $allBatchFiles = $bsrc.AllFiles
        $fileToRecord = $bsrc.FileToRecord

        # Lazy metadata guard: populate EXIF for records without metadata (Phase 1 batch).
        if (Test-ExifToolAvailable) {
            $needsMeta = @($allBatchFiles | Where-Object { $null -eq $_.originalMeta })
            if ($needsMeta.Count -gt 0) {
                try { Read-BatchChunkMetadata -BatchJsonPath $jsonToUse -Files $needsMeta -Batch $batch | Out-Null }
                catch { Write-Verbose "Lazy metadata load failed: $($_.Exception.Message)" }
            }
        }

        $imageExtPattern = Get-ImageExtensionPattern

        $rows = [System.Collections.ArrayList]::new()
        foreach ($f in $allBatchFiles) {
            $candidate = $f.resolvedPath
            if (-not $candidate) { continue }
            if ($candidate.StartsWith('./') -or $candidate.StartsWith('.\')) { $candidate = Join-Path -Path $BasePath -ChildPath $candidate.Substring(2) }
            elseif (-not [System.IO.Path]::IsPathRooted($candidate) -and (Test-Path -LiteralPath $BasePath)) { $candidate = Join-Path -Path $BasePath -ChildPath $candidate }
            if (-not (Test-Path -LiteralPath $candidate)) { continue }
            $abs = (Resolve-Path -LiteralPath $candidate).Path
            $f | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $abs -Force
            [void]$rows.Add((Get-RenameRecord -Rec $f))
        }

        $items = [System.Collections.ArrayList]::new()
        foreach ($r in $rows) {
            $fi = [System.IO.FileInfo]::new($r.SourceFile)
            if (-not $imageExtPattern.IsMatch($fi.Extension)) { continue }
            if ($r.UserComment -ne 'Screenshot') { continue }

            $date = Get-ExifDateFromRow -Row $r -IsVideo:$false -FallbackDate:(Get-FallbackDate)
            if (-not $date) { $date = Get-FallbackDate }
            [void]$items.Add([PSCustomObject]@{ File = $fi; DateTaken = $date; DateString = $date.ToString('yyyy-MM-dd') })
        }

        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Rename-Screenshots' -Message "Starting screenshot rename for $($items.Count) file(s)."

        if ($items.Count -eq 0) {
            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Screenshots' -Outcome 'success' -Message 'Screenshot rename complete. renamed=0; skipped=0; errors=0; total=0.'
            return [PSCustomObject]@{ Renamed = 0; Skipped = 0; Errors = 0; Details = @(); BatchJsonPath = $jsonToUse }
        }

        $grouped = $items | Group-Object -Property DateString | Sort-Object Name
        $total = ($items | Measure-Object).Count
        $processed = 0
        $renamed = 0
        $skipped = 0
        $errors = 0
        $details = [System.Collections.ArrayList]::new()

        Write-ProcessingLog -Level 'Info' -EventType 'PreActionCount' -Function 'Rename-Screenshots' -Message ('Starting screenshot rename for {0} file(s).' -f $total)

        foreach ($group in $grouped) {
            $date = $group.Name
            $files = $group.Group | Sort-Object DateTaken
            $imageSeq = 1
            foreach ($it in $files) {
                $processed++
                Write-ProgressBatch -Current $processed -Total $total -Message 'Renaming screenshots' -BatchSize 50
                try {
                    $file = $it.File
                    $seqFmt = $imageSeq.ToString(('D' + $ImageSeqDigits))
                    $newBase = "SCREEN_SHOT_${date}_$seqFmt"
                    $ext = $file.Extension.ToUpper()
                    $newName = "$newBase$ext"
                    $newPath = Join-Path $file.DirectoryName $newName

                    if ($file.FullName -eq $newPath) {
                        $imageSeq++
                        $skipped++
                        [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $newPath; Action = 'Skipped'; Reason = 'AlreadyNamed' })
                        Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-Screenshots' -FileName $file.FullName -Action 'Rename' -Outcome 'skipped' -Reason 'AlreadyNamed' -Message 'Skipped rename because filename already matches target pattern.'
                        continue
                    }

                    $finalPath = $newPath
                    $counter = 1
                    while (Test-Path -LiteralPath $finalPath) {
                        $finalName = "${newBase} ($counter)$ext"
                        $finalPath = Join-Path $file.DirectoryName $finalName
                        $counter++
                    }

                    $renamed++
                    [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $finalPath; Action = 'BatchOnly'; Reason = 'DeferredToCopyBack' })
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-Screenshots' -FileName $file.FullName -Action 'Rename' -Outcome 'success' -Message ("Queued batch-only rename to '{0}'." -f $finalPath)

                    $batchRec = $fileToRecord[$file.FullName]
                    if ($batchRec) {
                        $batchRec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue ([System.IO.Path]::GetFileName($finalPath)) -Force
                        $eSteps = if ($batchRec.steps) { @($batchRec.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($eSteps -notcontains 'renamed') { $batchRec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($eSteps + 'renamed') -join ',') -Force }
                    }

                    $imageSeq++
                }
                catch {
                    $errors++
                    [void]$details.Add([PSCustomObject]@{ Old = $file.FullName; New = $null; Action = 'Error'; Reason = $_.Exception.Message })
                    Write-ProcessingLog -Level 'Error' -EventType 'FileAction' -Function 'Rename-Screenshots' -FileName $file.FullName -Action 'Rename' -Outcome 'error' -Reason $_.Exception.Message -Message 'Screenshot rename failed.'
                }
            }
        }

        if ($renamed -gt 0) {
            try { [void](Write-BatchJson -BatchObject $batch -Path $jsonToUse) } catch { Write-Verbose "Failed to persist rename updates to batch: $($_.Exception.Message)" }
        }
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Screenshots' -Outcome 'success' -Message ('Screenshot rename completed. renamed={0}; skipped={1}; errors={2}; total={3}.' -f $renamed, $skipped, $errors, $total)
        return [PSCustomObject]@{ Renamed = $renamed; Skipped = $skipped; Errors = $errors; Details = $details.ToArray(); BatchJsonPath = $jsonToUse }
    }
    finally {
        # leave temp batch intact
    }
}

# Find-OrphanedLivePhotoPairsByMeta moved to src/helpers/CommonFunctions.ps1

# ----------------------------
# Rename-LivePhotos
# ----------------------------
function Rename-LivePhotos {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BasePath = '.'
    )

    try {
        $bsrc = Resolve-BatchInput -BatchJsonPath $BatchJsonPath -Path $Path -DefaultBasePath $BasePath
        $jsonToUse = $bsrc.JsonPath
        $BasePath = $bsrc.BasePath
        $batch = $bsrc.Batch
        $allBatchFiles = $bsrc.AllFiles
        $fileToRecord = $bsrc.FileToRecord

        # Lazy metadata guard: populate EXIF for records without metadata (Phase 1 batch).
        if (Test-ExifToolAvailable) {
            $needsMeta = @($allBatchFiles | Where-Object { $null -eq $_.originalMeta })
            if ($needsMeta.Count -gt 0) {
                try { Read-BatchChunkMetadata -BatchJsonPath $jsonToUse -Files $needsMeta -Batch $batch | Out-Null }
                catch { Write-Verbose "Lazy metadata load failed: $($_.Exception.Message)" }
            }
        }

        # Detect Live Photo pairs using UUID + filename matching.
        $liveResult = Get-LivePhotoPairs -FileRecords @($allBatchFiles)
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Rename-LivePhotos' -Message "Scanning $($allBatchFiles.Count) file(s); $($liveResult.Pairs.Count) Live Photo pair(s) detected."
        Set-StepProgress -Label 'Rename-LivePhotos' -Current 0 -Total $allBatchFiles.Count -Unit 'files'
        $processedCount = 0
        $pairs = [System.Collections.ArrayList]::new()
        foreach ($p in $liveResult.Pairs) {
            if (-not $p.Image.resolvedPath -or -not $p.Video.resolvedPath) { continue }
            if (-not (Test-Path -LiteralPath $p.Image.resolvedPath)) { continue }
            if (-not (Test-Path -LiteralPath $p.Video.resolvedPath)) { continue }
            $imgFile = [System.IO.FileInfo]::new($p.Image.resolvedPath)
            # Skip pairs that are already renamed with the LIVE_ prefix
            if ($imgFile.Name -match '^LIVE_') { continue }
            $vidFile = [System.IO.FileInfo]::new($p.Video.resolvedPath)
            [void]$pairs.Add([PSCustomObject]@{ Image = $imgFile; Video = $vidFile; VidRec = $p.Video })
        }

        $renamed = 0

        if ($pairs.Count -gt 0) {
            $fileData = [System.Collections.ArrayList]::new()
            foreach ($p in $pairs) {
                $date = if ($p.VidRec.metaDate) {
                    ConvertFrom-ExifDateString -DateString $p.VidRec.metaDate -Fallback (Get-FallbackDate)
                }
                else { Get-FallbackDate }
                [void]$fileData.Add([PSCustomObject]@{ Pair = $p; DateTaken = $date; Date = $date.ToString('yyyy-MM-dd') })
            }

            $groupedByDate = $fileData | Group-Object -Property Date | Sort-Object Name
            foreach ($grp in $groupedByDate) {
                $seq = 1
                foreach ($it in ($grp.Group | Sort-Object DateTaken)) {
                    $pair = $it.Pair
                    # Advance past any sequence slots already occupied by existing LIVE_ files
                    $base = New-MediaFileName -Prefix 'LIVE' -DateString $it.Date -Sequence $seq -SeqDigits 2
                    $imgNew = Join-Path $pair.Image.DirectoryName ("$base$($pair.Image.Extension)")
                    $vidNew = Join-Path $pair.Video.DirectoryName ("$base$($pair.Video.Extension)")
                    while ((Test-Path -LiteralPath $imgNew) -or (Test-Path -LiteralPath $vidNew)) {
                        $seq++
                        $base = New-MediaFileName -Prefix 'LIVE' -DateString $it.Date -Sequence $seq -SeqDigits 2
                        $imgNew = Join-Path $pair.Image.DirectoryName ("$base$($pair.Image.Extension)")
                        $vidNew = Join-Path $pair.Video.DirectoryName ("$base$($pair.Video.Extension)")
                    }
                    $processedCount += 2
                    if ($processedCount % 10 -eq 0 -or $processedCount -ge $allBatchFiles.Count) {
                        Set-StepProgress -Label 'Rename-LivePhotos' -Current $processedCount -Total $allBatchFiles.Count -Unit 'files'
                    }
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-LivePhotos' -FileName $pair.Image.FullName -Action 'Rename' -Outcome 'success' -Message ("Planned rename to '{0}'." -f $imgNew)
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-LivePhotos' -FileName $pair.Video.FullName -Action 'Rename' -Outcome 'success' -Message ("Planned rename to '{0}'." -f $vidNew)

                    # Record the intended target filename in the batch records only.
                    $imgRec = $fileToRecord[$pair.Image.FullName]
                    if ($imgRec) {
                        $imgRec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue (Split-Path -Leaf $imgNew) -Force
                        $eSteps = if ($imgRec.steps) { @($imgRec.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($eSteps -notcontains 'renamed') { $imgRec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($eSteps + 'renamed') -join ',') -Force }
                    }
                    $vidRec = $fileToRecord[$pair.Video.FullName]
                    if ($vidRec) {
                        $vidRec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue (Split-Path -Leaf $vidNew) -Force
                        $eSteps = if ($vidRec.steps) { @($vidRec.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($eSteps -notcontains 'renamed') { $vidRec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($eSteps + 'renamed') -join ',') -Force }
                    }
                    # Track current LIVE_ paths so the orphan pass (which rechecks resolvedPath) skips the original records.
                    $liveResult.PairedPaths[$pair.Image.FullName] = $true
                    $liveResult.PairedPaths[$pair.Video.FullName] = $true

                    $renamed++
                    $seq++
                }
            }
        }

        # --- Final metadata-based orphan pass ---
        # After primary UUID + filename detection, scan for any remaining MOV files
        # that carry Apple's StillImageTime metadata (exclusive to Live Photo video
        # components) and try to pair them with unmatched images via ContentIdentifier
        # (Pass A) or date-proximity within 5 seconds in the same directory (Pass B).
        $orphaned = Find-OrphanedLivePhotoPairsByMeta -AllFiles $allBatchFiles -AlreadyPaired $liveResult.PairedPaths
        if ($orphaned.Count -gt 0) {
            Write-Verbose "Rename-LivePhotos: metadata orphan pass found $($orphaned.Count) additional Live Photo pair(s) via StillImageTime"
            Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Rename-LivePhotos' -Message ('Metadata orphan pass found {0} additional pair(s).' -f $orphaned.Count)
            $orphanItems = [System.Collections.ArrayList]::new()
            foreach ($op in $orphaned) {
                $date = if ($op.Image.metaDate) {
                    ConvertFrom-ExifDateString -DateString $op.Image.metaDate -Fallback (
                        ConvertFrom-ExifDateString -DateString $op.Video.metaDate -Fallback (Get-FallbackDate)
                    )
                }
                elseif ($op.Video.metaDate) { ConvertFrom-ExifDateString -DateString $op.Video.metaDate -Fallback (Get-FallbackDate) }
                else { Get-FallbackDate }
                [void]$orphanItems.Add([PSCustomObject]@{ Pair = $op; DateTaken = $date; Date = $date.ToString('yyyy-MM-dd') })
            }

            $groupedOrphans = $orphanItems | Group-Object -Property Date | Sort-Object Name
            foreach ($grp in $groupedOrphans) {
                $seq = 1
                foreach ($it in ($grp.Group | Sort-Object DateTaken)) {
                    $imgFile = [System.IO.FileInfo]::new($it.Pair.Image.resolvedPath)
                    $vidFile = [System.IO.FileInfo]::new($it.Pair.Video.resolvedPath)
                    $base = New-MediaFileName -Prefix 'LIVE' -DateString $it.Date -Sequence $seq -SeqDigits 2
                    $imgNew = Join-Path $imgFile.DirectoryName ("$base$($imgFile.Extension)")
                    $vidNew = Join-Path $vidFile.DirectoryName ("$base$($vidFile.Extension)")
                    while ((Test-Path -LiteralPath $imgNew) -or (Test-Path -LiteralPath $vidNew)) {
                        $seq++
                        $base = New-MediaFileName -Prefix 'LIVE' -DateString $it.Date -Sequence $seq -SeqDigits 2
                        $imgNew = Join-Path $imgFile.DirectoryName ("$base$($imgFile.Extension)")
                        $vidNew = Join-Path $vidFile.DirectoryName ("$base$($vidFile.Extension)")
                    }
                    $processedCount += 2
                    if ($processedCount % 10 -eq 0 -or $processedCount -ge $allBatchFiles.Count) {
                        Set-StepProgress -Label 'Rename-LivePhotos' -Current $processedCount -Total $allBatchFiles.Count -Unit 'files'
                    }
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-LivePhotos' -FileName $imgFile.FullName -Action 'Rename' -Outcome 'success' -Message ("Planned rename to '{0}'." -f $imgNew)
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Rename-LivePhotos' -FileName $vidFile.FullName -Action 'Rename' -Outcome 'success' -Message ("Planned rename to '{0}'." -f $vidNew)
                    # Update batch records only.
                    $imgBatchRec = $fileToRecord[$imgFile.FullName]
                    if ($imgBatchRec) {
                        $imgBatchRec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue (Split-Path -Leaf $imgNew) -Force
                        $iSteps = if ($imgBatchRec.steps) { @($imgBatchRec.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($iSteps -notcontains 'renamed') { $imgBatchRec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($iSteps + 'renamed') -join ',') -Force }
                    }
                    $vidBatchRec = $fileToRecord[$vidFile.FullName]
                    if ($vidBatchRec) {
                        $vidBatchRec | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue (Split-Path -Leaf $vidNew) -Force
                        $vSteps = if ($vidBatchRec.steps) { @($vidBatchRec.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($vSteps -notcontains 'renamed') { $vidBatchRec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($vSteps + 'renamed') -join ',') -Force }
                    }
                    $renamed++
                    $seq++
                }
            }
        }

        if ($renamed -gt 0) {
            try { [void](Write-BatchJson -BatchObject $batch -Path $jsonToUse) } catch { Write-Verbose "Failed to persist rename updates to batch: $($_.Exception.Message)" }
        }
        Set-StepProgress -Label 'Rename-LivePhotos' -Current $allBatchFiles.Count -Total $allBatchFiles.Count -Unit 'files'
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-LivePhotos' -Outcome 'success' -Message ('Live photo rename completed. renamed={0}.' -f $renamed)
        return [PSCustomObject]@{ Renamed = $renamed; BatchJsonPath = $jsonToUse }
    }
    finally {
        # keep generated batch file for caller
    }
}


<#
.SYNOPSIS
    Repairs or validates EXIF/XMP metadata for media files using a MediaProcessing JSON batch or (legacy) ExifTool CSV.
.DESCRIPTION
    Orchestrates CSV generation (via ExifTool) or consumes a pre-generated CSV to validate and repair EXIF/XMP metadata and file timestamps as needed.
.PARAMETER Path
    Folder path to operate on. When omitted, defaults to the current directory.
.PARAMETER BatchJsonPath
    Path to a pre-generated MediaProcessing JSON batch. When provided, batch-driven mode is used.
.PARAMETER ThrottleLimit
    Maximum parallelism for applying fixes.
.EXAMPLE
    Repair-ExifMetadata -Path 'C:\Photos' -ThrottleLimit 8
.EXAMPLE
    Repair-ExifMetadata -BatchJsonPath 'C:\tmp\media-batch.json'
.OUTPUTS
    PSCustomObject summary of processing results (TotalFiles, FilesWithIssues, Fixed, Errors, etc.)
#>
function Build-NeighborOffsetMap {
    <#
    .SYNOPSIS
        Returns a mapping of resolvedPath -> nearest valid OffsetTimeOriginal.
    .DESCRIPTION
        Builds a neighbor offset lookup for records that lack an embedded offset.
        Only records in the same folder are considered. The nearest valid donor is
        chosen by filename sort order.
    .PARAMETER Records
        Array of batch record objects containing originalFolder, resolvedPath, and originalMeta.
    .OUTPUTS
        Hashtable mapping file resolvedPath to a valid offset string.
    #>
    param([Parameter(Mandatory = $true)][object[]]$Records)

    $offsetPattern = [regex]'^[+-]\d{2}:\d{2}$'
    $map = @{}
    $byFolder = @{}

    foreach ($rec in $Records) {
        if ($null -eq $rec -or $rec.corrupt -or $rec.duplicate) { continue }
        $folder = if ($rec.originalFolder) { $rec.originalFolder } else { '.' }
        if (-not $byFolder.ContainsKey($folder)) { $byFolder[$folder] = [System.Collections.ArrayList]::new() }
        [void]$byFolder[$folder].Add($rec)
    }

    foreach ($folder in $byFolder.Keys) {
        $sorted = @($byFolder[$folder] | Sort-Object originalFileName)
        $offsetAtIndex = @{}
        for ($i = 0; $i -lt $sorted.Count; $i++) {
            $meta = $sorted[$i].originalMeta
            if ($meta -and $meta.PSObject.Properties.Name -contains 'OffsetTimeOriginal') {
                $raw = "$($meta.OffsetTimeOriginal)".Trim('"').Trim()
                if ($offsetPattern.IsMatch($raw)) { $offsetAtIndex[$i] = $raw }
            }
        }
        if ($offsetAtIndex.Count -eq 0) { continue }

        for ($i = 0; $i -lt $sorted.Count; $i++) {
            if ($offsetAtIndex.ContainsKey($i)) { continue }
            $bestOffset = $null
            $bestDist = [int]::MaxValue
            foreach ($j in $offsetAtIndex.Keys) {
                $dist = [math]::Abs($i - $j)
                if ($dist -lt $bestDist) {
                    $bestDist = $dist
                    $bestOffset = $offsetAtIndex[$j]
                }
            }
            if ($bestOffset) {
                $map[$sorted[$i].resolvedPath] = $bestOffset
            }
        }
    }

    return $map
}

function Resolve-RepairExifMetadataBatch {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    if ($PSBoundParameters.ContainsKey('BatchJsonPath') -and [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        $BatchJsonPath = $null
    }

    if ($BatchJsonPath) {
        Wait-PendingBatchWrite -Path $BatchJsonPath
        if (-not (Test-Path -LiteralPath $BatchJsonPath)) { throw "Batch JSON path '$BatchJsonPath' not found" }
    }
    else {
        $existing = Find-BatchJson -Path $Path
        $BatchJsonPath = if ($existing) { $existing } else { Get-FileListBatch -Path $Path }
    }

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        return $null
    }

    return [PSCustomObject]@{
        BatchJsonPath = $BatchJsonPath
        Batch         = Read-BatchJson -Path $BatchJsonPath
    }
}

function Infer-RepairExifMetadataPathFromBatch {
    param(
        [Parameter(Mandatory = $true)][psobject]$Batch,
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][string]$CurrentPath
    )

    if ($Batch.sourcePath -and -not [string]::IsNullOrWhiteSpace([string]$Batch.sourcePath)) {
        try {
            if (-not [System.IO.Path]::IsPathRooted([string]$Batch.sourcePath)) {
                $batchSourceRoot = Split-Path -Path $BatchJsonPath -Parent
                $CurrentPath = Join-Path -Path $batchSourceRoot -ChildPath $Batch.sourcePath
            }
            else {
                $CurrentPath = $Batch.sourcePath
            }
            $CurrentPath = [System.IO.Path]::GetFullPath($CurrentPath)
        }
        catch {
            Write-Verbose "Repair-ExifMetadata: failed to resolve batch sourcePath '$($Batch.sourcePath)' — falling back to Path='$CurrentPath'"
        }
        Write-Verbose "Repair-ExifMetadata: using batch sourcePath='$CurrentPath' for file discovery"
    }
    elseif ($BatchJsonPath) {
        $CurrentPath = Split-Path -Path $BatchJsonPath -Parent
        Write-Verbose "Repair-ExifMetadata: inferred Path='$CurrentPath' from BatchJsonPath"
    }

    return $CurrentPath
}

function Build-RepairExifMetadataOrigPathLookup {
    param([Parameter(Mandatory = $true)][psobject]$Batch)

    $lookup = @{}
    foreach ($folder in $Batch.folders) {
        foreach ($f in $folder.files) {
            if (-not $f.resolvedPath) { continue }
            $lookup[$f.resolvedPath] = $f
        }
    }
    return $lookup
}

function Build-RepairExifMetadataRows {
    param([Parameter(Mandatory = $true)][psobject]$Batch)

    $rows = [System.Collections.ArrayList]::new()
    $batchOrdinal = 0
    foreach ($folder in $Batch.folders) {
        foreach ($f in $folder.files) {
            $r = [PSCustomObject]@{
                _BatchOrdinal     = $batchOrdinal
                SourceFile        = $f.resolvedPath
                DateTimeOriginal  = $null
                CreateDate        = $null
                MediaCreateDate   = $null
                ModifyDate        = $null
                'XMP:CreateDate'  = $null
                'XMP:DateCreated' = $null
                'FileModifyDate'  = $null
            }

            if ($f.originalMeta) {
                if ($f.originalMeta.DateTimeOriginal) { $r.DateTimeOriginal = $f.originalMeta.DateTimeOriginal }
                if ($f.originalMeta.CreateDate) { $r.CreateDate = $f.originalMeta.CreateDate }
                if ($f.originalMeta.MediaCreateDate) { $r.MediaCreateDate = $f.originalMeta.MediaCreateDate }
                if ($f.originalMeta.ModifyDate) { $r.ModifyDate = $f.originalMeta.ModifyDate }
                if ($f.originalMeta.'XMP:CreateDate') { $r.'XMP:CreateDate' = $f.originalMeta.'XMP:CreateDate' }
                if ($f.originalMeta.'XMP:DateCreated') { $r.'XMP:DateCreated' = $f.originalMeta.'XMP:DateCreated' }
                if ($f.originalMeta.FileModifyDate) { $r.FileModifyDate = $f.originalMeta.FileModifyDate }
            }

            if ($f.PSObject.Properties.Name -contains 'updatedMeta' -and $f.updatedMeta) {
                if ($f.updatedMeta.DateTimeOriginal) { $r.DateTimeOriginal = $f.updatedMeta.DateTimeOriginal }
                if ($f.updatedMeta.CreateDate) { $r.CreateDate = $f.updatedMeta.CreateDate }
                if ($f.updatedMeta.MediaCreateDate) { $r.MediaCreateDate = $f.updatedMeta.MediaCreateDate }
                if ($f.updatedMeta.ModifyDate) { $r.ModifyDate = $f.updatedMeta.ModifyDate }
                if ($f.updatedMeta.'XMP:CreateDate') { $r.'XMP:CreateDate' = $f.updatedMeta.'XMP:CreateDate' }
                if ($f.updatedMeta.'XMP:DateCreated') { $r.'XMP:DateCreated' = $f.updatedMeta.'XMP:DateCreated' }
                if ($f.updatedMeta.FileModifyDate) { $r.FileModifyDate = $f.updatedMeta.FileModifyDate }
            }

            if ($f.PSObject.Properties.Name -contains 'pendingMeta' -and $f.pendingMeta) {
                $pAllDates = $f.pendingMeta.AllDates
                if ($f.pendingMeta.DateTimeOriginal) { $r.DateTimeOriginal = $f.pendingMeta.DateTimeOriginal }
                elseif ($pAllDates) { $r.DateTimeOriginal = $pAllDates }
                if ($f.pendingMeta.CreateDate) { $r.CreateDate = $f.pendingMeta.CreateDate }
                elseif ($pAllDates) { $r.CreateDate = $pAllDates }
                if ($f.pendingMeta.MediaCreateDate) { $r.MediaCreateDate = $f.pendingMeta.MediaCreateDate }
                if ($f.pendingMeta.'XMP:CreateDate') { $r.'XMP:CreateDate' = $f.pendingMeta.'XMP:CreateDate' }
                if ($f.pendingMeta.'XMP:DateCreated') { $r.'XMP:DateCreated' = $f.pendingMeta.'XMP:DateCreated' }
            }

            if ($f.PSObject.Properties.Name -contains 'filenameDate' -and $f.filenameDate -and (Test-ValidExifDate -DateString ([string]$f.filenameDate))) {
                $dtoAbsent = -not $r.DateTimeOriginal -or -not (Test-ValidExifDate -DateString ([string]$r.DateTimeOriginal))
                if ($dtoAbsent) {
                    $r.DateTimeOriginal = [string]$f.filenameDate
                    $r | Add-Member -NotePropertyName '_filenameDateUsed' -NotePropertyValue $true -Force
                }
            }

            [void]$rows.Add($r)
            $batchOrdinal++
        }
    }

    return $rows
}

function Resolve-RepairExifMetadataTimezones {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][psobject]$Batch)

    $pendingFixCount = 0
    foreach ($folder in $Batch.folders) {
        foreach ($f in $folder.files) {
            $gpsLat = $null
            $gpsLon = $null
            foreach ($tier in @($f, $f.originalMeta, $f.updatedMeta, $f.pendingMeta)) {
                if ($null -eq $tier) { continue }
                if ($null -eq $gpsLat -and $tier.PSObject.Properties.Name -contains 'GPSLatitude' -and $tier.GPSLatitude) {
                    $gpsLat = $tier.GPSLatitude
                }
                if ($null -eq $gpsLon -and $tier.PSObject.Properties.Name -contains 'GPSLongitude' -and $tier.GPSLongitude) {
                    $gpsLon = $tier.GPSLongitude
                }
                if ($null -ne $gpsLat -and $null -ne $gpsLon) { break }
            }

            if ($gpsLat -and $gpsLon -and (-not ($f.PSObject.Properties.Name -contains 'aiTimezone' -and $f.aiTimezone))) {
                $gpsLat = script:Convert-GpsDmsToDecimal $gpsLat
                $gpsLon = script:Convert-GpsDmsToDecimal $gpsLon
                if ($null -ne $gpsLat -and $null -ne $gpsLon) {
                    $gpsTz = ConvertFrom-GpsToTimezone -Latitude $gpsLat -Longitude $gpsLon
                    if ($gpsTz) {
                        $f | Add-Member -NotePropertyName 'aiTimezone' -NotePropertyValue $gpsTz -Force
                        $f | Add-Member -NotePropertyName 'aiTimezoneConfidence' -NotePropertyValue 'high' -Force
                    }
                }
            }

            if ($f.PSObject.Properties.Name -contains 'aiTimezone' -and $f.aiTimezone) {
                $offsetAbsent = $true
                foreach ($tier in @($f.originalMeta, $f.updatedMeta, $f.pendingMeta)) {
                    if ($tier -and $tier.PSObject.Properties.Name -contains 'OffsetTimeOriginal' -and $tier.OffsetTimeOriginal) {
                        $offsetAbsent = $false
                        break
                    }
                }
                if ($offsetAbsent) {
                    if ($PSCmdlet.ShouldProcess($f.resolvedPath, 'Set OffsetTimeOriginal from aiTimezone')) {
                        Set-PendingMeta -Record $f -Fields ([ordered]@{ 'OffsetTimeOriginal' = [string]$f.aiTimezone })
                        $pendingFixCount++
                    }
                    $tzConf = if ($f.PSObject.Properties.Name -contains 'aiTimezoneConfidence') { [string]$f.aiTimezoneConfidence } else { 'medium' }
                    if ($tzConf -eq 'low') {
                        if ($PSCmdlet.ShouldProcess($f.resolvedPath, 'Append pipeline:tz-uncertain keyword')) {
                            Set-PendingMeta -Record $f -AppendKeywords @('pipeline:tz-uncertain')
                            $pendingFixCount++
                        }
                    }
                }
            }
        }
    }

    return $pendingFixCount
}

function Build-RepairExifMetadataFixItem {
    param(
        [Parameter(Mandatory = $true)][object]$Item,
        [Parameter(Mandatory = $true)][regex]$ImageExtPattern,
        [Parameter(Mandatory = $true)][regex]$VideoExtPattern
    )

    $fileIssues   = $Item.Issues
    $dateForExif  = $Item.DateToUse.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $changeMap    = @{}
    $hasFix       = $false

    if ($ImageExtPattern.IsMatch($Item.File.Extension)) {
        if (($fileIssues | Where-Object { $_ -match 'Invalid' }) -or ($fileIssues -contains 'Inconsistent dates')) {
            $changeMap['AllDates']         = $dateForExif
            $changeMap['XMP:CreateDate']   = $dateForExif
            $changeMap['XMP:DateCreated']  = $dateForExif
            $changeMap['IPTCDigest']       = 'new'
            $hasFix = $true
        }

        if ($fileIssues -contains 'Missing XMP:CreateDate') {
            $changeMap['XMP:CreateDate']  = $dateForExif
            $changeMap['XMP:DateCreated'] = $dateForExif
            $hasFix = $true
        }

        if ($fileIssues -contains 'OffsetTime mismatch' -and
            $Item.PSObject.Properties.Name -contains 'CanonicalOffset' -and $Item.CanonicalOffset) {
            $off = $Item.CanonicalOffset
            $changeMap['OffsetTime']           = $off
            $changeMap['OffsetTimeOriginal']    = $off
            $changeMap['OffsetTimeDigitized']   = $off
            if (-not $changeMap.ContainsKey('IPTCDigest')) { $changeMap['IPTCDigest'] = 'new' }
            $hasFix = $true
        }
    }
    elseif ($VideoExtPattern.IsMatch($Item.File.Extension)) {
        if (($fileIssues | Where-Object { $_ -match 'Invalid' }) -or ($fileIssues -contains 'Inconsistent dates')) {
            $changeMap['AllDates'] = $dateForExif
            $hasFix = $true
        }
    }

    if (-not $hasFix) { return $null }
    return [PSCustomObject]@{ Path = $Item.File.FullName; Date = $Item.DateToUse; Changes = $changeMap }
}

function Repair-ExifMetadata {
    [CmdletBinding()]

    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = ([Math]::Max([System.Environment]::ProcessorCount - 2, 1)),
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    $defaultThreads = [Math]::Max([System.Environment]::ProcessorCount - 2, 1)
    if (-not $ThrottleLimit -or $ThrottleLimit -le 0) { $ThrottleLimit = $defaultThreads }

    [void](Validate-ProcessingPath -Path $Path)

    # Normalize empty-string BatchJsonPath (tests/mocks may pass '')
    if ($PSBoundParameters.ContainsKey('BatchJsonPath') -and [string]::IsNullOrWhiteSpace($BatchJsonPath)) { $BatchJsonPath = $null }

    if ($BatchJsonPath) {
        Write-Verbose "Repair-ExifMetadata: entry with BatchJsonPath='$BatchJsonPath' Path='$Path' BoundBatchJsonPath=$($PSBoundParameters.ContainsKey('BatchJsonPath'))"
        if ($Batch -is [ref] -and $null -ne $Batch.Value) {
            $batchLoad = [PSCustomObject]@{ BatchJsonPath = $BatchJsonPath; Batch = $Batch.Value }
        } else {
            $batchLoad = Resolve-RepairExifMetadataBatch -Path $Path -BatchJsonPath $BatchJsonPath
        }
        if (-not $batchLoad) { throw "Batch JSON path could not be resolved for Path='$Path'" }

        $BatchJsonPath = $batchLoad.BatchJsonPath
        $batch = $batchLoad.Batch

        # If the caller did not explicitly provide -Path, infer it from the batch.
        if (-not $PSBoundParameters.ContainsKey('Path')) {
            $Path = Infer-RepairExifMetadataPathFromBatch -Batch $batch -BatchJsonPath $BatchJsonPath -CurrentPath $Path
        }

        $origByPath = Build-RepairExifMetadataOrigPathLookup -Batch $batch
        $batchData = Build-RepairExifMetadataRows -Batch $batch
        $batchDataByPath = @{}
        $batchDataByOrdinal = @{}
        foreach ($r in $batchData) {
            if ($r.SourceFile) { $batchDataByPath[$r.SourceFile] = $r }
            if ($r.PSObject.Properties.Name -contains '_BatchOrdinal') { $batchDataByOrdinal[[int]$r._BatchOrdinal] = $r }
        }

        foreach ($folder in $batch.folders) {
            foreach ($f in $folder.files) {
                if (-not $f.resolvedPath) { continue }
                Write-Verbose "Repair-ExifMetadata: processing batch entry with resolvedPath='$($f.resolvedPath)'"
            }
        }

        $pendingMetaFixCount = Resolve-RepairExifMetadataTimezones -Batch $batch
        Write-Verbose "Repair-ExifMetadata: loaded $($batchData.Count) batch rows and $($origByPath.Count) original batch entries. Pending timezone fixes: $pendingMetaFixCount"

        # Build file lookup from the batch instead of rescanning the filesystem.
        $filesByPath = @{}
        foreach ($folder in $batch.folders) {
            foreach ($f in $folder.files) {
                if (-not $f.resolvedPath) { continue }
                $norm = [System.IO.Path]::GetFullPath($f.resolvedPath)
                if (-not $filesByPath.ContainsKey($norm)) {
                    $filesByPath[$norm] = [System.IO.FileInfo]::new($norm)
                }
            }
        }

        $issues = @{ MissingDates = 0; InvalidDates = 0; InconsistentDates = 0; MissingXMP = 0; IPTCDigest = 0; OffsetIssues = 0; Fixed = 0; Errors = 0 }
        $issueList = [System.Collections.ArrayList]::new()
        $filesToFix = [System.Collections.ArrayList]::new()
        $offsetFieldPattern = [regex]'^[+-]\d{2}:\d{2}$'

        # will accumulate information about fixes so we can update the batch entries
        $allFixes = [System.Collections.ArrayList]::new()

        $imageExtPattern = Get-ImageExtensionPattern
        $videoExtPattern = Get-VideoExtensionPattern

        $processedCount = 0
        $totalFiles = $batchData.Count
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Repair-ExifMetadata' -Message "Checking $totalFiles file(s) for EXIF issues."
        Initialize-StepProgressBar -Label 'Repair-ExifMetadata' -Total $totalFiles
        foreach ($row in $batchData) {
            $processedCount++
            if ($processedCount % 50 -eq 0) { Update-StepProgressBar -Current $processedCount }

            $batchPath = $row.SourceFile
            # guard against missing or empty SourceFile values (seen in certain batches)
            if (-not $batchPath) { continue }

            if ($batchPath.StartsWith('./') -or $batchPath.StartsWith('.\')) { $batchPath = Join-Path (Get-Location).Path $batchPath.Substring(2) }
            try { $batchPath = [System.IO.Path]::GetFullPath($batchPath) } catch { continue }

            $file = $filesByPath[$batchPath]
            if (-not $file) { continue }

            $fileIssues = [System.Collections.ArrayList]::new()

            $dateValidation = Test-ExifDateFields -Row $row
            $validDatesHash = @{}
            foreach ($d in $dateValidation.ValidDates) { $validDatesHash[$d] = $true }

            if (-not $dateValidation.HasValidDate) { [void]$fileIssues.Add('Missing valid dates') }
            if ($dateValidation.InvalidDates.Count -gt 0) { [void]$fileIssues.Add("Invalid dates: $($dateValidation.InvalidDates -join ', ')") }
            if ($validDatesHash.Count -gt 1) { [void]$fileIssues.Add("Inconsistent dates: $($validDatesHash.Keys -join ' vs ')") }

            $batchEntry = $origByPath[$batchPath]
            $entryMeta = $null
            if ($batchEntry) {
                $mergedMeta = [ordered]@{}
                if ($batchEntry.PSObject.Properties.Name -contains 'originalMeta' -and $batchEntry.originalMeta) {
                    foreach ($prop in $batchEntry.originalMeta.PSObject.Properties) {
                        $mergedMeta[$prop.Name] = $prop.Value
                    }
                }
                if ($batchEntry.PSObject.Properties.Name -contains 'updatedMeta' -and $batchEntry.updatedMeta) {
                    foreach ($prop in $batchEntry.updatedMeta.PSObject.Properties) {
                        $mergedMeta[$prop.Name] = $prop.Value
                    }
                }
                if ($batchEntry.PSObject.Properties.Name -contains 'pendingMeta' -and $batchEntry.pendingMeta) {
                    $pendingEntries = if ($batchEntry.pendingMeta -is [System.Collections.IDictionary]) { $batchEntry.pendingMeta.GetEnumerator() } else { $batchEntry.pendingMeta.PSObject.Properties }
                    foreach ($entry in $pendingEntries) {
                        $key = if ($entry -is [System.Collections.DictionaryEntry]) { $entry.Key } else { $entry.Name }
                        $mergedMeta[$key] = $entry.Value
                    }
                }
                if ($mergedMeta.Count -gt 0) { $entryMeta = [PSCustomObject]$mergedMeta }
            }

            if ($imageExtPattern.IsMatch($file.Extension)) {
                $xmpCreateDate = $row.'XMP:CreateDate'
                if (-not $xmpCreateDate -or $xmpCreateDate -eq '') { [void]$fileIssues.Add('Missing XMP:CreateDate') }

                # Check OffsetTime* consistency (images only — these EXIF tags are not used in video containers)
                if ($entryMeta) {
                    $offsetValues = @()
                    foreach ($of in @('OffsetTime', 'OffsetTimeOriginal', 'OffsetTimeDigitized')) {
                        $v = if ($entryMeta.PSObject.Properties.Name -contains $of) { "$($entryMeta.$of)".Trim('"').Trim() } else { $null }
                        if ($v -and $offsetFieldPattern.IsMatch($v)) { $offsetValues += $v } else { $offsetValues += $null }
                    }
                    $presentOffsets = $offsetValues | Where-Object { $_ }
                    $uniqueOffsets = $presentOffsets | Select-Object -Unique
                    $hasOffsetIssue = ($presentOffsets.Count -lt 3) -or ($uniqueOffsets.Count -gt 1)
                    if ($hasOffsetIssue) { [void]$fileIssues.Add('OffsetTime mismatch') }
                }
            }

            if ($fileIssues.Count -gt 0) {
                $dateToUse = $null
                if ($validDatesHash.Count -gt 0) {
                    $dateToUse = ConvertFrom-ExifDateString -DateString $validDatesHash.Keys[0] -Formats @('yyyy-MM-dd HH:mm:ss') -Fallback $null
                    if (-not $dateToUse) { Write-Verbose "Failed to parse date for $($file.Name), using fallback" }
                }
                if (-not $dateToUse) { $dateToUse = Get-FallbackDate }

                [void]$filesToFix.Add([PSCustomObject]@{ File = $file; DateToUse = $dateToUse; Issues = $fileIssues; OriginalMeta = $entryMeta; ResolvedPath = $batchPath; FileName = $file.Name })
            }
        }
        Complete-StepProgressBar

        if ($filesToFix.Count -gt 0) {
            Write-Verbose "`nApplying fixes to $($filesToFix.Count) file(s)..."

            # Build neighbor offset map so files with missing offsets can borrow real
            # offsets from nearby files in the same folder.
            $allRecords = [System.Collections.ArrayList]::new()
            foreach ($folder in $batch.folders) {
                foreach ($f in $folder.files) {
                    [void]$allRecords.Add($f)
                }
            }
            $neighborOffsetMap = Build-NeighborOffsetMap -Records $allRecords

            # Read home timezone ID for DST-aware source-default fallback.
            $homeTimezoneId = ''
            try {
                $gs = Read-GlobalSettings -DestDir $Path
                if ($gs -and $gs.processing.PSObject.Properties.Name -contains 'homeTimezone') {
                    $homeTimezoneId = [string]$gs.processing.homeTimezone
                }
            } catch {
                Write-Verbose "Repair-ExifMetadata: failed to read homeTimezone from global settings: $($_.Exception.Message)"
            }

            # Pre-compute canonical offset for any file with an offset issue.
            # Done here (not inside the parallel block) because Get-CanonicalOffsetTime
            # is a module-scope function unavailable in ForEach-Object -Parallel runspaces.
            foreach ($item in $filesToFix) {
                if ($item.Issues -contains 'OffsetTime mismatch' -and $item.OriginalMeta) {
                    $neighborOff = if ($neighborOffsetMap.ContainsKey($item.ResolvedPath)) { $neighborOffsetMap[$item.ResolvedPath] } else { '' }
                    $mediaSource = Get-MediaSource -OriginalMeta $item.OriginalMeta -FileName $item.FileName
                    $captureDate = $null
                    if ($item.DateToUse) {
                        $captureDate = $item.DateToUse
                    }
                    $canonicalResult = Get-CanonicalOffsetTime -Meta $item.OriginalMeta `
                        -NeighborOffset $neighborOff `
                        -MediaSource $mediaSource `
                        -HomeTimezoneId $homeTimezoneId `
                        -CaptureDate $captureDate
                    # Only propagate the offset when we have real evidence (GPS or consensus).
                    # Zulu (+00:00) means "unknown timezone" — omitting is better than writing a
                    # misleading UTC offset that tools like PhotoPrism flag as invalid.
                    # Always propagate a canonical offset to metadata. When no concrete timezone
                    # evidence exists, Get-CanonicalOffsetTime returns '+00:00' (Zulu), which we
                    # now write as GMT and suppress from the final error log when no further
                    # unresolved timezone issues remain.
                    $canonicalOffset = $canonicalResult.Offset
                    $item | Add-Member -NotePropertyName 'CanonicalOffset' -NotePropertyValue $canonicalOffset -Force
                }
            }

            foreach ($item in $filesToFix) {
                $remainingIssues = [System.Collections.ArrayList]::new()
                foreach ($issue in $item.Issues) {
                    switch -Wildcard ($issue) {
                        'Missing XMP:CreateDate' { continue }
                        'Missing valid dates' { continue }
                        'Invalid dates*' { continue }
                        'Inconsistent dates*' { continue }
                        'OffsetTime mismatch' {
                            if ($item.PSObject.Properties.Name -contains 'CanonicalOffset' -and $item.CanonicalOffset) { continue }
                            [void]$remainingIssues.Add($issue)
                        }
                        default { [void]$remainingIssues.Add($issue) }
                    }
                }

                if ($remainingIssues.Count -gt 0) {
                    [void]$issueList.Add([PSCustomObject]@{ File = $item.File.Name; Issues = $remainingIssues -join '; '; FullPath = $item.File.FullName })
                    foreach ($issue in $remainingIssues) {
                        if ($issue -like 'Missing valid dates*') { $issues.MissingDates++ }
                        elseif ($issue -like 'Invalid dates*') { $issues.InvalidDates++ }
                        elseif ($issue -like 'Inconsistent dates*') { $issues.InconsistentDates++ }
                        elseif ($issue -eq 'Missing XMP:CreateDate') { $issues.MissingXMP++ }
                        elseif ($issue -eq 'OffsetTime mismatch') { $issues.OffsetIssues++ }
                    }
                }
            }

            $__buildFixItemFn = ${function:Build-RepairExifMetadataFixItem}

            # Partition into ThrottleLimit equal-size slices. Grouping by date created heavily
            # skewed groups (all files on the same date = one thread does all the work).
            $parallelGroups = [System.Collections.ArrayList]::new()
            if ($filesToFix.Count -gt 0) {
                $groupCount = [Math]::Min($ThrottleLimit, $filesToFix.Count)
                $sliceSize = [Math]::Max(1, [Math]::Ceiling($filesToFix.Count / $groupCount))
                for ($gi = 0; $gi -lt $filesToFix.Count; $gi += $sliceSize) {
                    $end = [Math]::Min($gi + $sliceSize - 1, $filesToFix.Count - 1)
                    $slice = [System.Collections.ArrayList]::new()
                    for ($si = $gi; $si -le $end; $si++) { [void]$slice.Add($filesToFix[$si]) }
                    [void]$parallelGroups.Add($slice)
                }
            }

            Start-ParallelStepProgress -Label 'Applying EXIF fixes' -Total $filesToFix.Count
            try {
                $serialCount = 0
                foreach ($slice in $parallelGroups) {
                    foreach ($item in $slice) {
                        try {
                            $fix = Build-RepairExifMetadataFixItem -Item $item -ImageExtPattern $imageExtPattern -VideoExtPattern $videoExtPattern
                            if ($fix) { [void]$allFixes.Add($fix) }
                        }
                        catch {
                            Write-Debug "RepairExifMetadata error for $($item.File.FullName): $($_.Exception.Message)"
                        }
                        $serialCount++
                        if ($serialCount % 50 -eq 0) { Update-StepProgressBar -Current $serialCount }
                    }
                }
                Update-StepProgressBar -Current $serialCount
            }
            finally {
                Stop-ParallelStepProgress
            }
            $issues.Fixed = $allFixes.Count

        }

        # Queue filenameDate writes back to the original batch records
        $pendingMetaFixCount = 0
        $recordOrdinal = 0

        foreach ($folder in $batch.folders) {
            foreach ($f in $folder.files) {
                $currentOrdinal = $recordOrdinal
                $recordOrdinal++

                $resolvedPathForLookup = $null
                if ($f.PSObject.Properties.Name -contains 'resolvedPath' -and -not [string]::IsNullOrWhiteSpace([string]$f.resolvedPath)) {
                    try {
                        $resolvedPathForLookup = [System.IO.Path]::GetFullPath([string]$f.resolvedPath)
                    }
                    catch {
                        $resolvedPathForLookup = [string]$f.resolvedPath
                    }
                }

                $r = $null
                if (-not [string]::IsNullOrWhiteSpace($resolvedPathForLookup) -and $batchDataByPath.ContainsKey($resolvedPathForLookup)) {
                    $r = $batchDataByPath[$resolvedPathForLookup]
                }
                elseif ($batchDataByOrdinal.ContainsKey($currentOrdinal)) {
                    # Fallback for test/minimal batches where resolvedPath is missing.
                    $r = $batchDataByOrdinal[$currentOrdinal]
                }

                if ($r -and $r.PSObject.Properties.Name -contains '_filenameDateUsed' -and $r._filenameDateUsed) {
                    Set-PendingMeta -Record $f -Fields ([ordered]@{ 'DateTimeOriginal' = $r.DateTimeOriginal })
                    Set-PendingMeta -Record $f -AppendKeywords @('pipeline:date-estimated:filename')
                    $f | Add-Member -NotePropertyName 'dateEstimateMethod' -NotePropertyValue 'filename-pattern' -Force
                    $pendingMetaFixCount++
                }
            }
        }

        # Schema-driven compliance validation: iterate every canonical field present in
        # each batch record and validate its value against the metadata standard.
        # Auto-corrects where the correct value can be derived deterministically
        # (e.g. wrong date separators, missing colon in offset, mixed-case boolean).
        # Logs a Warning for fields that are non-compliant and cannot be corrected.
        $schemaFixCount = 0
        $metadataSchema = Get-MetadataFieldSchema
        foreach ($folder in $batch.folders) {
            foreach ($rec in $folder.files) {
                $recExt = [System.IO.Path]::GetExtension($rec.originalFileName).ToLower()
                $recIsImage = $imageExtPattern.IsMatch($recExt)
                $recIsVideo = $videoExtPattern.IsMatch($recExt)

                # Merge three tiers into a flat effective-value map.
                # pendingMeta has highest priority; IDictionary and PSCustomObject both handled.
                $effective = @{}
                foreach ($tier in @($rec.originalMeta, $rec.updatedMeta, $rec.pendingMeta)) {
                    if ($null -eq $tier) { continue }
                    if ($tier -is [System.Collections.IDictionary]) {
                        foreach ($kv in $tier.GetEnumerator()) {
                            $pv = "$($kv.Value)".Trim()
                            if ($pv -ne '') { $effective[$kv.Key] = $pv }
                        }
                    }
                    else {
                        foreach ($prop in $tier.PSObject.Properties) {
                            $pv = "$($prop.Value)".Trim()
                            if ($pv -ne '') { $effective[$prop.Name] = $pv }
                        }
                    }
                }

                $corrections = [ordered]@{}
                foreach ($fieldName in $metadataSchema.Keys) {
                    $def = $metadataSchema[$fieldName]
                    if ($def.AppliesTo -eq 'image' -and -not $recIsImage) { continue }
                    if ($def.AppliesTo -eq 'video' -and -not $recIsVideo) { continue }
                    if (-not $effective.ContainsKey($fieldName)) { continue }

                    $fv = $effective[$fieldName]
                    # All-zero dates are known-absent placeholders: the repair logic already
                    # overwrites them via Get-BestExifDate. Skip compliance to avoid noise warnings.
                    if ($fv -match '^0{4}:' ) { continue }
                    $result = Test-MetadataFieldCompliance -FieldName $fieldName -Value $fv -Schema $metadataSchema
                    if ($result.Valid) { continue }

                    if ($result.Correctable) {
                        $corrections[$fieldName] = $result.CorrectedValue
                        Write-ProcessingLog -Level 'Verbose' -EventType 'MetadataRepair' -Function 'Repair-ExifMetadata' `
                            -Message "[$($rec.originalFileName)] Auto-correcting '$fieldName': '$fv' → '$($result.CorrectedValue)'"
                    }
                    else {
                        Write-ProcessingLog -Level 'Warning' -EventType 'MetadataViolation' -Function 'Repair-ExifMetadata' `
                            -Message "[$($rec.originalFileName)] Non-compliant '$fieldName' value '$fv' cannot be auto-corrected — $($result.Reason). Manual review required."
                    }
                }

                if ($corrections.Count -gt 0) {
                    Set-PendingMeta -Record $rec -Fields $corrections
                    $schemaFixCount += $corrections.Count
                }
            }
        }

        # GPS coordinate normalization pass: converts non-standard DMS strings (e.g. "48° 11' 35.82"")
        # in originalMeta to the positive decimal format exiftool expects (coordinate + Ref pair).
        # Runs after schema compliance so the schema pass sees the corrected values.
        $gpsFixCount = 0
        foreach ($folder in $batch.folders) {
            foreach ($rec in $folder.files) {
                $meta = $rec.originalMeta
                if ($null -eq $meta) { continue }

                $latRaw = if ($meta.PSObject.Properties.Name -contains 'GPSLatitude') { $meta.GPSLatitude }    else { $null }
                $lonRaw = if ($meta.PSObject.Properties.Name -contains 'GPSLongitude') { $meta.GPSLongitude }   else { $null }
                $latRef = if ($meta.PSObject.Properties.Name -contains 'GPSLatitudeRef') { $meta.GPSLatitudeRef } else { $null }
                $lonRef = if ($meta.PSObject.Properties.Name -contains 'GPSLongitudeRef') { $meta.GPSLongitudeRef } else { $null }

                if ($null -eq $latRaw -or $null -eq $lonRaw) { continue }

                # Skip records where both coordinates are already positive plain decimals.
                $plainLat = 0.0; $plainLon = 0.0
                $latOk = [double]::TryParse([string]$latRaw, [System.Globalization.NumberStyles]::Number, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$plainLat)
                $lonOk = [double]::TryParse([string]$lonRaw, [System.Globalization.NumberStyles]::Number, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$plainLon)
                if ($latOk -and $lonOk -and $plainLat -ge 0 -and $plainLon -ge 0) { continue }

                $latDec = script:Convert-GpsDmsToDecimal -Value $latRaw
                $lonDec = script:Convert-GpsDmsToDecimal -Value $lonRaw
                if ($null -eq $latDec -or $null -eq $lonDec) { continue }

                # Apply Ref-based sign when not already embedded in the decimal.
                if ($latRef -eq 'S' -and $latDec -gt 0) { $latDec = - $latDec }
                if ($lonRef -eq 'W' -and $lonDec -gt 0) { $lonDec = - $lonDec }

                $latDecAbs = [Math]::Abs($latDec)
                $lonDecAbs = [Math]::Abs($lonDec)
                $newLatRef = if ($latDec -ge 0) { 'N' } else { 'S' }
                $newLonRef = if ($lonDec -ge 0) { 'E' } else { 'W' }

                Set-PendingMeta -Record $rec -Fields ([ordered]@{
                        'GPS:GPSLatitude'     = $latDecAbs.ToString([System.Globalization.CultureInfo]::InvariantCulture)
                        'GPS:GPSLatitudeRef'  = $newLatRef
                        'GPS:GPSLongitude'    = $lonDecAbs.ToString([System.Globalization.CultureInfo]::InvariantCulture)
                        'GPS:GPSLongitudeRef' = $newLonRef
                    })
                $gpsFixCount++
                Write-ProcessingLog -Level 'Verbose' -EventType 'MetadataRepair' -Function 'Repair-ExifMetadata' `
                    -Message "[$($rec.originalFileName)] Normalizing GPS: $($latDecAbs)$newLatRef / $($lonDecAbs)$newLonRef"
            }
        }
        if ($gpsFixCount -gt 0) {
            Write-ProcessingLog -Level 'Info' -EventType 'MetadataRepair' -Function 'Repair-ExifMetadata' `
                -Message "Normalized GPS coordinates for $gpsFixCount file(s)."
        }

        # Apply filesystem timestamps sequentially (.NET API is not thread-safe here).
        if ($allFixes.Count -gt 0) {
            foreach ($fix in $allFixes) {
                try {
                    if (Test-Path -LiteralPath $fix.Path) {
                        $ts = script:Ensure-DateLocal $fix.Date
                        [System.IO.File]::SetCreationTime($fix.Path, $ts)
                        [System.IO.File]::SetLastWriteTime($fix.Path, $ts)
                    }
                    else {
                        Write-Debug "RepairExifMetadata: file not found for timestamp update: $($fix.Path)"
                    }
                }
                catch {
                    Write-Debug "RepairExifMetadata: timestamp update failed for $($fix.Path): $($_.Exception.Message)"
                }
            }
        }

        # Queue metadata changes via pending queue; Write-MediaMetadata flushes them.
        if ($allFixes.Count -gt 0) {
            foreach ($fix in $allFixes) {
                if ($fix.Changes.Count -gt 0) {
                    $resolved = (Resolve-Path -LiteralPath $fix.Path -ErrorAction SilentlyContinue)
                    if ($resolved) { $p = $resolved.Path } else { $p = $fix.Path }
                    if ($origByPath.ContainsKey($p)) {
                        $entry = $origByPath[$p]
                        script:Add-RightsFields -Fields $fix.Changes
                        Set-PendingMeta -Record $entry -Fields $fix.Changes
                        # stamp 'repaired' step token if not already present
                        $existingSteps = if ($entry.PSObject.Properties.Name -contains 'steps' -and $entry.steps) { @($entry.steps -split ',' | Where-Object { $_ }) } else { @() }
                        if ($existingSteps -notcontains 'repaired') {
                            $entry | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($existingSteps + 'repaired') -join ',') -Force
                        }
                    }
                }
            }

        }

        # Persist the batch JSON when either date-repair fixes, schema corrections,
        # or pending metadata writes were staged.
        if ($BatchJsonPath -and ($allFixes.Count -gt 0 -or $schemaFixCount -gt 0 -or $pendingMetaFixCount -gt 0)) {
            [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)
            Wait-PendingBatchWrite -Path $BatchJsonPath
        }

        $totalFileCount = ($batch.folders | ForEach-Object { $_.files.Count } | Measure-Object -Sum).Sum
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Repair-ExifMetadata' -Outcome 'success' `
            -Message ("EXIF repair complete. total=$totalFileCount; issues=$($issueList.Count); fixed=$($issues.Fixed); errors=$($issues.Errors)")
        return [PSCustomObject]@{
            TotalFiles      = $totalFileCount
            FilesWithIssues = $issueList.Count
            FilesProcessed  = $filesToFix.Count
            IssueBreakdown  = $issues
            Fixed           = $issues.Fixed
            UpdatedFiles    = $allFixes.Count
            FixDetails      = $allFixes.ToArray()
            Errors          = $issues.Errors
            Details         = $issueList.ToArray()
            BatchJsonPath   = $BatchJsonPath
        }
    }

    if (-not (Test-ExifToolAvailable)) { throw 'ExifTool is not available. Install exiftool or run Install-MediaProcessing to install dependencies.' }
    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }

    # Discover existing batch or generate a fresh one.
    $existing = Find-BatchJson -Path (Resolve-Path -LiteralPath $Path).Path
    $tempBatch = if ($existing) { $existing } else { Get-FileListBatch -Path $Path }

    # Defensive: if batch generation returned an empty or missing path, warn and return an empty summary instead of failing with parameter binding errors
    if (-not $tempBatch -or [string]::IsNullOrWhiteSpace($tempBatch) -or -not (Test-Path -LiteralPath $tempBatch)) {
        Write-Warning 'Repair-ExifMetadata: batch JSON not available or empty; skipping processing.'
        return [PSCustomObject]@{ TotalFiles = 0; FilesWithIssues = 0; FilesProcessed = 0; IssueBreakdown = @{ }; Fixed = 0; Errors = 0; Details = @(); BatchJsonPath = $null }
    }

    $summary = Repair-ExifMetadata -BatchJsonPath $tempBatch -Path $Path -ThrottleLimit $ThrottleLimit
    # Add BatchJsonPath to return value
    $summary | Add-Member -MemberType NoteProperty -Name 'BatchJsonPath' -Value (Resolve-Path -LiteralPath $tempBatch).Path -Force
    # Ensure any async batch write completes before returning to the caller (standalone mode).
    Wait-PendingBatchWrite -Path $tempBatch
    return $summary
}


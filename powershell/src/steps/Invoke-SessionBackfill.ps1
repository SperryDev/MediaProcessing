# ---------------------------------------------------------------------------
# Public: Invoke-SessionBackfill
# ---------------------------------------------------------------------------
function Invoke-SessionBackfill {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][int]$SessionWindowHours = 6,
        [Parameter(Mandatory = $false)][int]$GpsInterpolationMaxMinutes = 30,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $basePath = (Resolve-Path -LiteralPath $Path).Path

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
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Invoke-SessionBackfill' `
        -Message "Starting session backfill for path: $basePath"

    $records = Get-EligibleBatchRecords -Batch $batch

    $stats = [ordered]@{
        SessionsFound = 0
        FilesBackfilled = 0
        GpsInterpolated = 0
        Errors = 0
    }

    if ($records.Count -eq 0) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-SessionBackfill' `
            -Outcome 'success' -Message 'Session backfill complete. backfilled=0; errors=0 (no matching files).'
        $result = [ordered]@{}
        foreach ($kv in $stats.GetEnumerator()) { $result[$kv.Key] = $kv.Value }
        $result.BatchJsonPath = $BatchJsonPath
        return [PSCustomObject]$result
    }

    # Pre-cache DateTime per record to avoid repeated Get-BestExifDate calls.
    $dateCache = @{}
    foreach ($rec in $records) {
        $ext = [System.IO.Path]::GetExtension($rec.resolvedPath).TrimStart('.').ToLowerInvariant()
        try { $dateCache[$rec.id] = Get-BestExifDate -Rec $rec -ExtLower $ext } catch { $dateCache[$rec.id] = $null }
    }

    # Sort without pipeline enumeration overhead.
    $sortedRecords = $records.ToArray() | Sort-Object -Property @(
        @{ Expression = { $_.originalFolder } },
        @{ Expression = { $_.originalFileName } }
    )

    $sessions = [System.Collections.ArrayList]::new()
    $current = [System.Collections.ArrayList]::new()
    $lastKey = $null
    $lastDate = $null

    foreach ($rec in $sortedRecords) {
        $key = Get-RecordKey -Rec $rec
        $date = $dateCache[$rec.id]
        if ($current.Count -eq 0) {
            [void]$current.Add($rec)
            $lastKey = $key
            $lastDate = $date
            continue
        }

        $startNew = $false
        if ($key -ne $lastKey) { $startNew = $true }
        elseif ($rec.originalFolder -ne $current[$current.Count - 1].originalFolder) { $startNew = $true }
        elseif ($null -ne $lastDate -and $null -ne $date -and ([math]::Abs(($date - $lastDate).TotalHours) -gt $SessionWindowHours)) {
            $startNew = $true
        }

        if ($startNew) {
            [void]$sessions.Add([System.Collections.ArrayList]$current)
            $current = [System.Collections.ArrayList]::new()
        }

        [void]$current.Add($rec)
        $lastKey = $key
        $lastDate = $date
    }
    if ($current.Count -gt 0) { [void]$sessions.Add([System.Collections.ArrayList]$current) }

    # Fields to check on donors — ordered: preferred fields first.
    $backfillFields = @('OffsetTimeOriginal', 'LensModel', 'FocalLengthIn35mmFormat', 'XMP:Creator', 'IPTC:By-line')

    foreach ($session in $sessions) {
        if ($session.Count -lt 2) { continue }
        $stats.SessionsFound++

        # Pre-compute richness scores once per record in this session.
        $richnessMap = @{}
        foreach ($r in $session) { $richnessMap[$r.id] = Get-RecordRichnessScore -Rec $r }

        # Sort donors by descending richness — array sort avoids per-comparison scriptblock overhead.
        $donors = $session.ToArray() | Sort-Object -Property { $richnessMap[$_.id] } -Descending

        # Pre-index donor field values: donorFieldIndex[$donorId][$field] = value.
        $donorFieldIndex = @{}
        foreach ($donor in $donors) {
            $fv = @{}
            foreach ($field in $backfillFields) {
                $fv[$field] = Get-FieldValue -Rec $donor -Field $field
            }
            $donorFieldIndex[$donor.id] = $fv
        }

        for ($idx = 0; $idx -lt $session.Count; $idx++) {
            $rec = $session[$idx]
            $fieldsToFill = [ordered]@{}
            $targetMissing = [System.Collections.Generic.List[string]]::new()

            if (-not (Get-FieldValue -Rec $rec -Field 'OffsetTimeOriginal')) { [void]$targetMissing.Add('OffsetTimeOriginal') }
            if (-not (Get-FieldValue -Rec $rec -Field 'LensModel')) { [void]$targetMissing.Add('LensModel') }
            if (-not (Get-FieldValue -Rec $rec -Field 'FocalLengthIn35mmFormat')) { [void]$targetMissing.Add('FocalLengthIn35mmFormat') }
            if (-not (Get-FieldValue -Rec $rec -Field 'XMP:Creator') -and -not (Get-FieldValue -Rec $rec -Field 'IPTC:By-line')) {
                [void]$targetMissing.Add('Creator')
            }

            if ($targetMissing.Count -gt 0) {
                foreach ($field in $targetMissing) {
                    foreach ($donor in $donors) {
                        if ($donor.id -eq $rec.id) { continue }
                        $fv = $donorFieldIndex[$donor.id]
                        switch ($field) {
                            'OffsetTimeOriginal' {
                                $value = $fv['OffsetTimeOriginal']
                                if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
                                    $fieldsToFill['OffsetTimeOriginal'] = $value
                                    break
                                }
                            }
                            'LensModel' {
                                $value = $fv['LensModel']
                                if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
                                    $fieldsToFill['LensModel'] = $value
                                    $f35 = $fv['FocalLengthIn35mmFormat']
                                    if ($null -ne $f35 -and -not [string]::IsNullOrWhiteSpace([string]$f35)) {
                                        $fieldsToFill['FocalLengthIn35mmFormat'] = $f35
                                    }
                                    break
                                }
                            }
                            'FocalLengthIn35mmFormat' {
                                $value = $fv['FocalLengthIn35mmFormat']
                                if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
                                    $fieldsToFill['FocalLengthIn35mmFormat'] = $value
                                    break
                                }
                            }
                            'Creator' {
                                $value = $fv['XMP:Creator']
                                if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) {
                                    $value = $fv['IPTC:By-line']
                                }
                                if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
                                    $fieldsToFill['XMP:Creator'] = $value
                                    $fieldsToFill['IPTC:By-line'] = $value
                                    break
                                }
                            }
                        }
                    }
                }
            }

            if ($fieldsToFill.Count -gt 0) {
                try {
                    Set-PendingMeta -Record $rec -Fields $fieldsToFill
                    foreach ($fld in $fieldsToFill.Keys) { Add-BackfilledField -Rec $rec -FieldName $fld }
                    $stats.FilesBackfilled++
                }
                catch {
                    Write-ProcessingLog -Level 'Warning' -EventType 'SessionBackfillFailed' -Function 'Invoke-SessionBackfill' `
                        -FileName $rec.originalFileName -Message "Failed to queue backfill metadata for '$($rec.resolvedPath)': $($_.Exception.Message)"
                    $stats.Errors++
                }
            }
        }

        # GPS interpolation between two adjacent session mates when a file is missing GPS.
        for ($idx = 1; $idx -lt $session.Count - 1; $idx++) {
            $target = $session[$idx]
            if (Get-RecordGps -Rec $target) { continue }
            $prev = $session[$idx - 1]
            $next = $session[$idx + 1]
            $gpsPrev = Get-RecordGps -Rec $prev
            $gpsNext = Get-RecordGps -Rec $next
            if (-not $gpsPrev -or -not $gpsNext) { continue }
            $datePrev = $dateCache[$prev.id]
            $dateNext = $dateCache[$next.id]
            if ($null -eq $datePrev -or $null -eq $dateNext) { continue }
            $timeSpan = [math]::Abs(($dateNext - $datePrev).TotalMinutes)
            if ($timeSpan -gt ($GpsInterpolationMaxMinutes * 2)) { continue }
            $dist = Get-HaversineDistance -Lat1 $gpsPrev.Lat -Lon1 $gpsPrev.Lon -Lat2 $gpsNext.Lat -Lon2 $gpsNext.Lon
            if ($dist -gt 5000) { continue }

            $targetDate = $dateCache[$target.id]
            if ($null -eq $targetDate) { continue }

            $weight = if ($dateNext -ne $datePrev) { ($targetDate - $datePrev).TotalMinutes / ($dateNext - $datePrev).TotalMinutes } else { 0.5 }
            $weight = [math]::Max(0.0, [math]::Min(1.0, $weight))
            $interpLat = $gpsPrev.Lat + (($gpsNext.Lat - $gpsPrev.Lat) * $weight)
            $interpLon = $gpsPrev.Lon + (($gpsNext.Lon - $gpsPrev.Lon) * $weight)

            try {
                Set-PendingMeta -Record $target -Fields ([ordered]@{
                    'GPSLatitude' = $interpLat
                    'GPSLongitude' = $interpLon
                })
                Add-BackfilledField -Rec $target -FieldName 'GPSLatitude'
                Add-BackfilledField -Rec $target -FieldName 'GPSLongitude'
                Set-PendingMeta -Record $target -AppendKeywords @('pipeline:gps-estimated:interpolated','pipeline:backfill')
                $target | Add-Member -NotePropertyName 'gpsInterpolated' -NotePropertyValue $true -Force
                $stats.GpsInterpolated++
                $stats.FilesBackfilled++
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'SessionBackfillFailed' -Function 'Invoke-SessionBackfill' `
                    -FileName $target.originalFileName -Message "Failed to queue interpolated GPS for '$($target.resolvedPath)': $($_.Exception.Message)"
                $stats.Errors++
            }
        }
    }

    [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-SessionBackfill' -Outcome 'success' `
        -Message ('Session backfill complete. sessions={0}; filesBackfilled={1}; gpsInterpolated={2}; errors={3}' -f $stats.SessionsFound, $stats.FilesBackfilled, $stats.GpsInterpolated, $stats.Errors)

    $result = [PSCustomObject]$stats
    $result | Add-Member -NotePropertyName 'BatchJsonPath' -NotePropertyValue $BatchJsonPath -Force
    return $result
}

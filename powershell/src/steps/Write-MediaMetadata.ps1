
<#
.SYNOPSIS
    Writes the batch-confirmed metadata back to media files on disk.

.DESCRIPTION
    After the earlier pipeline steps have established the canonical metaDate for every
    file (Repair-ExifMetadata, Rename-Photos, etc.), this step commits that metadata
    to the actual files using a single bulk exiftool CSV invocation.

    Files are skipped when they already carry the 'metawritten' step token (idempotent).
    Corrupt and duplicate files are always skipped.

    Tag mapping:
      Images (jpg/jpeg/png/heic/dng/webp) — AllDates (EXIF format), XMP:CreateDate, XMP:DateCreated
                                             (ISO 8601 format), OffsetTime/OffsetTimeOriginal/
                                             OffsetTimeDigitized (when derivable), IPTCDigest=new
      Videos (mp4/mov)                    — AllDates (EXIF format)

.PARAMETER Path
    Root folder of the media library. Defaults to the current directory.

.PARAMETER BatchJsonPath
    Optional path to an existing batch JSON. When omitted the batch is located or
    generated automatically.

.OUTPUTS
    PSCustomObject with: TotalFiles, Written, Skipped, Errors, BatchJsonPath
#>

# ---------------------------------------------------------------------------
# Write-XmpSidecars and module-level WMM_* variables
# moved to src/helpers/SidecarGeneration.ps1
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Public function
# ---------------------------------------------------------------------------
function Write-MediaMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][bool]$BuildSidecar = $true,
        [Parameter(Mandatory = $false)][string]$SidecarFormat = '',
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $basePath = (Resolve-Path -LiteralPath $Path).Path

    # ---- Batch setup -------------------------------------------------------
    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path $basePath
        $BatchJsonPath = if ($existing) { $existing } else { Get-FileListBatch -Path $basePath }
    }
    elseif (-not (Test-Path -LiteralPath $BatchJsonPath)) {
        throw "Batch JSON path '$BatchJsonPath' does not exist."
    }

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        Write-Verbose "Write-MediaMetadata: No batch JSON available — skipping."
        return [PSCustomObject]@{ TotalFiles = 0; Written = 0; Skipped = 0; Errors = 0; BatchJsonPath = '' }
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }

    $stats = @{ TotalFiles = 0; Written = 0; Skipped = 0; Errors = 0 }
    $pendingRecords  = [System.Collections.ArrayList]::new()
    $offsetPattern   = [System.Text.RegularExpressions.Regex]'^[+-]\d{2}:\d{2}$'

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Write-MediaMetadata' `
        -Message "Starting metadata write-back for path: $basePath"

    # ---- Queue baseline writes for records without pending changes ----------
    foreach ($folder in $batch.folders) {
        if (-not $folder) { continue }
        foreach ($f in $folder.files) {
            if (-not $f -or $f.corrupt -or $f.duplicate) { continue }
            $stats.TotalFiles++

            $steps = if ($f.PSObject.Properties.Name -contains 'steps' -and $f.steps) { @($f.steps -split ',' | Where-Object { $_ }) } else { @() }

            if (-not $f.resolvedPath -or -not (Test-Path -LiteralPath $f.resolvedPath)) {
                Write-ProcessingLog -Level 'Debug' -EventType 'FileSkipped' -Function 'Write-MediaMetadata' -FileName $f.originalFileName -Reason 'file not found on disk'
                $stats.Skipped++
                continue
            }

            $ext = [System.IO.Path]::GetExtension($f.resolvedPath).TrimStart('.')
            if (-not $script:WMM_ImageExtPat.IsMatch(".$ext") -and -not $script:WMM_VideoExtPat.IsMatch(".$ext")) {
                Write-ProcessingLog -Level 'Debug' -EventType 'FileSkipped' -Function 'Write-MediaMetadata' -FileName $f.originalFileName -Reason "unsupported extension '.$ext'"
                $stats.Skipped++
                continue
            }

            # Files with queued changes (from Repair/Enrich/orchestrator match steps).
            # pendingMeta may deserialize as IDictionary OR PSCustomObject; both forms
            # must be treated as pending work. Also consider queued append-lists.
            $hasPendingMeta = $false
            if ($f.PSObject.Properties.Name -contains 'pendingMeta' -and $null -ne $f.pendingMeta) {
                if ($f.pendingMeta -is [System.Collections.IDictionary]) {
                    $hasPendingMeta = $f.pendingMeta.Count -gt 0
                }
                else {
                    $hasPendingMeta = @($f.pendingMeta.PSObject.Properties).Count -gt 0
                }
            }

            $hasPendingLists = $false
            foreach ($listField in @('pendingKeywords', 'pendingPeopleInImage', 'pendingHierarchicalSubjects')) {
                if ($f.PSObject.Properties.Name -contains $listField -and $null -ne $f.$listField -and $f.$listField.Count -gt 0) {
                    $hasPendingLists = $true
                    break
                }
            }

            $hasPending = $hasPendingMeta -or $hasPendingLists

            # Already written on a prior run — skip only when there is no new pending work.
            # (Enrich-MediaMetadata may stage new pendingMeta on a record after metawritten is set.)
            if ($steps -contains 'metawritten' -and -not $hasPending) {
                Write-ProcessingLog -Level 'Debug' -EventType 'FileSkipped' -Function 'Write-MediaMetadata' -FileName $f.originalFileName -Reason 'already has metawritten step'
                $stats.Skipped++; continue
            }

            if (-not $hasPending) {
                $metaDate = $f.metaDate
                if (-not (Test-ValidExifDate -DateString $metaDate)) {
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileSkipped' -Function 'Write-MediaMetadata' -FileName $f.originalFileName -Reason 'no pending metadata and no valid metaDate'
                    $stats.Skipped++
                    continue
                }

                # metaDate is ISO 8601 + TZ abbreviation (e.g. "2021-05-04T18:32:20PDT").
                # AllDates requires EXIF format "YYYY:MM:DD HH:MM:SS"; XMP fields use ISO 8601.
                $metaDt = ConvertFrom-ExifDateString -DateString $metaDate -Fallback $null
                if (-not $metaDt) {
                    Write-ProcessingLog -Level 'Debug' -EventType 'FileSkipped' -Function 'Write-MediaMetadata' -FileName $f.originalFileName -Reason 'could not parse metaDate'
                    $stats.Skipped++
                    continue
                }
                $exifDateStr = $metaDt.ToString('yyyy:MM:dd HH:mm:ss')
                $isoDateStr  = $metaDt.ToString('yyyy-MM-ddTHH:mm:ss')

                $baseFields = [ordered]@{ 'AllDates' = $exifDateStr }
                if ($script:WMM_ImageExtPat.IsMatch(".$ext")) {
                    $baseFields['XMP:CreateDate']  = $isoDateStr
                    $baseFields['XMP:DateCreated'] = $isoDateStr

                    # Derive the canonical UTC offset and write all three OffsetTime* fields.
                    $origMeta = if ($f.PSObject.Properties.Name -contains 'originalMeta') { $f.originalMeta } else { $null }
                    $updMeta  = if ($f.PSObject.Properties.Name -contains 'updatedMeta')  { $f.updatedMeta  } else { $null }
                    $canonicalOffset = $null
                    foreach ($tier in @($updMeta, $origMeta)) {
                        if (-not $tier) { continue }
                        foreach ($field in @('OffsetTimeOriginal', 'OffsetTime', 'OffsetTimeDigitized')) {
                            $v = if ($tier.PSObject.Properties.Name -contains $field) { "$($tier.$field)".Trim('"').Trim() } else { $null }
                            if ($v -and $offsetPattern.IsMatch($v)) { $canonicalOffset = $v; break }
                        }
                        if ($canonicalOffset) { break }
                    }
                    if (-not $canonicalOffset -and $origMeta -and (Get-Command Get-CanonicalOffsetTime -ErrorAction SilentlyContinue)) {
                        $offsetResult = Get-CanonicalOffsetTime -Meta $origMeta -CaptureDate $metaDt
                        if ($offsetResult -and $offsetResult.Source -ne 'Zulu') {
                            $canonicalOffset = $offsetResult.Offset
                        }
                    }
                    if ($canonicalOffset) {
                        $baseFields['OffsetTime']           = $canonicalOffset
                        $baseFields['OffsetTimeOriginal']   = $canonicalOffset
                        $baseFields['OffsetTimeDigitized']  = $canonicalOffset
                    }
                }
                script:Add-RightsFields -Fields $baseFields
                Set-PendingMeta -Record $f -Fields $baseFields
            }

            [void]$pendingRecords.Add($f)
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Write-MediaMetadata' `
        -Message "Writing metadata to $($pendingRecords.Count) file(s) ($($stats.Skipped) skipped)."

    # ---- Flush all pending changes via argfile exiftool write ---------------
    if ($pendingRecords.Count -gt 0) {
        $flushResult = Write-PendingMeta -Records $pendingRecords.ToArray()
        $stats.Written = $flushResult.Written
        $stats.Errors  = $flushResult.Errors
        if ($flushResult.Errors -gt 0) {
            Write-Verbose "Write-MediaMetadata: Write-PendingMeta reported $($flushResult.Errors) error(s): $($flushResult.ErrorDetails -join '; ')"
        }
    }

    # ---- Generate sidecars per requested format --------------------------------
    $effectiveSidecarFormat = if ($SidecarFormat) { $SidecarFormat }
                              elseif ($BuildSidecar) { 'XmpAndGoogleJson' }
                              else { 'None' }
    if ($effectiveSidecarFormat -ne 'None' -and $pendingRecords.Count -gt 0) {
        $sidecarRecords = $pendingRecords.ToArray()
        switch ($effectiveSidecarFormat) {
            'ExifToolJson'     { Write-ExifToolJsonSidecars -Records $sidecarRecords }
            'GooglePhotosJson' { Write-JsonSidecars         -Records $sidecarRecords }
            default            { Write-XmpSidecars          -Records $sidecarRecords
                                 Write-JsonSidecars         -Records $sidecarRecords }
        }
    }

    # ---- Persist batch -----------------------------------------------------
    [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)

    $resolvedBatchPath = (Resolve-Path -LiteralPath $BatchJsonPath).Path

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Write-MediaMetadata' -Outcome 'success' `
        -Message ("Metadata write-back complete. total=$($stats.TotalFiles); written=$($stats.Written); skipped=$($stats.Skipped); errors=$($stats.Errors)")

    return [PSCustomObject]@{
        TotalFiles    = $stats.TotalFiles
        Written       = $stats.Written
        Skipped       = $stats.Skipped
        Errors        = $stats.Errors
        BatchJsonPath = $resolvedBatchPath
    }
}

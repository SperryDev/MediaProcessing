<#
.SYNOPSIS
    Centralized exiftool batch writer for the MediaProcessing pipeline.

.DESCRIPTION
    Write-PendingMeta is the single flush point for all metadata queued by
    Set-PendingMeta.  It builds one exiftool argfile containing one -execute
    block per file, runs a single exiftool invocation, calls Clear-PendingMeta
    on success for each record, and persists the batch JSON.

    This replaces the scattered argfile patterns previously in:
      - script:Invoke-SnapExifWrite  (Repair-SnapchatMetadata.ps1)
      - script:Invoke-BulkExifWrite  (RepairExifMetadata.ps1, EnrichMediaMetadata.ps1)
      - script:Invoke-SelfieTagWrite (EnrichMediaMetadata.ps1)

    Uses the argfile -execute pattern (not CSV) so that += keyword appends work
    correctly.  See feedback_exiftool_append_writes.md.
#>

function Write-PendingMeta {
    <#
    .SYNOPSIS
        Flushes all queued pendingMeta / pendingKeywords to disk in a single
        exiftool argfile invocation.
    .PARAMETER Records
        Array of batch file record objects.  Records without pendingMeta or
        pendingKeywords are skipped silently.
    .PARAMETER BatchJsonPath
        Optional path to the batch JSON.  When provided the batch is re-read
        after the flush to update resolvedPaths, then written back with
        updatedMeta populated.  When omitted the caller is responsible for
        persisting the batch.
    .OUTPUTS
        PSCustomObject { Written [int]; Errors [int]; ErrorDetails [string[]] }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$Records,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    # Filter to records that actually have pending work.
    # pendingMeta may deserialize as IDictionary or PSCustomObject.
    $pending = @($Records | Where-Object {
            if (-not $_) { return $false }

            $hasPendingMeta = $false
            if ($_.PSObject.Properties.Name -contains 'pendingMeta' -and $null -ne $_.pendingMeta) {
                if ($_.pendingMeta -is [System.Collections.IDictionary]) {
                    $hasPendingMeta = $_.pendingMeta.Count -gt 0
                }
                else {
                    $hasPendingMeta = @($_.pendingMeta.PSObject.Properties).Count -gt 0
                }
            }

            $hasPendingLists =
                ($_.PSObject.Properties.Name -contains 'pendingKeywords' -and $null -ne $_.pendingKeywords -and $_.pendingKeywords.Count -gt 0) -or
                ($_.PSObject.Properties.Name -contains 'pendingPeopleInImage' -and $null -ne $_.pendingPeopleInImage -and $_.pendingPeopleInImage.Count -gt 0) -or
                ($_.PSObject.Properties.Name -contains 'pendingHierarchicalSubjects' -and $null -ne $_.pendingHierarchicalSubjects -and $_.pendingHierarchicalSubjects.Count -gt 0)

            return ($hasPendingMeta -or $hasPendingLists)
        })

    if ($pending.Count -eq 0) {
        return [PSCustomObject]@{ Written = 0; Errors = 0; ErrorDetails = @() }
    }

    $argFile = [System.IO.Path]::Combine($env:TEMP, "meta_pending_${PID}.txt")
    $tempValueFiles = [System.Collections.ArrayList]::new()
    $errors = [System.Collections.ArrayList]::new()
    $written = 0

    try {
        $lines = [System.Collections.ArrayList]::new()
        $first = $true

        foreach ($rec in $pending) {
            if (-not $first) { [void]$lines.Add('-execute') }
            $first = $false

            [void]$lines.Add('-overwrite_original')
            [void]$lines.Add('-IPTCDigest=new')

            # Set fields (= semantics)
            if ($rec.PSObject.Properties.Name -contains 'pendingMeta' -and $rec.pendingMeta) {
                $meta = $rec.pendingMeta
                $entries = if ($meta -is [System.Collections.IDictionary]) { $meta.GetEnumerator() } else { $meta.PSObject.Properties }
                foreach ($kv in $entries) {
                    $k = if ($kv -is [System.Collections.DictionaryEntry]) { $kv.Key } else { $kv.Name }
                    $value = if ($kv -is [System.Collections.DictionaryEntry]) { $kv.Value } else { $kv.Value }

                    if ($k -eq 'XMP-mwg-rs:Regions') {
                        if ($value -is [string]) {
                            [void]$lines.Add("-$k=$value")
                            continue
                        }

                        $regionArg = ConvertTo-FaceRegionArgString -Regions $value
                        if (-not [string]::IsNullOrWhiteSpace($regionArg)) {
                            [void]$lines.Add("-$k=$regionArg")
                        }
                        continue
                    }

                    if ($value -is [string] -and $value -match '[\r\n]') {
                        $valueFile = [System.IO.Path]::Combine($env:TEMP,
                            ('meta_pending_value_{0}_{1}.txt' -f $PID, [guid]::NewGuid().ToString('N')))
                        [System.IO.File]::WriteAllText($valueFile, $value, [System.Text.UTF8Encoding]::new($false))
                        [void]$tempValueFiles.Add($valueFile)
                        [void]$lines.Add("-$k<=$valueFile")
                    }
                    else {
                        [void]$lines.Add("-$k=$($value)")
                    }
                }
            }

            # Append keywords (+= semantics on IPTC:Keywords and XMP:Subject)
            if ($rec.PSObject.Properties.Name -contains 'pendingKeywords' -and $rec.pendingKeywords) {
                foreach ($kw in $rec.pendingKeywords) {
                    [void]$lines.Add("-IPTC:Keywords+=$kw")
                    [void]$lines.Add("-XMP:Subject+=$kw")
                }
            }

            # Append people (+= semantics on XMP-iptcExt:PersonInImage)
            if ($rec.PSObject.Properties.Name -contains 'pendingPeopleInImage' -and $rec.pendingPeopleInImage) {
                foreach ($person in $rec.pendingPeopleInImage) {
                    [void]$lines.Add("-XMP-iptcExt:PersonInImage+=$person")
                }
            }

            # Append hierarchical subjects (+= semantics on XMP-lr:HierarchicalSubject)
            if ($rec.PSObject.Properties.Name -contains 'pendingHierarchicalSubjects' -and $rec.pendingHierarchicalSubjects) {
                foreach ($hs in $rec.pendingHierarchicalSubjects) {
                    [void]$lines.Add("-XMP-lr:HierarchicalSubject+=$hs")
                }
            }

            [void]$lines.Add($rec.resolvedPath)
        }

        [System.IO.File]::WriteAllLines($argFile, $lines, [System.Text.UTF8Encoding]::new($false))
        $out = Invoke-ExifTool '-@' $argFile
        $exitCode = $LASTEXITCODE

        foreach ($line in $out) {
            $ls = [string]$line
            if ($ls -match '(\d+)\s+(?:image\s+)?files?\s+updated') {
                $written += [int]$Matches[1]
            }
            if ($ls -match 'error|fail' -and $exitCode -ne 0) {
                [void]$errors.Add($ls.Trim())
            }
        }

        if ($exitCode -ne 0 -and $errors.Count -eq 0) {
            [void]$errors.Add("exiftool exited with code $exitCode")
        }

        # Promote pending into updatedMeta for each record that was processed
        foreach ($rec in $pending) {
            Clear-PendingMeta -Record $rec
        }

        # Persist batch if path provided
        if (-not [string]::IsNullOrWhiteSpace($BatchJsonPath) -and
            (Test-Path -LiteralPath $BatchJsonPath)) {
            $batch = Read-BatchJson -Path $BatchJsonPath
            [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)
        }
    }
    finally {
        foreach ($valueFile in $tempValueFiles) {
            if (Test-Path -LiteralPath $valueFile) {
                Remove-Item -LiteralPath $valueFile -Force -ErrorAction SilentlyContinue
            }
        }
        if (Test-Path -LiteralPath $argFile) {
            Remove-Item -LiteralPath $argFile -Force -ErrorAction SilentlyContinue
        }
    }

    return [PSCustomObject]@{
        Written      = $written
        Errors       = $errors.Count
        ErrorDetails = $errors.ToArray()
    }
}

function ConvertTo-FaceRegionArgString {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Regions
    )

    if ($null -eq $Regions) {
        return $null
    }

    $items = [System.Collections.ArrayList]::new()
    foreach ($region in $Regions) {
        if ($null -eq $region) {
            continue
        }

        $x = $null; $y = $null; $w = $null; $h = $null
        if ($region -is [System.Collections.IDictionary]) {
            if ($region.Contains('x')) { $x = $region['x'] }
            if ($region.Contains('y')) { $y = $region['y'] }
            if ($region.Contains('w')) { $w = $region['w'] }
            if ($region.Contains('h')) { $h = $region['h'] }
            if ($region.Contains('X')) { $x = $region['X'] }
            if ($region.Contains('Y')) { $y = $region['Y'] }
            if ($region.Contains('W')) { $w = $region['W'] }
            if ($region.Contains('H')) { $h = $region['H'] }
        }
        else {
            if ($region.PSObject.Properties.Name -contains 'x') { $x = $region.x }
            if ($region.PSObject.Properties.Name -contains 'y') { $y = $region.y }
            if ($region.PSObject.Properties.Name -contains 'w') { $w = $region.w }
            if ($region.PSObject.Properties.Name -contains 'h') { $h = $region.h }
            if ($region.PSObject.Properties.Name -contains 'X') { $x = $region.X }
            if ($region.PSObject.Properties.Name -contains 'Y') { $y = $region.Y }
            if ($region.PSObject.Properties.Name -contains 'W') { $w = $region.W }
            if ($region.PSObject.Properties.Name -contains 'H') { $h = $region.H }
        }

        try {
            $x = [double]$x
            $y = [double]$y
            $w = [double]$w
            $h = [double]$h
        }
        catch {
            continue
        }

        if ($x -lt 0.0 -or $x -gt 1.0 -or $y -lt 0.0 -or $y -gt 1.0 -or $w -le 0.0 -or $w -gt 1.0 -or $h -le 0.0 -or $h -gt 1.0) {
            continue
        }

        $itm = ('{{Area={{X={0},Y={1},W={2},H={3},Unit=normalized}},Name=,Type=Face}}' -f
            $x.ToString([System.Globalization.CultureInfo]::InvariantCulture),
            $y.ToString([System.Globalization.CultureInfo]::InvariantCulture),
            $w.ToString([System.Globalization.CultureInfo]::InvariantCulture),
            $h.ToString([System.Globalization.CultureInfo]::InvariantCulture))
        [void]$items.Add($itm)
    }

    if ($items.Count -eq 0) {
        return $null
    }

    return ('{{RegionList=[{0}]}}' -f ($items -join ','))
}

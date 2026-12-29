<#
.SYNOPSIS
    Helpers for generating XMP sidecar files alongside media.
.DESCRIPTION
    Write-XmpSidecars is called by Write-MediaMetadata after the embedded
    metadata flush. Defined here so it can be unit-tested independently.
#>

# ---------------------------------------------------------------------------
# Module-level lookup tables used by Write-MediaMetadata
# ---------------------------------------------------------------------------
$script:WMM_ImageExtPat = Get-ImageExtensionPattern
$script:WMM_VideoExtPat = Get-VideoExtensionPattern
# Filesystem timestamps are managed by Sync-FileDates / the OS; never written via exiftool.
$script:WMM_FilesystemTags = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('FileModifyDate', 'FileCreateDate', 'FileAccessDate'),
    [System.StringComparer]::OrdinalIgnoreCase
)

# ---------------------------------------------------------------------------
# Write-XmpSidecars
#   Generates a .xmp sidecar file for each file in Records by running a
#   single batch exiftool call using the -w flag.  Called after the embedded
#   metadata flush so it reads the freshly-written tags from each source file.
# ---------------------------------------------------------------------------
function Write-JsonSidecars {
    <#
    .SYNOPSIS
        Generates Google Photos-compatible JSON sidecar files for media records.
    .DESCRIPTION
        Writes a <filename>.<ext>.json file alongside each media file (e.g. photo.jpg.json)
        containing the capture time, GPS coordinates, people tags, and description in the
        Google Photos Takeout JSON format that PhotoPrism and compatible apps consume.

        Called by Write-MediaMetadata after Write-PendingMeta so updatedMeta reflects the
        final flushed values including any GPS or people data added by Enrich-MediaMetadata.
    #>
    param([Parameter(Mandatory = $true)][object[]]$Records)
    if (-not $Records -or $Records.Count -eq 0) { return }

    foreach ($rec in $Records) {
        if (-not $rec.resolvedPath -or -not (Test-Path -LiteralPath $rec.resolvedPath)) { continue }

        $fileDir  = [System.IO.Path]::GetDirectoryName($rec.resolvedPath)
        $fileName = [System.IO.Path]::GetFileName($rec.resolvedPath)
        $jsonPath = [System.IO.Path]::Combine($fileDir, "$fileName.json")

        # Prefer updatedMeta (post-flush values), fall back to originalMeta.
        $meta = if ($rec.PSObject.Properties.Name -contains 'updatedMeta' -and $rec.updatedMeta) {
            $rec.updatedMeta
        } else { $rec.originalMeta }

        # ---- photoTakenTime --------------------------------------------------
        $tsBlock = $null
        $dateStr = if ($rec.PSObject.Properties.Name -contains 'metaDate') { $rec.metaDate } else { $null }
        if ($dateStr -and (Test-ValidExifDate -DateString $dateStr)) {
            $dt = ConvertFrom-ExifDateString -DateString $dateStr -Fallback $null
            if ($dt) {
                $epoch = [System.DateTimeOffset]::new([DateTime]::SpecifyKind($dt, [DateTimeKind]::Local)).ToUnixTimeSeconds()
                $tsBlock = [ordered]@{
                    timestamp = [string]$epoch
                    formatted = [DateTime]::SpecifyKind($dt, [DateTimeKind]::Local).ToUniversalTime().ToString('MMM d, yyyy, h:mm:ss tt UTC')
                }
            }
        }

        # ---- Single-pass metadata scan (GPS + People + Description) -----------
        $latRaw = $null; $lonRaw = $null; $altRaw = $null; $latRef = $null; $lonRef = $null
        $personRaw = $null
        $desc = ''
        $descFields = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@('Description', 'XMP:Description', 'XMP-dc:Description', 'ImageDescription', 'IPTC:Caption-Abstract'),
            [System.StringComparer]::OrdinalIgnoreCase)
        if ($meta) {
            foreach ($prop in $meta.PSObject.Properties) {
                switch ($prop.Name) {
                    'GPSLatitude'                  { $latRaw    = $prop.Value }
                    'GPSLongitude'                 { $lonRaw    = $prop.Value }
                    'GPSAltitude'                  { $altRaw    = $prop.Value }
                    'GPSLatitudeRef'               { $latRef    = $prop.Value }
                    'GPSLongitudeRef'              { $lonRef    = $prop.Value }
                    'XMP-iptcExt:PersonInImage'    { $personRaw = $prop.Value }
                    default {
                        if (-not $desc -and $descFields.Contains($prop.Name) -and "$($prop.Value)".Trim()) {
                            $desc = "$($prop.Value)".Trim()
                        }
                    }
                }
            }
        }

        # ---- GPS -------------------------------------------------------------
        $geoBlock = $null
        if ($null -ne $latRaw -and $null -ne $lonRaw) {
            try {
                $lat = [double]$latRaw
                $lon = [double]$lonRaw
                $alt = if ($null -ne $altRaw) { try { [double]$altRaw } catch { 0.0 } } else { 0.0 }
                if ($latRef -eq 'S' -and $lat -gt 0) { $lat = -$lat }
                if ($lonRef -eq 'W' -and $lon -gt 0) { $lon = -$lon }
                $geoBlock = [ordered]@{
                    latitude      = [Math]::Round($lat, 7)
                    longitude     = [Math]::Round($lon, 7)
                    altitude      = [Math]::Round($alt, 1)
                    latitudeSpan  = 0.0
                    longitudeSpan = 0.0
                }
            }
            catch {
                Write-Verbose "Write-JsonSidecars: GPS parse failed for '$fileName' — $($_.Exception.Message)"
            }
        }

        # ---- People ----------------------------------------------------------
        $peopleArr = @()
        if ($personRaw) {
            $names = if ($personRaw -is [array]) { $personRaw }
                     else { @("$personRaw" -split ',') }
            $peopleArr = @($names | Where-Object { "$_".Trim() } | ForEach-Object { [ordered]@{ name = "$_".Trim() } })
        }

        # ---- Build and write JSON --------------------------------------------
        $obj = [ordered]@{ title = $fileName; description = $desc }
        if ($tsBlock)           { $obj.photoTakenTime = $tsBlock }
        if ($geoBlock)          { $obj.geoData = $geoBlock; $obj.geoDataExif = $geoBlock }
        if ($peopleArr.Count -gt 0) { $obj.people = $peopleArr }

        try {
            $json = $obj | ConvertTo-Json -Depth 5
            [System.IO.File]::WriteAllText($jsonPath, $json, [System.Text.Encoding]::UTF8)
            Write-Verbose "Write-JsonSidecars: wrote '$jsonPath'"
        }
        catch {
            Write-Verbose "Write-JsonSidecars: failed for '$fileName' — $($_.Exception.Message)"
        }
    }
}

function Write-XmpSidecars {
    param([Parameter(Mandatory = $true)][object[]]$Records)
    if (-not $Records -or $Records.Count -eq 0) { return }

    $validPaths = [System.Collections.Generic.List[string]]::new()
    foreach ($rec in $Records) {
        if ($rec.resolvedPath -and (Test-Path -LiteralPath $rec.resolvedPath)) {
            $validPaths.Add($rec.resolvedPath)
        }
    }
    if ($validPaths.Count -eq 0) { return }

    $argFile = Join-Path $env:TEMP ("wmm_xmp_{0}.args" -f [System.Guid]::NewGuid().ToString('N'))
    try {
        $lines = [System.Collections.Generic.List[string]]::new()
        # -w! .xmp  =>  write XMP sidecar next to each source file, overwriting if present
        $lines.Add('-w!')
        $lines.Add('.xmp')
        foreach ($p in $validPaths) { $lines.Add($p) }
        [System.IO.File]::WriteAllLines($argFile, $lines, [System.Text.Encoding]::UTF8)

        $result = Invoke-ExifTool '-@' $argFile 2>&1
        Write-Verbose "Write-XmpSidecars: $($result -join ' | ')"
    }
    catch {
        Write-Verbose "Write-XmpSidecars: failed — $($_.Exception.Message)"
    }
    finally {
        if (Test-Path -LiteralPath $argFile) { Remove-Item -LiteralPath $argFile -Force -ErrorAction SilentlyContinue }
    }
}

function Write-ExifToolJsonSidecars {
    <#
    .SYNOPSIS
        Generates ExifTool JSON sidecar files for media records.
    .DESCRIPTION
        Writes a <basename>.json sidecar alongside each media file using a single batch
        exiftool call (exiftool -json -w! json). PhotoPrism reads these as ExifTool JSON
        sidecars, distinct from Google Photos-format <basename>.<ext>.json files.
        Called by Write-MediaMetadata when SidecarFormat is 'ExifToolJson'.
    #>
    param([Parameter(Mandatory = $true)][object[]]$Records)
    if (-not $Records -or $Records.Count -eq 0) { return }

    $validPaths = [System.Collections.Generic.List[string]]::new()
    foreach ($rec in $Records) {
        if ($rec.resolvedPath -and (Test-Path -LiteralPath $rec.resolvedPath)) {
            $validPaths.Add($rec.resolvedPath)
        }
    }
    if ($validPaths.Count -eq 0) { return }

    $argFile = Join-Path $env:TEMP ("wmm_etjson_{0}.args" -f [System.Guid]::NewGuid().ToString('N'))
    try {
        $lines = [System.Collections.Generic.List[string]]::new()
        # -json -w! json  =>  write ExifTool JSON sidecar <basename>.json next to each file,
        # overwriting if already present. PhotoPrism reads this as ExifTool JSON format.
        $lines.Add('-json')
        $lines.Add('-w!')
        $lines.Add('json')
        foreach ($p in $validPaths) { $lines.Add($p) }
        [System.IO.File]::WriteAllLines($argFile, $lines, [System.Text.Encoding]::UTF8)
        $result = Invoke-ExifTool '-@' $argFile 2>&1
        Write-Verbose "Write-ExifToolJsonSidecars: $($result -join ' | ')"
    }
    catch {
        Write-Verbose "Write-ExifToolJsonSidecars: failed — $($_.Exception.Message)"
    }
    finally {
        if (Test-Path -LiteralPath $argFile) { Remove-Item -LiteralPath $argFile -Force -ErrorAction SilentlyContinue }
    }
}

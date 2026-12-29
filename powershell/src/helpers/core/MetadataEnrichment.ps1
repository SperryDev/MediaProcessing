<#
.SYNOPSIS
    Private helpers for metadata enrichment operations.
.DESCRIPTION
    These helpers are used exclusively by Enrich-MediaMetadata and are defined here
    so they can be unit-tested independently and reused if future enrichment steps need them.
#>

# ---------------------------------------------------------------------------
# Module-level lookup tables used by Enrich-MediaMetadata
# ---------------------------------------------------------------------------
$script:EMM_ImageExtPat = Get-ImageExtensionPattern
$script:EMM_VideoExtPat = Get-VideoExtensionPattern
# Sources that get XMP:Source / IPTC:Source tags
$script:EMM_SourceTagSources = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(
        'Snapchat', 'Instagram', 'Ring', 'CapCut', 'TikTok', 'Facebook',
        'iPhoto', 'Picsart', 'Lensa', 'Google', 'Picasa', 'WindowsPhone',
        'Photoshop', 'Nikon', 'Konica', 'Olympus', 'Nokia', 'Canon'
    ),
    [System.StringComparer]::OrdinalIgnoreCase
)

# ---------------------------------------------------------------------------
# Parse Instagram UserComment JSON for caption / person data.
# Instagram embeds a private JSON blob in UserComment containing an "eId" key.
# Known useful fields:  caption / CaptionText / comment  →  XMP:Description
#                       username / acc / account         →  XMP:Creator
#                       tagged_users / people            →  XMP-iptcExt:PersonInImage
# Returns PSCustomObject { Description; Creator; People=[string[]] } or $null.
# ---------------------------------------------------------------------------
function Get-InstagramUserCommentMeta {
    param([object]$Meta)
    if ($null -eq $Meta) { return $null }

    $uc = $null
    foreach ($f in @('UserComment', 'Description')) {
        if ($Meta.PSObject.Properties.Name -contains $f) { $uc = $Meta.$f; break }
    }
    if ($null -eq $uc) { return $null }

    # Decode base64 if needed (older Instagram exports)
    $json = $null
    if ($uc -is [string] -and $uc -match '^[A-Za-z0-9+/=]{20,}$') {
        try {
            $decoded = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($uc))
            if ($decoded -match '"eId"') { $json = $decoded }
        }
        catch { Write-Verbose "Get-InstagramUserCommentMeta: base64 decode skipped: $($_.Exception.Message)" }
    }
    if ($null -eq $json -and $uc -is [string] -and $uc -match '"eId"') {
        $json = $uc
    }
    # Already a parsed PSCustomObject (BatchJson expands JSON strings in-place)
    if ($null -eq $json -and $uc -isnot [string] -and $uc.PSObject.Properties.Name -contains 'eId') {
        try { $json = $uc | ConvertTo-Json -Depth 5 -Compress }
        catch { Write-Verbose "Get-InstagramUserCommentMeta: PSObject serialize skipped: $($_.Exception.Message)" }
    }
    if ([string]::IsNullOrWhiteSpace($json)) { return $null }

    $obj = $null
    try { $obj = $json | ConvertFrom-Json -ErrorAction Stop } catch { return $null }
    if ($null -eq $obj) { return $null }

    $desc = $null
    $creator = $null
    $people = [System.Collections.Generic.List[string]]::new()

    # Caption
    foreach ($k in @('caption', 'CaptionText', 'comment', 'text', 'title')) {
        $v = $obj.PSObject.Properties[$k]
        if ($v -and -not [string]::IsNullOrWhiteSpace([string]$v.Value)) {
            $desc = [string]$v.Value; break
        }
    }
    # Creator / account
    foreach ($k in @('username', 'acc', 'account', 'owner', 'author')) {
        $v = $obj.PSObject.Properties[$k]
        if ($v -and -not [string]::IsNullOrWhiteSpace([string]$v.Value)) {
            $creator = [string]$v.Value; break
        }
    }
    # Tagged people
    foreach ($k in @('tagged_users', 'people', 'mentions', 'usertags')) {
        $v = $obj.PSObject.Properties[$k]
        if ($v -and $null -ne $v.Value) {
            $items = @($v.Value)
            foreach ($item in $items) {
                $name = $null
                if ($item -is [string]) { $name = $item }
                elseif ($item -is [PSCustomObject]) {
                    foreach ($nk in @('username', 'name', 'user')) {
                        $nv = $item.PSObject.Properties[$nk]
                        if ($nv) { $name = [string]$nv.Value; break }
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($name)) { $people.Add($name) }
            }
        }
    }

    if ($null -eq $desc -and $null -eq $creator -and $people.Count -eq 0) { return $null }
    return [PSCustomObject]@{ Description = $desc; Creator = $creator; People = $people.ToArray() }
}

# ---------------------------------------------------------------------------
# Extract CapCut content hash from Copyright field.
# CapCut stores a 32-char hex MD5 content identifier in Copyright.
# Returns the hash string if present, $null otherwise.
# ---------------------------------------------------------------------------
function Get-CapCutContentHash {
    param([object]$Meta)
    if ($null -eq $Meta) { return $null }
    if (-not ($Meta.PSObject.Properties.Name -contains 'Copyright')) { return $null }
    $copy = [string]$Meta.Copyright
    if ($copy -match '^[0-9a-f]{32}$') { return $copy }
    return $null
}

# ---------------------------------------------------------------------------
# Parse date string into IPTC DateCreated / TimeCreated parts.
# Accepts "YYYY:MM:DD HH:MM:SS" or "YYYY-MM-DD HH:MM:SS"
# Returns PSCustomObject { Date = "YYYY:MM:DD"; Time = "HH:MM:SS" } or $null
# ---------------------------------------------------------------------------
function ConvertTo-IptcDateParts {
    param([string]$DateStr)
    if ([string]::IsNullOrWhiteSpace($DateStr)) { return $null }
    if ($DateStr -match '^(\d{4})[-:](\d{2})[-:](\d{2})[ T](\d{2}):(\d{2}):(\d{2})') {
        return [PSCustomObject]@{
            Date = "$($Matches[1]):$($Matches[2]):$($Matches[3])"
            Time = "$($Matches[4]):$($Matches[5]):$($Matches[6])"
        }
    }
    return $null
}

# ---------------------------------------------------------------------------
# Extract decimal GPS from a batch file record.
# Three-tier priority: originalMeta → updatedMeta → pendingMeta (highest).
# Returns PSCustomObject { Lat; Lon } (decimal degrees) or $null.
# ---------------------------------------------------------------------------
function Get-RecordGps {
    param([object]$Rec)
    if ($null -eq $Rec) { return $null }

    $latRaw = $null
    $lonRaw = $null
    $latRef = $null
    $lonRef = $null

    # originalMeta and updatedMeta are PSCustomObjects with short-form field names.
    foreach ($tier in @($Rec.originalMeta, $Rec.updatedMeta)) {
        if ($null -eq $tier) { continue }
        foreach ($f in @('GPSLatitude', 'Latitude')) {
            if ($tier.PSObject.Properties.Name -contains $f -and $null -ne $tier.$f) { $latRaw = $tier.$f; break }
        }
        foreach ($f in @('GPSLongitude', 'Longitude')) {
            if ($tier.PSObject.Properties.Name -contains $f -and $null -ne $tier.$f) { $lonRaw = $tier.$f; break }
        }
        if ($tier.PSObject.Properties.Name -contains 'GPSLatitudeRef') { $latRef = $tier.GPSLatitudeRef }
        if ($tier.PSObject.Properties.Name -contains 'GPSLongitudeRef') { $lonRef = $tier.GPSLongitudeRef }
    }

    # pendingMeta uses namespace-qualified names (GPS:GPSLatitude etc.).
    # May be IDictionary (in-session) or PSCustomObject (after JSON round-trip).
    if ($Rec.PSObject.Properties.Name -contains 'pendingMeta' -and $null -ne $Rec.pendingMeta) {
        $pm = $Rec.pendingMeta
        $pmIsDict = $pm -is [System.Collections.IDictionary]
        foreach ($f in @('GPS:GPSLatitude', 'GPSLatitude')) {
            if ($pmIsDict) { if ($pm.Contains($f) -and $null -ne $pm[$f]) { $latRaw = $pm[$f]; break } }
            else { if ($pm.PSObject.Properties.Name -contains $f -and $null -ne $pm.$f) { $latRaw = $pm.$f; break } }
        }
        foreach ($f in @('GPS:GPSLongitude', 'GPSLongitude')) {
            if ($pmIsDict) { if ($pm.Contains($f) -and $null -ne $pm[$f]) { $lonRaw = $pm[$f]; break } }
            else { if ($pm.PSObject.Properties.Name -contains $f -and $null -ne $pm.$f) { $lonRaw = $pm.$f; break } }
        }
        foreach ($f in @('GPS:GPSLatitudeRef', 'GPSLatitudeRef')) {
            if ($pmIsDict) { if ($pm.Contains($f) -and $null -ne $pm[$f]) { $latRef = $pm[$f]; break } }
            else { if ($pm.PSObject.Properties.Name -contains $f -and $null -ne $pm.$f) { $latRef = $pm.$f; break } }
        }
        foreach ($f in @('GPS:GPSLongitudeRef', 'GPSLongitudeRef')) {
            if ($pmIsDict) { if ($pm.Contains($f) -and $null -ne $pm[$f]) { $lonRef = $pm[$f]; break } }
            else { if ($pm.PSObject.Properties.Name -contains $f -and $null -ne $pm.$f) { $lonRef = $pm.$f; break } }
        }
    }

    if ($null -eq $latRaw -or $null -eq $lonRaw) { return $null }

    $lat = script:Convert-GpsDmsToDecimal -Value $latRaw
    $lon = script:Convert-GpsDmsToDecimal -Value $lonRaw
    if ($null -eq $lat -or $null -eq $lon) { return $null }

    # Apply hemisphere refs if present and the decimal value is already positive.
    if ($latRef -eq 'S' -and $lat -gt 0) { $lat = - $lat }
    if ($lonRef -eq 'W' -and $lon -gt 0) { $lon = - $lon }

    return [PSCustomObject]@{ Lat = $lat; Lon = $lon }
}

# ---------------------------------------------------------------------------
# Ensure a write-request entry exists for a path; add to list and lookup if new.
# Returns the (possibly newly created) request object.
# ---------------------------------------------------------------------------
function Get-OrCreateWriteRequest {
    param(
        [string]$FilePath,
        [object]$Record,
        [System.Collections.ArrayList]$RequestList,
        [hashtable]$RequestByPath
    )
    if ($RequestByPath.ContainsKey($FilePath)) {
        return $RequestByPath[$FilePath]
    }
    $req = [PSCustomObject]@{
        SourceFile = $FilePath
        Fields     = [ordered]@{}
        Record     = $Record
        EnrichInfo = [ordered]@{ SourceTagged = $false; GPSGeocoded = $false; SelfieTagged = $false }
    }
    [void]$RequestList.Add($req)
    $RequestByPath[$FilePath] = $req
    return $req
}

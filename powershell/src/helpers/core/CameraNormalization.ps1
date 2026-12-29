# =============================================================================
# CameraNormalization.ps1  —  Camera Make/Model canonicalization and
# Lightroom-critical lens field mirroring (XMP-aux namespace).
#
# All functions are private to the module (script: scope).
#
# Public entry point called from the Enrich-MediaMetadata per-file loop:
#   script:Get-CameraLensFields -Meta $originalMeta
#
# Why XMP-aux matters for Lightroom:
#   Lightroom resolves lens correction profiles using, in priority order:
#     1. EXIF:Make        — brand (must match profile DB exactly, e.g. "Apple")
#     2. EXIF:Model       — body (e.g. "iPhone 16 Pro")
#     3. EXIF:LensModel   — lens string (often already present on iPhone exports)
#     4. XMP-aux:Lens     — Adobe's preferred lens-name field (often absent on
#                           iOS/Android exports — mirroring from LensModel fixes this)
#     5. XMP-aux:LensInfo — 4-value focal/aperture rational range
# =============================================================================

# ---------------------------------------------------------------------------
# Brand map  —  lowercase raw Make string → canonical display name.
# Covers iPhone 8–17 series (Make = "Apple") plus common DSLRs / mirrorless.
# Keys must be lowercase; values are the canonical form to write to EXIF:Make.
# ---------------------------------------------------------------------------
$script:CN_BrandMap = [ordered]@{
    'apple'                            = 'Apple'
    'nikon'                            = 'Nikon'
    'nikon corporation'                = 'Nikon'
    'canon'                            = 'Canon'
    'canon inc.'                       = 'Canon'
    'sony'                             = 'Sony'
    'samsung'                          = 'Samsung'
    'samsung electronics co., ltd.'    = 'Samsung'
    'olympus imaging corp.'            = 'Olympus'
    'olympus corporation'              = 'Olympus'
    'om digital solutions corporation' = 'OM System'
    'fujifilm'                         = 'Fujifilm'
    'fuji photo film co., ltd.'        = 'Fujifilm'
    'leica camera ag'                  = 'Leica'
    'ricoh imaging company, ltd.'      = 'Ricoh'
    'ricoh'                            = 'Ricoh'
    'panasonic'                        = 'Panasonic'
    'matsushita electric ind.co.,ltd'  = 'Panasonic'
    'dji'                              = 'DJI'
    'gopro'                            = 'GoPro'
    'google'                           = 'Google'
    'huawei'                           = 'Huawei'
    'huawei technologies co., ltd.'    = 'Huawei'
    'motorola'                         = 'Motorola'
    'motorola mobility llc'            = 'Motorola'
    'lg electronics'                   = 'LG'
    'htc'                              = 'HTC'
    'htc corporation'                  = 'HTC'
    'oneplus'                          = 'OnePlus'
    'xiaomi'                           = 'Xiaomi'
}

# ---------------------------------------------------------------------------
# script:Normalize-CameraMake
#   Looks up $Make in the brand map (case-insensitive key match).
#   Returns the canonical name only when it differs from the trimmed input
#   string (i.e. a write would actually change something).
#   Returns $null when no normalization is needed.
# ---------------------------------------------------------------------------
function script:Normalize-CameraMake {
    param([string]$Make)

    if ([string]::IsNullOrWhiteSpace($Make)) { return $null }

    $trimmed = $Make.Trim()
    $canonical = $script:CN_BrandMap[$trimmed.ToLower()]

    if ($null -eq $canonical) { return $null }

    # Only report a change when the string value actually differs (case-sensitive)
    if ($canonical -ceq $trimmed) { return $null }

    return $canonical
}

# ---------------------------------------------------------------------------
# script:Normalize-CameraModel
#   Strips a redundant brand prefix from Model when the Model string starts
#   with the canonical brand name (case-insensitive), e.g.:
#     "NIKON D850"          → "D850"        (canonical Make = "Nikon")
#     "Canon EOS 5D IV"     → "EOS 5D IV"   (canonical Make = "Canon")
#     "Apple iPhone 14 Pro" → "iPhone 14 Pro" (canonical Make = "Apple")
#   iPhones typically write Model as "iPhone XX Pro" (no "Apple " prefix)
#   so this function returns $null for most iPhone photos.
#
#   $Make must be the canonical (already-normalized) brand name.
#   Returns the stripped string only when it differs; $null otherwise.
# ---------------------------------------------------------------------------
function script:Normalize-CameraModel {
    param(
        [string]$Model,
        [string]$Make
    )

    if ([string]::IsNullOrWhiteSpace($Model) -or [string]::IsNullOrWhiteSpace($Make)) { return $null }

    $lower = $Model.ToLower()
    $prefix = $Make.ToLower()

    if (-not $lower.StartsWith($prefix)) { return $null }

    # Strip exactly Make.Length characters (safe because Make and prefix have same byte length
    # for the ASCII brand names in $CN_BrandMap), then trim common separators.
    $stripped = $Model.Substring($Make.Length).TrimStart(' ', '-', '_', ':')

    if ([string]::IsNullOrWhiteSpace($stripped)) { return $null }
    # Guard: return null if the value hasn't changed (e.g. Model == Make exactly)
    if ($stripped -ceq $Model) { return $null }

    return $stripped
}

# ---------------------------------------------------------------------------
# script:Get-CameraMode
#   Detects the primary capture mode from Apple/vendor maker notes and standard
#   EXIF fields.  Returns one of:
#     'burst' | 'night' | 'portrait' | 'macro' | 'panorama' | 'hdr' |
#     'proraw' | 'cinematic' | 'slowmo' | 'timelapse' | 'longexposure' | 'standard'
#   Returns $null when $Meta is $null.
#
#   Priority order (descending):
#     burst → night → portrait → macro → panorama → hdr → proraw →
#     cinematic → slowmo → timelapse → longexposure → standard
# ---------------------------------------------------------------------------
function script:Get-CameraMode {
    param(
        [object]$Meta,
        [string]$FileType = 'image',
        [string]$ExtLower = ''
    )

    if ($null -eq $Meta) { return $null }

    $props = $Meta.PSObject.Properties.Name

    # burst — Apple BurstUUID is written on every frame of a burst sequence
    if (($props -contains 'BurstUUID') -and -not [string]::IsNullOrWhiteSpace($Meta.BurstUUID)) {
        return 'burst'
    }

    # night — Apple NightMode maker notes (one or more may be present)
    if (($props -contains 'NightModeAutoExposure') -and $null -ne $Meta.NightModeAutoExposure -and
        [string]$Meta.NightModeAutoExposure -ne '0') {
        return 'night'
    }
    if (($props -contains 'NightModeActiveTime') -and $null -ne $Meta.NightModeActiveTime -and
        [string]$Meta.NightModeActiveTime -ne '0') {
        return 'night'
    }
    if (($props -contains 'NightMode') -and $null -ne $Meta.NightMode -and
        [string]$Meta.NightMode -ne '0') {
        return 'night'
    }

    # portrait — Apple PortraitVersion maker note (iPhone Portrait Mode)
    if (($props -contains 'PortraitVersion') -and -not [string]::IsNullOrWhiteSpace($Meta.PortraitVersion)) {
        return 'portrait'
    }

    # macro — FocusMode contains 'macro' (some cameras) or SubjectDistanceRange = 1
    if (($props -contains 'FocusMode') -and $Meta.FocusMode -match '(?i)macro') {
        return 'macro'
    }
    if (($props -contains 'SubjectDistanceRange') -and
        ($Meta.SubjectDistanceRange -eq 1 -or [string]$Meta.SubjectDistanceRange -eq '1' -or
        $Meta.SubjectDistanceRange -eq 'Macro')) {
        return 'macro'
    }

    # panorama — XMP-GPano ProjectionType or FullPanoWidthPixels (Google Photo Sphere)
    if (($props -contains 'ProjectionType') -and -not [string]::IsNullOrWhiteSpace($Meta.ProjectionType)) {
        return 'panorama'
    }
    if (($props -contains 'FullPanoWidthPixels') -and $null -ne $Meta.FullPanoWidthPixels) {
        return 'panorama'
    }

    # hdr — Apple gain-map headroom or standard EXIF 0xA401 CustomRendered flag
    if (($props -contains 'HDRHeadroom') -and $null -ne $Meta.HDRHeadroom) {
        return 'hdr'
    }
    if (($props -contains 'CustomRendered') -and $Meta.CustomRendered -match '^HDR') {
        return 'hdr'
    }

    # proraw — Apple ProRAW: linear 32-bit DNG encoded in HEIC container.
    # Detection: BitsPerSample=32, CFAPattern present, or LinearizationTable present.
    # Only applies to .heic files — DNG ProRAW files are handled by extension.
    if ($FileType -eq 'image' -and $ExtLower -eq 'heic') {
        if (($props -contains 'BitsPerSample') -and [string]$Meta.BitsPerSample -eq '32') {
            return 'proraw'
        }
        if (($props -contains 'CFAPattern') -and $null -ne $Meta.CFAPattern) {
            return 'proraw'
        }
        if (($props -contains 'LinearizationTable') -and $null -ne $Meta.LinearizationTable) {
            return 'proraw'
        }
    }

    # cinematic — Apple Cinematic Mode video (rack-focus video with depth data)
    if ($FileType -eq 'video') {
        if (($props -contains 'CinematicVideoStyle') -and
            -not [string]::IsNullOrWhiteSpace($Meta.CinematicVideoStyle)) {
            return 'cinematic'
        }
        if (($props -contains 'SpatialOverCaptureGroupID') -and
            -not [string]::IsNullOrWhiteSpace($Meta.SpatialOverCaptureGroupID)) {
            return 'cinematic'
        }
    }

    # slowmo — high frame rate video (120fps+ = slow motion capture)
    if ($FileType -eq 'video' -and ($props -contains 'VideoFrameRate') -and $null -ne $Meta.VideoFrameRate) {
        $fps = 0.0
        if ([double]::TryParse([string]$Meta.VideoFrameRate, [ref]$fps) -and $fps -ge 120) {
            return 'slowmo'
        }
    }

    # timelapse — Apple Time-lapse video (QuickTime CaptureMode tag)
    if ($FileType -eq 'video' -and ($props -contains 'CaptureMode') -and
        [string]$Meta.CaptureMode -eq 'Time-lapse') {
        return 'timelapse'
    }

    # longexposure — Apple Live Photo long exposure effect
    if ($FileType -eq 'image' -and ($props -contains 'LivePhotoAuto') -and
        $null -ne $Meta.LivePhotoAuto -and [string]$Meta.LivePhotoAuto -eq '1') {
        return 'longexposure'
    }

    return 'standard'
}

# ---------------------------------------------------------------------------
# script:Get-CaptureModeKeyword
#   Returns the display keyword for a capture mode. Some modes need special
#   casing that ToTitleCase cannot produce (e.g. 'proraw' → 'ProRAW').
# ---------------------------------------------------------------------------
function script:Get-CaptureModeKeyword {
    param([string]$Mode)
    switch ($Mode) {
        'proraw' { return 'ProRAW' }
        'slowmo' { return 'Slow Motion' }
        'timelapse' { return 'Time-Lapse' }
        'longexposure' { return 'Long Exposure' }
        'hdr' { return 'HDR' }
        default { return (Get-Culture).TextInfo.ToTitleCase($Mode) }
    }
}

# ---------------------------------------------------------------------------
# script:Get-LightSource
#   Detects the light source used when the photo was taken.
#   Returns a PSCustomObject:
#     Name      [string]  Normalized label: 'daylight'|'cloudy'|'shade'|
#                         'tungsten'|'fluorescent'|'flash'|'auto'|'unknown'
#     ExifValue [int]     Canonical EXIF:LightSource numeric (or $null)
#     WriteBack [bool]    $true when EXIF:LightSource was absent/Unknown and
#                         an inferred value is available to write back
#     Source    [string]  'exif' | 'colorTemp' | 'whiteBalance' | 'unknown'
#   Returns $null when $Meta is $null.
#
#   Priority order (descending):
#     1. EXIF:LightSource present and non-zero/non-Unknown → parse to name
#     2. ColorTemperature present → range-map to name, WriteBack=$true
#     3. WhiteBalance = 'Auto' → name='auto'
#     4. 'unknown'
# ---------------------------------------------------------------------------
function script:Get-LightSource {
    param([object]$Meta)

    if ($null -eq $Meta) { return $null }

    $props = $Meta.PSObject.Properties.Name

    # Canonical numeric → name map (only non-Unknown values listed)
    $script:_LS_NumericToName = @{
        1  = 'daylight'     # Daylight
        2  = 'fluorescent'  # Fluorescent
        3  = 'tungsten'     # Tungsten (Incandescent)
        4  = 'flash'        # Flash
        9  = 'daylight'     # Fine Weather
        10 = 'cloudy'       # Cloudy Weather
        11 = 'shade'        # Shade
        12 = 'fluorescent'  # Daylight Fluorescent (D 5700-7100K)
        13 = 'fluorescent'  # Day White Fluorescent (N 4600-5500K)
        14 = 'fluorescent'  # Cool White Fluorescent (W 3900-4500K)
        15 = 'fluorescent'  # White Fluorescent (WW 3200-3700K)
        17 = 'tungsten'     # Standard Light A
        18 = 'daylight'     # Standard Light B
        19 = 'daylight'     # Standard Light C
        20 = 'daylight'     # D55
        21 = 'daylight'     # D65
        22 = 'cloudy'       # D75
        23 = 'daylight'     # D50
        24 = 'tungsten'     # ISO Studio Tungsten
    }
    $script:_LS_NameToNumeric = @{
        'daylight'    = 1
        'fluorescent' = 2
        'tungsten'    = 3
        'flash'       = 4
        'cloudy'      = 10
        'shade'       = 11
    }

    $lsName = $null
    $lsNumeric = $null
    $source = 'unknown'
    $writeBack = $false

    # ---- 1. EXIF:LightSource (present and non-Unknown) -------------------
    $existingLs = if ($props -contains 'LightSource') { $Meta.LightSource } else { $null }
    $lsStr = if ($null -ne $existingLs) { [string]$existingLs } else { '' }
    $lsIsAbsentOrUnknown = $lsStr -eq '' -or $lsStr -eq 'Unknown' -or
    $lsStr -eq '0' -or $lsStr -eq '255' -or $lsStr -eq 'Other'

    if (-not $lsIsAbsentOrUnknown) {
        if ($lsStr -match '^\d+$') {
            $n = [int]$lsStr
            if ($script:_LS_NumericToName.ContainsKey($n)) {
                $lsName = $script:_LS_NumericToName[$n]
                $lsNumeric = $n
                $source = 'exif'
            }
        }
        else {
            # exiftool string description — match keyword
            $lsLower = $lsStr.ToLower()
            if ($lsLower -match 'daylight|fine weather|standard light [bc]') { $lsName = 'daylight' }
            elseif ($lsLower -match 'cloudy|d75') { $lsName = 'cloudy' }
            elseif ($lsLower -match 'shade') { $lsName = 'shade' }
            elseif ($lsLower -match 'fluorescent') { $lsName = 'fluorescent' }
            elseif ($lsLower -match 'tungsten|incandescent|standard light a|iso studio') { $lsName = 'tungsten' }
            elseif ($lsLower -match 'flash') { $lsName = 'flash' }

            if ($null -ne $lsName) {
                $source = 'exif'
                $lsNumeric = if ($script:_LS_NameToNumeric.ContainsKey($lsName)) {
                    $script:_LS_NameToNumeric[$lsName]
                }
                else { $null }
            }
        }
        # EXIF already has a valid value — no writeback needed
        $writeBack = $false
    }

    # ---- 2. Infer from ColorTemperature (if still no name) ---------------
    if ($null -eq $lsName) {
        $ct = if ($props -contains 'ColorTemperature') { $Meta.ColorTemperature } else { $null }
        if ($null -ne $ct) {
            $ctVal = 0
            if ([int]::TryParse([string]$ct, [ref]$ctVal) -and $ctVal -gt 0) {
                if ($ctVal -le 3700) { $lsName = 'tungsten'; $lsNumeric = 3; $source = 'colorTemp'; $writeBack = $true }
                elseif ($ctVal -le 4500) { $lsName = 'fluorescent'; $lsNumeric = 2; $source = 'colorTemp'; $writeBack = $true }
                elseif ($ctVal -le 6500) { $lsName = 'daylight'; $lsNumeric = 1; $source = 'colorTemp'; $writeBack = $true }
                elseif ($ctVal -le 8000) { $lsName = 'cloudy'; $lsNumeric = 10; $source = 'colorTemp'; $writeBack = $true }
                else { $lsName = 'shade'; $lsNumeric = 11; $source = 'colorTemp'; $writeBack = $true }
            }
        }
    }

    # ---- 3. WhiteBalance=Auto as a fallback label (no numeric write) -----
    if ($null -eq $lsName) {
        $wb = if ($props -contains 'WhiteBalance') { $Meta.WhiteBalance } else { $null }
        if ($null -ne $wb -and [string]$wb -match '^(0|Auto)$') {
            $lsName = 'auto'; $source = 'whiteBalance'; $writeBack = $false
        }
    }

    if ($null -eq $lsName) { $lsName = 'unknown' }

    return [PSCustomObject]@{
        Name      = $lsName
        ExifValue = $lsNumeric
        WriteBack = $writeBack
        Source    = $source
    }
}

# ---------------------------------------------------------------------------
# script:Get-CameraLensFields
#   Per-file entry point.  Accepts an originalMeta object (PSCustomObject from
#   the batch JSON record) and returns a result object:
#
#     Fields          [ordered]@{}   Fields to queue via Set-PendingMeta
#     CameraNormalized [bool]        $true when at least one field was produced
#
#   Field summary:
#     EXIF:Make            Canonical brand name (only when raw value differs)
#     EXIF:Model           Brand-prefix-stripped model  (only when raw value differs)
#     XMP-aux:Lens         Mirrored from EXIF:LensModel (only when absent in meta)
#     XMP-aux:LensInfo     Mirrored from EXIF:LensInfo / LensSpecification
#     XMP-exifEX:LensMake  Mirrored from EXIF:LensMake
#     XMP-exifEX:LensModel Mirrored from EXIF:LensModel
# ---------------------------------------------------------------------------
function script:Get-CameraLensFields {
    param([object]$Meta)

    $result = [PSCustomObject]@{
        Fields           = [ordered]@{}
        CameraNormalized = $false
    }

    if ($null -eq $Meta) { return $result }

    $props = $Meta.PSObject.Properties.Name

    # -- Make normalization --------------------------------------------------
    # Determine the canonical Make for use in Model prefix stripping below,
    # even when the Make value itself does not need to be written.
    $canonicalMake = $null
    if ($props -contains 'Make' -and -not [string]::IsNullOrWhiteSpace($Meta.Make)) {
        $normalized = script:Normalize-CameraMake -Make $Meta.Make
        if ($null -ne $normalized) {
            $result.Fields['EXIF:Make'] = $normalized
            $canonicalMake = $normalized
        }
        else {
            # Already canonical — still needed for Model prefix check
            $canonicalMake = $Meta.Make.Trim()
        }
    }

    # -- Model normalization (strip redundant brand prefix) ------------------
    if ($null -ne $canonicalMake -and
        $props -contains 'Model' -and
        -not [string]::IsNullOrWhiteSpace($Meta.Model)) {
        $normalized = script:Normalize-CameraModel -Model $Meta.Model -Make $canonicalMake
        if ($null -ne $normalized) {
            $result.Fields['EXIF:Model'] = $normalized
        }
    }

    # -- XMP-aux:Lens  (Lightroom reads this preferentially over EXIF:LensModel)
    # The 'Lens' property in originalMeta is exiftool's shorthand export name for
    # the XMP-aux:Lens field (Adobe/Lightroom namespace).  Mirror EXIF:LensModel
    # into it only when absent so Lightroom can resolve the lens correction profile.
    if ($props -contains 'LensModel' -and
        -not [string]::IsNullOrWhiteSpace($Meta.LensModel)) {
        $hasAuxLens = $props -contains 'Lens' -and -not [string]::IsNullOrWhiteSpace($Meta.Lens)
        if (-not $hasAuxLens) {
            $result.Fields['XMP-aux:Lens'] = $Meta.LensModel
        }
    }

    # -- XMP-aux:LensInfo  (4-value focal/aperture range rational)
    # 'LensInfo' in originalMeta is exiftool's composite export; some cameras
    # write it as 'LensSpecification'.  Mirror whichever is present.
    $lensInfoVal = $null
    if ($props -contains 'LensInfo' -and -not [string]::IsNullOrWhiteSpace($Meta.LensInfo)) {
        $lensInfoVal = $Meta.LensInfo
    }
    elseif ($props -contains 'LensSpecification' -and
        -not [string]::IsNullOrWhiteSpace($Meta.LensSpecification)) {
        $lensInfoVal = $Meta.LensSpecification
    }
    if ($null -ne $lensInfoVal) {
        $result.Fields['XMP-aux:LensInfo'] = $lensInfoVal
    }

    # -- XMP-exifEX:LensMake  (EXIF 2.3 XMP-namespace mirror of EXIF:LensMake)
    if ($props -contains 'LensMake' -and -not [string]::IsNullOrWhiteSpace($Meta.LensMake)) {
        $result.Fields['XMP-exifEX:LensMake'] = $Meta.LensMake
    }

    # -- XMP-exifEX:LensModel  (EXIF 2.3 XMP-namespace mirror of EXIF:LensModel)
    if ($props -contains 'LensModel' -and -not [string]::IsNullOrWhiteSpace($Meta.LensModel)) {
        $result.Fields['XMP-exifEX:LensModel'] = $Meta.LensModel
    }

    # -- XMP-exifEX:SerialNumber  (body serial, EXIF 2.3 XMP mirror)
    # Only mirror when BodySerialNumber is not already present in meta
    if ($props -contains 'SerialNumber' -and
        -not [string]::IsNullOrWhiteSpace($Meta.SerialNumber) -and
        -not ($props -contains 'BodySerialNumber' -and
              -not [string]::IsNullOrWhiteSpace($Meta.BodySerialNumber))) {
        $result.Fields['XMP-exifEX:SerialNumber'] = $Meta.SerialNumber.Trim()
    }

    # -- XMP-exifEX:LensSerialNumber
    if ($props -contains 'LensSerialNumber' -and
        -not [string]::IsNullOrWhiteSpace($Meta.LensSerialNumber)) {
        $result.Fields['XMP-exifEX:LensSerialNumber'] = $Meta.LensSerialNumber.Trim()
    }

    $result.CameraNormalized = $result.Fields.Count -gt 0
    return $result
}

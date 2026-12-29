<#
.SYNOPSIS
    Canonical metadata field schema for the MediaProcessing pipeline.

.DESCRIPTION
    Defines every approved writable metadata field, its expected value format,
    which file types it applies to, and — where deterministic — how to
    auto-correct a non-compliant value.

    Two public functions are exposed:
      Get-MetadataFieldSchema    — returns the complete schema (ordered hashtable)
      Test-MetadataFieldCompliance — validates a single field value against the schema

    Rules:
      • Only field names defined here may be passed to Set-PendingMeta.
      • Pattern (if set) is a regex the value must match.
      • Validate (if set) is an additional scriptblock check beyond the pattern
        (receives $value, returns $true/$false).
      • Correct (if set) is a scriptblock that returns a corrected string, or
        $null when correction is not possible.
      • AppliesTo controls which file types are checked:
          'image'  — JPEG, HEIC, PNG, etc.
          'video'  — MOV, MP4, etc.
          'both'   — all media files
#>

function Get-MetadataFieldSchema {
    <#
    .SYNOPSIS
        Returns the canonical metadata field schema as an ordered hashtable.
    .OUTPUTS
        System.Collections.Specialized.OrderedDictionary
    #>
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    # Helper scriptblock shared by all four EXIF date fields
    $correctExifDate = {
        param([string]$v)
        # ISO 8601 / dash-or-slash YYYY-first: 2024-01-15T14:30:00  or  2024/01/15 14:30:00  → 2024:01:15 14:30:00
        if ($v -match '^(\d{4})[-/](\d{2})[-/](\d{2})[T ](\d{2}:\d{2}:\d{2})') {
            return "$($Matches[1]):$($Matches[2]):$($Matches[3]) $($Matches[4])"
        }
        # US locale MM/DD/YYYY HH:MM:SS 24-hour (exiftool outputs this from some MOV atoms) → YYYY:MM:DD HH:MM:SS
        if ($v -match '^(\d{2})/(\d{2})/(\d{4}) (\d{2}:\d{2}:\d{2})$') {
            return "$($Matches[3]):$($Matches[1]):$($Matches[2]) $($Matches[4])"
        }
        # US locale M/D/YYYY H:MM:SS AM/PM (MetadataExtractor .NET output) → YYYY:MM:DD HH:MM:SS
        if ($v -match '^(\d{1,2})/(\d{1,2})/(\d{4})\s+(\d{1,2}):(\d{2}):(\d{2})\s+(AM|PM)$') {
            $h = [int]$Matches[4]
            if ($Matches[7] -eq 'PM' -and $h -ne 12) { $h += 12 }
            elseif ($Matches[7] -eq 'AM' -and $h -eq 12) { $h = 0 }
            return "$($Matches[3]):$($Matches[1].PadLeft(2,'0')):$($Matches[2].PadLeft(2,'0')) $($h.ToString('00')):$($Matches[5]):$($Matches[6])"
        }
        return $null
    }

    # Helper scriptblock shared by all three OffsetTime fields
    $correctOffset = {
        param([string]$v)
        # +0530 → +05:30
        if ($v -match '^([+-])(\d{2})(\d{2})$') { return "$($Matches[1])$($Matches[2]):$($Matches[3])" }
        # UTC+05:30 → +05:30
        if ($v -match '^UTC([+-]\d{2}:\d{2})$') { return $Matches[1] }
        return $null
    }

    return [ordered]@{

        # ── EXIF date fields ────────────────────────────────────────────────────
        # Format: YYYY:MM:DD HH:MM:SS  (colons in date part, space separator)
        # Reject all-zero dates (^0{4}:) — they indicate a missing/unset value.

        'DateTimeOriginal'                 = @{
            AppliesTo   = 'both'
            Description = 'Primary capture date (YYYY:MM:DD HH:MM:SS)'
            Pattern     = '^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}'
            Validate    = { param($v) $v -notmatch '^0{4}:' }
            Correct     = $correctExifDate
        }

        'CreateDate'                       = @{
            AppliesTo   = 'both'
            Description = 'Fallback creation date (YYYY:MM:DD HH:MM:SS)'
            Pattern     = '^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}'
            Validate    = { param($v) $v -notmatch '^0{4}:' }
            Correct     = $correctExifDate
        }

        'MediaCreateDate'                  = @{
            AppliesTo   = 'video'
            Description = 'Video creation date (YYYY:MM:DD HH:MM:SS)'
            Pattern     = '^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}'
            Validate    = { param($v) $v -notmatch '^0{4}:' }
            Correct     = $correctExifDate
        }

        'ModifyDate'                       = @{
            AppliesTo   = 'both'
            Description = 'Last-modified date (YYYY:MM:DD HH:MM:SS)'
            Pattern     = '^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}'
            Validate    = { param($v) $v -notmatch '^0{4}:' }
            Correct     = $correctExifDate
        }

        # ── Timezone offset fields (images only) ────────────────────────────────
        # Format: ±HH:MM  e.g. +05:30  -08:00

        'OffsetTime'                       = @{
            AppliesTo   = 'image'
            Description = 'UTC offset for ModifyDate (±HH:MM)'
            Pattern     = '^[+-]\d{2}:\d{2}$'
            Validate    = $null
            Correct     = $correctOffset
        }

        'OffsetTimeOriginal'               = @{
            AppliesTo   = 'image'
            Description = 'UTC offset for DateTimeOriginal (±HH:MM)'
            Pattern     = '^[+-]\d{2}:\d{2}$'
            Validate    = $null
            Correct     = $correctOffset
        }

        'OffsetTimeDigitized'              = @{
            AppliesTo   = 'image'
            Description = 'UTC offset for CreateDate (±HH:MM)'
            Pattern     = '^[+-]\d{2}:\d{2}$'
            Validate    = $null
            Correct     = $correctOffset
        }

        # ── XMP date fields ─────────────────────────────────────────────────────
        # XMP accepts both ISO 8601 (YYYY-MM-DDTHH:MM:SS) and EXIF-style formats.
        # Either separator is valid; reject all-zero years only.

        'XMP:CreateDate'                   = @{
            AppliesTo   = 'both'
            Description = 'XMP creation date (ISO 8601 or EXIF format)'
            Pattern     = '^\d{4}[-:]\d{2}[-:]\d{2}[T ]\d{2}:\d{2}:\d{2}'
            Validate    = { param($v) $v -notmatch '^0{4}' }
            Correct     = $null
        }

        'XMP:DateCreated'                  = @{
            AppliesTo   = 'both'
            Description = 'XMP date created (ISO 8601 or EXIF format)'
            Pattern     = '^\d{4}[-:]\d{2}[-:]\d{2}[T ]\d{2}:\d{2}:\d{2}'
            Validate    = { param($v) $v -notmatch '^0{4}' }
            Correct     = $null
        }

        'XMP-photoshop:DateCreated'        = @{
            AppliesTo   = 'image'
            Description = 'Photoshop creation date (ISO 8601 or EXIF format)'
            Pattern     = '^\d{4}[-:]\d{2}[-:]\d{2}[T ]\d{2}:\d{2}:\d{2}'
            Validate    = { param($v) $v -notmatch '^0{4}' }
            Correct     = $null
        }

        # ── IPTC date / time fields ─────────────────────────────────────────────
        # DateCreated: YYYYMMDD (8 digits, no separators)
        # TimeCreated: HHMMSS±HHMM  (no colons)

        'IPTC:DateCreated'                 = @{
            AppliesTo   = 'both'
            Description = 'IPTC creation date (YYYYMMDD)'
            Pattern     = '^\d{8}$'
            Validate    = { param($v) $v -ne '00000000' }
            Correct     = {
                param([string]$v)
                # 2024-01-15 or 2024:01:15 → 20240115
                if ($v -match '^(\d{4})[-:/](\d{2})[-:/](\d{2})') {
                    return "$($Matches[1])$($Matches[2])$($Matches[3])"
                }
                return $null
            }
        }

        'IPTC:TimeCreated'                 = @{
            AppliesTo   = 'both'
            Description = 'IPTC creation time (HHMMSS±HHMM)'
            Pattern     = '^\d{6}[+-]\d{4}$'
            Validate    = $null
            Correct     = {
                param([string]$v)
                # HH:MM:SS+HH:MM → HHMMSS+HHMM
                if ($v -match '^(\d{2}):(\d{2}):(\d{2})([+-])(\d{2}):(\d{2})$') {
                    return "$($Matches[1])$($Matches[2])$($Matches[3])$($Matches[4])$($Matches[5])$($Matches[6])"
                }
                # HHMMSS+HH:MM → HHMMSS+HHMM
                if ($v -match '^(\d{6})([+-])(\d{2}):(\d{2})$') {
                    return "$($Matches[1])$($Matches[2])$($Matches[3])$($Matches[4])"
                }
                return $null
            }
        }

        # ── Rights / licensing fields ───────────────────────────────────────────

        'XMP-xmpRights:Marked'             = @{
            AppliesTo   = 'both'
            Description = "Rights-managed flag ('True' or 'False')"
            Pattern     = '^(True|False)$'
            Validate    = $null
            Correct     = {
                param([string]$v)
                switch ($v.Trim().ToLower()) {
                    'true' { return 'True' }
                    'false' { return 'False' }
                    '1' { return 'True' }
                    '0' { return 'False' }
                    'yes' { return 'True' }
                    'no' { return 'False' }
                }
                return $null
            }
        }

        'XMP-plus:DataMining#'             = @{
            AppliesTo   = 'both'
            Description = 'PLUS data-mining restriction code (must begin with DMI-)'
            Pattern     = '^DMI-'
            Validate    = $null
            Correct     = $null     # Controlled vocabulary — cannot guess
        }

        'XMP-plus:ImageFileConstraints'    = @{
            AppliesTo   = 'both'
            Description = 'PLUS image-file constraint code (must begin with IF-)'
            Pattern     = '^IF-'
            Validate    = $null
            Correct     = $null
        }

        'XMP-xmpRights:UsageTerms'         = @{
            AppliesTo   = 'both'
            Description = 'Human-readable usage terms (non-empty string)'
            Pattern     = $null     # any non-empty string is valid
            Validate    = $null
            Correct     = $null
        }

        # ── Attribution fields ──────────────────────────────────────────────────
        # All are free-form non-empty strings; no auto-correction possible.

        'XMP:Creator'                      = @{
            AppliesTo   = 'both'
            Description = 'Creator / photographer name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'IPTC:By-line'                     = @{
            AppliesTo   = 'both'
            Description = 'Photographer byline (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'EXIF:Artist'                      = @{
            AppliesTo   = 'both'
            Description = 'Artist / creator name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'EXIF:Copyright'                   = @{
            AppliesTo   = 'both'
            Description = 'Copyright notice (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'IPTC:CopyrightNotice'             = @{
            AppliesTo   = 'both'
            Description = 'Copyright notice (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP:Rights'                       = @{
            AppliesTo   = 'both'
            Description = 'Rights statement (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP:Source'                       = @{
            AppliesTo   = 'both'
            Description = 'Media source attribution (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'IPTC:Source'                      = @{
            AppliesTo   = 'both'
            Description = 'Media source attribution (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP:Description'                  = @{
            AppliesTo   = 'both'
            Description = 'Image / video description (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'IPTC:Caption-Abstract'            = @{
            AppliesTo   = 'both'
            Description = 'Caption or abstract text (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'EXIF:ImageDescription'            = @{
            AppliesTo   = 'both'
            Description = 'Image description (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-dc:Description'               = @{
            AppliesTo   = 'both'
            Description = 'Dublin Core description (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP:ImageUniqueID'                = @{
            AppliesTo   = 'both'
            Description = 'Unique image identifier (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-xmpMM:DerivedFromDocumentID'  = @{
            AppliesTo   = 'both'
            Description = 'XMP document lineage identifier (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-dc:Identifier'                = @{
            AppliesTo   = 'both'
            Description = 'Dublin Core identifier (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        # ── Location fields ─────────────────────────────────────────────────────

        'IPTC:City'                        = @{
            AppliesTo   = 'both'
            Description = 'City name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'IPTC:Province-State'              = @{
            AppliesTo   = 'both'
            Description = 'Province or state name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'IPTC:Country-PrimaryLocationName' = @{
            AppliesTo   = 'both'
            Description = 'Country name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'IPTC:Country-PrimaryLocationCode' = @{
            AppliesTo   = 'both'
            Description = 'ISO 3166-1 alpha-3 country code (3 uppercase letters)'
            Pattern     = '^[A-Z]{3}$'
            Validate    = $null
            Correct     = {
                param([string]$v)
                $t = $v.Trim()
                if ($t -match '^[a-zA-Z]{3}$') { return $t.ToUpper() }
                return $null
            }
        }

        'XMP-photoshop:City'               = @{
            AppliesTo   = 'both'
            Description = 'City name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-photoshop:State'              = @{
            AppliesTo   = 'both'
            Description = 'State or province name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-photoshop:Country'            = @{
            AppliesTo   = 'both'
            Description = 'Country name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-iptcCore:City'                = @{
            AppliesTo   = 'both'
            Description = 'City name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-iptcCore:ProvinceState'       = @{
            AppliesTo   = 'both'
            Description = 'Province or state name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-iptcCore:CountryName'         = @{
            AppliesTo   = 'both'
            Description = 'Country name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-iptcCore:CountryCode'         = @{
            AppliesTo   = 'both'
            Description = 'ISO 3166-1 alpha-2 country code (2 uppercase letters)'
            Pattern     = '^[A-Z]{2}$'
            Validate    = $null
            Correct     = {
                param([string]$v)
                $t = $v.Trim()
                if ($t -match '^[a-zA-Z]{2}$') { return $t.ToUpper() }
                return $null
            }
        }

        'IPTC:Sub-location'                = @{
            AppliesTo   = 'both'
            Description = 'IPTC sub-location name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-iptcCore:Location'            = @{
            AppliesTo   = 'both'
            Description = 'XMP IPTC location name (non-empty string)'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        # ── IPTC encoding ───────────────────────────────────────────────────────
        # exiftool renders the UTF-8 ESC sequence as the literal 4-char string "\x1b%G",
        # the byte sequence ESC%G, or the string "UTF8". Accept any of these forms.

        'IPTC:CodedCharacterSet'           = @{
            AppliesTo   = 'both'
            Description = 'IPTC coded character set (must indicate UTF-8)'
            Pattern     = '(UTF[-]?8|\\x1b%G|\x1b%G|ESC %G)'
            Validate    = $null
            Correct     = $null     # Binary ESC sequence — cannot safely rewrite as text
        }

        # ── Color / camera settings ─────────────────────────────────────────────

        'XMP-crs:Temperature'              = @{
            AppliesTo   = 'image'
            Description = 'White-balance color temperature in Kelvin (2000–50000, integer)'
            Pattern     = '^\d+$'
            Validate    = { param($v) [int]$v -ge 2000 -and [int]$v -le 50000 }
            Correct     = $null     # Cannot guess the correct temperature
        }

        'EXIF:LightSource'                 = @{
            AppliesTo   = 'image'
            Description = 'Primary light source (0=Unknown, 1=Daylight, 2=Fluorescent, 3=Tungsten, 4=Flash, 9=Fine Weather, 10=Cloudy, 11=Shade)'
            Pattern     = '^\d+$'
            Validate    = { param($v) [int]$v -ge 0 -and [int]$v -le 255 }
            Correct     = $null     # Cannot safely correct an invalid light source value
        }

        'XMP-crs:WhiteBalance'             = @{
            AppliesTo   = 'image'
            Description = 'White balance preset label in Adobe Camera Raw namespace (Lightroom reads this for white balance display)'
            Pattern     = $null     # Free-form string; Lightroom presets: Auto, Daylight, Cloudy, Shade, Tungsten, Fluorescent, Flash, Custom
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        # ── Camera equipment ────────────────────────────────────────────────────

        'EXIF:Make'                        = @{
            AppliesTo   = 'both'
            Description = 'Camera manufacturer brand name (e.g. "Apple", "Nikon")'
            Pattern     = $null     # Free-form string; validated via CN_BrandMap
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'EXIF:Model'                       = @{
            AppliesTo   = 'both'
            Description = 'Camera model name (e.g. "iPhone 16 Pro", "D850")'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'EXIF:LensMake'                    = @{
            AppliesTo   = 'image'
            Description = 'Lens manufacturer brand name'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'EXIF:LensModel'                   = @{
            AppliesTo   = 'image'
            Description = 'Lens model name (e.g. "iPhone 16 Pro back triple camera 6.86mm f/1.78")'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'EXIF:LensInfo'                    = @{
            AppliesTo   = 'image'
            Description = '4-value space-separated focal length / aperture range (min max min max)'
            Pattern     = '^[\d.]+ [\d.]+ [\d.]+ [\d.]+$'
            Validate    = $null
            Correct     = $null     # Cannot safely reconstruct a malformed lens spec
        }

        'EXIF:FocalLength'                 = @{
            AppliesTo   = 'both'
            Description = 'Actual lens focal length in millimetres (e.g. 4.0)'
            Pattern     = $null
            Validate    = { param($v) $n = 0.0; [double]::TryParse([string]$v, [ref]$n) -and $n -gt 0 }
            Correct     = $null
        }

        'EXIF:ApertureValue'               = @{
            AppliesTo   = 'both'
            Description = 'Aperture value (AV) describing the lens aperture (e.g. 1.8)'
            Pattern     = $null
            Validate    = { param($v) $n = 0.0; [double]::TryParse([string]$v, [ref]$n) -and $n -gt 0 }
            Correct     = $null
        }

        'EXIF:ISOSpeedRatings'             = @{
            AppliesTo   = 'both'
            Description = 'ISO sensitivity rating (e.g. 100, 400)'
            Pattern     = '^\d+$'
            Validate    = { param($v) $n = 0; [int]::TryParse([string]$v, [ref]$n) -and $n -gt 0 }
            Correct     = $null
        }

        'EXIF:ExposureTime'                = @{
            AppliesTo   = 'both'
            Description = 'Exposure time as a rational string or decimal (e.g. 1/60, 0.016)'
            # Accept integers, rationals (1/60), and decimal floats (5.43...) from video containers.
            Pattern     = '^[\d]+([./]\d+)?$'
            Validate    = $null
            Correct     = {
                param([string]$v)
                # Convert decimal float → rational approximation with denominator ≤ 100000
                $d = 0.0
                if ([double]::TryParse($v, [System.Globalization.NumberStyles]::Any,
                        [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d) -and $d -gt 0) {
                    if ($d -ge 1.0) { return [string][int][math]::Round($d) }
                    $denom = [int][math]::Round(1.0 / $d)
                    return "1/$denom"
                }
                return $null
            }
        }

        'EXIF:FocalLengthIn35mmFormat'     = @{
            AppliesTo   = 'image'
            Description = '35 mm equivalent focal length as an integer (e.g. 28)'
            Pattern     = $null
            Validate    = { param($v) $n = 0; [int]::TryParse([string]$v, [ref]$n) -and $n -gt 0 }
            Correct     = $null
        }

        # Adobe XMP-aux namespace — used by Lightroom for lens correction matching

        'XMP-aux:Lens'                     = @{
            AppliesTo   = 'image'
            Description = 'Lens display name in Adobe XMP-aux namespace (Lightroom reads this preferentially)'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'XMP-aux:LensInfo'                 = @{
            AppliesTo   = 'image'
            Description = '4-value focal/aperture range in Adobe XMP-aux namespace'
            Pattern     = '^[\d.]+ [\d.]+ [\d.]+ [\d.]+$'
            Validate    = $null
            Correct     = $null
        }

        # EXIF 2.3 XMP-exifEX namespace mirrors

        'XMP-exifEX:LensMake'              = @{
            AppliesTo   = 'image'
            Description = 'Lens manufacturer (EXIF 2.3 XMP-exifEX namespace mirror of EXIF:LensMake)'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'XMP-exifEX:LensModel'             = @{
            AppliesTo   = 'image'
            Description = 'Lens model (EXIF 2.3 XMP-exifEX namespace mirror of EXIF:LensModel)'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'XMP-exifEX:SerialNumber'          = @{
            AppliesTo   = 'image'
            Description = 'Camera body serial number (EXIF 2.3 XMP-exifEX namespace mirror of EXIF:SerialNumber)'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'XMP-exifEX:LensSerialNumber'      = @{
            AppliesTo   = 'image'
            Description = 'Lens serial number (EXIF 2.3 XMP-exifEX namespace mirror of EXIF:LensSerialNumber)'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim() }
        }

        'XMP-exifEX:CameraPosition'        = @{
            AppliesTo   = 'image'
            Description = 'Camera position as reported by Instagram exif_data (e.g. "back", "front", "unknown")'
            Pattern     = $null
            Validate    = $null
            Correct     = { param($v) $v.Trim().ToLower() }
        }

        # ---- Camera mode fields (written by Enrich-MediaMetadata) --------

        'EXIF:SceneCaptureType'            = @{
            AppliesTo   = 'image'
            Description = 'Type of scene that was shot. 0=Standard 2=Portrait 3=Night 4=Other (EXIF 0xA406)'
            Pattern     = '^\d+$'
            Validate    = { param($v) [int]::TryParse($v, [ref]$null) -and [int]$v -ge 0 -and [int]$v -le 65535 }
            Correct     = $null
        }

        'EXIF:SubjectDistanceRange'        = @{
            AppliesTo   = 'image'
            Description = 'Distance to the subject. 0=Unknown 1=Macro 2=CloseView 3=DistantView (EXIF 0xA40C)'
            Pattern     = '^\d+$'
            Validate    = { param($v) [int]::TryParse($v, [ref]$null) -and [int]$v -ge 0 -and [int]$v -le 3 }
            Correct     = $null
        }

        'XMP-lr:HierarchicalSubject'       = @{
            AppliesTo   = 'both'
            Description = 'Lightroom hierarchical keyword path (pipe-separated), e.g. "Camera Mode|Night"'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }

        'XMP-mwg-rs:Regions'              = @{
            AppliesTo   = 'both'
            Description = 'MWG face-region struct for face bounding boxes.'
            Pattern     = $null
            Validate    = $null
            Correct     = $null
        }
    }
}

function Test-MetadataFieldCompliance {
    <#
    .SYNOPSIS
        Validates a single metadata field value against the schema.
    .PARAMETER FieldName
        The exiftool tag name (e.g. 'DateTimeOriginal', 'IPTC:City').
    .PARAMETER Value
        The current string value of the field.
    .PARAMETER Schema
        The schema hashtable returned by Get-MetadataFieldSchema.
    .OUTPUTS
        Hashtable with keys:
          Valid          [bool]   — whether the value is compliant
          Correctable    [bool]   — whether an auto-correction is available
          CorrectedValue [string] — the corrected value (null when not correctable)
          Reason         [string] — human-readable explanation of the failure (null when valid)
    #>
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string] $FieldName,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value,
        [Parameter(Mandatory)][System.Collections.IDictionary] $Schema
    )

    # Unknown fields are not validated (only approved fields are in the schema)
    if (-not $Schema.Contains($FieldName)) {
        return @{ Valid = $true; Correctable = $false; CorrectedValue = $null; Reason = $null }
    }

    $def = $Schema[$FieldName]

    # Empty / whitespace-only is never valid for any field
    if ([string]::IsNullOrWhiteSpace($Value)) {
        return @{
            Valid          = $false
            Correctable    = $false
            CorrectedValue = $null
            Reason         = 'Value is empty or whitespace'
        }
    }

    # Pattern check — if Pattern is null, any non-empty string is accepted
    if ($def.Pattern -and $Value -notmatch $def.Pattern) {
        $corrected = $null
        if ($def.Correct) {
            try { $corrected = & $def.Correct $Value } catch { $corrected = $null }
        }
        return @{
            Valid          = $false
            Correctable    = ($null -ne $corrected)
            CorrectedValue = $corrected
            Reason         = "Value does not match expected format for $FieldName ($($def.Description))"
        }
    }

    # Semantic validation — checked only when the format is already correct
    if ($def.Validate) {
        $ok = $false
        try { $ok = & $def.Validate $Value } catch { $ok = $false }
        if (-not $ok) {
            return @{
                Valid          = $false
                Correctable    = $false
                CorrectedValue = $null
                Reason         = "Value '$Value' failed semantic validation for $FieldName ($($def.Description))"
            }
        }
    }

    return @{ Valid = $true; Correctable = $false; CorrectedValue = $null; Reason = $null }
}

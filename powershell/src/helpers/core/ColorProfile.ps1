# =============================================================================
# ColorProfile.ps1 — ICC color profile lookup and P3-to-sRGB conversion helpers.
#
# Dependencies: none
# Consumed by:  src/scripts/EnrichMediaMetadata.ps1
#               src/scripts/ConvertStillMedia.ps1
# =============================================================================

# Maps lowercase ProfileID hex (32-char MD5) to canonical profile name strings.
# Used to populate XMP-photoshop:ICCProfile during enrichment.
$script:CP_KnownIccProfiles = @{
    'ca1a9582257f104d389913d5d1ea1582' = 'Display P3'          # Apple iPhone / iPad (wide gamut)
    '00000000000000000000000000000000' = 'sRGB IEC61966-2.1'   # Untagged / default sRGB sentinel
    'f6d50084fa0fd8639a494bdf79889c7f' = 'sRGB IEC61966-2.1'   # ICC v2 sRGB (common)
    '7fb8e89f646f7c1c68cca99bb01b4e2d' = 'Adobe RGB (1998)'
    'e803c0baa6d44acb8e80e42ed67e6f04' = 'ProPhoto RGB'
}

# ProfileID hex for Display P3 (Apple wide-gamut).
$script:CP_DisplayP3Hex     = 'ca1a9582257f104d389913d5d1ea1582'

# Canonical sRGB profile name used when updating metadata after P3-to-sRGB conversion.
$script:CP_SrgbProfileName  = 'sRGB IEC61966-2.1'

# ---------------------------------------------------------------------------
# Private: Get-IccProfileName
# Resolves an ICC profile from a metadata object.
# Returns [PSCustomObject]@{ Name = '...'; Hex = '...' } when a useful profile
# is found, or $null when no profile information is available.
# ---------------------------------------------------------------------------
function script:Get-IccProfileName {
    param([object]$Meta)

    if ($null -eq $Meta) { return $null }

    $profileHex  = $null
    $profileName = $null

    if ($Meta.PSObject.Properties.Name -contains 'ProfileID') {
        $hex = ($Meta.ProfileID -replace '[^0-9a-fA-F]', '').ToLower()
        if ($hex.Length -eq 32) {
            $profileHex  = $hex
            $profileName = $script:CP_KnownIccProfiles[$hex]
        }
    }

    if ([string]::IsNullOrWhiteSpace($profileName) -and
        ($Meta.PSObject.Properties.Name -contains 'ProfileDescription')) {
        $profileName = $Meta.ProfileDescription
    }

    if ([string]::IsNullOrWhiteSpace($profileName) -and $null -eq $profileHex) { return $null }

    return [PSCustomObject]@{ Name = $profileName; Hex = $profileHex }
}

# ---------------------------------------------------------------------------
# Private: Test-HasUsableColorProfile
# Returns $true when metadata already contains a usable ICC color profile.
# ---------------------------------------------------------------------------
function script:Test-HasUsableColorProfile {
    param([object]$Meta)

    if ($null -eq $Meta) { return $false }

    if ($Meta.PSObject.Properties.Name -contains 'ProfileID' -and
        -not [string]::IsNullOrWhiteSpace($Meta.ProfileID)) {
        return $true
    }

    if ($Meta.PSObject.Properties.Name -contains 'ProfileDescription' -and
        -not [string]::IsNullOrWhiteSpace($Meta.ProfileDescription)) {
        return $true
    }

    if ($Meta.PSObject.Properties.Name -contains 'XMP-photoshop:ICCProfile' -and
        -not [string]::IsNullOrWhiteSpace($Meta.'XMP-photoshop:ICCProfile')) {
        return $true
    }

    if ($Meta.PSObject.Properties.Name -contains 'ICCProfile' -and
        -not [string]::IsNullOrWhiteSpace($Meta.ICCProfile)) {
        return $true
    }

    return $false
}

# ---------------------------------------------------------------------------
# Private: Get-IPhoneGenerationFromModel
# Extracts the Apple iPhone generation number from a camera model string.
# ---------------------------------------------------------------------------
function script:Get-IPhoneGenerationFromModel {
    param([string]$Model)

    if ([string]::IsNullOrWhiteSpace($Model)) { return $null }

    $normalized = $Model.Trim()
    $match = [regex]::Match($normalized, '(?i)iPhone\s*([0-9]{1,2})\b')
    if ($match.Success) {
        return [int]$match.Groups[1].Value
    }

    $match = [regex]::Match($normalized, '(?i)iPhone\s*([0-9]{1,2})$')
    if ($match.Success) {
        return [int]$match.Groups[1].Value
    }

    return $null
}

# ---------------------------------------------------------------------------
# Private: Get-IPhoneCaptureDate
# Returns the first valid Apple capture date from EXIF metadata fields.
# ---------------------------------------------------------------------------
function script:Get-IPhoneCaptureDate {
    param([object]$Meta)

    if ($null -eq $Meta) { return $null }

    foreach ($field in @('DateTimeOriginal', 'CreateDate')) {
        if (( $Meta.PSObject.Properties.Name -contains $field ) -and
            -not [string]::IsNullOrWhiteSpace($Meta.$field) -and
            ( Test-ValidExifDate -DateString $Meta.$field )) {
            return ConvertFrom-ExifDateString -DateString $Meta.$field -Fallback $null
        }
    }

    return $null
}

# ---------------------------------------------------------------------------
# Private: Get-InferredAppleColorProfile
# Infers a default Apple iPhone ICC profile for camera-original images that
# lack usable profile metadata.
# ---------------------------------------------------------------------------
function script:Get-InferredAppleColorProfile {
    param(
        [object]$Meta,
        [string]$Source,
        [string]$FileType = 'image'
    )

    if ($null -eq $Meta -or [string]::IsNullOrWhiteSpace($FileType) -or
        $FileType.ToLower() -ne 'image') {
        return $null
    }

    if (script:Test-HasUsableColorProfile -Meta $Meta) { return $null }

    if (-not [string]::IsNullOrWhiteSpace($Source) -and $Source -ne 'Apple') {
        return $null
    }

    if ($Meta.PSObject.Properties.Name -contains 'Make' -and
        ($Meta.Make -is [string]) -and $Meta.Make -ne 'Apple') {
        return $null
    }

    $model = if ($Meta.PSObject.Properties.Name -contains 'Model') { $Meta.Model } else { $null }
    $generation = script:Get-IPhoneGenerationFromModel -Model $model
    $captureDate = script:Get-IPhoneCaptureDate -Meta $Meta

    if ($null -eq $generation) {
        if ($null -eq $captureDate) { return $null }

        $threshold = [datetime]::Parse('2018-09-12T00:00:00Z')
        if ($captureDate.ToUniversalTime() -le $threshold) { return $null }

        # No model available but the capture date is after the Apple iPhone 8+ cutoff.
        $generation = 8
    }

    $profileName = $script:CP_SrgbProfileName
    $profileHex = '00000000000000000000000000000000'
    if ($generation -ge 7) {
        $profileName = $script:CP_KnownIccProfiles[$script:CP_DisplayP3Hex]
        $profileHex = $script:CP_DisplayP3Hex
    }

    $reason = if ($generation -ge 7) {
        "Inferred Display P3 for Apple iPhone generation $generation."
    } else {
        "Inferred sRGB for Apple iPhone generation $generation."
    }

    return [PSCustomObject]@{
        Name   = $profileName
        Hex    = $profileHex
        Inferred = $true
        Reason = $reason
    }
}

# ---------------------------------------------------------------------------
# Private: Test-IsDisplayP3
# Returns $true when the given ProfileID hex matches Display P3.
# ---------------------------------------------------------------------------
function script:Test-IsDisplayP3 {
    param([string]$ProfileHex)

    if ([string]::IsNullOrWhiteSpace($ProfileHex)) { return $false }
    return $ProfileHex -ieq $script:CP_DisplayP3Hex
}

# ---------------------------------------------------------------------------
# Private: Get-P3ToSrgbMagickArgs
# Inserts `-colorspace sRGB` into an existing ImageMagick args array so that
# Display P3 pixel data is converted to sRGB during the encode.
# The colorspace option is injected immediately after the input-file argument.
# ---------------------------------------------------------------------------
function script:Get-P3ToSrgbMagickArgs {
    param([string[]]$ToolArgs)

    if ($null -eq $ToolArgs -or $ToolArgs.Count -lt 2) { return $ToolArgs }

    $result = [System.Collections.Generic.List[string]]::new()
    $result.Add($ToolArgs[0])   # input path
    $result.Add('-colorspace')
    $result.Add('sRGB')
    for ($i = 1; $i -lt $ToolArgs.Count; $i++) {
        $result.Add($ToolArgs[$i])
    }
    return $result.ToArray()
}

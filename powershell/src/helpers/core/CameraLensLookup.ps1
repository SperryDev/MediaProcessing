# CameraLensLookup.ps1
# Lookup table and inference function for mapping device Make/Model to camera
# sensor and lens metadata. Supports disambiguation by focal length (±1mm) or
# resolution (≥10% gap between closest two sensors). Used by Enrich-MediaMetadata
# to backfill LensModel, FocalLengthIn35mmFormat, LensInfo, and FocalLength when
# those fields are absent from the original EXIF.

$script:CameraLensTable = @{
    'Apple|iPhone 4' = @{ Sensors = @(
        @{ Camera='back-wide'; Megapixels=5;   FocalLength=3.85; FocalLength35mm=29; Aperture='f/2.8'; LensModel='iPhone 4 back camera 3.85mm f/2.8' }
        @{ Camera='front';     Megapixels=0.3; FocalLength=$null; FocalLength35mm=35; Aperture='f/2.8'; LensModel='iPhone 4 front camera f/2.8' }
    )}
    'Apple|iPhone 8' = @{ Sensors = @(
        @{ Camera='back-wide'; Megapixels=12; FocalLength=4.0;  FocalLength35mm=28; Aperture='f/1.8'; LensModel='iPhone 8 back camera 4.0mm f/1.8' }
        @{ Camera='front';     Megapixels=7;  FocalLength=2.87; FocalLength35mm=32; Aperture='f/2.2'; LensModel='iPhone 8 front camera 2.87mm f/2.2' }
    )}
    'Apple|iPhone 8 Plus' = @{ Sensors = @(
        @{ Camera='back-wide'; Megapixels=12; FocalLength=3.99; FocalLength35mm=28; Aperture='f/1.8'; LensModel='iPhone 8 Plus back dual camera 3.99mm f/1.8' }
        @{ Camera='back-tele'; Megapixels=12; FocalLength=6.6;  FocalLength35mm=57; Aperture='f/2.8'; LensModel='iPhone 8 Plus back dual camera 6.6mm f/2.8' }
        @{ Camera='front';     Megapixels=7;  FocalLength=2.87; FocalLength35mm=32; Aperture='f/2.2'; LensModel='iPhone 8 Plus front camera 2.87mm f/2.2' }
    )}
    'Apple|iPhone X' = @{ Sensors = @(
        @{ Camera='back-wide'; Megapixels=12; FocalLength=4.0; FocalLength35mm=28; Aperture='f/1.8'; LensModel='iPhone X back dual camera 4mm f/1.8' }
        @{ Camera='back-tele'; Megapixels=12; FocalLength=6.0; FocalLength35mm=52; Aperture='f/2.4'; LensModel='iPhone X back dual camera 6mm f/2.4' }
        @{ Camera='front';     Megapixels=7;  FocalLength=2.87; FocalLength35mm=32; Aperture='f/2.2'; LensModel='iPhone X front camera 2.87mm f/2.2' }
    )}
    'Apple|iPhone 11' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=12; FocalLength=4.25; FocalLength35mm=26; Aperture='f/1.8'; LensModel='iPhone 11 back dual wide camera 4.25mm f/1.8' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=1.54; FocalLength35mm=13; Aperture='f/2.4'; LensModel='iPhone 11 back dual ultrawide camera 1.54mm f/2.4' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/2.2'; LensModel='iPhone 11 front camera 2.71mm f/2.2' }
    )}
    'Apple|iPhone 11 Pro' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=12; FocalLength=4.25; FocalLength35mm=26; Aperture='f/1.8'; LensModel='iPhone 11 Pro back triple camera 4.25mm f/1.8' }
        @{ Camera='back-tele';       Megapixels=12; FocalLength=6.0;  FocalLength35mm=52; Aperture='f/2.0'; LensModel='iPhone 11 Pro back triple camera 6mm f/2.0' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=1.54; FocalLength35mm=13; Aperture='f/2.4'; LensModel='iPhone 11 Pro back triple camera 1.54mm f/2.4' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/2.2'; LensModel='iPhone 11 Pro front camera 2.71mm f/2.2' }
    )}
    'Apple|iPhone 12' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=12; FocalLength=4.2;  FocalLength35mm=26; Aperture='f/1.6'; LensModel='iPhone 12 back dual wide camera 4.2mm f/1.6' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=1.55; FocalLength35mm=13; Aperture='f/2.4'; LensModel='iPhone 12 back dual ultrawide camera 1.55mm f/2.4' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/2.2'; LensModel='iPhone 12 front camera 2.71mm f/2.2' }
    )}
    'Apple|iPhone 12 Pro' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=12; FocalLength=4.2;  FocalLength35mm=26; Aperture='f/1.6'; LensModel='iPhone 12 Pro back triple camera 4.2mm f/1.6' }
        @{ Camera='back-tele';       Megapixels=12; FocalLength=6.5;  FocalLength35mm=65; Aperture='f/2.0'; LensModel='iPhone 12 Pro back triple camera 6.5mm f/2.0' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=1.55; FocalLength35mm=13; Aperture='f/2.4'; LensModel='iPhone 12 Pro back triple camera 1.55mm f/2.4' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/2.2'; LensModel='iPhone 12 Pro front camera 2.71mm f/2.2' }
    )}
    'Apple|iPhone 13' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=12; FocalLength=5.1;  FocalLength35mm=26; Aperture='f/1.6'; LensModel='iPhone 13 back dual wide camera 5.1mm f/1.6' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=1.55; FocalLength35mm=13; Aperture='f/2.4'; LensModel='iPhone 13 back dual ultrawide camera 1.55mm f/2.4' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/2.2'; LensModel='iPhone 13 front camera 2.71mm f/2.2' }
    )}
    'Apple|iPhone 13 Pro' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=12; FocalLength=5.7;  FocalLength35mm=24; Aperture='f/1.5'; LensModel='iPhone 13 Pro back triple camera 5.7mm f/1.5' }
        @{ Camera='back-tele';       Megapixels=12; FocalLength=7.7;  FocalLength35mm=77; Aperture='f/2.8'; LensModel='iPhone 13 Pro back triple camera 7.7mm f/2.8' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=1.57; FocalLength35mm=13; Aperture='f/1.8'; LensModel='iPhone 13 Pro back triple camera 1.57mm f/1.8' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/2.2'; LensModel='iPhone 13 Pro front camera 2.71mm f/2.2' }
    )}
    'Apple|iPhone 14' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=12; FocalLength=5.1;  FocalLength35mm=26; Aperture='f/1.5'; LensModel='iPhone 14 back dual wide camera 5.1mm f/1.5' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=1.55; FocalLength35mm=13; Aperture='f/2.4'; LensModel='iPhone 14 back dual ultrawide camera 1.55mm f/2.4' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/1.9'; LensModel='iPhone 14 front camera 2.71mm f/1.9' }
    )}
    'Apple|iPhone 14 Pro' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=48; FocalLength=6.86; FocalLength35mm=24; Aperture='f/1.78'; LensModel='iPhone 14 Pro back triple camera 6.86mm f/1.78' }
        @{ Camera='back-tele';       Megapixels=12; FocalLength=9.0;  FocalLength35mm=77; Aperture='f/2.8';  LensModel='iPhone 14 Pro back triple camera 9mm f/2.8' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=2.22; FocalLength35mm=13; Aperture='f/2.2';  LensModel='iPhone 14 Pro back triple camera 2.22mm f/2.2' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/1.9';  LensModel='iPhone 14 Pro front camera 2.71mm f/1.9' }
    )}
    'Apple|iPhone 15' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=48; FocalLength=6.86; FocalLength35mm=24; Aperture='f/1.6'; LensModel='iPhone 15 back dual wide camera 6.86mm f/1.6' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=2.22; FocalLength35mm=13; Aperture='f/2.4'; LensModel='iPhone 15 back dual ultrawide camera 2.22mm f/2.4' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71; FocalLength35mm=23; Aperture='f/1.9'; LensModel='iPhone 15 front camera 2.71mm f/1.9' }
    )}
    'Apple|iPhone 15 Pro' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=48; FocalLength=6.765; FocalLength35mm=24; Aperture='f/1.78'; LensModel='iPhone 15 Pro back triple camera 6.765mm f/1.78' }
        @{ Camera='back-tele';       Megapixels=12; FocalLength=9.0;   FocalLength35mm=77; Aperture='f/2.8';  LensModel='iPhone 15 Pro back triple camera 9mm f/2.8' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=2.22;  FocalLength35mm=13; Aperture='f/2.2';  LensModel='iPhone 15 Pro back triple camera 2.22mm f/2.2' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71;  FocalLength35mm=23; Aperture='f/1.9';  LensModel='iPhone 15 Pro front camera 2.71mm f/1.9' }
    )}
    'Apple|iPhone 16' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=48; FocalLength=6.765; FocalLength35mm=26; Aperture='f/1.6'; LensModel='iPhone 16 back dual wide camera 6.765mm f/1.6' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=2.22;  FocalLength35mm=13; Aperture='f/2.2'; LensModel='iPhone 16 back dual ultrawide camera 2.22mm f/2.2' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71;  FocalLength35mm=23; Aperture='f/1.9'; LensModel='iPhone 16 front camera 2.71mm f/1.9' }
    )}
    'Apple|iPhone 16 Pro' = @{ Sensors = @(
        @{ Camera='back-wide';       Megapixels=48; FocalLength=6.765; FocalLength35mm=24; Aperture='f/1.78'; LensModel='iPhone 16 Pro back triple camera 6.765mm f/1.78' }
        @{ Camera='back-tele';       Megapixels=12; FocalLength=9.0;   FocalLength35mm=77; Aperture='f/2.8';  LensModel='iPhone 16 Pro back triple camera 9mm f/2.8' }
        @{ Camera='back-ultrawide';  Megapixels=12; FocalLength=2.22;  FocalLength35mm=13; Aperture='f/2.2';  LensModel='iPhone 16 Pro back triple camera 2.22mm f/2.2' }
        @{ Camera='front';           Megapixels=12; FocalLength=2.71;  FocalLength35mm=23; Aperture='f/1.9';  LensModel='iPhone 16 Pro front camera 2.71mm f/1.9' }
    )}
}

function Get-CameraLensInfo {
    <#
    .SYNOPSIS
        Infers camera sensor and lens metadata from device Make/Model, optional
        pixel count, and optional focal length.

    .DESCRIPTION
        Returns a PSCustomObject with inferredCamera, lensModel, focalLength35mm,
        lensInfo, focalLength, and inferenceSource; or $null when no inference
        is possible (device not in table, ExistingLensModel already set, etc.).

        Disambiguation priority:
          1. FocalLength (±1mm tolerance) — most precise.
          2. Resolution — only used when the closest sensor has a ≥10% pixel-count
             gap over the second-closest (avoids ambiguity on same-MP multi-camera
             phones like iPhone 13 Pro).
          3. Ambiguous fallback (inferredCamera = 'back-unknown').

    .PARAMETER Make
        EXIF Make string (e.g. 'Apple').

    .PARAMETER Model
        EXIF Model string (e.g. 'iPhone 13 Pro').

    .PARAMETER PixelCount
        Total pixel count (ImageWidth * ImageHeight) as a long integer.

    .PARAMETER FocalLength
        EXIF FocalLength in millimetres.

    .PARAMETER ExistingLensModel
        When non-empty, the file already has a LensModel — return $null immediately.

    .PARAMETER LookupTable
        Optional test-injection hashtable that replaces $script:CameraLensTable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Make,
        [Parameter(Mandatory = $true)][string]$Model,
        [Parameter(Mandatory = $false)][nullable[long]]$PixelCount,
        [Parameter(Mandatory = $false)][nullable[double]]$FocalLength,
        [Parameter(Mandatory = $false)][string]$ExistingLensModel,
        [Parameter(Mandatory = $false)][hashtable]$LookupTable
    )

    # Guard: do not overwrite an existing lens model
    if (-not [string]::IsNullOrWhiteSpace($ExistingLensModel)) { return $null }

    # Allow test injection; fall back to module-level table
    $table = $script:CameraLensTable
    if ($LookupTable) { $table = $LookupTable }

    $key = "${Make}|${Model}"
    if (-not $table.ContainsKey($key)) { return $null }

    $sensors = @($table[$key].Sensors)
    if ($sensors.Count -eq 0) { return $null }

    # Single-sensor device: return directly (resolution inference trivially unambiguous)
    if ($sensors.Count -eq 1) {
        $s = $sensors[0]
        $ap = $s.Aperture -replace 'f/', ''
        $lensInfoVal = $null
        if ($null -ne $s.FocalLength) {
            $lensInfoVal = "$($s.FocalLength) $($s.FocalLength) $ap $ap"
        }
        $src = 'model-only'
        if ($null -ne $PixelCount -and $PixelCount -gt 0) { $src = 'resolution' }
        return [PSCustomObject]@{
            inferredCamera  = $s.Camera
            lensModel       = $s.LensModel
            focalLength35mm = $s.FocalLength35mm
            lensInfo        = $lensInfoVal
            focalLength     = $s.FocalLength
            inferenceSource = $src
        }
    }

    # Multi-sensor path ---------------------------------------------------------

    # Priority 1: focal length match (±1mm) — most precise
    if ($null -ne $FocalLength) {
        $best = $null
        $bestDist = [double]::MaxValue
        foreach ($s in $sensors) {
            if ($null -eq $s.FocalLength) { continue }
            $dist = [Math]::Abs($s.FocalLength - $FocalLength)
            if ($dist -lt $bestDist -and $dist -le 1.0) {
                $bestDist = $dist
                $best = $s
            }
        }
        if ($best) {
            $ap = $best.Aperture -replace 'f/', ''
            $lensInfoVal = $null
            if ($null -ne $best.FocalLength) {
                $lensInfoVal = "$($best.FocalLength) $($best.FocalLength) $ap $ap"
            }
            return [PSCustomObject]@{
                inferredCamera  = $best.Camera
                lensModel       = $best.LensModel
                focalLength35mm = $best.FocalLength35mm
                lensInfo        = $lensInfoVal
                focalLength     = $best.FocalLength
                inferenceSource = 'focal-length'
            }
        }
    }

    # Priority 2: resolution disambiguation (≥10% gap required)
    if ($null -ne $PixelCount -and $PixelCount -gt 0) {
        $sorted = $sensors | Sort-Object { [Math]::Abs([long]($_.Megapixels * 1000000L) - $PixelCount) }
        $first  = [Math]::Abs([long]($sorted[0].Megapixels * 1000000L) - $PixelCount)
        if ($sorted.Count -ge 2) {
            $second = [Math]::Abs([long]($sorted[1].Megapixels * 1000000L) - $PixelCount)
            # Clear win: exact match, or second candidate is at least 10% further away
            $clearWin = ($first -eq 0) -or ($second -gt 0 -and (($second - $first) / [double]$second) -ge 0.1)
            if (-not $clearWin) {
                return [PSCustomObject]@{
                    inferredCamera  = 'back-unknown'
                    lensModel       = $null
                    focalLength35mm = $null
                    lensInfo        = $null
                    focalLength     = $null
                    inferenceSource = 'ambiguous'
                }
            }
        }
        $best = $sorted[0]
        $ap = $best.Aperture -replace 'f/', ''
        $lensInfoVal = $null
        if ($null -ne $best.FocalLength) {
            $lensInfoVal = "$($best.FocalLength) $($best.FocalLength) $ap $ap"
        }
        return [PSCustomObject]@{
            inferredCamera  = $best.Camera
            lensModel       = $best.LensModel
            focalLength35mm = $best.FocalLength35mm
            lensInfo        = $lensInfoVal
            focalLength     = $best.FocalLength
            inferenceSource = 'resolution'
        }
    }

    # Cannot disambiguate
    return [PSCustomObject]@{
        inferredCamera  = 'back-unknown'
        lensModel       = $null
        focalLength35mm = $null
        lensInfo        = $null
        focalLength     = $null
        inferenceSource = 'ambiguous'
    }
}

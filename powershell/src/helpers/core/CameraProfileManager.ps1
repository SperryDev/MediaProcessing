# =============================================================================
# CameraProfileManager.ps1  —  Per-camera RawTherapee pp3 profile management.
#
# Responsible for creating and locating .pp3 processing profiles used by
# Convert-RawToDng.  Profiles are stored globally in:
#   $env:APPDATA\MediaProcessing\camera-profiles\
#
# A profile is created once per camera (Make+Model) and persists across runs.
# Users can open and customise their camera profiles in RawTherapee; subsequent
# pipeline runs will reuse the customised file without overwriting it.
#
# All functions are private to the module (script: scope).
# Public entry point called from Convert-RawToDng:
#   script:Resolve-BatchCameraProfiles -FileRecords $rawRecords
# =============================================================================

$script:CameraProfilesDir = Join-Path $env:APPDATA 'MediaProcessing\camera-profiles'

# ---------------------------------------------------------------------------
# Neutral pp3 template — written to every new profile file.
# Settings: Camera white balance, highlight recovery on, all destructive
# processing disabled.  Suitable for archival DNG output.
# ---------------------------------------------------------------------------
$script:_NeutralPp3Template = @'
[Version]
AppVersion=5.8
Version=348

[General]
Rank=0
ColorLabel=0
InTrash=false

[Exposure]
Auto=false
Clip=0.02
Compensation=0
Brightness=0
Contrast=0
Saturation=0
Black=0
HighlightCompr=0
HighlightComprThreshold=33
ShadowCompr=50
ClampOOG=true

[White Balance]
Setting=Camera
Temperature=6504
Green=1
Equal=1
TemperatureBias=0

[HLRecovery]
Enabled=true
Method=Blend
Hlth=0

[Sharpening]
Enabled=false

[Microcontrast]
Enabled=false

[Impulse Denoising]
Enabled=false

[Directional Pyramid Denoising]
Enabled=false

[Defringing]
Enabled=false

[Dehaze]
Enabled=false

[Vibrance]
Enabled=false

[Color appearance]
Enabled=false

[EPD]
Enabled=false

[FattalToneMapping]
Enabled=false

[LogEncoding]
Enabled=false

[Wavelet]
Enabled=false

[Directional Pyramid Equalizer]
Enabled=false

[HSV Equalizer]
Enabled=false

[SoftLight]
Enabled=false

[Film Simulation]
Enabled=false

[Grain]
Enabled=false

[Color Correction]
Enabled=false

[RGB Curves]
Enabled=false

[Color Toning]
Enabled=false

[Lens Correction]
Enabled=false

[Distortion]
Amount=0

[CAC]
Enabled=false

[Vignetting Correction]
Amount=0
Radius=50
Strength=1

[ICM]
InputProfile=cameraICC
ToneCurve=false
BlendCMSMatrix=false
PreferredProfile=true
WorkingProfile=ProPhoto
OutputProfile=RT_sRGB
OutputProfileIntent=Relative
FreeGamma=false
OutputGamut=false
Softproofing=false

[RAW]
DarkFrame=/
DarkFrameAuto=false
FlatFieldFile=/
FlatFieldAutoSelect=false
FlatFieldBlurRadius=32
FlatFieldBlurType=Area Flatfield
FlatFieldAutoClipControl=0
FlatFieldHighlightControl=0
CA=false
CAAvoidColourshift=true
CARedChrism=0
CABlueChrism=0
HotPixelFilter=false
DeadPixelFilter=false
HotDeadPixelThresh=100
PreExposure=1
PrePreserv=0

[RAW Bayer]
Method=amaze
BorderFactor=4
ImageNum=0
CcSteps=0
GreenEqThreshold=0
DCBIterations=2
DCBEnhanced=false
LMMSEIterations=2
DualDemosaicAutoContrast=true
DualDemosaicContrast=0
PDAFLinesFilter=false

[RAW X-Trans]
Method=3-pass (best)
DualDemosaicAutoContrast=true
DualDemosaicContrast=0
BorderFactor=7
CcSteps=0
'@

# ---------------------------------------------------------------------------
# script:Get-SafeProfileName
#   Converts Make + Model into a filesystem-safe string.
#   Strips characters illegal in Windows filenames; collapses runs of
#   whitespace/underscores to a single underscore.
#   Returns e.g. "Canon-EOS_R5" or "_generic" for the fallback.
# ---------------------------------------------------------------------------
function script:Get-SafeProfileName {
    param(
        [string]$Make,
        [string]$Model
    )
    $illegal = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($illegal)

    $safeMake  = ($Make  -replace $pattern, '' -replace '\s+', '_').Trim('_')
    $safeModel = ($Model -replace $pattern, '' -replace '\s+', '_').Trim('_')

    if ([string]::IsNullOrWhiteSpace($safeMake))  { $safeMake  = 'Unknown' }
    if ([string]::IsNullOrWhiteSpace($safeModel)) { $safeModel = 'Unknown' }

    return "$safeMake-$safeModel"
}

# ---------------------------------------------------------------------------
# script:Get-CameraProfilePath
#   Returns the full path for a named camera profile pp3 file.
#   Does NOT create the file.
# ---------------------------------------------------------------------------
function script:Get-CameraProfilePath {
    param(
        [string]$Make,
        [string]$Model
    )
    $name = script:Get-SafeProfileName -Make $Make -Model $Model
    return Join-Path $script:CameraProfilesDir "$name.pp3"
}

# ---------------------------------------------------------------------------
# script:Ensure-ProfileDirectory
#   Creates $script:CameraProfilesDir if it does not yet exist.
# ---------------------------------------------------------------------------
function script:Ensure-ProfileDirectory {
    if (-not (Test-Path -LiteralPath $script:CameraProfilesDir)) {
        $null = [System.IO.Directory]::CreateDirectory($script:CameraProfilesDir)
    }
}

# ---------------------------------------------------------------------------
# script:New-CameraProfile
#   Creates a named per-camera pp3 if it does not already exist.
#   Idempotent: if the file already exists (user may have customised it)
#   it is left untouched.
#   Returns the full path to the profile file.
# ---------------------------------------------------------------------------
function script:New-CameraProfile {
    param(
        [string]$Make,
        [string]$Model
    )
    script:Ensure-ProfileDirectory
    $path = script:Get-CameraProfilePath -Make $Make -Model $Model
    if (-not (Test-Path -LiteralPath $path)) {
        [System.IO.File]::WriteAllText($path, $script:_NeutralPp3Template, [System.Text.Encoding]::UTF8)
        Write-Verbose "[CameraProfileManager] Created camera profile: $path"
    }
    return $path
}

# ---------------------------------------------------------------------------
# script:Get-GenericCameraProfile
#   Returns the path for the generic fallback profile (_generic.pp3).
#   Creates the file if absent.
# ---------------------------------------------------------------------------
function script:Get-GenericCameraProfile {
    script:Ensure-ProfileDirectory
    $path = Join-Path $script:CameraProfilesDir '_generic.pp3'
    if (-not (Test-Path -LiteralPath $path)) {
        [System.IO.File]::WriteAllText($path, $script:_NeutralPp3Template, [System.Text.Encoding]::UTF8)
        Write-Verbose "[CameraProfileManager] Created generic fallback profile: $path"
    }
    return $path
}

# ---------------------------------------------------------------------------
# script:Resolve-BatchCameraProfiles
#   Groups RAW file records by camera (Make + Model from originalMeta).
#   Cameras with ≥3 files get a named per-camera profile (created if absent).
#   All others use the generic fallback profile.
#
#   Normalisation uses Normalize-CameraMake / Normalize-CameraModel from
#   CameraNormalization.ps1 which is dot-sourced into module scope before
#   this file.
#
#   Returns a [hashtable] keyed by "{CanonicalMake}|{CanonicalModel}" whose
#   values are the full pp3 file paths.  The special key "|" (both empty)
#   maps to the generic profile for files without Make/Model metadata.
# ---------------------------------------------------------------------------
function script:Resolve-BatchCameraProfiles {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$FileRecords
    )

    # Group records by canonical camera identity.
    $groups = @{}  # key "{Make}|{Model}" → [System.Collections.ArrayList] of records

    foreach ($rec in $FileRecords) {
        $rawMake  = if ($null -ne $rec.originalMeta -and $rec.originalMeta.PSObject.Properties['Make'])  { [string]$rec.originalMeta.Make  } else { '' }
        $rawModel = if ($null -ne $rec.originalMeta -and $rec.originalMeta.PSObject.Properties['Model']) { [string]$rec.originalMeta.Model } else { '' }

        # Normalise make via the brand map in CameraNormalization.ps1.
        $canonMake = if (-not [string]::IsNullOrWhiteSpace($rawMake)) {
            $norm = script:Normalize-CameraMake -Make $rawMake
            if ($null -ne $norm) { $norm } else { $rawMake.Trim() }
        }
        else { '' }

        # Normalise model (strip redundant brand prefix).
        $canonModel = if (-not [string]::IsNullOrWhiteSpace($rawModel) -and -not [string]::IsNullOrWhiteSpace($canonMake)) {
            $norm = script:Normalize-CameraModel -Model $rawModel -Make $canonMake
            if ($null -ne $norm) { $norm } else { $rawModel.Trim() }
        }
        elseif (-not [string]::IsNullOrWhiteSpace($rawModel)) {
            $rawModel.Trim()
        }
        else { '' }

        $key = "$canonMake|$canonModel"
        if (-not $groups.ContainsKey($key)) {
            $groups[$key] = [System.Collections.ArrayList]::new()
        }
        [void]$groups[$key].Add($rec)
    }

    # Build the result map: camera key → pp3 path.
    $profileMap = @{}
    foreach ($key in $groups.Keys) {
        $parts = $key -split '\|', 2
        $make  = $parts[0]
        $model = if ($parts.Count -gt 1) { $parts[1] } else { '' }

        if ($groups[$key].Count -ge 3 -and (-not [string]::IsNullOrWhiteSpace($make) -or -not [string]::IsNullOrWhiteSpace($model))) {
            $profileMap[$key] = script:New-CameraProfile -Make $make -Model $model
            Write-Verbose ("[CameraProfileManager] Camera '{0}' has {1} RAW files — using named profile." -f $key, $groups[$key].Count)
        }
        else {
            $profileMap[$key] = script:Get-GenericCameraProfile
            Write-Verbose ("[CameraProfileManager] Camera '{0}' has {1} RAW file(s) — using generic profile." -f $key, $groups[$key].Count)
        }
    }

    return $profileMap
}

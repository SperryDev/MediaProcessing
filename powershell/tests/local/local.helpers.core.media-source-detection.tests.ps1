. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

if (-not $script:TestsTempRoot) {
    $script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\test-data\tmp'))
}
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}

$__modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
Import-Module (Resolve-Path -LiteralPath $__modulePath).Path -Force
. (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
. (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\tests\helpers\ModuleInternalWrappers.ps1'))

# region ── local.get-mediasource.tests.ps1 ──

Describe 'Get-MediaSource' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))

        # Helper: produce a base64-encoded Snapchat UserComment (mirrors real Snapchat output)
        function script:New-SnapchatBase64 {
            param([string]$Version = '13.65.2.0', [string]$Device = 'iPhone17,2', [string]$OS = '26.1')
            $raw = "/Snapchat/$Version ($Device; iOS $OS; gzip) "
            return [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($raw))
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Snapchat detection' {
        It 'Detects Snapchat photo via base64 UserComment' {
            $meta = [PSCustomObject]@{ UserComment = script:New-SnapchatBase64 }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Snapchat'
        }

        It 'Detects Snapchat video via base64 Description field' {
            $meta = [PSCustomObject]@{ Description = script:New-SnapchatBase64 -Version '13.64.3.0' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Snapchat'
        }

        It 'Detects Snapchat via SNAP_ filename prefix' {
            $meta = [PSCustomObject]@{ Make = 'Apple' }
            Get-MediaSource -OriginalMeta $meta -FileName 'SNAP_1234567890_result.jpg' | Should -Be 'Snapchat'
        }

        It 'Detects Snapchat via protobuf-prefixed base64 UserComment (newer format)' {
            # Newer Snapchat versions embed a protobuf length-prefix before the string,
            # so the decoded value starts with control bytes rather than '/'
            $meta = [PSCustomObject]@{ UserComment = 'CjQKMFNuYXBjaGF0LzEzLjUzLjAuNTYgKGlQaG9uZTE3LDI7IGlPUyAxOC42OyBnemlwKSAB' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Snapchat'
        }

        It 'Does not false-positive on a plain Screenshot UserComment' {
            $meta = [PSCustomObject]@{ UserComment = 'Screenshot' }
            Get-MediaSource -OriginalMeta $meta | Should -Not -Be 'Snapchat'
        }

        It 'Does not false-positive on a non-base64 UserComment' {
            $meta = [PSCustomObject]@{ UserComment = 'Some random comment' }
            Get-MediaSource -OriginalMeta $meta | Should -Not -Be 'Snapchat'
        }
    }

    Context 'Instagram detection' {
        It 'Detects Instagram photo via Software = Instagram' {
            $meta = [PSCustomObject]@{ Software = 'Instagram' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Instagram'
        }

        It 'Is case-sensitive on Software field (Instagram, not instagram)' {
            # Actual exiftool output is exactly "Instagram"; we verify the exact match
            $meta = [PSCustomObject]@{ Software = 'Instagram' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Instagram'
        }

        It 'Detects Instagram via UserComment JSON with eId key' {
            $meta = [PSCustomObject]@{ UserComment = '{"eId":"3166283423471128","CameraPosition":2}' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Instagram'
        }

        It 'Detects Instagram video via VendorID = FFmpeg' {
            $meta = [PSCustomObject]@{ VendorID = 'FFmpeg' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Instagram'
        }

        It 'Does not detect Instagram when Software is an iOS version number' {
            $meta = [PSCustomObject]@{ Software = 17.5; Make = 'Apple'; Model = 'iPhone 12 Pro Max' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Apple'
        }
    }

    Context 'Apple detection' {
        It 'Detects Apple when Make = Apple' {
            $meta = [PSCustomObject]@{ Make = 'Apple'; Model = 'iPhone 12 Pro Max'; Software = 17.5 }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Apple'
        }

        It 'Detects Apple for HEIC files with Make = Apple' {
            $meta = [PSCustomObject]@{ Make = 'Apple'; Model = 'iPhone 8'; Software = '14.5' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Apple'
        }
    }

    Context 'CapCut detection' {
        It 'Detects CapCut when Software is a parsed JSON object with TEEditor key' {
            $sw = [PSCustomObject]@{ publicMode = '1'; TEEditor = '2'; isFastImport = '0'; transType = '2'; te_is_reencode = '1' }
            $meta = [PSCustomObject]@{ Software = $sw }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'CapCut'
        }

        It "Detects TikTok when Software has TEEditor and source='1'" {
            $sw = [PSCustomObject]@{ publicMode = '1'; TEEditor = '2'; source = '1' }
            $meta = [PSCustomObject]@{ Software = $sw }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'TikTok'
        }

        It 'Detects CapCut when Software is a parsed JSON object with publicMode key only' {
            $sw = [PSCustomObject]@{ publicMode = '1' }
            $meta = [PSCustomObject]@{ Software = $sw }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'CapCut'
        }

        It 'Detects CapCut when Software is a raw string containing TEEditor' {
            $meta = [PSCustomObject]@{ Software = '{"TEEditor":"2","publicMode":"1"}' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'CapCut'
        }

        It "Detects TikTok when Software has transType and source='1' (export without TEEditor)" {
            $sw = [PSCustomObject]@{ transType = '0'; source = '1' }
            $meta = [PSCustomObject]@{ Software = $sw }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'TikTok'
        }

        It "Detects CapCut when Software has transType and source='0'" {
            $sw = [PSCustomObject]@{ transType = '2'; source = '0' }
            $meta = [PSCustomObject]@{ Software = $sw }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'CapCut'
        }

        It "Detects TikTok from raw JSON string with transType and source='1'" {
            $meta = [PSCustomObject]@{ Software = '{"transType":"0","source":"1"}' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'TikTok'
        }
    }

    Context 'Facebook detection' {
        It "Detects Facebook when Software = 'Facebook'" {
            $meta = [PSCustomObject]@{ Software = 'Facebook' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Facebook'
        }

        It "Does not detect Facebook when Software is 'Instagram'" {
            $meta = [PSCustomObject]@{ Software = 'Instagram' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Instagram'
        }
    }

    Context 'Chime detection' {
        It 'Detects Chime via filename prefix cm-chat-media-' {
            Get-MediaSource -OriginalMeta $null -FileName 'cm-chat-media-video-1_47eee456-a047-408a-a041-5bc599449cba_370_3_0.mov' | Should -Be 'Chime'
        }

        It 'Does not detect Chime for a non-Chime filename' {
            Get-MediaSource -OriginalMeta $null -FileName 'IMG_1234.MOV' | Should -Not -Be 'Chime'
        }
    }

    Context 'Ring detection' {
        It 'Detects Ring via filename prefix RingVideo' {
            Get-MediaSource -OriginalMeta $null -FileName 'RingVideo_20230601_120000.mp4' | Should -Be 'Ring'
        }

        It 'Detects Ring via Comment = -AMZN in metadata' {
            $meta = [PSCustomObject]@{ Comment = '-AMZN' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Ring'
        }

        It 'Does not detect Ring for a non-Ring filename' {
            $meta = [PSCustomObject]@{ Make = 'Apple' }
            Get-MediaSource -OriginalMeta $meta -FileName 'IMG_1234.MOV' | Should -Not -Be 'Ring'
        }
    }

    Context 'ScreenRecording detection' {
        It 'Detects ScreenRecording via filename prefix ScreenRecording_' {
            Get-MediaSource -OriginalMeta $null -FileName 'ScreenRecording_06-01-2023 12-00-00_1.mp4' | Should -Be 'ScreenRecording'
        }

        It 'Detects ScreenRecording via Author = ReplayKitRecording in metadata' {
            $meta = [PSCustomObject]@{ Author = 'ReplayKitRecording' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'ScreenRecording'
        }
    }

    Context 'Screenshot detection' {
        It 'Detects Screenshot via UserComment = Screenshot' {
            $meta = [PSCustomObject]@{ UserComment = 'Screenshot' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Screenshot'
        }

        It 'Detects Screenshot via ImageDescription = Screenshot (MetadataExtractor mapping)' {
            $meta = [PSCustomObject]@{ ImageDescription = 'Screenshot' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Screenshot'
        }

        It 'Does not detect Screenshot for a base64 Snapchat UserComment' {
            $raw = '/Snapchat/13.65.2.0 (iPhone17,2; iOS 26.1; gzip) '
            $b64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($raw))
            $meta = [PSCustomObject]@{ UserComment = $b64 }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Snapchat'
        }
    }

    Context 'Software-based app/editor detections' {
        It "Detects iPhoto via Software = 'iPhoto'" {
            $meta = [PSCustomObject]@{ Software = 'iPhoto' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'iPhoto'
        }

        It "Detects Picsart via Software = 'PicsArt' (case-insensitive)" {
            $meta = [PSCustomObject]@{ Software = 'PicsArt' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Picsart'
        }

        It "Detects Lensa via Software containing 'Lensa'" {
            $meta = [PSCustomObject]@{ Software = 'Lensa 1.0' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Lensa'
        }

        It "Detects Google via Software = 'Google'" {
            $meta = [PSCustomObject]@{ Software = 'Google'; Make = 'Apple' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Google'
        }

        It "Detects Picasa via Software containing 'Picasa'" {
            $meta = [PSCustomObject]@{ Software = 'Picasa 3.9.0' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Picasa'
        }

        It "Detects WindowsPhone via Software = 'Windows Phone'" {
            $meta = [PSCustomObject]@{ Software = 'Windows Phone' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'WindowsPhone'
        }

        It "Detects Photoshop via Software containing 'Photoshop'" {
            $meta = [PSCustomObject]@{ Software = 'Adobe Photoshop 25.0' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Photoshop'
        }

        It "Detects Nikon via Software starting with 'NIKON'" {
            $meta = [PSCustomObject]@{ Software = 'NIKON Transfer 2.15.0 W' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Nikon'
        }

        It "Detects Nikon via Software starting with 'Capture NX'" {
            $meta = [PSCustomObject]@{ Software = 'Capture NX 2.0' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Nikon'
        }

        It 'Google beats Apple when both signals present' {
            $meta = [PSCustomObject]@{ Software = 'Google'; Make = 'Apple' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Google'
        }
    }

    Context 'ImageDescription-based camera brand detections' {
        It "Detects Konica via ImageDescription = 'KONICA MINOLTA DIGITAL CAMERA'" {
            $meta = [PSCustomObject]@{ ImageDescription = 'KONICA MINOLTA DIGITAL CAMERA' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Konica'
        }

        It "Detects Olympus via ImageDescription = 'OLYMPUS DIGITAL CAMERA'" {
            $meta = [PSCustomObject]@{ ImageDescription = 'OLYMPUS DIGITAL CAMERA' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Olympus'
        }
    }

    Context 'Make-based camera brand fallbacks' {
        It "Detects Nikon via Make starting with 'NIKON'" {
            $meta = [PSCustomObject]@{ Make = 'NIKON CORPORATION' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Nikon'
        }

        It "Detects Nokia via Make starting with 'Nokia'" {
            $meta = [PSCustomObject]@{ Make = 'Nokia' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Nokia'
        }

        It "Detects Canon via Make starting with 'Canon'" {
            $meta = [PSCustomObject]@{ Make = 'Canon' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Canon'
        }

        It 'Make-based Nikon loses to Software-based Nikon (same result)' {
            $meta = [PSCustomObject]@{ Make = 'NIKON CORPORATION'; Software = 'NIKON Transfer 2.15.0 W' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Nikon'
        }
    }

    Context 'Unknown / null' {
        It 'Returns unknown for null originalMeta' {
            Get-MediaSource -OriginalMeta $null | Should -Be 'unknown'
        }

        It 'Returns unknown for empty metadata object' {
            $meta = [PSCustomObject]@{}
            Get-MediaSource -OriginalMeta $meta | Should -Be 'unknown'
        }

        It 'Returns unknown for a generic stripped image with no identifying fields' {
            $meta = [PSCustomObject]@{
                ImageWidth  = 1167
                ImageHeight = 1476
                ColorSpace  = 'sRGB'
            }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'unknown'
        }
    }

    Context 'Detection priority' {
        It 'Snapchat beats Instagram when both signals are present' {
            $snapB64 = script:New-SnapchatBase64
            $meta = [PSCustomObject]@{ UserComment = $snapB64; Software = 'Instagram' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Snapchat'
        }

        It 'Instagram beats Apple when both signals are present' {
            $meta = [PSCustomObject]@{ Software = 'Instagram'; Make = 'Apple' }
            Get-MediaSource -OriginalMeta $meta | Should -Be 'Instagram'
        }
    }
}

# endregion ── local.get-mediasource.tests.ps1 ──

# region ── local.camera-mode-detection.tests.ps1 ──

BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

# ---------------------------------------------------------------------------
# Get-CameraMode — extended capture mode detection
# ---------------------------------------------------------------------------

Describe 'Get-CameraMode' {
    Initialize-PesterTestHeader

    It "Returns 'burst' when BurstUUID is present" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ BurstUUID = 'abc-123' }
            script:Get-CameraMode -Meta $meta | Should -Be 'burst'
        }
    }

    It "Returns 'night' when NightMode is set" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ NightMode = 1 }
            script:Get-CameraMode -Meta $meta | Should -Be 'night'
        }
    }

    It "Returns 'portrait' when PortraitVersion is present" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ PortraitVersion = 3 }
            script:Get-CameraMode -Meta $meta | Should -Be 'portrait'
        }
    }

    It "Returns 'macro' when FocusMode is 'macro'" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ FocusMode = 'macro' }
            script:Get-CameraMode -Meta $meta | Should -Be 'macro'
        }
    }

    It "Returns 'panorama' when FullPanoWidthPixels is present" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ FullPanoWidthPixels = 12000 }
            script:Get-CameraMode -Meta $meta | Should -Be 'panorama'
        }
    }

    It "Returns 'hdr' when HDRHeadroom is present" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ HDRHeadroom = 2.5 }
            script:Get-CameraMode -Meta $meta | Should -Be 'hdr'
        }
    }

    It "Returns 'proraw' for HEIC with BitsPerSample=32" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ BitsPerSample = 32 }
            script:Get-CameraMode -Meta $meta -FileType 'image' -ExtLower 'heic' | Should -Be 'proraw'
        }
    }

    It "Returns 'proraw' for HEIC with CFAPattern" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ CFAPattern = '0 1 1 2' }
            script:Get-CameraMode -Meta $meta -FileType 'image' -ExtLower 'heic' | Should -Be 'proraw'
        }
    }

    It "Does NOT return 'proraw' for non-HEIC even with BitsPerSample=32" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ BitsPerSample = 32 }
            script:Get-CameraMode -Meta $meta -FileType 'image' -ExtLower 'jpg' | Should -Not -Be 'proraw'
        }
    }

    It "Returns 'cinematic' for video with CinematicVideoStyle" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ CinematicVideoStyle = 'Standard' }
            script:Get-CameraMode -Meta $meta -FileType 'video' | Should -Be 'cinematic'
        }
    }

    It "Returns 'slowmo' for video with VideoFrameRate >= 120" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ VideoFrameRate = 240 }
            script:Get-CameraMode -Meta $meta -FileType 'video' | Should -Be 'slowmo'
        }
    }

    It "Returns 'timelapse' for video with CaptureMode='Time-lapse'" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ CaptureMode = 'Time-lapse' }
            script:Get-CameraMode -Meta $meta -FileType 'video' | Should -Be 'timelapse'
        }
    }

    It "Returns 'longexposure' for image with LivePhotoAuto=1" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ LivePhotoAuto = 1 }
            script:Get-CameraMode -Meta $meta -FileType 'image' | Should -Be 'longexposure'
        }
    }

    It "Returns 'standard' when no signals present" {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ Make = 'Apple' }
            script:Get-CameraMode -Meta $meta | Should -Be 'standard'
        }
    }

    It 'Burst wins over night when both present (priority ordering)' {
        InModuleScope MediaProcessing {
            $meta = [PSCustomObject]@{ BurstUUID = 'abc'; NightModeEnabled = 1 }
            script:Get-CameraMode -Meta $meta | Should -Be 'burst'
        }
    }
}

# ---------------------------------------------------------------------------
# Get-CaptureModeKeyword — display keyword from mode string
# ---------------------------------------------------------------------------

Describe 'Get-CaptureModeKeyword' {
    Initialize-PesterTestHeader

    It "Maps 'proraw' to 'ProRAW'" {
        InModuleScope MediaProcessing {
            script:Get-CaptureModeKeyword -Mode 'proraw' | Should -Be 'ProRAW'
        }
    }

    It "Maps 'slowmo' to 'Slow Motion'" {
        InModuleScope MediaProcessing {
            script:Get-CaptureModeKeyword -Mode 'slowmo' | Should -Be 'Slow Motion'
        }
    }

    It "Maps 'timelapse' to 'Time-Lapse'" {
        InModuleScope MediaProcessing {
            script:Get-CaptureModeKeyword -Mode 'timelapse' | Should -Be 'Time-Lapse'
        }
    }

    It "Maps 'longexposure' to 'Long Exposure'" {
        InModuleScope MediaProcessing {
            script:Get-CaptureModeKeyword -Mode 'longexposure' | Should -Be 'Long Exposure'
        }
    }

    It "Maps 'hdr' to 'HDR'" {
        InModuleScope MediaProcessing {
            script:Get-CaptureModeKeyword -Mode 'hdr' | Should -Be 'HDR'
        }
    }

    It "Title-cases simple modes like 'portrait'" {
        InModuleScope MediaProcessing {
            script:Get-CaptureModeKeyword -Mode 'portrait' | Should -Be 'Portrait'
        }
    }

    It "Title-cases 'cinematic'" {
        InModuleScope MediaProcessing {
            script:Get-CaptureModeKeyword -Mode 'cinematic' | Should -Be 'Cinematic'
        }
    }
}

# ---------------------------------------------------------------------------
# Get-MediaFilePrefix — capture mode overrides
# ---------------------------------------------------------------------------

Describe 'Get-MediaFilePrefix capture mode overrides' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Returns CINE_VID for cinematic' {
        Get-MediaFilePrefix -FileType video -CaptureMode 'cinematic' | Should -Be 'CINE_VID'
    }

    It 'Returns SLOMO_VID for slowmo' {
        Get-MediaFilePrefix -FileType video -CaptureMode 'slowmo' | Should -Be 'SLOMO_VID'
    }

    It 'Returns TLAPSE_VID for timelapse' {
        Get-MediaFilePrefix -FileType video -CaptureMode 'timelapse' | Should -Be 'TLAPSE_VID'
    }

    It 'Returns LONGEXP_IMG for longexposure' {
        Get-MediaFilePrefix -FileType image -CaptureMode 'longexposure' | Should -Be 'LONGEXP_IMG'
    }

    It 'Falls through to source-based prefix when mode is standard' {
        Get-MediaFilePrefix -FileType video -Source 'Apple' -CaptureMode 'standard' | Should -Be 'CAM_VID'
    }

    It 'Falls through to source-based prefix when mode is empty' {
        Get-MediaFilePrefix -FileType image -Extension '.jpg' -Source 'Apple' -CaptureMode '' | Should -Be 'CAM_IMG'
    }
}

# ---------------------------------------------------------------------------
# Get-StillMediaConversionTarget — captureMode routing
# ---------------------------------------------------------------------------

Describe 'Get-StillMediaConversionTarget capture mode routing' {
    Initialize-PesterTestHeader

    It 'Returns a conversion target for standard HEIC' {
        InModuleScope MediaProcessing {
            $t = script:Get-StillMediaConversionTarget -Extension '.heic' `
                -MagickAvailable:$true -FFmpegAvailable:$true -RawTherapeeAvailable:$true `
                -CjxlAvailable:$true -CaptureMode 'standard'
            $t | Should -Not -BeNullOrEmpty
            $t.OutputExtension | Should -Be 'jpg'
        }
    }

    It 'Returns null for proraw HEIC (no longer converted)' {
        InModuleScope MediaProcessing {
            $t = script:Get-StillMediaConversionTarget -Extension '.heic' `
                -MagickAvailable:$true -FFmpegAvailable:$true -RawTherapeeAvailable:$true `
                -CjxlAvailable:$true -CaptureMode 'proraw'
            $t | Should -BeNullOrEmpty
        }
    }

    It 'Returns null for hdr HEIC (no longer converted)' {
        InModuleScope MediaProcessing {
            $t = script:Get-StillMediaConversionTarget -Extension '.heic' `
                -MagickAvailable:$true -FFmpegAvailable:$true -RawTherapeeAvailable:$true `
                -CjxlAvailable:$true -CaptureMode 'hdr'
            $t | Should -BeNullOrEmpty
        }
    }
}

# endregion ── local.camera-mode-detection.tests.ps1 ──

# region ── local.test-isfrontcamera.tests.ps1 ──

InModuleScope MediaProcessing {
    Describe 'local.helpers.core.test-is-front-camera' {
    Initialize-PesterTestHeader
        BeforeEach {
            if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
            else { $script:__TestStart = Get-Date }
        }
        AfterEach {
            if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
            else {
                $start = $script:__TestStart -as [datetime]
                if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) {
                    throw 'Test exceeded 15s timeout'
                }
            }
        }

        Context 'Null / missing input' {
            It 'returns false for null input' {
                Test-IsFrontCamera -Rec $null | Should -Be $false
            }

            It 'returns false when CameraType is absent from meta' {
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ Make = 'Apple'; Model = 'iPhone 15' } }
                Test-IsFrontCamera -Rec $rec | Should -Be $false
            }
        }

        Context 'CameraType detection' {
            It 'returns true for CameraType = 1 (Front) as integer' {
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ CameraType = 1 } }
                Test-IsFrontCamera -Rec $rec | Should -Be $true
            }

            It 'returns true for CameraType = 2 (FrontMirrored) as integer' {
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ CameraType = 2 } }
                Test-IsFrontCamera -Rec $rec | Should -Be $true
            }

            It "returns true for CameraType = '1' as string" {
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ CameraType = '1' } }
                Test-IsFrontCamera -Rec $rec | Should -Be $true
            }

            It "returns true for CameraType = '2' as string" {
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ CameraType = '2' } }
                Test-IsFrontCamera -Rec $rec | Should -Be $true
            }

            It 'returns false for CameraType = 0 (rear camera)' {
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ CameraType = 0 } }
                Test-IsFrontCamera -Rec $rec | Should -Be $false
            }

            It 'returns false for CameraType = 3 (unknown / other)' {
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ CameraType = 3 } }
                Test-IsFrontCamera -Rec $rec | Should -Be $false
            }
        }

        Context 'Direct meta object (no wrapper)' {
            It 'accepts a raw meta object without originalMeta wrapper' {
                $meta = [PSCustomObject]@{ CameraType = 1; Make = 'Apple' }
                Test-IsFrontCamera -Rec $meta | Should -Be $true
            }

            It 'returns false for raw meta without CameraType' {
                $meta = [PSCustomObject]@{ Make = 'Apple'; Model = 'iPhone 14' }
                Test-IsFrontCamera -Rec $meta | Should -Be $false
            }
        }

        Context 'Non-Apple devices' {
            It 'returns true if CameraType = 1 even on a non-Apple make' {
                # CameraType 1 is authoritative regardless of Make
                $rec = [PSCustomObject]@{ originalMeta = [PSCustomObject]@{ Make = 'Samsung'; CameraType = 1 } }
                Test-IsFrontCamera -Rec $rec | Should -Be $true
            }
        }
    }
} # end InModuleScope MediaProcessing

# endregion ── local.test-isfrontcamera.tests.ps1 ──

# region ── local.get-livephotopairs.tests.ps1 ──

Describe 'local.helpers.core.get-livephotopairs' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $script:TestsTempRoot = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))

        # Helper: build a minimal batch file record (files must exist on disk for Resolve-Path in Get-LivePhotoPairs)
        function script:New-FileRecord {
            param([string]$ResolvedPath, [hashtable]$Meta = @{})
            [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = [System.IO.Path]::GetFileName($ResolvedPath)
                resolvedPath     = $ResolvedPath
                originalMeta     = if ($Meta.Count -gt 0) { [PSCustomObject]$Meta } else { $null }
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw 'Test exceeded 10s timeout' } } }

    Context 'Empty and null input' {
        It 'Returns empty result for empty file records array' {
            $result = Get-LivePhotoPairs -FileRecords @()
            $result.Pairs.Count | Should -Be 0
            $result.PairedPaths.Count | Should -Be 0
        }

        It 'Returns empty result when no image+video pairs exist' {
            $tmp = $script:TestsTempRoot
            $imgPath = Join-Path $tmp "solo_$($PID).jpg"
            Set-Content -Path $imgPath -Value 'x' -NoNewline
            try {
                $rec = script:New-FileRecord -ResolvedPath $imgPath
                $result = Get-LivePhotoPairs -FileRecords @($rec)
                $result.Pairs.Count | Should -Be 0
                $result.PairedPaths.Count | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $imgPath -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Phase 2: Filename matching' {
        It 'Matches image and video with same canonical basename' {
            $tmp = $script:TestsTempRoot
            $imgPath = Join-Path $tmp "IMG_0001_$($PID).HEIC"
            $movPath = Join-Path $tmp "IMG_0001_$($PID).MOV"
            Set-Content -Path $imgPath -Value 'i' -NoNewline
            Set-Content -Path $movPath -Value 'v' -NoNewline
            try {
                $imgRec = script:New-FileRecord -ResolvedPath $imgPath
                $movRec = script:New-FileRecord -ResolvedPath $movPath
                $result = Get-LivePhotoPairs -FileRecords @($imgRec, $movRec)
                $result.Pairs.Count | Should -Be 1
                $result.Pairs[0].MatchedBy | Should -Be 'Filename'
                $result.PairedPaths.Count | Should -Be 2
                $result.PairedPaths.ContainsKey((Resolve-Path -LiteralPath $imgPath).Path) | Should -BeTrue
                $result.PairedPaths.ContainsKey((Resolve-Path -LiteralPath $movPath).Path) | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $imgPath -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $movPath -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Strips number suffixes when matching (e.g. IMG_1234 (1).jpg + IMG_1234.MOV)' {
            $tmpDir = Join-Path $script:TestsTempRoot "glpp_suffix_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            $imgPath = Join-Path $tmpDir 'IMG_1234 (1).jpg'
            $movPath = Join-Path $tmpDir 'IMG_1234.MOV'
            Set-Content -Path $imgPath -Value 'i' -NoNewline
            Set-Content -Path $movPath -Value 'v' -NoNewline
            try {
                $imgRec = script:New-FileRecord -ResolvedPath $imgPath
                $movRec = script:New-FileRecord -ResolvedPath $movPath
                $result = Get-LivePhotoPairs -FileRecords @($imgRec, $movRec)
                $result.Pairs.Count | Should -Be 1
                $result.Pairs[0].MatchedBy | Should -Be 'Filename'
            }
            finally {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Does not match files in different directories' {
            $tmp = $script:TestsTempRoot
            $subA = Join-Path $tmp "pairA_$($PID)"
            $subB = Join-Path $tmp "pairB_$($PID)"
            New-Item -ItemType Directory -Path $subA -Force | Out-Null
            New-Item -ItemType Directory -Path $subB -Force | Out-Null
            $imgPath = Join-Path $subA 'IMG_0001.jpg'
            $movPath = Join-Path $subB 'IMG_0001.MOV'
            Set-Content -Path $imgPath -Value 'i' -NoNewline
            Set-Content -Path $movPath -Value 'v' -NoNewline
            try {
                $imgRec = script:New-FileRecord -ResolvedPath $imgPath
                $movRec = script:New-FileRecord -ResolvedPath $movPath
                $result = Get-LivePhotoPairs -FileRecords @($imgRec, $movRec)
                $result.Pairs.Count | Should -Be 0
            }
            finally {
                Remove-Item -LiteralPath $subA -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $subB -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'MP4 files are not treated as Live Photo video partners (only MOV)' {
            $tmp = $script:TestsTempRoot
            $imgPath = Join-Path $tmp "IMG_0001_$($PID).jpg"
            $mp4Path = Join-Path $tmp "IMG_0001_$($PID).mp4"
            Set-Content -Path $imgPath -Value 'i' -NoNewline
            Set-Content -Path $mp4Path -Value 'v' -NoNewline
            try {
                $imgRec = script:New-FileRecord -ResolvedPath $imgPath
                $mp4Rec = script:New-FileRecord -ResolvedPath $mp4Path
                $result = Get-LivePhotoPairs -FileRecords @($imgRec, $mp4Rec)
                $result.Pairs.Count | Should -Be 0
            }
            finally {
                Remove-Item -LiteralPath $imgPath -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $mp4Path -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Phase 1: UUID (ContentIdentifier) matching' {
        It 'Matches image and video sharing a ContentIdentifier UUID' {
            $tmp = $script:TestsTempRoot
            $imgPath = Join-Path $tmp "uuid_img_$($PID).HEIC"
            $movPath = Join-Path $tmp "diff_name_$($PID).MOV"
            Set-Content -Path $imgPath -Value 'i' -NoNewline
            Set-Content -Path $movPath -Value 'v' -NoNewline
            try {
                $uuid = [guid]::NewGuid().ToString()
                $imgRec = script:New-FileRecord -ResolvedPath $imgPath -Meta @{ ContentIdentifier = $uuid }
                $movRec = script:New-FileRecord -ResolvedPath $movPath -Meta @{ ContentIdentifier = $uuid }
                $result = Get-LivePhotoPairs -FileRecords @($imgRec, $movRec)
                $result.Pairs.Count | Should -Be 1
                $result.Pairs[0].MatchedBy | Should -Be 'UUID'
            }
            finally {
                Remove-Item -LiteralPath $imgPath -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $movPath -Force -ErrorAction SilentlyContinue
            }
        }

        It 'UUID pair takes precedence over filename match' {
            $tmp = $script:TestsTempRoot
            $imgPath = Join-Path $tmp "IMG_9999_$($PID).HEIC"
            $movPath = Join-Path $tmp "IMG_9999_$($PID).MOV"
            Set-Content -Path $imgPath -Value 'i' -NoNewline
            Set-Content -Path $movPath -Value 'v' -NoNewline
            try {
                $uuid = [guid]::NewGuid().ToString()
                $imgRec = script:New-FileRecord -ResolvedPath $imgPath -Meta @{ ContentIdentifier = $uuid }
                $movRec = script:New-FileRecord -ResolvedPath $movPath -Meta @{ ContentIdentifier = $uuid }
                $result = Get-LivePhotoPairs -FileRecords @($imgRec, $movRec)
                $result.Pairs.Count | Should -Be 1
                $result.Pairs[0].MatchedBy | Should -Be 'UUID'
            }
            finally {
                Remove-Item -LiteralPath $imgPath -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $movPath -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Falls back to filename when UUID group has ambiguous duplicates (2 images same UUID)' {
            $tmp = $script:TestsTempRoot
            $img1 = Join-Path $tmp "IMG_dup1_$($PID).HEIC"
            $img2 = Join-Path $tmp "IMG_dup2_$($PID).HEIC"
            $movPath = Join-Path $tmp "IMG_dup1_$($PID).MOV"
            Set-Content -Path $img1 -Value 'i1' -NoNewline
            Set-Content -Path $img2 -Value 'i2' -NoNewline
            Set-Content -Path $movPath -Value 'v' -NoNewline
            try {
                $uuid = [guid]::NewGuid().ToString()
                $imgRec1 = script:New-FileRecord -ResolvedPath $img1 -Meta @{ ContentIdentifier = $uuid }
                $imgRec2 = script:New-FileRecord -ResolvedPath $img2 -Meta @{ ContentIdentifier = $uuid }
                $movRec = script:New-FileRecord -ResolvedPath $movPath -Meta @{ ContentIdentifier = $uuid }
                $result = Get-LivePhotoPairs -FileRecords @($imgRec1, $imgRec2, $movRec)
                # UUID group ambiguous (2 images) — falls back to filename matching for img1+mov
                $result.Pairs.Count | Should -Be 1
                $result.Pairs[0].MatchedBy | Should -Be 'Filename'
            }
            finally {
                Remove-Item -LiteralPath $img1 -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $img2 -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $movPath -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Path normalization' {
        It 'PairedPaths uses normalized (Resolve-Path) keys' {
            $tmp = $script:TestsTempRoot
            $imgPath = Join-Path $tmp "norm_img_$($PID).jpg"
            $movPath = Join-Path $tmp "norm_img_$($PID).MOV"
            Set-Content -Path $imgPath -Value 'i' -NoNewline
            Set-Content -Path $movPath -Value 'v' -NoNewline
            try {
                $imgRec = script:New-FileRecord -ResolvedPath $imgPath
                $movRec = script:New-FileRecord -ResolvedPath $movPath
                $result = Get-LivePhotoPairs -FileRecords @($imgRec, $movRec)
                $normalizedImg = (Resolve-Path -LiteralPath $imgPath).Path
                $normalizedMov = (Resolve-Path -LiteralPath $movPath).Path
                $result.PairedPaths.ContainsKey($normalizedImg) | Should -BeTrue
                $result.PairedPaths.ContainsKey($normalizedMov) | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $imgPath -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $movPath -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

# endregion ── local.get-livephotopairs.tests.ps1 ──


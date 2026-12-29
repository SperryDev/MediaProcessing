. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

Describe 'system.prereq.exe' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'exiftool is in PATH and reports a valid version string' {
        InModuleScope MediaProcessing { Test-ExifToolAvailable } | Should -BeTrue -Because 'exiftool is a required dependency for all EXIF read/write operations'
        $version = & exiftool -ver 2>&1
        $version | Should -Match '^\d+\.\d+' -Because 'exiftool -ver should return a numeric version string'
    }

    It 'ffmpeg is in PATH and reports a valid version string' {
        InModuleScope MediaProcessing { Test-FFmpegAvailable } | Should -BeTrue -Because 'ffmpeg is a required dependency for video conversion'
        $versionOutput = & ffmpeg -version 2>&1
        ($versionOutput -join "`n") | Should -Match 'ffmpeg version' -Because 'ffmpeg -version should report its version banner'
    }

    It 'ImageMagick (magick) is in PATH and reports a valid version string' {
        $available = InModuleScope MediaProcessing { Test-ImageMagickAvailable }
        $available | Should -BeTrue -Because 'ImageMagick (magick) must be installed on this machine'
        $versionOutput = & magick --version 2>&1
        ($versionOutput -join "`n") | Should -Match 'ImageMagick' -Because 'magick --version should report the ImageMagick version banner'
    }

    It 'vipsthumbnail (libvips) is in PATH and reports a valid version string' {
        $available = InModuleScope MediaProcessing { Test-LibVipsAvailable }
        $available | Should -BeTrue -Because 'libvips (vipsthumbnail) must be installed on this machine'
        $versionOutput = & vipsthumbnail --version 2>&1
        $firstLine = (($versionOutput -join "`n") -split '\r?\n')[0]
        $firstLine | Should -Match '^(vipsthumbnail|vips)' -Because 'vipsthumbnail --version should report its name and version'
    }

    It 'at least one image thumbnail backend is available' {
        $available = InModuleScope MediaProcessing { Test-ThumbnailBackendAvailable }
        $available | Should -BeTrue -Because 'Add-EmbeddedThumbnail requires at least one thumbnail engine: ImageMagick or libvips'
    }

    It 'rawTherapee-cli is available and reports a valid version string' {
        $available = InModuleScope MediaProcessing { Test-RawTherapeeAvailable }
        $available | Should -BeTrue -Because 'RawTherapee-cli must be installed on this machine'
        $cmd = Get-Command rawTherapee-cli -ErrorAction SilentlyContinue -CommandType Application
        if (-not $cmd) {
            $rtDirs = @(
                (Join-Path $env:ProgramFiles 'RawTherapee'),
                (Join-Path ${env:ProgramFiles(x86)} 'RawTherapee')
            )
            foreach ($dir in $rtDirs) {
                $found = Get-ChildItem -LiteralPath $dir -Filter 'rawtherapee-cli.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($found) { $cmd = $found; break }
            }
        }
        $cmd | Should -Not -BeNullOrEmpty -Because 'Test-RawTherapeeAvailable returned true but rawtherapee-cli.exe was not locatable'
    }


    It 'cjxl (JPEG XL encoder) is in PATH and executable' {
        $available = InModuleScope MediaProcessing { Test-CjxlAvailable }
        $available | Should -BeTrue -Because 'cjxl must be installed on this machine'
        $cmd = Get-Command 'cjxl' -ErrorAction SilentlyContinue
        $cmd.CommandType | Should -BeIn @('Application', 'ExternalScript') -Because 'cjxl must be an executable application'
    }

    It 'Windows Defender is available and MpCmdRun.exe resolves to an existing file' {
        $available = InModuleScope MediaProcessing { Test-DefenderAvailable }
        $available | Should -BeTrue -Because 'Windows Defender must be installed and accessible for the AV scan step'
        $mpCmdPath = InModuleScope MediaProcessing { Get-MpCmdRunPath }
        $mpCmdPath | Should -Not -BeNullOrEmpty -Because 'Get-MpCmdRunPath must resolve a path when Defender is available'
        Test-Path -LiteralPath $mpCmdPath | Should -BeTrue -Because "MpCmdRun.exe must exist on disk at the resolved path '$mpCmdPath'"
    }

    It 'Windows Defender MpCmdRun.exe resolves to the versioned ProgramData platform path on Windows 11' {
        $mpCmdPath = InModuleScope MediaProcessing { Get-MpCmdRunPath }
        $mpCmdPath | Should -Not -BeNullOrEmpty
        $mpCmdPath | Should -Match 'ProgramData\\Microsoft\\Windows Defender\\Platform' `
            -Because 'Windows 11 Defender uses a versioned platform path under ProgramData, not the legacy ProgramFiles path'
    }
}

Describe 'system.prereq.models' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'NSFW detection model files are present and available' {
        $available = InModuleScope MediaProcessing { Test-ContentModerationAvailable }
        $available | Should -Be $true -Because 'NSFW detection model files must be present for AI features to work'
    }

    It 'Art classification model files are present and available' {
        $modelPath = InModuleScope MediaProcessing { Get-ArtModelPath }
        $modelPath | Should -Not -BeNullOrEmpty -Because 'Art classification model path must be configured'
        Test-Path -LiteralPath $modelPath | Should -BeTrue -Because 'Art classification model files must be present on this machine'
        $available = InModuleScope MediaProcessing { Test-ArtModelAvailable }
        $available | Should -Be $true -Because 'Art classification model files must be available for AI features to work'
    }

    It 'Scene classification model files are present and available' {
        $modelPath = InModuleScope MediaProcessing { Get-SceneModelPath }
        $modelPath | Should -Not -BeNullOrEmpty -Because 'Scene classification model path must be configured'
        Test-Path -LiteralPath $modelPath | Should -BeTrue -Because 'Scene classification model files must be present on this machine'
        $available = InModuleScope MediaProcessing { Test-SceneModelAvailable }
        $available | Should -Be $true -Because 'Scene classification model files must be available for AI features to work'
    }

    It 'Face detection model files are present and available' {
        $available = InModuleScope MediaProcessing { Test-FaceDetectionAvailable }
        $available | Should -Be $true -Because 'Face detection model files must be present for AI features to work'
    }

    It 'LLM model (phi-3.5-mini-instruct-Q4_K_M.gguf) is present' {
        $modelPath = Join-Path $PSScriptRoot '..\..\src\\requirements\\models\phi-3.5-mini-instruct-Q4_K_M.gguf'
        Test-Path -LiteralPath $modelPath | Should -BeTrue -Because 'LLM model phi-3.5-mini-instruct-Q4_K_M.gguf must be present on this machine'
    }
}

Describe 'system.prereq.runtimelibs' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'GeoTimeZone DLL is present in src/requirements/lib and loadable' {
        $dllPath = Join-Path $PSScriptRoot '..\..\src\requirements\lib\GeoTimeZone.dll'
        Test-Path -LiteralPath $dllPath | Should -BeTrue -Because 'GeoTimeZone.dll must be present in src/requirements/lib for GPS-to-timezone conversion'
        { [System.Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $dllPath).Path) } | Should -Not -Throw -Because 'GeoTimeZone.dll must be loadable from src/requirements/lib'
    }

    It 'MetadataExtractor DLL is present in src/requirements/lib and loadable' {
        $dllPath = Join-Path $PSScriptRoot '..\..\src\requirements\lib\MetadataExtractor.dll'
        Test-Path -LiteralPath $dllPath | Should -BeTrue -Because 'MetadataExtractor.dll must be present in src/requirements/lib for fast EXIF metadata reading'
        { [System.Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $dllPath).Path) } | Should -Not -Throw -Because 'MetadataExtractor.dll must be loadable from src/requirements/lib'
    }

    It 'Microsoft.Data.Sqlite assembly is available' {
        $available = InModuleScope MediaProcessing { Test-SqliteAvailable }
        $available | Should -BeTrue -Because 'Microsoft.Data.Sqlite must be installed on this machine for geocoding cache support'
    }

    It 'OnnxRuntime assembly loads and inference is available' {
        $available = InModuleScope MediaProcessing { Test-OnnxRuntimeAvailable }
        $available | Should -BeTrue -Because 'OnnxRuntime is required for AI model inference (NSFW detection, art classification, etc.)'
    }

    It 'LLamaSharp assembly loads successfully' {
        $available = InModuleScope MediaProcessing { Test-LocalLlmAvailable }
        $available | Should -BeTrue -Because 'LLamaSharp must be available on this machine for local LLM support'
    }

    It 'Python 3.10+ is available' {
        $available = InModuleScope MediaProcessing { Test-PythonAvailable }
        $available | Should -BeTrue -Because 'Python 3.10+ must be installed on this machine'
    }
}


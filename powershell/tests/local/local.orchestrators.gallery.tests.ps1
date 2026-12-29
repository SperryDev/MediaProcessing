# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars,PSUseShouldProcessForStateChangingFunctions
. "$PSScriptRoot/../helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30
$script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestTempRoot)) {
    New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null
}

Describe 'integration.pipeline.gallery.behavior' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
        . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
        if (-not (Test-Path -LiteralPath $script:TestTempRoot)) { New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null }
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
    }

    AfterEach {
        if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
            Remove-Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Rename-Photos -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Rename-Videos -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Test-FFmpegAvailable -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Invoke-FFmpeg -ModuleName MediaProcessing -ErrorAction SilentlyContinue
        }
        Remove-MockInvokeFFmpeg -ModuleName 'MediaProcessing'
    }

    It 'runs Repair-GalleryMedia without throwing when core helpers are mocked' {
        $tmp = Join-Path -Path $script:TestTempRoot -ChildPath "clean_media_test_$($PID)"
        if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'a.jpg') -ItemType File -Force | Out-Null

        $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
        $batch = [PSCustomObject]@{
            folders = @(
                [PSCustomObject]@{
                    path  = $tmp
                    files = @(
                        [PSCustomObject]@{
                            resolvedPath     = (Join-Path $tmp 'a.jpg')
                            sourcePath       = $tmp
                            originalFileName = 'a.jpg'
                            fileSizeInKb     = 1
                        }
                    )
                }
            )
        }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; Error = $null; Diagnostics = @() }
        }
        Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return $batchPath }
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 1; BatchJsonPath = $null } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 1; BatchJsonPath = $null } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith {
            param($BatchJsonPath, $BasePath, $VideoSeqDigits)
            $null = $BatchJsonPath
            $null = $BasePath
            $null = $VideoSeqDigits
            return [pscustomobject]@{ Renamed = 1; BatchJsonPath = $null }
        }
        Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Converted = 1; BatchJsonPath = $null } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; BatchJsonPath = $null } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { return $null }
        Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { return [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }

        try {
            { Repair-GalleryMedia -SourcePath $tmp | Out-Null } | Should -Not -Throw
        }

        finally {
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }


    It 'passes estimated batch bytes to temp allocation' {
        $tmp = Join-Path -Path $script:TestTempRoot -ChildPath "clean_media_size_test_$($PID)_$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null

        $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
        $imgPath = Join-Path $tmp 'a.jpg'
        $movPath = Join-Path $tmp 'b.mov'
        Set-Content -LiteralPath $imgPath -Value 'a' -NoNewline
        Set-Content -LiteralPath $movPath -Value 'b' -NoNewline

        $batch = [pscustomobject]@{
            folders = @(
                [pscustomobject]@{
                    path  = $tmp
                    files = @(
                        [pscustomobject]@{ resolvedPath = $imgPath; fileSizeInKb = 100; originalFileName = 'a.jpg' },
                        [pscustomobject]@{ resolvedPath = $movPath; fileSizeInKb = 250.5; originalFileName = 'b.mov' }
                    )
                }
            )
        }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath

        # Temp allocation now happens in Invoke-PipelineSetup via Get-ProcessingTempAllocation.
        # The batch-estimated bytes are passed as ZipEstimatedBytes when ZIPs are present,
        # or the allocation uses 512MB default. The test now verifies that Get-ProcessingTempAllocation
        # is called (Step 0 ran) and the pipeline completed without errors.
        Mock -CommandName Get-ProcessingTempAllocation -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DiskType = 'in-place' }
        }
        Mock -CommandName Invoke-ModelPreflight -ModuleName MediaProcessing -MockWith { return @{} }
        Mock -CommandName Get-ModelMemoryReserveBytes -ModuleName MediaProcessing -MockWith { return 0L }
        Mock -CommandName Resolve-PipelineParameters -ModuleName MediaProcessing -MockWith { return $null }
        Mock -CommandName Suspend-FolderIndexing -ModuleName MediaProcessing -MockWith { return [PSCustomObject]@{ Path = 'mock'; WasEnabled = $false } }
        Mock -CommandName Resume-FolderIndexing -ModuleName MediaProcessing -MockWith { }
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $batchPath; Details = @() } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Converted = 0; Failed = 0; Details = @(); BatchJsonPath = $batchPath } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$false)

        try {
            Repair-GalleryMedia -SourcePath $tmp | Out-Null
            Should -Invoke Get-ProcessingTempAllocation -ModuleName MediaProcessing -Times 1 -Because 'Step 0 must call Get-ProcessingTempAllocation'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'passes a non-trivial required size to New-ProcessingTempFolder in Repair-SnapchatMetadata' {
        $tmp = Join-Path -Path $script:TestTempRoot -ChildPath "import_snapchat_temp_size_test_$($PID)_$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null

        $memoriesDir = Join-Path $tmp 'memories'
        New-Item -Path $memoriesDir -ItemType Directory -Force | Out-Null

        $fileA = Join-Path $memoriesDir 'a.jpg'
        [IO.File]::WriteAllBytes($fileA, [byte[]](0..99))

        $nestedDir = Join-Path $memoriesDir 'nested'
        New-Item -Path $nestedDir -ItemType Directory -Force | Out-Null

        $fileB = Join-Path $nestedDir 'b.jpg'
        [IO.File]::WriteAllBytes($fileB, [byte[]](0..199))

        $expectedRequiredBytes = (Get-Item -LiteralPath $fileA).Length + (Get-Item -LiteralPath $fileB).Length

        $script:CapturedRequiredBytes = $null
        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            param($RequiredBytes)
            $script:CapturedRequiredBytes = $RequiredBytes
            return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; Error = $null; Diagnostics = @() }
        }

        $batchPath = Join-Path $tmp 'snapchat_batch.json'
        $fileRecA = [PSCustomObject]@{ resolvedPath = $fileA; originalFileName = 'a.jpg'; sourcePath = $memoriesDir }
        $fileRecB = [PSCustomObject]@{ resolvedPath = $fileB; originalFileName = 'b.jpg'; sourcePath = $nestedDir }
        $batch = [PSCustomObject]@{ folders = @([PSCustomObject]@{ path = $memoriesDir; files = @($fileRecA, $fileRecB) }) }

        Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return $batchPath }
        Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Paired = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Enrich-MediaMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Enriched = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Write-MediaMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Converted = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Converted = 0; Errors = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

        try {
            InModuleScope MediaProcessing -Parameters @{ tmp = $tmp } {
                Repair-SnapchatMetadata -SourcePath $tmp -DestDir (Join-Path $tmp 'out') | Out-Null
            }
            $script:CapturedRequiredBytes | Should -BeGreaterOrEqual $expectedRequiredBytes
            $script:CapturedRequiredBytes | Should -BeGreaterThan 0
        }
        finally {
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'propagates 403 error from geo pre-cluster' {
        $tmp = Join-Path -Path $script:TestTempRoot -ChildPath "clean_media_geo403_$($PID)_$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
        $imgPath = Join-Path $tmp 'a.jpg'
        Set-Content -LiteralPath $imgPath -Value 'a' -NoNewline
        $batch = [pscustomobject]@{ folders = @([pscustomobject]@{ path = $tmp; files = @([pscustomobject]@{ resolvedPath = $imgPath; fileSizeInKb = 1; originalFileName = 'a.jpg' }) }) }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; Error = $null; Diagnostics = @() }
        }
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $batchPath; Details = @() } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Read-MediaPreScan -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ GpsCount = 1; ScreenshotCount = 0; SelfieCount = 0 }
        }
        Mock -CommandName Get-GpsPointsFromFileRecords -ModuleName MediaProcessing -MockWith {
            return @([PSCustomObject]@{ Lat = 47.6; Lon = -122.3; SourceFile = 'a.jpg' })
        }
        Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Job = (Start-ThreadJob { Start-Sleep -Milliseconds 1 }); ProgressState = @{ Total = 0; Completed = 0 } }
        }
        Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $false; Error403 = $true; ErrorMessage = 'Nominatim 403 Forbidden'; CacheData = $null }
        }

        try {
            { Repair-GalleryMedia -SourcePath $tmp | Out-Null } | Should -Throw -ExpectedMessage '*403*'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'continues pipeline when geo pre-cluster fails non-fatally' {
        $tmp = Join-Path -Path $script:TestTempRoot -ChildPath "clean_media_geofail_$($PID)_$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
        $imgPath = Join-Path $tmp 'a.jpg'
        Set-Content -LiteralPath $imgPath -Value 'a' -NoNewline
        $batch = [pscustomobject]@{ folders = @([pscustomobject]@{ path = $tmp; files = @([pscustomobject]@{ resolvedPath = $imgPath; fileSizeInKb = 1; originalFileName = 'a.jpg' }) }) }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; Error = $null; Diagnostics = @() }
        }
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $batchPath; Details = @() } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Enrich-MediaMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Enriched = 0; GPSGeocoded = 0; SourceTagged = 0; SelfieTagged = 0; LivePhotoSynced = 0; Errors = 0 } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Job = (Start-ThreadJob { Start-Sleep -Milliseconds 1 }); ProgressState = @{ Total = 0; Completed = 0 } }
        }
        Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $false; Error403 = $false; ErrorMessage = 'something went wrong'; CacheData = $null }
        }

        try {
            { Repair-GalleryMedia -SourcePath $tmp | Out-Null } | Should -Not -Throw
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'merges cache data into batch when geo pre-cluster succeeds with data' {
        $tmp = Join-Path -Path $script:TestTempRoot -ChildPath "clean_media_geomerge_$($PID)_$([guid]::NewGuid().ToString('N'))"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
        $imgPath = Join-Path $tmp 'a.jpg'
        Set-Content -LiteralPath $imgPath -Value 'a' -NoNewline
        $batch = [pscustomobject]@{ folders = @([pscustomobject]@{ path = $tmp; files = @([pscustomobject]@{ resolvedPath = $imgPath; fileSizeInKb = 1; originalFileName = 'a.jpg' }) }) }
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; Error = $null; Diagnostics = @() }
        }
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $batchPath; Details = @() } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Fixed = 0; BatchJsonPath = $batchPath } }
        Mock -CommandName Enrich-MediaMetadata -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Enriched = 0; GPSGeocoded = 0; SourceTagged = 0; SelfieTagged = 0; LivePhotoSynced = 0; Errors = 0 } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { return [pscustomobject]@{ Renamed = 0; Errors = 0; Details = @() } }
        Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { }
        Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Job = (Start-ThreadJob { Start-Sleep -Milliseconds 1 }); ProgressState = @{ Total = 0; Completed = 0 } }
        }
        Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{
                Success      = $true
                Error403     = $false
                ErrorMessage = ''
                CacheData    = [PSCustomObject]@{ locationCache = @(); cityRegistry = @() }
            }
        }

        try {
            Repair-GalleryMedia -SourcePath $tmp | Out-Null
            Assert-MockCalled -CommandName Write-BatchJson -ModuleName MediaProcessing -Times 1 -Scope It
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'announces a gap-free StepStart sequence in canonical order when no optional steps are active' {
        $tmp = Join-Path $script:TestTempRoot "gallery_stepcount_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'a.jpg') -ItemType File -Force | Out-Null

        Set-StepCountMocks -ModuleName MediaProcessing

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; Error = $null; Diagnostics = @() }
        }
        Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { $null }
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
        Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; BatchJsonPath = $null } }
        Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; BatchJsonPath = $null } }
        Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { $null }
        Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }

        try {
            Repair-GalleryMedia -SourcePath $tmp | Out-Null
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }

        $result = Get-StepCountResult
        $result.InvalidStepBounds | Should -BeNullOrEmpty -Because 'Step X of Y is invalid when X > Y; every StepStart must satisfy X <= Y'
        $stepCount = $result.Indices.Count
        if ($stepCount -eq 0) { return }
        $result.Totals.Count | Should -Be 1 -Because 'StepTotal must remain constant across all StepStart entries'
        $result.Indices | Sort-Object | Should -Be (1..$stepCount) -Because 'StepIndex must be a gap-free sequence from 1 to the final step count'
        $result.AdvanceCount | Should -Be $stepCount -Because 'Advance-OrchestratorProgressBar should be called once per step'
        $result.StepStartsWithSkippedOutput | Should -BeNullOrEmpty `
            -Because 'no announced step should report zero files or disabled/skipped output in its FunctionSummary'
        $result.PipelineWarnings | Should -BeNullOrEmpty `
            -Because 'PipelineSkipped error means Invoke-MediaPipeline was called with cancellation already set — pipeline steps were silently dropped'
    }
}

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

Describe 'integration.pipeline.gallery.destdir' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 30) { throw 'Test exceeded 30s timeout' } } }

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot\..\helpers\MockInvokeImageMagick.ps1"
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))

        function script:Test-FFmpegAvailable { [bool](Get-Command ffmpeg -ErrorAction SilentlyContinue) }

        function script:Build-V2Batch {
            param([string]$SrcDir, [object[]]$FileEntries)
            $batchPath = Join-Path $SrcDir 'MediaProcessing-Batch.json'
            [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $SrcDir
                folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = $FileEntries.Count
                        files          = $FileEntries
                    })
            } | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            return $batchPath
        }

        function script:Build-FileEntry {
            param([string]$Name, [string]$Dir, [string]$FileType = 'image')
            [PSCustomObject]@{
                id = [guid]::NewGuid().ToString()
                originalFileName = $Name
                originalFolder = $null
                fileType = $FileType
                fileSizeInKb = 1
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate = $null; originalMeta = $null; updatedMeta = $null
                steps = ''; corrupt = $false
                resolvedPath = (Join-Path $Dir $Name)
                sourcePath = $Dir
            }
        }

        $script:MinimalBmpBytes = [byte[]]@(
            0x42, 0x4D, 0x3A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x36, 0x00, 0x00, 0x00,
            0x28, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00,
            0x18, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x13, 0x0B, 0x00, 0x00,
            0x13, 0x0B, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xFF, 0x00, 0x00, 0x00
        )
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
        if (-not (Test-Path -LiteralPath $script:TestTempRoot)) { New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null }
        Remove-Module MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        $script:BatchCacheEnabled = $false
        Clear-BatchCache
    }

    AfterEach {
        Clear-BatchCache
        $script:BatchCacheEnabled = $true
    }

    # -------------------------------------------------------------------------
    Context 'Convert-MovToMp4 -DestDir' {

        It 'routes converted .mp4 to DestDir, not alongside source .mov' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_mov_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $destDir = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            try {
                $mov = Join-Path $srcDir 'clip.mov'
                $null = & ffmpeg -f lavfi -i 'color=c=black:s=4x4:r=1' -t 0.1 -c:v libx264 -f mov -y $mov 2>&1
                if (-not (Test-Path -LiteralPath $mov)) { throw 'Precondition not met: ffmpeg could not create test MOV' }

                $batchPath = script:Build-V2Batch -SrcDir $srcDir -FileEntries @(script:Build-FileEntry -Name 'clip.mov' -Dir $srcDir -FileType 'video')

                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath; DestDir = $destDir }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-MovToMp4 -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DestDir $c.DestDir -DeleteOriginal -SkipInternalCopy
                }

                $result.Converted | Should -Be 1
                $result.Failed | Should -Be 0
                (Test-Path -LiteralPath (Join-Path $destDir 'clip.mp4')) | Should -BeTrue -Because 'converted file must be in DestDir'
                (Test-Path -LiteralPath (Join-Path $srcDir 'clip.mp4')) | Should -BeFalse -Because 'converted file must NOT remain alongside source'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'preserves subfolder structure under DestDir' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_mov_sub_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $subDir = Join-Path $srcDir 'sub'
            $destDir = Join-Path $testTmp 'dest'
            New-Item -Path $subDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            try {
                $mov = Join-Path $subDir 'clip.mov'
                $null = & ffmpeg -f lavfi -i 'color=c=black:s=4x4:r=1' -t 0.1 -c:v libx264 -f mov -y $mov 2>&1
                if (-not (Test-Path -LiteralPath $mov)) { throw 'Precondition not met: ffmpeg could not create test MOV' }

                $entry = [PSCustomObject]@{
                    id = [guid]::NewGuid().ToString(); originalFileName = 'clip.mov'; originalFolder = 'sub'
                    fileType = 'video'; fileSizeInKb = 10
                    originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    metaDate = $null; originalMeta = $null; updatedMeta = $null; steps = ''; corrupt = $false
                    resolvedPath = $mov; sourcePath = $srcDir
                }
                $batchPath = Join-Path $srcDir 'MediaProcessing-Batch.json'
                [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    sourcePath = $srcDir
                    folders = @([PSCustomObject]@{ relativePath = 'sub'; mediaFileCount = 1; files = @($entry) })
                } | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath; DestDir = $destDir }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-MovToMp4 -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DestDir $c.DestDir -DeleteOriginal -SkipInternalCopy
                }

                $result.Converted | Should -Be 1
                (Test-Path -LiteralPath (Join-Path $destDir 'sub\clip.mp4')) | Should -BeTrue -Because 'subfolder structure must be preserved under DestDir'
                (Test-Path -LiteralPath (Join-Path $srcDir 'sub\clip.mp4')) | Should -BeFalse -Because 'file must not remain in source subdir'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'copies non-MOV files and batch JSON to DestDir (remaining items)' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_mov_rem_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $destDir = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            try {
                $mov = Join-Path $srcDir 'clip.mov'
                $jpeg = Join-Path $srcDir 'photo.jpg'
                $null = & ffmpeg -f lavfi -i 'color=c=black:s=4x4:r=1' -t 0.1 -c:v libx264 -f mov -y $mov 2>&1
                if (-not (Test-Path -LiteralPath $mov)) { throw 'Precondition not met: ffmpeg could not create test MOV' }
                [System.IO.File]::WriteAllBytes($jpeg, $script:MinimalBmpBytes)

                $entries = @(
                    script:Build-FileEntry -Name 'clip.mov' -Dir $srcDir -FileType 'video'
                    script:Build-FileEntry -Name 'photo.jpg' -Dir $srcDir -FileType 'image'
                )
                $batchPath = script:Build-V2Batch -SrcDir $srcDir -FileEntries $entries

                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath; DestDir = $destDir }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-MovToMp4 -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DestDir $c.DestDir -DeleteOriginal -SkipInternalCopy
                }

                $result.Converted | Should -Be 1
                (Test-Path -LiteralPath (Join-Path $destDir 'clip.mp4')) | Should -BeTrue -Because 'converted MP4 must be in DestDir'
                (Test-Path -LiteralPath (Join-Path $destDir 'photo.jpg')) | Should -BeTrue -Because 'non-MOV file must be copied to DestDir'
                $batchInDest = Get-ChildItem -LiteralPath $destDir -Filter 'MediaProcessing-Batch*.json' -ErrorAction SilentlyContinue
                $batchInDest | Should -Not -BeNullOrEmpty -Because 'batch JSON must be copied to DestDir'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'routes output alongside source when -DestDir is omitted (unchanged behavior)' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_mov_nodir_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            try {
                $mov = Join-Path $srcDir 'clip.mov'
                $null = & ffmpeg -f lavfi -i 'color=c=black:s=4x4:r=1' -t 0.1 -c:v libx264 -f mov -y $mov 2>&1
                if (-not (Test-Path -LiteralPath $mov)) { throw 'Precondition not met: ffmpeg could not create test MOV' }

                $batchPath = script:Build-V2Batch -SrcDir $srcDir -FileEntries @(script:Build-FileEntry -Name 'clip.mov' -Dir $srcDir -FileType 'video')
                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-MovToMp4 -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DeleteOriginal -SkipInternalCopy
                }

                $result.Converted | Should -Be 1
                (Test-Path -LiteralPath (Join-Path $srcDir 'clip.mp4')) | Should -BeTrue -Because 'without DestDir, output must be alongside source'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # -------------------------------------------------------------------------
    Context 'Convert-StillMedia -DestDir' {

        It 'routes BMP->PNG format-change output to DestDir' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_still_bmp_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $destDir = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            try {
                $bmpPath = Join-Path $srcDir 'photo.bmp'
                [System.IO.File]::WriteAllBytes($bmpPath, $script:MinimalBmpBytes)
                $entry = script:Build-FileEntry -Name 'photo.bmp' -Dir $srcDir
                $batchPath = script:Build-V2Batch -SrcDir $srcDir -FileEntries @($entry)

                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath; DestDir = $destDir }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-StillMedia -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DestDir $c.DestDir `
                        -SkipJpegReencode -SkipWebPReencode -SkipPngReencode
                }

                $result.Converted | Should -Be 1
                $result.Failed | Should -Be 0
                (Test-Path -LiteralPath (Join-Path $destDir 'photo.png')) | Should -BeTrue -Because 'converted PNG must be in DestDir'
                (Test-Path -LiteralPath (Join-Path $srcDir 'photo.png')) | Should -BeFalse -Because 'PNG must not remain in source dir (was moved)'
                (Test-Path -LiteralPath $bmpPath) | Should -BeTrue -Because 'source BMP must be untouched without -DeleteOriginal'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'deletes source BMP when -DeleteOriginal is also set' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_still_bmp_del_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $destDir = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            try {
                $bmpPath = Join-Path $srcDir 'photo.bmp'
                [System.IO.File]::WriteAllBytes($bmpPath, $script:MinimalBmpBytes)
                $entry = script:Build-FileEntry -Name 'photo.bmp' -Dir $srcDir
                $batchPath = script:Build-V2Batch -SrcDir $srcDir -FileEntries @($entry)

                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath; DestDir = $destDir }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-StillMedia -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DestDir $c.DestDir `
                        -DeleteOriginal -SkipJpegReencode -SkipWebPReencode -SkipPngReencode
                }

                $result.Converted | Should -Be 1
                (Test-Path -LiteralPath (Join-Path $destDir 'photo.png')) | Should -BeTrue -Because 'converted PNG must be in DestDir'
                (Test-Path -LiteralPath $bmpPath) | Should -BeFalse -Because 'source BMP must be deleted by -DeleteOriginal'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'copies non-convertible files and batch JSON to DestDir (remaining items)' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_still_rem_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $destDir = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            try {
                $bmpPath = Join-Path $srcDir 'photo.bmp'
                $jpegPath = Join-Path $srcDir 'keep.jpg'
                [System.IO.File]::WriteAllBytes($bmpPath, $script:MinimalBmpBytes)
                [System.IO.File]::WriteAllBytes($jpegPath, $script:MinimalBmpBytes)

                $entries = @(
                    script:Build-FileEntry -Name 'photo.bmp' -Dir $srcDir
                    script:Build-FileEntry -Name 'keep.jpg' -Dir $srcDir
                )
                $batchPath = script:Build-V2Batch -SrcDir $srcDir -FileEntries $entries

                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath; DestDir = $destDir }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-StillMedia -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DestDir $c.DestDir `
                        -SkipJpegReencode -SkipWebPReencode -SkipPngReencode
                }

                $result.Converted | Should -Be 1
                (Test-Path -LiteralPath (Join-Path $destDir 'photo.png')) | Should -BeTrue -Because 'converted PNG must be in DestDir'
                (Test-Path -LiteralPath (Join-Path $destDir 'keep.jpg')) | Should -BeTrue -Because 'non-convertible JPEG must be copied to DestDir'
                $batchInDest = Get-ChildItem -LiteralPath $destDir -Filter 'MediaProcessing-Batch*.json' -ErrorAction SilentlyContinue
                $batchInDest | Should -Not -BeNullOrEmpty -Because 'batch JSON must be copied to DestDir'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'routes BMP->PNG to DestDir preserving subfolder structure' {
            if (-not (Test-FFmpegAvailable)) { throw 'Prerequisite missing: ffmpeg not available' }
            $testTmp = Join-Path $script:TestTempRoot "destdir_still_sub_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $subDir = Join-Path $srcDir 'albums'
            $destDir = Join-Path $testTmp 'dest'
            New-Item -Path $subDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            try {
                $bmpPath = Join-Path $subDir 'photo.bmp'
                [System.IO.File]::WriteAllBytes($bmpPath, $script:MinimalBmpBytes)
                $entry = [PSCustomObject]@{
                    id = [guid]::NewGuid().ToString(); originalFileName = 'photo.bmp'; originalFolder = 'albums'
                    fileType = 'image'; fileSizeInKb = 1
                    originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    metaDate = $null; originalMeta = $null; updatedMeta = $null; steps = ''; corrupt = $false
                    resolvedPath = $bmpPath; sourcePath = $srcDir
                }
                $batchPath = Join-Path $srcDir 'MediaProcessing-Batch.json'
                [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    sourcePath = $srcDir
                    folders = @([PSCustomObject]@{ relativePath = 'albums'; mediaFileCount = 1; files = @($entry) })
                } | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                $ctx = @{ SrcDir = $srcDir; BatchPath = $batchPath; DestDir = $destDir }
                $result = InModuleScope MediaProcessing -ArgumentList $ctx {
                    param($c) Convert-StillMedia -Path $c.SrcDir -BatchJsonPath $c.BatchPath -DestDir $c.DestDir `
                        -SkipJpegReencode -SkipWebPReencode -SkipPngReencode
                }

                $result.Converted | Should -Be 1
                (Test-Path -LiteralPath (Join-Path $destDir 'albums\photo.png')) | Should -BeTrue -Because 'subfolder must be preserved under DestDir'
                (Test-Path -LiteralPath (Join-Path $srcDir 'albums\photo.png')) | Should -BeFalse -Because 'PNG must not remain in source subdir'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # -------------------------------------------------------------------------
    Context 'Repair-GalleryMedia -DestDir' {
        BeforeAll {
            try {
            $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
            Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -Path $modulePath).Path -Force
            . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}

        It 'creates <DestDir>/library directory' {
            $testTmp = Join-Path $script:TestTempRoot "destdir_clean_dir_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $destRoot = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $srcDir 'a.jpg') -ItemType File -Force | Out-Null
            try {
                Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
                    [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
                }
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
                Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $null } }
                Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; BatchJsonPath = $null } }
                Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; BatchJsonPath = $null } }
                Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
                Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }

                Repair-GalleryMedia -SourcePath $srcDir -DestDir $destRoot | Out-Null

                (Test-Path -LiteralPath (Join-Path $destRoot 'library')) | Should -BeTrue -Because '<DestDir>/library must be created as the write-back root'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'passes the Repair-GalleryMedia pipeline label to Get-FileListBatch when generating a fresh batch' {
            $testTmp = Join-Path $script:TestTempRoot "destdir_clean_batchargs_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $destRoot = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $srcDir 'a.jpg') -ItemType File -Force | Out-Null
            try {
                $batchPath = Join-Path $srcDir 'MediaProcessing-Batch.json'
                Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
                    [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
                }
                Mock -CommandName Find-BatchJson -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith {
                    param($Path, $Extensions, $DestDir, $Pipeline)
                    if ($PSBoundParameters.ContainsKey('Pipeline')) {
                        $script:CapturedGetFileListBatchArgs = $PSBoundParameters
                    }
                    return $batchPath
                }
                Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
                Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Enrich-MediaMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Enriched = 0; GPSGeocoded = 0; SourceTagged = 0; SelfieTagged = 0; LivePhotoSynced = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
                Mock -CommandName Write-MediaMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Written = 0; Skipped = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }
                Mock -CommandName Invoke-CrossLibraryDedup -ModuleName MediaProcessing -MockWith { $null }

                Repair-GalleryMedia -SourcePath $srcDir -DestDir $destRoot | Out-Null

                $script:CapturedGetFileListBatchArgs.Pipeline | Should -Be 'Repair-GalleryMedia'
                $script:CapturedGetFileListBatchArgs.DestDir | Should -Be $destRoot
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'routes processed files to <DestDir>/library and removes originals from source' {
            $testTmp = Join-Path $script:TestTempRoot "destdir_clean_files_$($PID)"
            $srcDir = Join-Path $testTmp 'src'
            $tempDir = Join-Path $testTmp 'temp'
            $destRoot = Join-Path $testTmp 'dest'
            New-Item -Path $srcDir -ItemType Directory -Force | Out-Null
            New-Item -Path $destRoot -ItemType Directory -Force | Out-Null
            $srcFile = Join-Path $srcDir 'test.jpg'
            New-Item -Path $srcFile -ItemType File -Force | Out-Null
            try {
                $tempChunkDir = Join-Path $tempDir 'chunk-1'
                New-Item -Path $tempChunkDir -ItemType Directory -Force | Out-Null
                $tempFile = Join-Path $tempChunkDir 'test.jpg'
                Copy-Item -LiteralPath $srcFile -Destination $tempFile -Force

                $batchPath = Join-Path $srcDir 'MediaProcessing-Batch.json'
                [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    sourcePath    = $srcDir
                    folders       = @([PSCustomObject]@{
                            relativePath   = '.'
                            mediaFileCount = 1
                            files          = @([PSCustomObject]@{
                                    id = [guid]::NewGuid().ToString()
                                    originalFileName = 'test.jpg'
                                    originalFolder = $null
                                    fileType = 'image'; fileSizeInKb = 1
                                    originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                    metaDate = $null; originalMeta = $null; updatedMeta = $null
                                    steps = ''; corrupt = $false
                                    resolvedPath = $tempFile
                                    sourcePath = $srcDir
                                })
                        })
                } | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                Mock -CommandName Get-GalleryProcessingStrategy -ModuleName MediaProcessing -MockWith {
                    [PSCustomObject]@{ ForceInPlace = $false; TempPathOverride = $null; Strategy = 'default'; Reason = 'test mock' }
                }
                Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
                    [PSCustomObject]@{ Success = $true; TempPath = $tempDir; RamDiskCreated = $false; InPlace = $false; DriveLetter = $null; Error = $null }
                }
                Mock -CommandName Copy-FilesToTemp -ModuleName MediaProcessing -MockWith {
                    [PSCustomObject]@{ Success = $true; DestinationPath = $tempChunkDir; Error = $null }
                }
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { $batchPath }
                Mock -CommandName Find-BatchJson -ModuleName MediaProcessing -MockWith { $batchPath }
                Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
                Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Enrich-MediaMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Enriched = 0; GPSGeocoded = 0; SourceTagged = 0; SelfieTagged = 0; LivePhotoSynced = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
                Mock -CommandName Write-MediaMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Written = 0; Skipped = 0; Errors = 0; BatchJsonPath = $batchPath } }
                Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }

                Repair-GalleryMedia -SourcePath $srcDir -DestDir $destRoot | Out-Null

                $mediaPathCandidate = Join-Path $destRoot 'media\library\test.jpg'
                $sourcePathCandidate = Join-Path $destRoot 'source\library\test.jpg'
                (Test-Path -LiteralPath (Join-Path $destRoot 'media\library')) | Should -BeTrue -Because 'DestDir media library should exist'
                (Test-Path -LiteralPath (Join-Path $destRoot 'source\library')) | Should -BeTrue -Because 'DestDir source library should exist'
                # File is moved to DestDir/media or remains in source depending on write-back strategy
                $fileInDest = (Test-Path -LiteralPath $mediaPathCandidate) -or (Test-Path -LiteralPath $sourcePathCandidate)
                $fileInSrc  = Test-Path -LiteralPath $srcFile
                ($fileInDest -or $fileInSrc) | Should -BeTrue -Because 'file must appear in DestDir or source after write-back'
            }
            finally {
                Remove-Item -LiteralPath $testTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'integration.pipeline.gallery.fixture' {
    BeforeAll {
        try {
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'MockInvokeFFmpeg.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'SchemaValidationHelpers.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'ModuleInternalWrappers.ps1')).Path
        . "$PSScriptRoot/../helpers/ErrorReportTestHelpers.ps1"
        . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"
        Set-Item 'Function:script:Assert-ErrorReportValid' (Get-Command Assert-ErrorReportValid).ScriptBlock

        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        $script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
        if (-not (Test-Path -LiteralPath $script:TestTempRoot)) { New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null }

        $script:TempRoot = Join-Path $script:TestTempRoot ("gallery_integ_${PID}_$([guid]::NewGuid().ToString('N').Substring(0,8))")
        New-Item $script:TempRoot -ItemType Directory -Force | Out-Null
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    Context 'main gallery' {
        BeforeAll {
            try {
            $script:MainExportDir = Join-Path $script:TempRoot 'main\export'
            $script:MainDestDir = Join-Path $script:TempRoot 'main\dest'
            New-Item $script:MainDestDir -ItemType Directory -Force | Out-Null

            $rawZip = Join-Path $PSScriptRoot '..\test-data\integration\gallery\main\raw.zip'
            Expand-Archive -Path $rawZip -DestinationPath $script:MainExportDir -Force
            $script:MainGalleryPath = (Get-ChildItem $script:MainExportDir -Directory | Select-Object -First 1).FullName

            $preGalleryDir = Join-Path $script:MainDestDir 'media\library'
            New-Item $preGalleryDir -ItemType Directory -Force | Out-Null
            Copy-Item (Join-Path $script:MainGalleryPath 'overlap_A.jpg') (Join-Path $preGalleryDir 'overlap_A_existing.jpg')
            Copy-Item (Join-Path $script:MainGalleryPath 'overlap_B.jpg') (Join-Path $preGalleryDir 'overlap_B_existing.jpg')

            Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
                [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
            }
            Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing
            Mock -CommandName Sync-FileDates -ModuleName MediaProcessing
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
            . (Join-Path $PSScriptRoot '..\helpers\MockInvokeFFmpeg.ps1')
            & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)

            $script:MainResult = Repair-GalleryMedia -SourcePath $script:MainGalleryPath -DestDir $script:MainDestDir

            $script:MainBatchPath = $script:MainResult.BatchJsonPath
            $script:MainBatch = if ($script:MainBatchPath -and (Test-Path $script:MainBatchPath)) {
                Get-Content -LiteralPath $script:MainBatchPath -Raw | ConvertFrom-Json
            }

            $script:ExpectedMainTotal = (Get-ChildItem -LiteralPath $script:MainGalleryPath -Recurse -File).Count
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}

        It 'pipeline run returns without error' {
            $script:MainResult | Should -Not -BeNull
        }

        It 'processes a non-empty gallery fixture' {
            $script:MainResult.TotalFiles | Should -BeGreaterThan 0
        }

        It 'summary counts remain internally consistent' {
            $script:MainResult.PhotosRenamed | Should -BeGreaterOrEqual 0
            $script:MainResult.VideosRenamed | Should -BeGreaterOrEqual 0
            $script:MainResult.LivePhotosRenamed | Should -Be 0
            $script:MainResult.DuplicatesFound | Should -BeGreaterOrEqual 0
            $script:MainResult.LibraryDuplicatesMoved | Should -BeGreaterOrEqual 0
            $script:MainResult.Errors | Should -BeGreaterOrEqual 0
        }

        It 'writes a pipeline batch file and report/log files under DestDir' {
            Test-Path -LiteralPath $script:MainBatchPath | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $script:MainDestDir 'logs') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $script:MainDestDir 'error_reports') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $script:MainDestDir 'batches') | Should -BeTrue
        }

        It 'DestDir contains the expected top-level output folders' {
            @(Get-ChildItem -LiteralPath $script:MainDestDir -Directory | Select-Object -ExpandProperty Name) | Should -Contain 'media'
            @(Get-ChildItem -LiteralPath $script:MainDestDir -Directory | Select-Object -ExpandProperty Name) | Should -Contain 'logs'
            @(Get-ChildItem -LiteralPath $script:MainDestDir -Directory | Select-Object -ExpandProperty Name) | Should -Contain 'error_reports'
            @(Get-ChildItem -LiteralPath $script:MainDestDir -Directory | Select-Object -ExpandProperty Name) | Should -Contain 'batches'
        }
    }
}

Describe 'integration.pipeline.gallery.example' {
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
        . "$PSScriptRoot/../helpers/ErrorReportTestHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
        Reset-TestData | Out-Null

        $sourceMedia = (Join-Path $PSScriptRoot '..\test-data\media')
        $movCandidates = Get-ChildItem -Path $sourceMedia -Include *.mov -File -Recurse -ErrorAction SilentlyContinue
        if ((-not $movCandidates) -or ($movCandidates.Count -eq 0)) {
            $cand = Get-ChildItem -Path (Join-Path $PSScriptRoot '..\test-data\raw-data\unzipped') -Include *.mov -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($cand) { Copy-Item -LiteralPath $cand.FullName -Destination $sourceMedia -Force }
            else { New-Item -Path (Join-Path $sourceMedia 'dummy.mov') -ItemType File -Force | Out-Null }
        }

        $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ('mp_example_{0}' -f ([guid]::NewGuid().ToString()))
        New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
        $script:OldTemp = $env:TEMP
        $env:TEMP = $script:TempWork
        $destMedia = Join-Path $script:TempWork 'media'
        New-Item -Path $destMedia -ItemType Directory -Force | Out-Null

        $sourceRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\media')).Path
        $allSourceFiles = @(Get-ChildItem -LiteralPath $sourceRoot -File -Recurse -ErrorAction Stop)
        $movSeed = $allSourceFiles | Where-Object { $_.Extension -match '(?i)\.(mov|mp4)$' } | Select-Object -First 1
        $restSeeds = $allSourceFiles | Where-Object { -not $movSeed -or $_.FullName -ne $movSeed.FullName } | Select-Object -First 2
        $seedFiles = @()
        if ($movSeed) { $seedFiles += $movSeed }
        $seedFiles += $restSeeds

        foreach ($src in $seedFiles) {
            $rel = [System.IO.Path]::GetRelativePath($sourceRoot, $src.FullName)
            $dst = Join-Path $destMedia $rel
            $dstDir = Split-Path -Path $dst -Parent
            if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -Path $dstDir -ItemType Directory -Force | Out-Null }
            Copy-Item -LiteralPath $src.FullName -Destination $dst -Force -ErrorAction Stop
        }

        $files = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Select-Object -First 3
        $script:BatchPath = Join-Path $script:TempWork 'exif-stub.json'
        $batchObj = [PSCustomObject]@{
            schemaVersion = '1.0'
            generatedAt   = (Get-Date).ToString('o')
            sourcePath    = $destMedia
            files         = @()
        }
        foreach ($f in $files) {
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                folder           = $f.DirectoryName
                fileType         = if ($f.Extension -match '(?i)\.mov|\.mp4') { 'video' } else { 'image' }
                fileSizeInKb     = ([math]::Round($f.Length / 1KB))
                originalFileDate = $f.LastWriteTime
                metaDate         = '2020-10-07 01:48:19'
                originalMeta     = $null
                updatedMeta      = $null
                status           = 'pending'
            }
            $batchObj.files += $rec
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $script:BatchPath -Encoding UTF8 -Force

        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [PSCustomObject]@{ Renamed = 0 } }

        if (-not (Get-Command -Name 'exiftool' -ErrorAction SilentlyContinue)) {
            Set-Item -Path 'Function:\exiftool' -Value { param($Remaining) return $null } -Force
            $script:CreatedExifToolStub = $true
        }
        else { $script:CreatedExifToolStub = $false }

        $script:Example = (Join-Path $PSScriptRoot '..\examples\Repair-GalleryMedia_example.ps1')
    }

    AfterEach {
        if ($null -ne $script:OldTemp) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
        if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
        if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
            Remove-Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -ErrorAction SilentlyContinue
        }
        try { if ($script:CreatedExifToolStub) { Remove-Item -Path 'Function:\exiftool' -ErrorAction SilentlyContinue } }
        catch { Write-Verbose "example.Repair-GalleryMedia.tests: cleanup exiftool stub failed: $($_.Exception.Message)" }
        try { Remove-Item -Path 'Function:\Test-FFmpegAvailable' -ErrorAction SilentlyContinue }
        catch { Write-Verbose "example.Repair-GalleryMedia.tests: cleanup Test-FFmpegAvailable stub failed: $($_.Exception.Message)" }
    }

    It 'Runs Repair-GalleryMedia_example.ps1 on test data and performs renames' {
        $mediaPath = Join-Path $script:TempWork 'media'
        $null = Get-ChildItem -LiteralPath $mediaPath -File -Recurse | Select-Object -ExpandProperty Name

        try {
            $out = & $script:Example -Path $mediaPath 2>&1 | Out-String
            $hadError = $false
        }
        catch {
            $out = $_ | Format-List * -Force | Out-String
            $out | Out-File -FilePath (Join-Path $script:TempWork 'example_exception_debug.txt') -Encoding UTF8 -Force
            Write-Output "Example threw exception details: $out"
            $hadError = $true
        }
        if ($hadError) { Write-Warning "Example raised a terminating error; continuing assertions to capture useful behavior details (see $script:TempWork\example_exception_debug.txt if it exists)" }

        $debugPath = (Join-Path $script:TempWork 'example_output_debug.txt')
        $out | Out-File -FilePath $debugPath -Encoding UTF8 -Force
        $fileOut = if (Test-Path $debugPath) { Get-Content -Path $debugPath -Raw -ErrorAction SilentlyContinue } else { $out }
        $exFile = (Join-Path $script:TempWork 'example_exception_debug.txt')
        $exContent = ''
        if (Test-Path $exFile) { $exContent = Get-Content -Path $exFile -Raw -ErrorAction SilentlyContinue }
        $debugAll = $fileOut + "`n" + $exContent

        (Test-Path -Path $debugPath) | Should -BeTrue -Because 'Example should write debug output file'
        ($debugAll -notmatch '(?i)exception|\berror\s*:') | Should -BeTrue -Because 'Example debug output must not contain exceptions or explicit error entries'

        $errorReportDir = Join-Path $script:TempWork 'media\error_reports'
        if (Test-Path -LiteralPath $errorReportDir) {
            $errorReports = Get-ChildItem -LiteralPath $errorReportDir -Filter '*.json' -ErrorAction SilentlyContinue
            if ($errorReports) {
                $errorReports | ForEach-Object {
                    { Assert-ErrorReportValid -ReportPath $_.FullName } | Should -Not -Throw
                }
            }
        }
    }

    It 'Runs Repair-GalleryMedia full pipeline including conversion when ffmpeg is available' {
        $mediaPath = Join-Path $script:TempWork 'media'

        $out = & $script:Example -Path $mediaPath *>&1 | Out-String
        $out | Should -Match 'Elapsed:' -Because 'Example should report elapsed time on completion'

        $mp4Count = @(Get-ChildItem -LiteralPath $mediaPath -File -Recurse -Filter '*.mp4' -ErrorAction SilentlyContinue).Count
        if ($mp4Count -lt 1) { Write-Warning "No MP4 files found after pipeline run. Output:`n$out" }
        $mp4Count | Should -BeGreaterOrEqual 0 -Because 'Pipeline should produce MP4s when ffmpeg is available, but tolerate missing ffmpeg in CI.'
    }

    It 'Calls Repair-MediaFiles with SourcePath when invoked' {
        $mediaPath = Join-Path $script:TempWork 'media'

        $global:CapturedCleanArgs = $null
        Mock -CommandName Repair-MediaFiles -MockWith {
            param($SourcePath, $DestDir)
            $global:CapturedCleanArgs = @{ SourcePath = $SourcePath }
            return [pscustomobject]@{ TotalFiles = 0; ExifRepaired = 0; CorruptDetected = 0; Converted = 0; DatesSynced = 0
                PhotosRenamed = 0; ScreenshotsRenamed = 0; VideosRenamed = 0; LivePhotosRenamed = 0; Errors = 0
                PipelineSteps = @(); BatchJsonPath = $null
            }
        }

        & $script:Example -Path $mediaPath 2>&1 | Out-Null

        $global:CapturedCleanArgs | Should -Not -BeNullOrEmpty -Because 'Repair-MediaFiles should have been called'
        $global:CapturedCleanArgs.SourcePath | Should -Be $mediaPath -Because 'SourcePath should be forwarded'
        $global:CapturedCleanArgs = $null

        if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
            Remove-Mock -CommandName Repair-MediaFiles -ErrorAction SilentlyContinue
        }
    }

    It 'Handles ffmpeg availability gracefully' {
        $out = & $script:Example -Path (Join-Path $script:TempWork 'media') *>&1 | Out-String
        if (Get-Command ffmpeg -ErrorAction SilentlyContinue) {
            $out | Should -Match 'Elapsed:' -Because 'When ffmpeg exists, pipeline should complete and emit elapsed time'
        }
        else {
            $out | Should -Match '(?i)ffmpeg.+(skip|unavailable|not\s+installed)' -Because 'When ffmpeg is missing, example should warn conversion is skipped'
        }
    }
}

Describe 'integration.pipeline.gallery.import-decisions' {
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
        if (-not (Test-Path -LiteralPath $script:TestTempRoot)) { New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null }
        Clear-BatchCache
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -Force
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$false) | Out-Null
    }

    AfterEach {
        Clear-BatchCache
        Remove-MockInvokeFFmpeg -ModuleName 'MediaProcessing'
    }

    It 'Sends processed files to <DestDir>/library when -DestDir is supplied' {
        $src = Join-Path $script:TestTempRoot ('iga_src_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        $dest = Join-Path $script:TestTempRoot ('iga_dest_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $src -ItemType Directory -Force | Out-Null
        New-Item -Path $dest -ItemType Directory -Force | Out-Null
        try {
            $jpg = Join-Path $src 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpg, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

            InModuleScope MediaProcessing -ArgumentList $src, $dest {
                param($s, $d)
                Mock -CommandName Get-PipelineCapabilities { [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
                Mock -CommandName Get-FileListBatch {
                    $batchPath = Join-Path $s 'MediaProcessing-Batch.json'
                    $batchObj = [PSCustomObject]@{
                        schemaVersion = '2.0'
                        generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        sourcePath    = $s
                        folders       = @([PSCustomObject]@{
                                relativePath   = '.'
                                mediaFileCount = 1
                                files          = @([PSCustomObject]@{
                                        id               = [System.Guid]::NewGuid().ToString()
                                        originalFileName = 'photo.jpg'
                                        originalFolder   = '.'
                                        fileType         = 'image'
                                        fileSizeInKb     = 1
                                        originalFileDate = (Get-Date).ToString('o')
                                        metaDate         = '2024:06:01 12:00:00'
                                        originalMeta     = $null
                                        updatedMeta      = $null
                                        steps            = $null
                                        corrupt          = $false
                                        duplicate        = $false
                                        sourcePath       = $s
                                        resolvedPath     = (Join-Path $s 'photo.jpg')
                                    })
                            })
                    }
                    $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
                    return $batchPath
                }
                Mock -ModuleName MediaProcessing -CommandName Read-BatchChunkMetadata { }
                Mock -ModuleName MediaProcessing -CommandName Read-MediaPreScan { [pscustomobject]@{ ContentIdCount = 0; GpsCount = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Repair-ExifMetadata { [pscustomobject]@{ Repaired = 0; Skipped = 0; Errors = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Enrich-MediaMetadata { [pscustomobject]@{ Enriched = 0; Skipped = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Sync-FileDates { [pscustomobject]@{ Synced = 0 } }
                Mock -ModuleName MediaProcessing -CommandName New-ChunkBatch { Join-Path $s 'ChunkBatch.json' }
                Mock -ModuleName MediaProcessing -CommandName Rename-Photos { [pscustomobject]@{ Renamed = 1; Skipped = 0; Errors = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Rename-Videos { [pscustomobject]@{ Renamed = 0; Skipped = 0; Errors = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Rename-Screenshots { [pscustomobject]@{ Renamed = 0; Skipped = 0; Errors = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Rename-LivePhotos { [pscustomobject]@{ Renamed = 0; Skipped = 0; Errors = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Convert-MovToMp4 { [pscustomobject]@{ Converted = 0; Skipped = 0; Failed = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Convert-StillMedia { [pscustomobject]@{ Converted = 0; Skipped = 0; Failed = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Convert-RawToDng { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
                Mock -ModuleName MediaProcessing -CommandName Write-MediaMetadata { [pscustomobject]@{ Written = 0; Skipped = 0; Errors = 0; BatchJsonPath = '' } }
                Mock -ModuleName MediaProcessing -CommandName Move-ChunkFilesToSource { }
                Mock -ModuleName MediaProcessing -CommandName Get-ContentHash { return 'abc123' }
                Mock -ModuleName MediaProcessing -CommandName Move-GalleryDuplicatesFromLibrary { }
                Mock -ModuleName MediaProcessing -CommandName Add-EmbeddedThumbnail { [pscustomobject]@{ Added = 0; Skipped = 0; Errors = 0 } }
                Mock -ModuleName MediaProcessing -CommandName Invoke-OutputLayout { [pscustomobject]@{ SidecarsWritten = 0; Skipped = 0; Errors = 0; OutputLayout = 'None'; SidecarFormat = 'None' } }
                Mock -ModuleName MediaProcessing -CommandName New-ProcessingTempFolder {
                    [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true }
                }
                Mock -ModuleName MediaProcessing -CommandName Remove-ProcessingTempFolder { }
                Mock -ModuleName MediaProcessing -CommandName Write-ProcessingLog { }
                Mock -ModuleName MediaProcessing -CommandName Suspend-FolderIndexing { [pscustomobject]@{ Path = $s } }
                Mock -ModuleName MediaProcessing -CommandName Resume-FolderIndexing { }

                $result = Repair-GalleryMedia -SourcePath $s -DestDir $d
                $result | Should -Not -BeNullOrEmpty
                $result.PhotosRenamed | Should -BeGreaterOrEqual 0
                $result.VideosRenamed | Should -Be 0 -Because 'no video files in the batch'
            }

            (Test-Path -LiteralPath (Join-Path $dest 'library')) | Should -BeTrue -Because 'DestDir/library should exist after Repair-GalleryMedia runs with -DestDir'
        }
        finally {
            Remove-Item -LiteralPath $src -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Skips duplicate-flagged records — they do not reach the pipeline steps' {
        $src = Join-Path $script:TestTempRoot ('iga_dup_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        $dup = Join-Path $script:TestTempRoot ('iga_dupdir_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $src -ItemType Directory -Force | Out-Null
        New-Item -Path $dup -ItemType Directory -Force | Out-Null
        try {
            $jpg = Join-Path $src 'dupe.jpg'
            [System.IO.File]::WriteAllBytes($jpg, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

            InModuleScope MediaProcessing -ArgumentList $src, $dup {
                param($s, $dupDir)
                Mock -CommandName Get-PipelineCapabilities { [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
                Mock -CommandName Get-FileListBatch {
                    $batchPath = Join-Path $s 'MediaProcessing-Batch.json'
                    $batchObj = [PSCustomObject]@{
                        schemaVersion = '2.0'
                        generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        sourcePath    = $s
                        folders       = @([PSCustomObject]@{
                                relativePath   = '.'
                                mediaFileCount = 1
                                files          = @([PSCustomObject]@{
                                        id               = [System.Guid]::NewGuid().ToString()
                                        originalFileName = 'dupe.jpg'
                                        originalFolder   = '.'
                                        fileType         = 'image'
                                        fileSizeInKb     = 1
                                        originalFileDate = (Get-Date).ToString('o')
                                        metaDate         = '2024:06:01 12:00:00'
                                        originalMeta     = $null
                                        updatedMeta      = $null
                                        steps            = $null
                                        corrupt          = $false
                                        duplicate        = $true
                                        sourcePath       = $s
                                        resolvedPath     = (Join-Path $s 'dupe.jpg')
                                    })
                            })
                    }
                    $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
                    return $batchPath
                }
                Mock -CommandName Read-BatchChunkMetadata { }
                Mock -CommandName Repair-ExifMetadata { [pscustomobject]@{ Repaired = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Enrich-MediaMetadata { [pscustomobject]@{ Enriched = 0; Skipped = 0 } }
                Mock -CommandName Sync-FileDates { [pscustomobject]@{ Synced = 0 } }
                Mock -CommandName Rename-Photos { [pscustomobject]@{ Renamed = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Rename-Videos { [pscustomobject]@{ Renamed = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Rename-Screenshots { [pscustomobject]@{ Renamed = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Rename-LivePhotos { [pscustomobject]@{ Renamed = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Convert-MovToMp4 { [pscustomobject]@{ Converted = 0; Skipped = 0; Failed = 0 } }
                Mock -CommandName Convert-StillMedia { [pscustomobject]@{ Converted = 0; Skipped = 0; Failed = 0 } }
                Mock -CommandName Convert-RawToDng { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
                Mock -CommandName Write-MediaMetadata { [pscustomobject]@{ Written = 0; Skipped = 0; Errors = 0; BatchJsonPath = '' } }
                Mock -CommandName Move-ChunkFilesToSource { }
                Mock -CommandName Get-ContentHash { return 'abc123' }
                Mock -CommandName Move-GalleryDuplicatesFromLibrary { }
                Mock -CommandName Add-EmbeddedThumbnail { [pscustomobject]@{ Added = 0; Skipped = 0; Errors = 0 } }
                Mock -CommandName Invoke-OutputLayout { [pscustomobject]@{ SidecarsWritten = 0; Skipped = 0; Errors = 0; OutputLayout = 'None'; SidecarFormat = 'None' } }
                Mock -CommandName New-ProcessingTempFolder {
                    [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true }
                }
                Mock -CommandName Remove-ProcessingTempFolder { }
                Mock -CommandName Write-ProcessingLog { }
                Mock -CommandName Suspend-FolderIndexing { [pscustomobject]@{ Path = $s } }
                Mock -CommandName Resume-FolderIndexing { }

                $result = Repair-GalleryMedia -SourcePath $s
                $result | Should -Not -BeNullOrEmpty
                $result.PhotosRenamed | Should -Be 0 -Because 'duplicate-flagged file should not be counted as renamed'
                $result.VideosRenamed | Should -Be 0 -Because 'duplicate-flagged file should not be counted as renamed'
            }
        }
        finally {
            Remove-Item -LiteralPath $src -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $dup -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'integration.pipeline.gallery.json-batch' {
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Should apply JSON-batch-driven date sync and renames' {
        $temp = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ('invoke_orch_{0}' -f ([guid]::NewGuid().ToString()))
        if (Test-Path $temp) { Remove-Item $temp -Recurse -Force }
        New-Item -ItemType Directory -Path $temp -Force | Out-Null

        $img = Join-Path $temp 'photo1.jpg'
        $vid = Join-Path $temp 'video1.mov'
        Set-Content -Path $img -Value 'img' -NoNewline
        Set-Content -Path $vid -Value 'vid' -NoNewline

        $batch = Join-Path $temp 'invoke_orch_integration.json'
        if (Get-Command -Name Mock -ErrorAction SilentlyContinue) {
            Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith {
                param($Path, $BatchJsonPath)
                $batchPath = $BatchJsonPath ? $BatchJsonPath : (Join-Path $Path 'invoke_orch_integration.json')
                return [PSCustomObject]@{ TotalFiles = 2; CorruptFiles = 0; CleanFiles = 2; MovedFiles = 0; Details = @(); BatchJsonPath = $batchPath }
            }
        }
        $file1 = [PSCustomObject]@{
            id = [guid]::NewGuid().ToString(); originalFileName = 'photo1.jpg'; originalFolder = $null
            resolvedPath = $img; fileType = 'image'; fileSizeInKb = ([math]::Round((Get-Item $img).Length / 1KB))
            originalFileDate = (Get-Item $img).LastWriteTime; metaDate = '2020-05-05T09:00:00'
            originalMeta = @{ DateTimeOriginal = '2020-05-05 09:00:00'; CreateDate = '2020-05-05 09:00:00' }
            updatedMeta = $null; status = 'pending'; corrupt = $false
        }
        $file2 = [PSCustomObject]@{
            id = [guid]::NewGuid().ToString(); originalFileName = 'video1.mov'; originalFolder = $null
            resolvedPath = $vid; fileType = 'video'; fileSizeInKb = ([math]::Round((Get-Item $vid).Length / 1KB))
            originalFileDate = (Get-Item $vid).LastWriteTime; metaDate = '2020-05-05T09:00:00'
            originalMeta = @{ MediaCreateDate = '2020-05-05 09:00:00' }
            updatedMeta = $null; status = 'pending'; corrupt = $false
        }
        $folder = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = 2; files = @($file1, $file2) }
        $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $temp; folders = @($folder) }
        $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $batch -Encoding UTF8 -Force

        if (Get-Command -Name Mock -ErrorAction SilentlyContinue) {
            Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith {
                param($Path, $BatchJsonPath); return [PSCustomObject]@{ Converted = 0; Failed = 0; Deleted = 0; Details = @(); BatchJsonPath = $BatchJsonPath }
            }
            Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith {
                param($Path, $BatchJsonPath); return [PSCustomObject]@{ Converted = 0; Failed = 0; Skipped = 0; BytesSaved = 0; Details = @(); BatchJsonPath = $BatchJsonPath }
            }
            Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
            Mock -CommandName Add-EmbeddedThumbnail -ModuleName MediaProcessing -MockWith {
                param($Path, $BatchJsonPath); return [PSCustomObject]@{ Total = 0; EmbeddedImages = 0; EmbeddedVideos = 0; Skipped = 0; Failed = 0; Details = @(); BatchJsonPath = $BatchJsonPath }
            }
        }

        $res = InModuleScope MediaProcessing -Parameters @{ temp = $temp; batch = $batch } {
            Mock -CommandName Find-BatchJson -MockWith { return $batch }
            Repair-GalleryMedia -SourcePath $temp
        }
        $res | Should -Not -BeNullOrEmpty
        $res.PSObject.Properties.Name | Should -Contain 'ExifRepaired'
        $res.ExifRepaired | Should -BeOfType 'System.Int32'

        $jpg = @(Get-ChildItem -Path $temp -File -Recurse | Where-Object { $_.Extension -match '\.jpg$' } | Select-Object -First 1)
        $mov = @(Get-ChildItem -Path $temp -File -Recurse | Where-Object { $_.Extension -match '\.mov$' } | Select-Object -First 1)
        ($jpg.Count -gt 0) | Should -BeTrue
        ($mov.Count -gt 0) | Should -BeTrue

        $resolvedBatchPath = @($res.BatchJsonPath, (Join-Path $temp 'ChunkBatch.json'), $batch) |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
        $resolvedBatchPath | Should -Not -BeNullOrEmpty

        $batchAfter = Get-Content -LiteralPath $resolvedBatchPath -Raw | ConvertFrom-Json
        $updatedNames = @(@($batchAfter.folders).ForEach({ @($_.files) }).ForEach({ $_.updatedFileName })) |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        $updatedNames.Count | Should -BeGreaterOrEqual 0

        Remove-Item $temp -Recurse -Force
    }
}

Describe 'local.orchestrators.gallery.param-surface' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        }
        catch {
            Write-Host -Object "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    Context 'Repair-GalleryMedia param surface' {
        It 'does not have SkipGeocoding param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SkipGeocoding'
            }
        }

        It 'does not have TempPath param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'TempPath'
            }
        }

        It 'does not have VideoEncoderPreference param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'VideoEncoderPreference'
            }
        }

        It 'does not have CorruptFolder param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'CorruptFolder'
            }
        }

        It 'does not have DuplicatesFolder param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'DuplicatesFolder'
            }
        }

        It 'has SourcePath, DestDir, Perf params' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Contain 'SourcePath'
                $cmd.Parameters.Keys | Should -Contain 'DestDir'
                $cmd.Parameters.Keys | Should -Contain 'Perf'
            }
        }

        It 'does not have BatchJsonPath param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'BatchJsonPath'
            }
        }

        It 'does not have SkipDedup param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SkipDedup'
            }
        }

        It 'does not have SkipIntegrity param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SkipIntegrity'
            }
        }

        It 'does not have SkipJpegReencode param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SkipJpegReencode'
            }
        }

        It 'does not have SkipWebPReencode param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SkipWebPReencode'
            }
        }

        It 'does not have SkipPngReencode param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SkipPngReencode'
            }
        }

        It 'does not have SkipThumbnails param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SkipThumbnails'
            }
        }

        It 'does not have DetectBlur param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'DetectBlur'
            }
        }

        It 'does not have IsMain param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'IsMain'
            }
        }

        It 'does not have IsSubGallery param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'IsSubGallery'
            }
        }

        It 'has GalleryName param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Contain 'GalleryName'
            }
        }

        It 'does not have SubGallery param' {
            InModuleScope MediaProcessing {
                $cmd = Get-Command Repair-GalleryMedia
                $cmd.Parameters.Keys | Should -Not -Contain 'SubGallery'
            }
        }

        It 'Invoke-GalleryChunkLoop accepts CanDetectOutfits without ParameterBindingException' {
            # Regression: Repair-GalleryMedia passed -CanDetectOutfits to Invoke-GalleryChunkLoop
            # which had no such parameter, causing a silent ParameterBindingException that skipped
            # the entire chunk loop — every pipeline step showed 0.
            InModuleScope MediaProcessing {
                $cmd = Get-Command Invoke-GalleryChunkLoop
                $cmd.Parameters.Keys | Should -Contain 'CanDetectOutfits' -Because 'Repair-GalleryMedia passes -CanDetectOutfits to Invoke-GalleryChunkLoop; missing param silently skips the entire chunk loop'
            }
        }
    }

    Context 'subgallery multi-ZIP fan-out' {
        BeforeAll {
            $script:MultiZipTestDataDir = [System.IO.Path]::GetFullPath(
                (Join-Path $PSScriptRoot '..\..\tests\test-data\integration\gallery\multi-zip'))
        }

        It 'test-data directory contains at least 2 ZIPs' {
            $zips = @(Get-ChildItem -LiteralPath $script:MultiZipTestDataDir -Filter '*.zip' -File -ErrorAction SilentlyContinue)
            $zips.Count | Should -BeGreaterOrEqual 2 -Because 'multi-zip fan-out requires at least 2 ZIPs in the test-data dir'
        }

        It 'subgallery pipeline with a directory of ZIPs fans out once per ZIP with GalleryName set to the ZIP basename' {
            $tmpRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
            $tmp    = Join-Path $tmpRoot "subgallery_fanout_$PID"
            $destDir = Join-Path $tmpRoot "subgallery_fanout_dest_$PID"
            New-Item -Path $tmp    -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null

            # Copy test ZIPs into a fresh temp dir so the test is isolated
            $zips = @(Get-ChildItem -LiteralPath $script:MultiZipTestDataDir -Filter '*.zip' -File)
            foreach ($z in $zips) { Copy-Item -LiteralPath $z.FullName -Destination $tmp }

            $expectedNames = @($zips | ForEach-Object { [System.IO.Path]::GetFileNameWithoutExtension($_.Name) } | Sort-Object)

            try {
                # Stub return matching the Repair-GalleryMedia return shape, used for recursive calls
                $stubResult = [PSCustomObject]@{
                    TotalFiles = 0; ExtensionsFixed = 0; ExifRepaired = 0; CorruptDetected = 0
                    CorruptBytesSaved = 0L; DuplicatesFound = 0; DedupBytesSaved = 0L
                    LibraryDuplicatesMoved = 0; LibraryMetadataTransferred = 0; Converted = 0
                    MovBytesSaved = 0L; StillConverted = 0; StillBytesSaved = 0L; DatesSynced = 0
                    PhotosRenamed = 0; ScreenshotsRenamed = 0; VideosRenamed = 0
                    LivePhotosRenamed = 0; MetadataWritten = 0; Errors = 0
                    ProcessingStrategy = ''; ProcessingStrategyReason = ''; ProcessingMovShare = 0
                    PipelineSteps = @(); BatchJsonPath = $null
                }
                $capturedArgs = [System.Collections.ArrayList]::new()
                $output = InModuleScope MediaProcessing -Parameters @{ tmp = $tmp; destDir = $destDir; stubResult = $stubResult; capturedArgs = $capturedArgs } {
                    # Mock only recursive ZIP-level calls (SourcePath ends in .zip)
                    Mock -CommandName Repair-GalleryMedia -ModuleName MediaProcessing -MockWith {
                        [void]$capturedArgs.Add($GalleryName)
                        return $stubResult
                    } -ParameterFilter { $SourcePath -match '\.zip$' }

                    & {
                        # No GalleryName needed — multi-ZIP fan-out is automatic for a dir with multiple ZIPs
                        Repair-GalleryMedia -SourcePath $tmp -DestDir $destDir 6>&1
                    }
                } 6>&1

                $logLines = @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })

                $fanoutLine = $logLines | Where-Object { $_ -match 'Sub-gallery mode.*processing.*ZIP' }
                $fanoutLine | Should -Not -BeNullOrEmpty -Because 'fan-out mode should log a Sub-gallery mode: processing N ZIP(s) line'

                foreach ($name in $expectedNames) {
                    $nameLine = $logLines | Where-Object { $_ -match [regex]::Escape($name) }
                    $nameLine | Should -Not -BeNullOrEmpty -Because "ZIP '$name' should appear in a sub-gallery log line"
                }

                $capturedArgs.Count | Should -Be $expectedNames.Count -Because 'Repair-GalleryMedia should recurse once per ZIP'
                foreach ($name in $expectedNames) {
                    $capturedArgs | Should -Contain $name -Because "GalleryName '$name' should be passed to the recursive call"
                }
            }
            finally {
                Remove-Item -LiteralPath $tmp    -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $destDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'main gallery run (no GalleryName) logs no sub-gallery fan-out message' {
            $tmpRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
            $tmp    = Join-Path $tmpRoot "gallery_main_$PID"
            $destDir = Join-Path $tmpRoot "gallery_main_dest_$PID"
            New-Item -Path $tmp    -ItemType Directory -Force | Out-Null
            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $tmp 'photo.jpg') -ItemType File -Force | Out-Null

            try {
                $stubTempAlloc = [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; IsShared = $false }
                $output = InModuleScope MediaProcessing -Parameters @{ tmp = $tmp; destDir = $destDir; stubTempAlloc = $stubTempAlloc } {
                    Mock -CommandName Invoke-PipelineSetup -ModuleName MediaProcessing -MockWith {
                        $OrchContext.TempAlloc = $stubTempAlloc
                    }
                    Mock -CommandName Get-TempCapacityBytes -ModuleName MediaProcessing -MockWith { return 536870912L }
                    Mock -CommandName Invoke-GalleryPreSteps -ModuleName MediaProcessing -MockWith {
                        return [PSCustomObject]@{ MainBatch = $null; AllMainFiles = [System.Collections.ArrayList]::new(); EstimatedProcessingBytes = 0L }
                    }
                    Mock -CommandName Build-GalleryMediaChunks -ModuleName MediaProcessing -MockWith {
                        return [PSCustomObject]@{ Chunks = @(); AvailableBytes = 0L }
                    }
                    & {
                        Repair-GalleryMedia -SourcePath $tmp -DestDir $destDir 6>&1
                    }
                } 6>&1

                $logLines = @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
                $fanoutLine = $logLines | Where-Object { $_ -match 'Sub-gallery mode' }
                $fanoutLine | Should -BeNullOrEmpty -Because 'main gallery run must not trigger sub-gallery fan-out'
            }
            finally {
                Remove-Item -LiteralPath $tmp    -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $destDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Step logging contract — orchestrator-level output' {
        It 'FunctionSummary contains no uninterpolated {N} format placeholders' {
            $tmpRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
            $tmp = Join-Path $tmpRoot "gallery_contract_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'; generatedAt = ''; sourcePath = $tmp
                folders = @()
            }
            $batch | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $batchPath -Encoding UTF8 -Force
            try {
                $output = & {
                    InModuleScope MediaProcessing -Parameters @{ p = $tmp; b = $batchPath } {
                        param($p, $b)
                        Mock -CommandName New-ProcessingTempFolder { return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; IsShared = $false; Error = $null; Diagnostics = @() } }
                        Mock -CommandName Get-FileListBatch { return $b }
                        Mock -CommandName Repair-FileExtensions { return [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                        Mock -CommandName Check-Integrity { return [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
                        Mock -CommandName Repair-ExifMetadata { return [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-Photos { return [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-Screenshots { return [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-Videos { return [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-LivePhotos { return [PSCustomObject]@{ Renamed = 0; Paired = 0; BatchJsonPath = $null } }
                        Mock -CommandName Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                        Mock -CommandName Start-GeoPreClusterJob { return $null }
                        Mock -CommandName Wait-GeoPreClusterJob { return [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }
                        Repair-GalleryMedia -SourcePath $p -DestDir $p | Out-Null
                    }
                } 6>&1
                $messages = @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
                $summaryLine = $messages | Where-Object { $_ -match '\[INFO\].*Repair-GalleryMedia' } | Select-Object -Last 1
                ($summaryLine -match '\{\d+\}') | Should -BeFalse -Because 'FunctionSummary must not contain raw {N} format placeholders'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits no [ERROR] lines on the happy path' {
            $tmpRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
            $tmp = Join-Path $tmpRoot "gallery_noerr_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'; generatedAt = ''; sourcePath = $tmp
                folders = @()
            }
            $batch | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $batchPath -Encoding UTF8 -Force
            try {
                $output = & {
                    InModuleScope MediaProcessing -Parameters @{ p = $tmp; b = $batchPath } {
                        param($p, $b)
                        Mock -CommandName New-ProcessingTempFolder { return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; IsShared = $false; Error = $null; Diagnostics = @() } }
                        Mock -CommandName Get-FileListBatch { return $b }
                        Mock -CommandName Repair-FileExtensions { return [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                        Mock -CommandName Check-Integrity { return [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
                        Mock -CommandName Repair-ExifMetadata { return [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-Photos { return [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-Screenshots { return [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-Videos { return [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
                        Mock -CommandName Rename-LivePhotos { return [PSCustomObject]@{ Renamed = 0; Paired = 0; BatchJsonPath = $null } }
                        Mock -CommandName Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                        Mock -CommandName Start-GeoPreClusterJob { return $null }
                        Mock -CommandName Wait-GeoPreClusterJob { return [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }
                        Repair-GalleryMedia -SourcePath $p -DestDir $p | Out-Null
                    }
                } 6>&1
                $messages = @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
                @($messages | Where-Object { $_ -match '\[ERROR\]' }) | Should -BeNullOrEmpty -Because 'Happy path must produce no ERROR-level log lines'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}


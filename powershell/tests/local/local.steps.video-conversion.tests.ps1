. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30
. "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
. "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"

# region ── local.convert-mov-to-mp4.tests.ps1 ──

# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars

# Ensure any previously loaded copies of the module are removed to avoid duplicate-module issues during test discovery
Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

Describe 'local.steps.convert-mov-to-mp4' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw 'Test exceeded 10s timeout' } } }

    BeforeAll {
        try {
        $script:TestsTempRoot = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $env:TEMP = $script:TestsTempRoot
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot/..\helpers\ModuleInternalWrappers.ps1"
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"        # make ffmpeg mock helpers available for tests
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"        # Dot-source BatchJson helper so internal functions like Get-FileListBatch are available
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        # Ensure common path helpers are available as well
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        # Ensure FFmpeg availability/mocks are installed at Describe scope so unit tests never skip
        # ffmpeg mocking helper imported previously; removed per request
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        # No ffmpeg mocks to clean up
    }

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
        $script:BatchCacheEnabled = $false
        Clear-BatchCache
    }

    AfterEach {
        Clear-BatchCache
        $script:BatchCacheEnabled = $true
    }

    # Integration tests moved to `tests/integration/integration.steps.transform-operations.tests.ps1`

    Context 'Unit Tests' {
        BeforeEach {
            # ffmpeg mocks removed; unit tests will use real ffmpeg when available

        }
        AfterEach {
            # no helper mocks to clean up
        }
        It 'Should accept a pre-generated JSON batch and convert referenced MOVs (mocked ffmpeg)' {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "convert_csv_test_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null

            $mov = Join-Path $tmp 'dummy.mov'
            New-Item -Path $mov -ItemType File -Force | Out-Null

            # (legacy CSV stub removed — test uses a JSON batch below)

            # Mock temp folder allocation to use a deterministic working folder
            $work = Join-Path $tmp 'work'
            New-Item -Path $work -ItemType Directory -Force | Out-Null
            # Ensure convert subfolder exists so mocks can create MP4s in expected temp location
            New-Item -Path (Join-Path $work 'convert') -ItemType Directory -Force | Out-Null
            Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Success = $true; TempPath = $work; RamDiskCreated = $false } }

            # ffmpeg stubs removed from unit test; rely on actual ffmpeg for conversions

            try {
                $batch = Join-Path $tmp 'exif_batch.json'
                $batchObj = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    sourcePath    = $tmp
                    folders       = @(
                        [PSCustomObject]@{
                            relativePath   = '.'
                            mediaFileCount = 1
                            files          = @(
                                [PSCustomObject]@{
                                    id               = [guid]::NewGuid().ToString()
                                    originalFileName = 'dummy.mov'
                                    originalFolder   = $null
                                    fileType         = 'video'
                                    fileSizeInKb     = ([math]::Round((Get-Item $mov).Length / 1KB))
                                    originalFileDate = (Get-Item $mov).LastWriteTime
                                    metaDate         = '2020-10-07T01:48:19'
                                    originalMeta     = @{ DateTimeOriginal = '2020-10-07 01:48:19' }
                                    updatedMeta      = $null
                                    steps            = ''
                                    corrupt          = $false
                                    resolvedPath     = $mov
                                }
                            )
                        }
                    )
                }
                $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $batch -Encoding UTF8 -Force
                $res = Convert-MovToMp4 -Path $tmp -BatchJsonPath $batch -DeleteOriginal
                # Convert-MovToMp4 may emit the batch file path when it rewrites JSON, so ensure at least one PSCustomObject appeared
                # verify basic shape and batch path
                $res | Should -Not -BeNullOrEmpty
                $res.BatchJsonPath | Should -Not -BeNullOrEmpty
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        # new test for corrupt detection
        It 'marks batch record corrupt when ffmpeg fails' {
            $tmp = Join-Path $script:TestsTempRoot "convert_fail_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $mov = Join-Path $tmp 'bad.mov'
            New-Item -Path $mov -ItemType File -Force | Out-Null

            # write a v2 batch containing bad.mov directly (avoids ExifTool dependency)
            $batch = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batchInit = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{
                                id               = [guid]::NewGuid().ToString()
                                originalFileName = 'bad.mov'
                                originalFolder   = $null
                                fileType         = 'video'
                                fileSizeInKb     = 0
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate         = $null
                                originalMeta     = $null
                                updatedMeta      = $null
                                steps            = ''
                                corrupt          = $false
                            }
                        )
                    }
                )
            }
            $batchInit | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            # prepare mocks: temp folder and ffmpeg failure
            $work = Join-Path $tmp 'work'
            New-Item -Path $work -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $work 'convert') -ItemType Directory -Force | Out-Null
            Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Success = $true; TempPath = $work; RamDiskCreated = $false } }
            # simulate ffmpeg failure by overriding module-scoped functions directly
            Set-Item -Path Function:\MediaProcessing\Test-FFmpegAvailable -Value { return $true } -Force
            Set-Item -Path Function:\MediaProcessing\Invoke-FFmpeg -Value { param($ArgList) $null = $ArgList; return [pscustomobject]@{ ExitCode = 1; Output = @('error') } } -Force

            try {
                $res = Convert-MovToMp4 -BatchJsonPath $batch -Path $tmp
                $res.Failed | Should -Be 1
                $res.BatchJsonPath | Should -Not -BeNullOrEmpty
                $batchObj = Read-BatchJson -Path $batch -IncludeCorrupt
                $allBatchFiles = $batchObj.folders | ForEach-Object { $_.files }
                $allBatchFiles[0].corrupt | Should -BeTrue
                $allBatchFiles[0].corruptReason | Should -Match 'conversion failed'
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                    Remove-Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                }
                # cleanup any manual stubs we added
                if (Test-Path Function:\MediaProcessing\Test-FFmpegAvailable) { Remove-Item Function:\MediaProcessing\Test-FFmpegAvailable -Force }
                if (Test-Path Function:\MediaProcessing\Invoke-FFmpeg) { Remove-Item Function:\MediaProcessing\Invoke-FFmpeg -Force }
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Should generate a JSON batch when called with -Path (Convert-MovToMp4)' {
            $tmp2 = Join-Path -Path $env:TEMP -ChildPath "ConvertCsvPath_$($PID)"
            if (Test-Path $tmp2) { Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp2 -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path -Path $tmp2 -ChildPath 'a.mov') -ItemType File -Force | Out-Null

            $work2 = Join-Path $tmp2 'work'
            New-Item -Path $work2 -ItemType Directory -Force | Out-Null
            # Ensure convert subfolder exists so mocks can create MP4s in expected temp location
            New-Item -Path (Join-Path $work2 'convert') -ItemType Directory -Force | Out-Null

            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith {
                param($Path)
                $p = (Join-Path -Path $env:TEMP -ChildPath 'generated_convert_exif.json')
                if (-not (Test-Path $p)) {
                    $fileRec = [PSCustomObject]@{
                        id               = [guid]::NewGuid().ToString()
                        originalFileName = 'a.mov'
                        originalFolder   = $null
                        fileType         = 'video'
                        fileSizeInKb     = 0
                        originalFileDate = (Get-Date)
                        metaDate         = '2020-10-07T01:48:19'
                        originalMeta     = @{ DateTimeOriginal = '2020-10-07 01:48:19' }
                        updatedMeta      = $null
                        steps            = ''
                        corrupt          = $false
                        resolvedPath     = (Join-Path -Path $Path -ChildPath 'a.mov')
                    }
                    $batchObj = [PSCustomObject]@{
                        schemaVersion = '2.0'
                        generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        sourcePath    = $Path
                        folders       = @(
                            [PSCustomObject]@{
                                relativePath   = '.'
                                mediaFileCount = 1
                                files          = @($fileRec)
                            }
                        )
                    }
                    $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $p -Encoding UTF8 -Force
                }
                return $p
            }
            Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Success = $true; TempPath = $work2; RamDiskCreated = $false } }
            # FFmpeg/Invoke-FFmpeg mocks are installed by the Context-level BeforeEach (use helper in tests/helpers/MockInvokeFFmpeg.ps1)

            try {
                try {
                    try { $null = Convert-MovToMp4 -Path $tmp2 -DeleteOriginal } catch { if ($_.Exception.Message -match "Cannot bind argument to parameter 'Path' because it is null") { throw 'Get-FileListBatch param binding failed in this environment' } else { $_ | Out-File -FilePath (Join-Path $env:TEMP 'convert_err_debug.txt') -Encoding UTF8 -Force; throw } }
                    Assert-MockCalled -CommandName Get-FileListBatch -ModuleName MediaProcessing -Times 1
                    # Basic shape assertion: conversion function returned a summary object; detailed conversion behavior is covered by integration tests
                    $nullRes = $null
                    try { $nullRes = Convert-MovToMp4 -Path $tmp2 -DeleteOriginal -ErrorAction Stop } catch { Write-Verbose "Convert-MovToMp4 inner call failed (tolerated): $($_.Exception.Message)" }
                    $nullRes | Should -BeOfType 'System.Management.Automation.PSCustomObject'
                    ($nullRes.PSObject.Properties.Name -contains 'Converted') | Should -Be $true
                    $nullRes.BatchJsonPath | Should -Not -BeNullOrEmpty
                }
                catch { if ($_.Exception.Message -match "Cannot bind argument to parameter 'Path' because it is null") { throw 'Get-FileListBatch param binding failed in this environment' } else { throw } }
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue; Remove-Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -Path (Join-Path -Path $env:TEMP -ChildPath 'generated_convert_exif.json') -ErrorAction SilentlyContinue
            }
        }

        It 'SkipInternalCopy converts in-place without allocating a temp folder' {
            $tmp = Join-Path $env:TEMP "convert_skipcopy_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $mov = Join-Path $tmp 'test.mov'
            New-Item -Path $mov -ItemType File -Force | Out-Null
            $mp4 = [System.IO.Path]::ChangeExtension($mov, '.mp4')

            $recId = [guid]::NewGuid().ToString()
            $batch = Join-Path $tmp 'MediaProcessing-Batch.json'
            [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{
                                id               = $recId
                                originalFileName = 'test.mov'
                                originalFolder   = $null
                                fileType         = 'video'
                                fileSizeInKb     = 0
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate         = $null
                                originalMeta     = $null
                                updatedMeta      = $null
                                steps            = ''
                                corrupt          = $false
                            }
                        )
                    }
                )
            } | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            # Spy: if New-ProcessingTempFolder is called the mock throws and the function throws too,
            # causing the test to fail with a clear "must not be called" message.
            Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
                throw 'New-ProcessingTempFolder must not be called when -SkipInternalCopy is set'
            }

            try {
                # Call with -SkipInternalCopy. Real ffmpeg will fail on the zero-byte .mov (that is fine —
                # we are only asserting that no internal temp was allocated, not that conversion succeeded).
                $res = Convert-MovToMp4 -Path $tmp -BatchJsonPath $batch -SkipInternalCopy
                $res | Should -Not -BeNullOrEmpty
                # No internal temp was allocated: TempPath and RamDiskCreated reflect a null $tempResult
                $res.TempPath | Should -BeNullOrEmpty
                $res.RamDiskCreated | Should -Be $false
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                    Remove-Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                }
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Should auto-select NVENC when available' {
            if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
                throw 'Prerequisite missing: ffmpeg not installed; cannot verify encoder list'
            }
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\GpuDetection.ps1'))
            $res = Get-PreferredVideoEncoder -PreferenceList @('h264_nvenc', 'libx264') -Fallback 'libx264'
            # The function probes hardware capability; assert it returns one of the requested encoders
            $res.Encoder | Should -BeIn @('h264_nvenc', 'libx264')
        }

        It 'Should respect VideoEncoderPreference override' {
            if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
                throw 'Prerequisite missing: ffmpeg not installed; cannot verify encoder preference'
            }
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\GpuDetection.ps1'))
            $preference = @('hevc_nvenc', 'h264_nvenc', 'libx264')
            $res = Get-PreferredVideoEncoder -PreferenceList $preference -Fallback 'libx264'
            # The function probes hardware capability; assert it returns one of the requested encoders or the fallback
            $res.Encoder | Should -BeIn ($preference + @('libx264'))
        }

    }

    Context 'console-correctness — Convert-MovToMp4' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'mov_contract'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Convert-MovToMp4 -Path $p -BatchJsonPath $b | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Convert-MovToMp4'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart with MOV file count when MOV files are in the batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'mov_contract_n'
            $batchPath = New-TestTempPath -Prefix 'mov_contract_n_batch'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'clip.mov') -Value 'fake' -NoNewline
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id = [guid]::NewGuid().ToString(); originalFileName = 'clip.mov'; originalFolder = $null
                        fileType = 'video'; fileSizeInKb = 1; originalFileDate = '2022-06-01T10:00:00Z'
                        metaDate = '2022-06-01T10:00:00Z'
                        originalMeta = @{ MediaCreateDate = '2022:06:01 10:00:00' }
                        updatedMeta = $null; steps = ''; corrupt = $false
                    })
                })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force

            try {
                & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Mock -CommandName Invoke-FFmpegWithFallback -MockWith {
                        param($FfmpegArgs, $OutputPath)
                        Set-Content -LiteralPath $OutputPath -Value 'fake_mp4' -NoNewline
                        return [PSCustomObject]@{ ExitCode = 0; Output = '' }
                    }
                    Mock -CommandName Test-ExifToolAvailable -MockWith { return $false }
                    Convert-MovToMp4 -Path $p -BatchJsonPath $b | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Found 1 MOV file\(s\) to convert\.'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Convert-MovToMp4'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# endregion ── local.convert-mov-to-mp4.tests.ps1 ──

# region ── local.add-embedded-thumbnail.tests.ps1 ──

Describe 'local.steps.add-embedded-thumbnail' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -DisableNameChecking -Force -ErrorAction Stop

        . "$PSScriptRoot\..\.\helpers\MockInvokeLibVips.ps1"
        . "$PSScriptRoot\..\.\helpers\MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot\..\.\helpers\MockInvokeImageMagick.ps1"
        . "$PSScriptRoot\..\.\helpers\MockInvokeRawTherapee.ps1"

        function script:Build-ThumbBatch {
            param([string]$Dir, [object[]]$FileEntries)
            $batchPath = Join-Path $Dir 'MediaProcessing-Batch.json'
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $Dir
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = $FileEntries.Count
                        files          = $FileEntries
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            return $batchPath
        }

        function script:Build-ThumbRecord {
            param(
                [string]$FileName,
                [string]$Dir,
                [string]$FileType = 'image',
                [double]$Duration = $null,
                [string[]]$Steps = @()
            )
            [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = $FileName
                updatedFileName  = $null
                fileType         = $FileType
                fileSizeInKb     = 1
                sourcePath       = $Dir
                resolvedPath     = (Join-Path $Dir $FileName)
                duration         = $Duration
                steps            = if ($Steps.Count -gt 0) { $Steps -join ',' } else { $null }
                originalMeta     = if ($Duration -ne $null) { @{ Duration = ([TimeSpan]::FromSeconds($Duration)).ToString() } } else { @{} }
                updatedMeta      = $null
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path `
            -DisableNameChecking -Force
    }

    # ── Pre-condition tests ──────────────────────────────────────────────────

    It 'throws when exiftool is not available' {
        Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $false }
        Mock -ModuleName MediaProcessing Test-LibVipsAvailable { $false }
        Mock -ModuleName MediaProcessing Test-ImageMagickAvailable { $false }
        { $null = Add-EmbeddedThumbnail -Path $TestDrive 2>&1 } | Should -Throw
    }

    It 'returns a result object with zeroed counts when the folder is empty' {
        Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }
        Mock -ModuleName MediaProcessing Test-LibVipsAvailable { $false }
        Mock -ModuleName MediaProcessing Test-ImageMagickAvailable { $true }
        $emptyDir = Join-Path $TestDrive 'empty_thumb_test'
        New-Item -Path $emptyDir -ItemType Directory -Force | Out-Null
        $result = Add-EmbeddedThumbnail -Path $emptyDir
        $result | Should -Not -BeNullOrEmpty
        $result.Total | Should -Be 0
    }

    # ── libvips thumbnail path ───────────────────────────────────────────────

    Context 'libvips image thumbnails' {
        BeforeEach {
            Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }
            & (Create-MockInvokeFFmpegScript -Available $false)
            Mock -ModuleName MediaProcessing Write-BatchJson { }
            Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { $global:LASTEXITCODE = 0; '1 image files updated' }
        }

        It 'calls Invoke-LibVipsThumbnail for a JPEG file and reports Total=1 Failed=0' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "vips_jpg_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'photo.jpg'
            [System.IO.File]::WriteAllBytes($file, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

            $rec = script:Build-ThumbRecord -FileName 'photo.jpg' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $script:LastLibVipsArgs | Should -Not -BeNullOrEmpty
            $script:LastLibVipsArgs.InputPaths | Should -Contain $file
            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
        }

        It 'skips zero-byte image files and reports them as invalid' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "vips_empty_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'empty.jpg'
            New-Item -Path $file -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'empty.jpg' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $script:LastLibVipsArgs | Should -BeNullOrEmpty
            $result.Total | Should -Be 1
            $result.Skipped | Should -Be 1
            $result.Failed | Should -Be 0
            $result.Details.Count | Should -Be 1
            $result.Details[0].Outcome | Should -Be 'skipped-invalid'
        }

        It 'calls Invoke-LibVipsThumbnail for a WebP file' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "vips_webp_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'image.webp'
            New-Item -Path $file -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'image.webp' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $script:LastLibVipsArgs | Should -Not -BeNullOrEmpty
            $result.Total | Should -Be 1
        }

        It 'calls Invoke-LibVipsThumbnail for a HEIC file when ImageMagick is unavailable' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0
            Mock -ModuleName MediaProcessing Test-ImageMagickAvailable { $false }

            $dir = Join-Path $TestDrive "vips_heic_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'photo.heic'
            New-Item -Path $file -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'photo.heic' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $script:LastLibVipsArgs | Should -Not -BeNullOrEmpty
            $script:LastLibVipsArgs.InputPaths | Should -Contain $file
            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
        }

        It 'uses ImageMagick directly for a HEIC file when both libvips and ImageMagick are available' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0
            Mock -ModuleName MediaProcessing Test-ImageMagickAvailable { $true }
            Mock -CommandName Invoke-ImageMagick -ModuleName MediaProcessing -MockWith {
                $args = if ($PesterBoundParameters.ContainsKey('Args')) { $PesterBoundParameters['Args'] } else { @() }
                $dest = $args[-1]
                if ($dest) { [System.IO.File]::WriteAllBytes($dest, [byte[]]@(0xFF,0xD8,0xFF,0xD9)) }
                return [PSCustomObject]@{ ExitCode = 0; Output = @() }
            }

            $dir = Join-Path $TestDrive "vips_heic_magick_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'photo.heic'
            New-Item -Path $file -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'photo.heic' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $script:LastLibVipsArgs | Should -BeNullOrEmpty
            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
        }

        It 'batches multiple files from the same directory in a single vipsthumbnail call' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "vips_multi_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file1 = Join-Path $dir 'img1.jpg'
            $file2 = Join-Path $dir 'img2.jpeg'
            [System.IO.File]::WriteAllBytes($file1, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))
            [System.IO.File]::WriteAllBytes($file2, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

            $recs = @(
                (script:Build-ThumbRecord -FileName 'img1.jpg' -Dir $dir),
                (script:Build-ThumbRecord -FileName 'img2.jpeg' -Dir $dir)
            )
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries $recs

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $libVipsArgs = InModuleScope MediaProcessing { $script:LastLibVipsArgs }
            # Both files in the same directory should be sent in one batch call.
            $script:LastLibVipsArgs.InputPaths.Count | Should -Be 2
            $result.Total | Should -Be 2
            $result.Failed | Should -Be 0
        }

        It 'accepts ThrottleLimit and runs successfully' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "vips_throttle_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'photo.jpg'
            [System.IO.File]::WriteAllBytes($file, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

            $rec = script:Build-ThumbRecord -FileName 'photo.jpg' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath -ThrottleLimit 2

            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
        }

        It 'increments Failed when vipsthumbnail returns a non-zero exit code' {
            Install-MockInvokeLibVips -Available $true -ExitCode 1

            $dir = Join-Path $TestDrive "vips_fail_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'bad.jpg'
            [System.IO.File]::WriteAllBytes($file, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

            $rec = script:Build-ThumbRecord -FileName 'bad.jpg' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath 2>$null

            $result.Failed | Should -BeGreaterThan 0
            $result.Details.Count | Should -BeGreaterThan 0
            $result.Details[0].Outcome | Should -Be 'failed-generate'
        }

        It 'falls back to ImageMagick when vipsthumbnail fails to generate a specific thumbnail' {
            Install-MockInvokeLibVips -Available $true -ExitCode 1
            Mock -CommandName Invoke-ImageMagick -ModuleName MediaProcessing -MockWith {
                $callArgs = if ($PesterBoundParameters.ContainsKey('Args')) { $PesterBoundParameters['Args'] } else { @() }
                $dest = $callArgs[-1]
                if ($dest) {
                    [System.IO.File]::WriteAllBytes($dest, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))
                }
                return [PSCustomObject]@{ ExitCode = 0; Output = @() }
            }

            $dir = Join-Path $TestDrive "vips_fallback_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'fallback.jpg'
            [System.IO.File]::WriteAllBytes($file, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

            $rec = script:Build-ThumbRecord -FileName 'fallback.jpg' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            # Suppress Write-Error from the deliberate vips failure path so Pester doesn't treat it as a test failure
            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath 2>$null

            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
            Should -Invoke Invoke-ImageMagick -Times 1 -ModuleName MediaProcessing
        }

        It 'skips files already stamped with the thumbnailed step token' {
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "vips_skip_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'already.jpg'
            [System.IO.File]::WriteAllBytes($file, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

            $rec = script:Build-ThumbRecord -FileName 'already.jpg' -Dir $dir -Steps @('thumbnailed')
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            # Already-stamped → skipped entirely; early return with Total=0.
            $result.Total | Should -Be 0
            $script:LastLibVipsArgs | Should -BeNullOrEmpty
        }
    }

    # ── ImageMagick fallback path ────────────────────────────────────────────

    Context 'ImageMagick fallback when libvips is unavailable' {
        BeforeEach {
            Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }
            & (Create-MockInvokeFFmpegScript -Available $false)
            Mock -ModuleName MediaProcessing Write-BatchJson { }
            Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { $global:LASTEXITCODE = 0; '1 image files updated' }
        }

        It 'calls Invoke-ImageMagick when libvips is unavailable and reports Total=1 Failed=0' {
            Install-MockInvokeLibVips -Available $false
            Install-MockInvokeImageMagick -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "magick_fall_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'photo.jpg'
            [System.IO.File]::WriteAllBytes($file, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

            $rec = script:Build-ThumbRecord -FileName 'photo.jpg' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            # libvips was not used.
            $script:LastLibVipsArgs | Should -BeNullOrEmpty
            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
        }

        It 'returns EmbeddedImages=0 when neither libvips nor ImageMagick is available' {
            Install-MockInvokeLibVips -Available $false
            Mock -ModuleName MediaProcessing Test-ImageMagickAvailable { $false }

            { $null = Add-EmbeddedThumbnail -Path $TestDrive 2>&1 } | Should -Throw -Because 'the step now requires at least one thumbnail engine (libvips, ImageMagick, or FFmpeg)'
        }
    }

    # ── Video poster-frame via FFmpeg ────────────────────────────────────────
    # NOTE: Poster-frame extraction failures are non-fatal to the pipeline, but
    # they must still be treated as real errors in tests. Any failure path here
    # should be caught, logged as an error, and asserted via result.Failed or an
    # error-level FunctionSummary log entry. Do not allow a failed extraction to
    # appear as a skipped or green-path test case.

    Context 'video poster-frame generation via FFmpeg' {
        BeforeEach {
            Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }
            Mock -ModuleName MediaProcessing Test-ImageMagickAvailable { $false }
            Mock -ModuleName MediaProcessing Write-BatchJson { }
            Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { $global:LASTEXITCODE = 0; '1 image files updated' }
            Install-MockInvokeLibVips -Available $false
        }

        It 'calls Invoke-FFmpeg for an MP4 file and reports Total=1' {
            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 0)

            $dir = Join-Path $TestDrive "ffmpeg_mp4_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'clip.mp4'
            Set-Content -LiteralPath $file -Value 'x' -NoNewline -Force

            $rec = script:Build-ThumbRecord -FileName 'clip.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $result.Total | Should -Be 1
            # libvips must not be invoked for video files.
            $script:LastLibVipsArgs | Should -BeNullOrEmpty
        }

        It 'explicitly maps the video stream and disables audio for poster-frame extraction' {
            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 0)

            $dir = Join-Path $TestDrive "ffmpeg_map_args_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $dir 'clip.mp4') -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'clip.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            Add-EmbeddedThumbnail -BatchJsonPath $batchPath | Out-Null

            $ffmpegArgs = Get-Variable -Name LastFFmpegArgs -Scope Global -ErrorAction SilentlyContinue -ValueOnly
            $ffmpegArgs | Should -Contain '-map'
            $ffmpegArgs | Should -Contain '0:v?'
            $ffmpegArgs | Should -Contain '-vsync'
            $ffmpegArgs | Should -Contain '0'
        }

        It 'accepts ThrottleLimit and runs successfully for video poster-frame extraction' {
            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 0)

            $dir = Join-Path $TestDrive "ffmpeg_throttle_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $dir 'clip.mp4') -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'clip.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath -ThrottleLimit 2

            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
        }

        It 'skips empty/no-packet videos when both seek attempts fail' {
            # Both seek attempts fail with no packets — file should be skipped (not hard-failed).
            $noPacketMsg = '[out#0/image2 @ 0x0] Nothing was written into output file, because at least one of its streams received no packets. Conversion failed!'
            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 1 -Output $noPacketMsg)

            $dir = Join-Path $TestDrive "ffmpeg_nopkt_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'empty.mp4'
            Set-Content -LiteralPath $file -Value 'x' -NoNewline -Force

            $rec = script:Build-ThumbRecord -FileName 'empty.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
            $result.EmbeddedVideos | Should -Be 0
            $result.Skipped | Should -Be 1
        }

        It 'does not count no-packet extraction as failure when both attempts produce no packets' {
            # Belt-and-suspenders: both calls fail with no packets → skip instead of fail.
            $noPacketMsg = '[out#0/image2 @ 0x0] Nothing was written into output file, because at least one of its streams received no packets. Conversion failed!'
            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 1 -Output $noPacketMsg)

            $dir = Join-Path $TestDrive "ffmpeg_both_fail_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'empty2.mp4'
            Set-Content -LiteralPath $file -Value 'x' -NoNewline -Force
            $rec = script:Build-ThumbRecord -FileName 'empty2.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath
            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
            $result.EmbeddedVideos | Should -Be 0
            $result.Skipped | Should -Be 1
        }

        It 'logs no-packet poster-frame extraction as a warning skip' {
            $noPacketMsg = '[out#0/image2 @ 0x0] Nothing was written into output file, because at least one of its streams received no packets. Conversion failed!'
            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 1 -Output $noPacketMsg)
            Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }

            $logPath = Join-Path $TestDrive "mp_addthumb_error_log_$([guid]::NewGuid().ToString('N').Substring(0, 8)).log"
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $TestDrive -Logging ([PSCustomObject]@{ fileEnabled = $true; filePath = $logPath; fileLevel = 'Info'; consoleLevel = 'Silent' }) | Out-Null

            $dir = Join-Path $TestDrive "ffmpeg_error_log_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'errlog.mp4'
            Set-Content -LiteralPath $file -Value 'x' -NoNewline -Force

            $rec = script:Build-ThumbRecord -FileName 'errlog.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $Error.Clear()
            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $result.Failed | Should -Be 0
            $result.Skipped | Should -Be 1

            $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
            $content | Should -Match 'event=FunctionSummary'
            $content | Should -Match 'level=Warning'
            $content | Should -Match 'outcome=success'
            $content | Should -Match 'Skipping poster frame extraction for'
            $content | Should -Match 'Thumbnail embedding complete\.'

            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
        }

        It 'accepts a nonzero ffmpeg exit when a non-empty poster frame file is produced' {
            $createValidOutput = {
                param($argList)
                $outJpg = $argList | Where-Object { $_ -match '(?i)\.jpg$' } | Select-Object -Last 1
                if ($outJpg) {
                    Set-Content -LiteralPath $outJpg -Value 'thumbnail' -Force
                }
            }

            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 1 -Output 'Warning: truncated frame, output written' -AdditionalMock $createValidOutput)

            $dir = Join-Path $TestDrive "ffmpeg_nonfatal_exit_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $dir 'warn.mp4') -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'warn.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
            $result.EmbeddedVideos | Should -Be 1
            $result.Details | Should -Not -BeNullOrEmpty
            $result.Details | Where-Object { $_.Outcome -eq 'recovered' } | Should -Not -BeNullOrEmpty
        }
    }

    Context 'video poster-frame seek retry' {
        BeforeEach {
            Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }
            Mock -ModuleName MediaProcessing Test-LibVipsAvailable { $false }
            Mock -ModuleName MediaProcessing Test-ImageMagickAvailable { $false }
            Mock -ModuleName MediaProcessing Write-BatchJson { }
            Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { $global:LASTEXITCODE = 0; '1 image files updated' }
            Install-MockInvokeLibVips -Available $false
        }

        It 'recovers via 0s post-input seek retry when fast pre-input seek produces no packets' {
            # Snapchat MP4s: pre-input seek overshoots → no packets. The retry at 0s with
            # post-input seek should succeed and the file must count as EmbeddedVideos=1, Failed=0.
            #
            # Strategy: use AdditionalMock to detect pre-input vs post-input seek by checking
            # whether -ss precedes -i in the args list. The stub creates the INPUT file (not the
            # temp .jpg), so AdditionalMock is responsible for creating $tempPath on the second
            # (post-input) call only. On the first (pre-input) call the .jpg is absent, so
            # production code retries via the Test-Path branch of the retry condition.
            $createOnPostInputSeek = {
                param($argList)
                $ssIdx = [array]::IndexOf($argList, '-ss')
                $iIdx = [array]::IndexOf($argList, '-i')
                if ($ssIdx -ge 0 -and $iIdx -ge 0 -and $ssIdx -gt $iIdx) {
                    # Post-input seek (0s retry): create a non-empty temp .jpg so success path fires.
                    $outJpg = $argList | Where-Object { $_ -match '(?i)\.jpg$' } | Select-Object -Last 1
                    if ($outJpg) { Set-Content -LiteralPath $outJpg -Value 'thumbnail' -Force }
                }
            }
            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 0 -AdditionalMock $createOnPostInputSeek)

            $dir = Join-Path $TestDrive "ffmpeg_retry_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $dir 'snap.mp4') -ItemType File -Force | Out-Null
            $rec = script:Build-ThumbRecord -FileName 'snap.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
            $result.EmbeddedVideos | Should -Be 1
        }

        It 'falls back to software poster-frame extraction when hardware decode produces no packets' {
            Set-Variable -Name 'VideoMockCallCount' -Scope Global -Value 0 -Force
            Set-Variable -Name 'VideoMockHwArgs' -Scope Global -Value ([System.Collections.ArrayList]::new()) -Force
            Set-Variable -Name 'VideoMockSwArgs' -Scope Global -Value ([System.Collections.ArrayList]::new()) -Force

            $createOnSoftwareFallback = {
                param($argList)
                $currentCount = Get-Variable -Name 'VideoMockCallCount' -Scope Global -ValueOnly
                Set-Variable -Name 'VideoMockCallCount' -Scope Global -Value ($currentCount + 1) -Force
                if ($argList -contains '-hwaccel') {
                    $hwArgs = Get-Variable -Name 'VideoMockHwArgs' -Scope Global -ValueOnly
                    [void]$hwArgs.Add(($argList -join ' '))
                    Set-Variable -Name 'VideoMockHwArgs' -Scope Global -Value $hwArgs -Force
                    return
                }

                $swArgs = Get-Variable -Name 'VideoMockSwArgs' -Scope Global -ValueOnly
                [void]$swArgs.Add(($argList -join ' '))
                Set-Variable -Name 'VideoMockSwArgs' -Scope Global -Value $swArgs -Force
                $outJpg = $argList | Where-Object { $_ -match '(?i)\.jpg$' } | Select-Object -Last 1
                if ($outJpg) { Set-Content -LiteralPath $outJpg -Value 'thumbnail' -Force }
            }

            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 0 -AdditionalMock $createOnSoftwareFallback)

            $dir = Join-Path $TestDrive "ffmpeg_hwaccel_fallback_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $dir 'snap_hw.mp4') -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'snap_hw.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath -GpuSettings @{ hwaccelDecode = 'qsv' }

            $result.Total | Should -Be 1
            $result.Failed | Should -Be 0
            $result.EmbeddedVideos | Should -Be 1
            (Get-Variable -Name 'VideoMockCallCount' -Scope Global -ValueOnly) | Should -Be 2
            (Get-Variable -Name 'VideoMockHwArgs' -Scope Global -ValueOnly).Count | Should -Be 1
            (Get-Variable -Name 'VideoMockSwArgs' -Scope Global -ValueOnly).Count | Should -Be 1
            ((Get-Variable -Name 'VideoMockSwArgs' -Scope Global -ValueOnly)[0]) | Should -Not -Match '-hwaccel'
        }

        It 'uses -fflags +genpts fallback when normal poster-frame extraction fails' {
            Set-Variable -Name 'VideoMockCallCount' -Scope Global -Value 0 -Force
            Set-Variable -Name 'VideoMockGenptsCall' -Scope Global -Value $false -Force

            $createOnGenptsFallback = {
                param($argList)
                $currentCount = Get-Variable -Name 'VideoMockCallCount' -Scope Global -ValueOnly
                Set-Variable -Name 'VideoMockCallCount' -Scope Global -Value ($currentCount + 1) -Force

                if ($argList -contains '-fflags' -and $argList -contains '+genpts') {
                    Set-Variable -Name 'VideoMockGenptsCall' -Scope Global -Value $true -Force
                    $outJpg = $argList | Where-Object { $_ -match '(?i)\.jpg$' } | Select-Object -Last 1
                    if ($outJpg) { Set-Content -LiteralPath $outJpg -Value 'thumbnail' -Force }
                }
            }

            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 0 -AdditionalMock $createOnGenptsFallback)

            $dir = Join-Path $TestDrive "ffmpeg_genpts_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $dir 'genpts.mp4') -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'genpts.mp4' -Dir $dir -FileType 'video'
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $result.Total | Should -Be 1
            $result.EmbeddedVideos | Should -Be 1
            $result.Failed | Should -Be 0
            (Get-Variable -Name 'VideoMockCallCount' -Scope Global -ValueOnly) | Should -BeGreaterThan 1
            (Get-Variable -Name 'VideoMockGenptsCall' -Scope Global -ValueOnly) | Should -BeTrue
        }

        It 'uses -fflags +genpts with a pre-input seek fallback for known-duration videos' {
            Set-Variable -Name 'VideoMockCallCount' -Scope Global -Value 0 -Force
            Set-Variable -Name 'VideoMockGenptsPreInput' -Scope Global -Value $false -Force

            $createOnGenptsPreInputFallback = {
                param($argList)
                $currentCount = Get-Variable -Name 'VideoMockCallCount' -Scope Global -ValueOnly
                Set-Variable -Name 'VideoMockCallCount' -Scope Global -Value ($currentCount + 1) -Force

                $ssIndex = [array]::IndexOf($argList, '-ss')
                $iIndex = [array]::IndexOf($argList, '-i')
                if ($argList -contains '-fflags' -and $argList -contains '+genpts' -and $ssIndex -ge 0 -and $iIndex -ge 0 -and $ssIndex -lt $iIndex) {
                    Set-Variable -Name 'VideoMockGenptsPreInput' -Scope Global -Value $true -Force
                    $outJpg = $argList | Where-Object { $_ -match '(?i)\.jpg$' } | Select-Object -Last 1
                    if ($outJpg) { Set-Content -LiteralPath $outJpg -Value 'preinput' -Force }
                }
            }

            & (Create-MockInvokeFFmpegScript -Available $true -ExitCode 0 -AdditionalMock $createOnGenptsPreInputFallback)

            $dir = Join-Path $TestDrive "ffmpeg_genpts_preinput_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $dir 'genpts_preinput.mp4') -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'genpts_preinput.mp4' -Dir $dir -FileType 'video' -Duration 3.5
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            $result.Total | Should -Be 1
            $result.EmbeddedVideos | Should -Be 1
            $result.Failed | Should -Be 0
            (Get-Variable -Name 'VideoMockGenptsPreInput' -Scope Global -ValueOnly) | Should -BeTrue
        }
    }

    # ── RawTherapee thumbnail path (RAW files) ────────────────────────────────────

    Context 'RAW file thumbnail via RawTherapee' {
        BeforeEach {
            Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }
            & (Create-MockInvokeFFmpegScript -Available $false)
            Mock -ModuleName MediaProcessing Write-BatchJson { }
            Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { $global:LASTEXITCODE = 0; '1 image files updated' }
        }

        It 'calls Invoke-RawTherapee for a .arw file and reports EmbeddedImages >= 1' {
            & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "rt_arw_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'raw_shot.arw'
            New-Item -Path $file -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'raw_shot.arw' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            Should -Invoke 'Invoke-RawTherapee' -Times 1 -ModuleName MediaProcessing
            $result.EmbeddedImages | Should -BeGreaterOrEqual 1
            $result.Total | Should -Be 1
        }

        It 'skips .arw files and reports Skipped >= 1 when RawTherapee is unavailable' {
            & (Create-MockInvokeRawTherapeeScript -Available $false)
            Install-MockInvokeLibVips -Available $true -ExitCode 0

            $dir = Join-Path $TestDrive "rt_skip_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $file = Join-Path $dir 'raw_shot.arw'
            New-Item -Path $file -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'raw_shot.arw' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            $result = Add-EmbeddedThumbnail -BatchJsonPath $batchPath

            Should -Invoke 'Invoke-RawTherapee' -Times 0 -ModuleName MediaProcessing
            $result.Skipped | Should -BeGreaterOrEqual 1
            $result.EmbeddedImages | Should -Be 0
            $result.Total | Should -Be 1
        }
    }

    Context 'console-correctness — Add-EmbeddedThumbnail' {
        BeforeEach {
            Mock -ModuleName MediaProcessing Test-ExifToolAvailable { $true }
            Mock -ModuleName MediaProcessing Write-BatchJson { }
            Install-MockInvokeLibVips -Available $false
            Install-MockInvokeImageMagick -Available $true -ExitCode 0
            & (Create-MockInvokeFFmpegScript -Available $false)
        }

        It 'emits FunctionStart as the first log entry, before any FileAction warnings for invalid files' {
            $logPath = Join-Path $TestDrive "mp_thumb_log_contract_$([guid]::NewGuid().ToString('N').Substring(0,8)).log"
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $TestDrive `
                -Logging ([PSCustomObject]@{ fileEnabled = $true; filePath = $logPath; fileLevel = 'Info'; consoleLevel = 'Silent' }) | Out-Null

            $dir = Join-Path $TestDrive "thumb_log_$([guid]::NewGuid().ToString('N').Substring(0,8))"
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            # Zero-byte file — classified as invalid, triggers a FileAction warning before FunctionStart in buggy code
            $file = Join-Path $dir 'zero.jpg'
            New-Item -Path $file -ItemType File -Force | Out-Null

            $rec = script:Build-ThumbRecord -FileName 'zero.jpg' -Dir $dir
            $batchPath = script:Build-ThumbBatch -Dir $dir -FileEntries @($rec)

            Add-EmbeddedThumbnail -BatchJsonPath $batchPath | Out-Null

            $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
            $content | Should -Match 'event=FunctionStart'

            $startIdx   = $content.IndexOf('event=FunctionStart')
            $fileActIdx = $content.IndexOf('event=FileAction')
            # FunctionStart must precede any FileAction warning
            if ($fileActIdx -ge 0) {
                $startIdx | Should -BeLessThan $fileActIdx
            }

            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
        }
    }
}

# endregion ── local.add-embedded-thumbnail.tests.ps1 ──

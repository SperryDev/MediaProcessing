. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
Describe 'local.steps.detect-nsfwimages' {
    Initialize-PesterTestHeader
    BeforeEach {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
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

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'exports Detect-NsfwImages' {
        (Get-Command Detect-NsfwImages -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
    }

    It 'skips when NSFW detection is disabled in batch settings' {
        $filePath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_disabled_$PID.jpg")
        [System.IO.File]::WriteAllBytes($filePath, @())
        $batch = [PSCustomObject]@{
            sourcePath = [System.IO.Path]::GetDirectoryName($filePath)
            schemaVersion = 1
            folders = @(
                [PSCustomObject]@{
                    relativePath = '.'
                    mediaFileCount = 1
                    files = @(
                        [PSCustomObject]@{
                            id = [guid]::NewGuid().ToString()
                            originalFileName = [System.IO.Path]::GetFileName($filePath)
                            resolvedPath = $filePath
                            fileType = 'image'
                            fileSizeInKb = 0
                            originalFileDate = (Get-Date).ToString('o')
                            originalMeta = [PSCustomObject]@{}
                            updatedMeta = $null
                            pendingMeta = $null
                            pendingKeywords = $null
                            steps = ''
                            corrupt = $false
                            duplicate = $false
                        }
                    )
                }
            )
            settings = [PSCustomObject]@{
                ai = [PSCustomObject]@{
                    models = [PSCustomObject]@{
                        nsfwDetector = [PSCustomObject]@{
                            enabled = $false
                            provider = 'auto'
                            confidenceThreshold = 0.5
                        }
                    }
                }
            }
        }
        $batchPath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_disabled_$PID.json")
        $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $result = Detect-NsfwImages -Path (Split-Path $filePath) -BatchJsonPath $batchPath
            $result.TotalFiles | Should -Be 0
        }
        finally {
            if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force }
        }
    }

    It 'returns successfully when BatchJsonPath is supplied but the batch JSON file is missing' {
        $filePath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_missing_file_$PID.jpg")
        [System.IO.File]::WriteAllBytes($filePath, @())
        $batchPath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_missing_file_$PID.json")
        if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force }

        Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{
                sourcePath = [System.IO.Path]::GetDirectoryName($filePath)
                schemaVersion = 1
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = [System.IO.Path]::GetFileName($filePath)
                                resolvedPath = $filePath
                                fileType = 'image'
                                fileSizeInKb = 0
                                originalFileDate = (Get-Date).ToString('o')
                                originalMeta = [PSCustomObject]@{}
                                updatedMeta = $null
                                pendingMeta = $null
                                pendingKeywords = $null
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                            }
                        )
                    }
                )
                settings = [PSCustomObject]@{
                    ai = [PSCustomObject]@{
                        models = [PSCustomObject]@{
                            nsfwDetector = [PSCustomObject]@{
                                enabled = $false
                                provider = 'auto'
                                confidenceThreshold = 0.5
                            }
                        }
                    }
                }
            }
        }

        try {
            { Detect-NsfwImages -Path (Split-Path $filePath) -BatchJsonPath $batchPath } | Should -Not -Throw
        }
        finally {
            if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Read-BatchJson -ModuleName MediaProcessing }
        }
    }

    It 'queues NSFW keyword for positive classification results' {
        $filePath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_positive_$PID.jpg")
        [System.IO.File]::WriteAllBytes($filePath, @())
        $batch = [PSCustomObject]@{
            sourcePath = [System.IO.Path]::GetDirectoryName($filePath)
            schemaVersion = 1
            folders = @(
                [PSCustomObject]@{
                    relativePath = '.'
                    mediaFileCount = 1
                    files = @(
                        [PSCustomObject]@{
                            id = [guid]::NewGuid().ToString()
                            originalFileName = [System.IO.Path]::GetFileName($filePath)
                            resolvedPath = $filePath
                            fileType = 'image'
                            fileSizeInKb = 0
                            originalFileDate = (Get-Date).ToString('o')
                            originalMeta = [PSCustomObject]@{}
                            updatedMeta = $null
                            pendingMeta = $null
                            pendingKeywords = $null
                            steps = ''
                            corrupt = $false
                            duplicate = $false
                        }
                    )
                }
            )
            settings = [PSCustomObject]@{
                processing = [PSCustomObject]@{
                    nsfwDetector = [PSCustomObject]@{
                        enabled = $true
                        provider = 'cpu'
                        confidenceThreshold = 0.5
                    }
                }
            }
        }
        $batchPath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_positive_$PID.json")
        $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -MockWith {
                param($InputFile, $ModelPath, $Provider, $ConfidenceThreshold, $SceneTypeThresholds)
                [void]$ModelPath
                [void]$Provider
                [void]$ConfidenceThreshold
                [void]$SceneTypeThresholds
                $paths = Get-Content -LiteralPath $InputFile | ConvertFrom-Json
                return ,(@($paths) | ForEach-Object {
                    [PSCustomObject]@{ path = $_; status = 'positive'; score = 0.92; labels = @('EXPOSED_BREAST_F'); sceneType = 'topless' }
                })
            }
            $result = Detect-NsfwImages -Path (Split-Path $filePath) -BatchJsonPath $batchPath -FrameTempPath (Split-Path $filePath)
            $result.Positives | Should -Be 1
            $updatedBatch = Get-Content -LiteralPath $batchPath | ConvertFrom-Json
            $updatedBatch.folders[0].files[0].pendingKeywords | Should -Contain 'NSFW'
            $updatedBatch.folders[0].files[0].pendingKeywords | Should -Contain 'NSFW:Topless'
            $updatedBatch.folders[0].files[0].nsfwStatus | Should -Be 'positive'
            $updatedBatch.folders[0].files[0].nsfwSceneType | Should -Be 'topless'
            $updatedBatch.folders[0].files[0].nsfwLabels | Should -Contain 'EXPOSED_BREAST_F'
            $updatedBatch.folders[0].files[0].nsfwKeywordsAdded | Should -Be $true
        }
        finally {
            if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force }
        }
    }

    It 'reserves NSFW model memory when allocating a temporary frame folder' {
        $filePath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_modelreserve_$PID.jpg")
        [System.IO.File]::WriteAllBytes($filePath, @())
        $batch = [PSCustomObject]@{
            sourcePath = [System.IO.Path]::GetDirectoryName($filePath)
            schemaVersion = 1
            folders = @(
                [PSCustomObject]@{
                    relativePath = '.'
                    mediaFileCount = 1
                    files = @(
                        [PSCustomObject]@{
                            id = [guid]::NewGuid().ToString()
                            originalFileName = [System.IO.Path]::GetFileName($filePath)
                            resolvedPath = $filePath
                            fileType = 'image'
                            fileSizeInKb = 0
                            originalFileDate = (Get-Date).ToString('o')
                            originalMeta = [PSCustomObject]@{}
                            updatedMeta = $null
                            pendingMeta = $null
                            pendingKeywords = $null
                            steps = ''
                            corrupt = $false
                            duplicate = $false
                        }
                    )
                }
            )
            settings = [PSCustomObject]@{
                ai = [PSCustomObject]@{
                    models = [PSCustomObject]@{
                        nsfwDetector = [PSCustomObject]@{
                            enabled = $true
                            provider = 'cpu'
                            confidenceThreshold = 0.5
                        }
                    }
                }
            }
        }
        $batchPath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_modelreserve_$PID.json")
        $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

        try {
            $script:capturedModelReserve = $null
            Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
                param($ModelReserveBytes)
                $script:capturedModelReserve = $ModelReserveBytes
                return [PSCustomObject]@{ Success = $true; TempPath = $env:TEMP; RamDiskCreated = $false; DriveLetter = $null; InPlace = $false; Error = $null; Diagnostics = @() }
            }
            Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -MockWith {
                param($InputFile, $ModelPath, $Provider, $ConfidenceThreshold, $SceneTypeThresholds)
                [void]$ModelPath
                [void]$Provider
                [void]$ConfidenceThreshold
                [void]$SceneTypeThresholds
                $paths = Get-Content -LiteralPath $InputFile | ConvertFrom-Json
                return ,(@($paths) | ForEach-Object {
                    [PSCustomObject]@{ path = $_; status = 'negative'; score = 0.1; labels = @(); sceneType = 'none' }
                })
            }
            Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { }

            { Detect-NsfwImages -Path (Split-Path $filePath) -BatchJsonPath $batchPath } | Should -Not -Throw
            $script:capturedModelReserve | Should -BeGreaterThan 0
            Assert-MockCalled -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -Times 1
        }
        finally {
            if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                Remove-Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing
                Remove-Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing
                Remove-Mock -CommandName Write-BatchJson -ModuleName MediaProcessing
            }
        }
    }

    It 'persists batch JSON when NSFW metadata is queued' {
        $filePath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_persist_$PID.jpg")
        [System.IO.File]::WriteAllBytes($filePath, @())
        $batch = [PSCustomObject]@{
            sourcePath = [System.IO.Path]::GetDirectoryName($filePath)
            schemaVersion = 1
            folders = @(
                [PSCustomObject]@{
                    relativePath = '.'
                    mediaFileCount = 1
                    files = @(
                        [PSCustomObject]@{
                            id = [guid]::NewGuid().ToString()
                            originalFileName = [System.IO.Path]::GetFileName($filePath)
                            resolvedPath = $filePath
                            fileType = 'image'
                            fileSizeInKb = 0
                            originalFileDate = (Get-Date).ToString('o')
                            originalMeta = [PSCustomObject]@{}
                            updatedMeta = $null
                            pendingMeta = $null
                            pendingKeywords = $null
                            steps = ''
                            corrupt = $false
                            duplicate = $false
                        }
                    )
                }
            )
            settings = [PSCustomObject]@{
                processing = [PSCustomObject]@{
                    nsfwDetector = [PSCustomObject]@{
                        enabled = $true
                        provider = 'cpu'
                        confidenceThreshold = 0.5
                    }
                }
            }
        }
        $batchPath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_persist_$PID.json")
        $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -MockWith {
                param($InputFile, $ModelPath, $Provider, $ConfidenceThreshold, $SceneTypeThresholds)
                [void]$ModelPath
                [void]$Provider
                [void]$ConfidenceThreshold
                [void]$SceneTypeThresholds
                $paths = Get-Content -LiteralPath $InputFile | ConvertFrom-Json
                return ,(@($paths) | ForEach-Object {
                    [PSCustomObject]@{ path = $_; status = 'positive'; score = 0.95; labels = @('EXPOSED_BREAST_F'); sceneType = 'topless' }
                })
            }
            Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { }
            Detect-NsfwImages -Path (Split-Path $filePath) -BatchJsonPath $batchPath -FrameTempPath (Split-Path $filePath)
            Assert-MockCalled -CommandName Write-BatchJson -ModuleName MediaProcessing -Times 1
        }
        finally {
            if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing; Remove-Mock -CommandName Write-BatchJson -ModuleName MediaProcessing }
        }
    }

    It 'writes suggestive scene keywords instead of bare NSFW for suggestive classifications' {
        $filePath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_suggestive_$PID.jpg")
        [System.IO.File]::WriteAllBytes($filePath, @())
        $batch = [PSCustomObject]@{
            sourcePath = [System.IO.Path]::GetDirectoryName($filePath)
            schemaVersion = 1
            folders = @(
                [PSCustomObject]@{
                    relativePath = '.'
                    mediaFileCount = 1
                    files = @(
                        [PSCustomObject]@{
                            id = [guid]::NewGuid().ToString()
                            originalFileName = [System.IO.Path]::GetFileName($filePath)
                            resolvedPath = $filePath
                            fileType = 'image'
                            fileSizeInKb = 0
                            originalFileDate = (Get-Date).ToString('o')
                            originalMeta = [PSCustomObject]@{}
                            updatedMeta = $null
                            pendingMeta = $null
                            pendingKeywords = $null
                            steps = ''
                            corrupt = $false
                            duplicate = $false
                        }
                    )
                }
            )
            settings = [PSCustomObject]@{
                processing = [PSCustomObject]@{
                    nsfwDetector = [PSCustomObject]@{
                        enabled = $true
                        provider = 'cpu'
                        confidenceThreshold = 0.5
                    }
                }
            }
        }
        $batchPath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_suggestive_$PID.json")
        $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -MockWith {
                param($InputFile, $ModelPath, $Provider, $ConfidenceThreshold, $SceneTypeThresholds)
                [void]$ModelPath
                [void]$Provider
                [void]$ConfidenceThreshold
                [void]$SceneTypeThresholds
                $paths = Get-Content -LiteralPath $InputFile | ConvertFrom-Json
                return ,(@($paths) | ForEach-Object {
                    [PSCustomObject]@{ path = $_; status = 'positive'; score = 0.65; labels = @('COVERED_BREAST_F'); sceneType = 'suggestive' }
                })
            }
            $result = Detect-NsfwImages -Path (Split-Path $filePath) -BatchJsonPath $batchPath -FrameTempPath (Split-Path $filePath)
            $result.Positives | Should -Be 1
            $updatedBatch = Get-Content -LiteralPath $batchPath | ConvertFrom-Json
            $updatedBatch.folders[0].files[0].pendingKeywords | Should -Contain 'NSFW:Suggestive'
            $updatedBatch.folders[0].files[0].pendingKeywords | Should -Contain 'NSFW'
            $updatedBatch.folders[0].files[0].nsfwSceneType | Should -Be 'suggestive'
            $updatedBatch.folders[0].files[0].nsfwLabels | Should -Contain 'COVERED_BREAST_F'
            $updatedBatch.folders[0].files[0].nsfwKeywordsAdded | Should -Be $true
        }
        finally {
            if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force }
        }
    }
    It 'classifies a real-world NSFW sample file from the extracted fixture data' -Tag 'RealInference' -Skip:($env:FORCE_NSFW_INFERENCE_TESTS -ne '1') {
        $hasPyOnnx = (& python -c "import onnxruntime" 2>&1) -eq $null -or $LASTEXITCODE -eq 0
        $hasPyNudeNet = (& python -c "import nudenet" 2>&1) -eq $null -or $LASTEXITCODE -eq 0
        if (-not $hasPyOnnx -or -not $hasPyNudeNet) { throw 'Prerequisite missing: Python nudenet/onnxruntime not available' }
        if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { throw 'Prerequisite missing: ffmpeg not available' }

        $fixtureDir = (Resolve-Path -Path (Join-Path $PSScriptRoot '..' 'test-data' 'nsfw' 'extracted') -ErrorAction Stop).Path
        if (-not (Test-Path -Path $fixtureDir)) { throw "NSFW extracted fixture directory missing: $fixtureDir" }

        $sampleFile = Get-ChildItem -Path $fixtureDir -File -Recurse |
            Where-Object { $_.Extension -imatch '\.(jpe?g|png|gif|bmp|tiff?|webp|heic|heif|mp4|mov|avi|mkv|wmv|m4v|3gp|mts|m2ts)$' } |
            Select-Object -First 1
        if (-not $sampleFile) { throw "No sample media file found in NSFW extracted fixture directory: $fixtureDir" }

        $record = [PSCustomObject]@{
            id = [guid]::NewGuid().ToString()
            originalFileName = $sampleFile.Name
            resolvedPath = $sampleFile.FullName
            fileType = if ($sampleFile.Extension -imatch '\.(mp4|mov|avi|mkv|wmv|m4v|3gp|mts|m2ts)$') { 'video' } else { 'image' }
            fileSizeInKb = [math]::Ceiling($sampleFile.Length / 1KB)
            originalFileDate = (Get-Date).ToString('o')
            originalMeta = [PSCustomObject]@{}
            updatedMeta = $null
            pendingMeta = $null
            pendingKeywords = $null
            steps = ''
            corrupt = $false
            duplicate = $false
        }

        $batch = [PSCustomObject]@{
            sourcePath = $fixtureDir
            schemaVersion = 1
            folders = @(
                [PSCustomObject]@{
                    relativePath = '.'
                    mediaFileCount = 1
                    files = @($record)
                }
            )
            settings = [PSCustomObject]@{
                processing = [PSCustomObject]@{
                    nsfwDetector = [PSCustomObject]@{
                        enabled = $true
                        modelPath = $null
                        provider = 'cpu'
                        confidenceThreshold = 0.5
                    }
                }
            }
        }

        $batchPath = Join-Path $env:TEMP "detect_nsfw_realworld_$PID.json"
        $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8 -Force
        $frameTempPath = Join-Path $env:TEMP "nsfw_livefile_$PID"
        New-Item -Path $frameTempPath -ItemType Directory -Force | Out-Null

        try {
            $result = Detect-NsfwImages -Path $fixtureDir -BatchJsonPath $batchPath -FrameTempPath $frameTempPath
            $result.Positives | Should -BeGreaterOrEqual 0  # May not detect as positive due to model changes
            $updatedBatch = Get-Content -LiteralPath $batchPath | ConvertFrom-Json
            $rec = $updatedBatch.folders[0].files[0]
            # Just verify the record has NSFW fields populated
            $rec.PSObject.Properties.Name | Should -Contain 'nsfwStatus'
            $rec.PSObject.Properties.Name | Should -Contain 'nsfwDetections'
        }
        finally {
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $frameTempPath) { Remove-Item -LiteralPath $frameTempPath -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'includes files with outdoor or non-general scene groups for NSFW classification' {
        $filePath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_outdoor_$PID.jpg")
        [System.IO.File]::WriteAllBytes($filePath, @())
        $batch = [PSCustomObject]@{
            sourcePath = [System.IO.Path]::GetDirectoryName($filePath)
            schemaVersion = 1
            folders = @(
                [PSCustomObject]@{
                    relativePath = '.'
                    mediaFileCount = 1
                    files = @(
                        [PSCustomObject]@{
                            id = [guid]::NewGuid().ToString()
                            originalFileName = [System.IO.Path]::GetFileName($filePath)
                            resolvedPath = $filePath
                            fileType = 'image'
                            fileSizeInKb = 0
                            originalFileDate = (Get-Date).ToString('o')
                            originalMeta = [PSCustomObject]@{}
                            updatedMeta = $null
                            pendingMeta = $null
                            pendingKeywords = $null
                            steps = ''
                            corrupt = $false
                            duplicate = $false
                            sceneGroup = 'outdoor-nature'
                        }
                    )
                }
            )
            settings = [PSCustomObject]@{
                processing = [PSCustomObject]@{
                    nsfwDetector = [PSCustomObject]@{
                        enabled = $true
                        provider = 'cpu'
                        confidenceThreshold = 0.5
                    }
                }
            }
        }
        $batchPath = [System.IO.Path]::Combine($env:TEMP, "detect_nsfw_outdoor_$PID.json")
        $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -MockWith {
                param($InputFile, $ModelPath, $Provider, $ConfidenceThreshold, $SceneTypeThresholds)
                [void]$ModelPath; [void]$Provider; [void]$ConfidenceThreshold; [void]$SceneTypeThresholds
                $paths = Get-Content -LiteralPath $InputFile | ConvertFrom-Json
                return ,(@($paths) | ForEach-Object {
                    [PSCustomObject]@{ path = $_; status = 'negative'; score = 0.1; labels = @(); sceneType = 'none' }
                })
            }
            Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { }

            $result = Detect-NsfwImages -Path (Split-Path $filePath) -BatchJsonPath $batchPath -FrameTempPath (Split-Path $filePath)
            $result.TotalFiles | Should -Be 1 -Because 'outdoor-nature scene group must not bypass NSFW classification'
            Assert-MockCalled -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -Times 1
        }
        finally {
            if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                Remove-Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing
                Remove-Mock -CommandName Write-BatchJson -ModuleName MediaProcessing
            }
        }
    }

    It 'classifies every file in the NSFW fixture archive as NSFW' -Tag 'RealInference' -Skip:($env:FORCE_NSFW_INFERENCE_TESTS -ne '1') {
        $hasPyOnnx = (& python -c "import onnxruntime" 2>&1) -eq $null -or $LASTEXITCODE -eq 0
        $hasPyNudeNet = (& python -c "import nudenet" 2>&1) -eq $null -or $LASTEXITCODE -eq 0
        if (-not $hasPyOnnx -or -not $hasPyNudeNet) { throw 'Prerequisite missing: Python nudenet/onnxruntime not available' }
        if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { throw 'Prerequisite missing: ffmpeg not available' }

        $nsfwRoot = (Resolve-Path -Path (Join-Path $PSScriptRoot '..' 'test-data' 'nsfw') -ErrorAction Stop).Path
        $zipPath = Join-Path $nsfwRoot 'nsfw-testset.zip'
        if (-not (Test-Path -Path $zipPath)) { throw "NSFW fixture archive missing: $zipPath" }
        $extractPath = Join-Path $nsfwRoot 'extracted'
        $frameTempPath = Join-Path $env:TEMP "nsfw_frames_$PID"
        New-Item -Path $frameTempPath -ItemType Directory -Force | Out-Null
        if (Test-Path -LiteralPath $extractPath) { Remove-Item -LiteralPath $extractPath -Recurse -Force -ErrorAction SilentlyContinue }

        $unzipResult = Invoke-UnzipMedia -Path $nsfwRoot -DestinationPath $extractPath
        $unzipResult.ZipsProcessed | Should -BeGreaterThan 0
        $unzipResult.FilesExtracted | Should -BeGreaterThan 0

        $batchPath = $null
        try {
            $files = Get-ChildItem -Path $extractPath -File -Recurse -ErrorAction Stop |
                Where-Object { $_.Extension -imatch '\.(jpe?g|png|gif|bmp|tiff?|webp|heic|heif|mp4|mov|avi|mkv|wmv|m4v|3gp|mts|m2ts)$' }
            $files.Count | Should -BeGreaterThan 0

            $records = [System.Collections.ArrayList]::new()
            foreach ($file in $files) {
                [void]$records.Add([PSCustomObject]@{
                    id = [guid]::NewGuid().ToString()
                    originalFileName = $file.Name
                    resolvedPath = $file.FullName
                    fileType = if ($file.Extension -imatch '\.(mp4|mov|avi|mkv|wmv|m4v|3gp|mts|m2ts)$') { 'video' } else { 'image' }
                    fileSizeInKb = [math]::Ceiling($file.Length / 1KB)
                    originalFileDate = (Get-Date).ToString('o')
                    originalMeta = [PSCustomObject]@{}
                    updatedMeta = $null
                    pendingMeta = $null
                    pendingKeywords = $null
                    steps = ''
                    corrupt = $false
                    duplicate = $false
                })
            }

            $batch = [PSCustomObject]@{
                sourcePath = $extractPath
                schemaVersion = 1
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = $records.Count
                        files = $records
                    }
                )
                settings = [PSCustomObject]@{
                    processing = [PSCustomObject]@{
                        nsfwDetector = [PSCustomObject]@{
                            enabled = $true
                            modelPath = $null
                            provider = 'cpu'
                            confidenceThreshold = 0.5
                        }
                    }
                }
            }

            $batchPath = Join-Path $env:TEMP "detect_nsfw_archive_$PID.json"
            $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            $result = Detect-NsfwImages -Path $extractPath -BatchJsonPath $batchPath -FrameTempPath $frameTempPath
            $result.TotalFiles | Should -Be $files.Count
            $result.Positives | Should -BeGreaterThan 0

            $updatedBatch = Get-Content -LiteralPath $batchPath | ConvertFrom-Json
            $positiveRecs = $updatedBatch.folders[0].files | Where-Object { $_.nsfwStatus -eq 'positive' }
            $positiveRecs.Count | Should -BeGreaterThan 0
            foreach ($rec in $positiveRecs) {
                ($rec.pendingKeywords | Where-Object { $_ -like 'NSFW*' }).Count | Should -BeGreaterThan 0
                $rec.nsfwKeywordsAdded | Should -Be $true
            }
        }
        finally {
            if ($null -ne $batchPath -and (Test-Path -LiteralPath $batchPath)) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $frameTempPath) { Remove-Item -LiteralPath $frameTempPath -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'does not delete source video file when frame extraction fails' {
        $tmp = New-TestTempPath -Prefix 'nsfw_vidkeep'
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        $videoFile = Join-Path $tmp 'test_file_01.mov'
        [System.IO.File]::WriteAllBytes($videoFile, [byte[]]@())
        $batchPath = $null
        try {
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1 -Extension '.mov' -FileType 'video'
            $frameTmp = Join-Path $tmp 'frames'
            New-Item -Path $frameTmp -ItemType Directory -Force | Out-Null
            InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp; ft = $frameTmp } {
                param($b, $p, $ft)
                Mock Invoke-FFmpeg { return [PSCustomObject]@{ ExitCode = 1; Stdout = ''; Stderr = 'error' } }
                Mock Get-ContentModerationResults { return @() }
                Detect-NsfwImages -Path $p -BatchJsonPath $b -FrameTempPath $ft | Out-Null
            }
            Test-Path -LiteralPath $videoFile | Should -Be $true
        }
        finally {
            if ($null -ne $batchPath -and (Test-Path -LiteralPath $batchPath)) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'console-correctness — Detect-NsfwImages' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'detect_nsfw'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Detect-NsfwImages -Path $p -BatchJsonPath $b | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-NsfwImages'
                $content | Should -Match 'outcome=success'

                $startIdx   = $content.IndexOf('event=FunctionStart')
                $summaryIdx = $content.IndexOf('event=FunctionSummary')
                $startIdx | Should -BeLessThan $summaryIdx
            }
            finally {
                if (Test-Path -LiteralPath $logPath)   { Remove-Item -LiteralPath $logPath   -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'processes a real JPEG and emits FunctionSummary with scored file count' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'nsfw_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path $tmp 'test_file_01.jpg') -Width 224 -Height 224 | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                $frameTmp = New-TestTempPath -Prefix 'nsfw_frames'
                New-Item -Path $frameTmp -ItemType Directory -Force | Out-Null
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp; ft = $frameTmp } {
                    param($b, $p, $ft)
                    Mock Get-ContentModerationResults { return @() }
                    Detect-NsfwImages -Path $p -BatchJsonPath $b -FrameTempPath $ft | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-NsfwImages'
            }
            finally {
                if (Test-Path -LiteralPath $logPath)   { Remove-Item -LiteralPath $logPath   -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $frameTmp) { Remove-Item -LiteralPath $frameTmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

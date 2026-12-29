. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.detect-art-media' {
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'ArtClassificationModel' {
        It 'returns $false when the art model file does not exist' {
            InModuleScope MediaProcessing {
                $result = Test-ArtModelAvailable -ModelPath 'C:\nonexistent\model.onnx'
                $result | Should -BeFalse
            }
        }

        It 'returns $true when the art model file exists and runtime is available' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "art_model_test_$PID.onnx"
                Set-Content -LiteralPath $tmp -Value 'fake'
                try {
                    Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing { return $true }
                    $result = Test-ArtModelAvailable -ModelPath $tmp
                    $result | Should -BeTrue
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'returns the configured model path when artClassification.modelPath is set' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-GlobalSettings {
                    return [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{ artClassification = [PSCustomObject]@{ modelPath = 'D:\custom\art.onnx' } }
                        }
                    }
                }
                $result = Get-ArtModelPath
                $result | Should -Be 'D:\custom\art.onnx'
            }
        }

        It 'returns the default src/requirements/models path when no configured path exists' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-GlobalSettings {
                    return [PSCustomObject]@{
                        ai = [PSCustomObject]@{ models = [PSCustomObject]@{ artClassification = [PSCustomObject]@{ modelPath = $null } } }
                    }
                }
                $result = Get-ArtModelPath
                $result | Should -Match 'src\\requirements\\models\\art-classifier\.onnx'
            }
        }
    }

    Context 'Get-MediaFilePrefix - art prefixes' {
        It 'returns ART_ for art status in gallery mode' {
            InModuleScope MediaProcessing {
                $result = Get-MediaFilePrefix -FileType 'image' -Extension '.jpg' -ArtStatus 'art' -Pipeline 'gallery'
                $result | Should -Be 'ART_'
            }
        }

        It 'returns SNAPCHAT-Art_ for art status in snapchat mode' {
            InModuleScope MediaProcessing {
                $result = Get-MediaFilePrefix -FileType 'image' -Extension '.jpg' -ArtStatus 'art' -Pipeline 'snapchat'
                $result | Should -Be 'SNAPCHAT-Art_'
            }
        }

        It 'returns TIKTOK-Art_ for art status in tiktok mode' {
            InModuleScope MediaProcessing {
                $result = Get-MediaFilePrefix -FileType 'video' -Extension '.mp4' -ArtStatus 'art' -Pipeline 'tiktok'
                $result | Should -Be 'TIKTOK-Art_'
            }
        }

        It 'does not apply art prefix for non-art status' {
            InModuleScope MediaProcessing {
                $result = Get-MediaFilePrefix -FileType 'image' -Extension '.jpg' -Pipeline 'gallery'
                $result | Should -Not -Match 'Art_'
            }
        }
    }

    Context 'Detect-ArtMedia - scene gate' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:TestBatch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath = 'C:\fake\photo.jpg'
                                    originalFileName = 'photo.jpg'
                                    corrupt = $false
                                    duplicate = $false
                                    artStatus = $null
                                    sourcePath = 'C:\fake'
                                },
                                [PSCustomObject]@{
                                    resolvedPath = 'C:\fake\art.jpg'
                                    originalFileName = 'art.jpg'
                                    corrupt = $false
                                    duplicate = $false
                                    artStatus = $null
                                    sourcePath = 'C:\fake'
                                }
                            )
                        }
                    )
                }
            }
        }

        It 'short-circuits as not-art when sceneGroup is outside art candidate groups' {
            InModuleScope MediaProcessing {
                $script:TestBatch.folders[0].files[0] | Add-Member -NotePropertyName 'sceneGroup' -NotePropertyValue 'outdoor-nature' -Force
                $script:TestBatch.folders[0].files[1] | Add-Member -NotePropertyName 'sceneGroup' -NotePropertyValue 'outdoor-nature' -Force
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:TestBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing { @() }

                Detect-ArtMedia -BatchJsonPath 'fake.json'

                $rec = $script:TestBatch.folders[0].files[0]
                $rec.artStatus | Should -Be 'not-art'
                $rec.artClassifiedBy | Should -Be 'scene-gate'
                Assert-MockCalled -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing -Times 0
            }
        }

        It 'skips already-classified records' {
            InModuleScope MediaProcessing {
                $script:TestBatch.folders[0].files[0].artStatus = 'art'
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:TestBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing { throw 'should not be called for already-classified' }

                Detect-ArtMedia -BatchJsonPath 'fake.json'
            }
        }
    }

    Context 'Detect-ArtMedia - ONNX classification' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:OnnxBatch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath = 'C:\fake\painting.jpg'
                                    originalFileName = 'painting.jpg'
                                    corrupt = $false
                                    duplicate = $false
                                    artStatus = $null
                                    sourcePath = 'C:\fake'
                                }
                            )
                        }
                    )
                }
            }
        }

        It 'classifies as art when ONNX returns art:painting with high confidence' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ status = 'art:painting'; score = 0.92; labels = @() })
                }

                Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.artStatus | Should -Be 'art'
                $rec.artStyle | Should -Be 'painting'
                $rec.artConfidence | Should -BeGreaterThan 0.65
                $rec.artClassifiedBy | Should -Be 'onnx'
            }
        }

        It 'classifies as meme when ONNX returns meme with high confidence' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ status = 'meme'; score = 0.88; labels = @() })
                }

                Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.artStatus | Should -Be 'meme'
            }
        }

        It 'routes to Phi fallback when ONNX confidence is below threshold' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ status = 'art:painting'; score = 0.50; labels = @() })
                }
                Mock -CommandName Invoke-LocalLlm -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ Request = $Requests[0]; Classification = 'art' })
                }

                Detect-ArtMedia -BatchJsonPath 'fake.json'

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.artStatus | Should -Be 'art'
                $rec.artClassifiedBy | Should -Be 'onnx+phi'
            }
        }

        It 'marks artStatus=skipped on inference errors' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing { throw 'inference exploded' }

                $result = Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

                $result.Errors | Should -Be 1
                $script:OnnxBatch.folders[0].files[0].artStatus | Should -Be 'skipped'
            }
        }
    }

    Context 'Detect-ArtMedia - overlay and metadata output' {
        It 'sets has-social-overlay when overlay label is present' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath = 'C:\fake\art-overlay.jpg'
                                    originalFileName = 'art-overlay.jpg'
                                    corrupt = $false
                                    duplicate = $false
                                    artStatus = $null
                                    sourcePath = 'C:\fake'
                                }
                            )
                        }
                    )
                }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ status = 'art:painting'; score = 0.90; labels = @('overlay') })
                }
                Mock -CommandName Find-NearDuplicates -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Details = @() }
                }

                Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

                $rec = $batch.folders[0].files[0]
                $rec.artFlags | Should -Contain 'has-social-overlay'
            }
        }

        It 'records original overlay file when pHash duplicate is found' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath = 'C:\fake\art-overlay.jpg'
                                    originalFileName = 'art-overlay.jpg'
                                    corrupt = $false
                                    duplicate = $false
                                    artStatus = $null
                                    sourcePath = 'C:\fake'
                                }
                            )
                        }
                    )
                }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ status = 'art:painting'; score = 0.90; labels = @('overlay') })
                }
                Mock -CommandName Find-NearDuplicates -ModuleName MediaProcessing {
                    return [PSCustomObject]@{
                        Details = @(
                            [PSCustomObject]@{
                                File = 'C:\fake\art-original.jpg'
                                NearDuplicateOf = 'C:\fake\art-overlay.jpg'
                            }
                        )
                    }
                }

                Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

                $rec = $batch.folders[0].files[0]
                $rec.artOverlayOriginalFile | Should -Be 'art-original.jpg'
                $rec.artFlags | Should -Contain 'original-found'
            }
        }

        It 'writes art style metadata for art records' {
            InModuleScope MediaProcessing {
                $script:capturedKeywords = @()
                $script:capturedFields = @{}
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath = 'C:\fake\art.jpg'
                                    originalFileName = 'art.jpg'
                                    corrupt = $false
                                    duplicate = $false
                                    artStatus = $null
                                    sourcePath = 'C:\fake'
                                }
                            )
                        }
                    )
                }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ status = 'art:drawing'; score = 0.85; labels = @() })
                }
                Mock -CommandName Find-NearDuplicates -ModuleName MediaProcessing { return [PSCustomObject]@{ Details = @() } }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing {
                    $script:capturedKeywords = $AppendKeywords
                    $script:capturedFields = $Fields
                }

                Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

                $script:capturedKeywords | Should -Contain 'art:style:drawing'
                $script:capturedFields['XMP:Description'] | Should -Match 'drawing'
            }
        }

        It 'writes meme keyword for meme records' {
            InModuleScope MediaProcessing {
                $script:capturedKeywords = @()
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath = 'C:\fake\meme.jpg'
                                    originalFileName = 'meme.jpg'
                                    corrupt = $false
                                    duplicate = $false
                                    artStatus = $null
                                    sourcePath = 'C:\fake'
                                }
                            )
                        }
                    )
                }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-ArtModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing {
                    return @([PSCustomObject]@{ status = 'meme'; score = 0.91; labels = @() })
                }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing {
                    $script:capturedKeywords = $AppendKeywords
                }

                Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

                $script:capturedKeywords | Should -Contain 'meme'
            }
        }
    }

    Context 'src/requirements/models/README.md coverage' {
        It 'has a section for every .onnx file in src/requirements/models/' {
            $modelsDir = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\\requirements\\models')
            $readmePath = Join-Path $modelsDir 'README.md'
            $readmePath | Should -Exist

            $readmeContent = Get-Content -LiteralPath $readmePath -Raw
            $onnxFiles = Get-ChildItem -LiteralPath $modelsDir -Filter '*.onnx' -ErrorAction SilentlyContinue
            foreach ($onnx in $onnxFiles) {
                $readmeContent | Should -Match ([regex]::Escape($onnx.Name))
            }
        }
    }

    Context 'PipelineUtilities - art step counting' {
        It 'includes an additional step when CanDetectArt is true' {
            InModuleScope MediaProcessing {
                $withoutArt = Get-PipelineStepCount -BaseCount 9 -CanDetectArt:$false
                $withArt = Get-PipelineStepCount -BaseCount 9 -CanDetectArt:$true

                $withArt | Should -Be ($withoutArt + 1)
            }
        }
    }

    Context 'PipelineEngine - Detect-ArtMedia step' {
        It 'calls Detect-ArtMedia after Convert-MovToMp4 when CanDetectArt is true' {
            InModuleScope MediaProcessing {
                $script:callSequence = [System.Collections.ArrayList]::new()

                Mock -CommandName Write-MediaMetadata -ModuleName MediaProcessing {
                    [PSCustomObject]@{ Written = 0; Errors = 0 }
                }
                Mock -CommandName Invoke-SessionBackfill -ModuleName MediaProcessing {
                    [PSCustomObject]@{ Backfilled = 0; Errors = 0; BatchJsonPath = 'fake.json' }
                }
                Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing {
                    [void]$script:callSequence.Add('Convert-MovToMp4')
                    [PSCustomObject]@{ Converted = 0; Errors = 0; BatchJsonPath = 'fake.json' }
                }
                Mock -CommandName Detect-ArtMedia -ModuleName MediaProcessing {
                    [void]$script:callSequence.Add('Detect-ArtMedia')
                    [PSCustomObject]@{ Art = 1; Meme = 0; Borderline = 0; Errors = 0; BatchJsonPath = 'fake.json' }
                }
                Mock -CommandName Test-ProcessingCancellationRequested -ModuleName MediaProcessing { return $false }
                Mock -CommandName Advance-OrchestratorProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }

                $batchRef = [ref]'fake.json'
                $stepRef = [ref]0
                $cancelledRef = [ref]$false
                $stats = @{ Errors = 0; Converted = 0; ArtDetected = 0; MemeDetected = 0; BorderlineDetected = 0 }

                $result = Invoke-PipelineWriteAndConversionSteps `
                    -BatchJsonPath $batchRef `
                    -WorkDir 'C:\fake' `
                    -StepIndex $stepRef `
                    -StepTotal 4 `
                    -StepBarTotal 1 `
                    -Cancelled $cancelledRef `
                    -Stats $stats `
                    -CanConvertMov:$true `
                    -CanDetectArt:$true `
                    -CanConvertStill:$false `
                    -CanEmbedThumbnails:$false `
                    -SkipNsfwDetection:$true `
                    -Pipeline 'gallery' `
                    -CallerName 'TestCaller'

                $result | Should -Be 'fake.json'
                $script:callSequence | Should -Be @('Convert-MovToMp4', 'Detect-ArtMedia')
                $stats.ArtDetected | Should -Be 1
            }
        }
    }

    Context 'console-correctness — Detect-ArtMedia' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tempRoot = $tempRoot } {
                    Detect-ArtMedia -BatchJsonPath $batchPath -Path $tempRoot | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-ArtMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'processes a real JPEG and emits FunctionSummary with scored file count' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'art_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path $tmp 'test_file_01.jpg') | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Detect-ArtMedia -BatchJsonPath $b -Path $p | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-ArtMedia'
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

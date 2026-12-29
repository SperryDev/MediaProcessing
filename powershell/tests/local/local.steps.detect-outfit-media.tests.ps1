. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

# Integration tests against real images in tests/test-data/outfits/ (14 JPEG files)
# can be added later as tests/integration/integration.detect-outfit-media.tests.ps1

Describe 'local.steps.detect-outfit-media' {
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

    Context 'OutfitClassificationModel' {
        It 'returns $false when the outfit model file does not exist' {
            InModuleScope MediaProcessing {
                $result = Test-OutfitModelAvailable -ModelPath 'C:\nonexistent\outfit-classifier.onnx'
                $result | Should -BeFalse
            }
        }

        It 'returns $true when the outfit model file exists and ONNX runtime is available' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "outfit_model_test_$PID.onnx"
                Set-Content -LiteralPath $tmp -Value 'fake'
                try {
                    Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing { return $true }
                    $result = Test-OutfitModelAvailable -ModelPath $tmp
                    $result | Should -BeTrue
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'returns the configured model path when outfitClassification.modelPath is set' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-GlobalSettings -ModuleName MediaProcessing {
                    return [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{ outfitClassification = [PSCustomObject]@{ modelPath = 'D:\custom\outfit.onnx' } }
                        }
                    }
                }
                $result = Get-OutfitModelPath
                $result | Should -Be 'D:\custom\outfit.onnx'
            }
        }

        It 'returns the default src/requirements/models path when no configured path exists' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-GlobalSettings -ModuleName MediaProcessing {
                    return [PSCustomObject]@{
                        ai = [PSCustomObject]@{ models = [PSCustomObject]@{ outfitClassification = [PSCustomObject]@{ modelPath = $null } } }
                    }
                }
                $result = Get-OutfitModelPath
                $result | Should -Match 'src\\requirements\\models\\outfit-classifier\.onnx'
            }
        }
    }

    Context 'Detect-OutfitMedia - gate logic' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:GateBatch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath    = 'C:\fake\photo.jpg'
                                    originalFileName = 'photo.jpg'
                                    sourcePath      = 'C:\fake'
                                    corrupt         = $false
                                    duplicate       = $false
                                    pendingMeta     = $null
                                    updatedMeta     = $null
                                }
                            )
                        }
                    )
                }
            }
        }

        It 'marks outfitStatus=skipped and never calls inference when no face regions present' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:GateBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing { throw 'should not be called' }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:GateBatch.folders[0].files[0]
                $rec.outfitStatus | Should -Be 'skipped'
                $result.Skipped | Should -Be 1
            }
        }

        It 'marks outfitStatus=skipped when nsfwStatus is flagged' {
            InModuleScope MediaProcessing {
                $script:GateBatch.folders[0].files[0].pendingMeta = [ordered]@{
                    'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                }
                $script:GateBatch.folders[0].files[0] | Add-Member -NotePropertyName 'nsfwStatus' -NotePropertyValue 'flagged' -Force

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:GateBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing { throw 'should not be called' }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:GateBatch.folders[0].files[0]
                $rec.outfitStatus | Should -Be 'skipped'
                $result.Skipped | Should -Be 1
            }
        }

        It 'marks outfitStatus=skipped when nsfwStatus is positive' {
            InModuleScope MediaProcessing {
                $script:GateBatch.folders[0].files[0].pendingMeta = [ordered]@{
                    'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                }
                $script:GateBatch.folders[0].files[0] | Add-Member -NotePropertyName 'nsfwStatus' -NotePropertyValue 'positive' -Force

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:GateBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing { throw 'should not be called' }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:GateBatch.folders[0].files[0]
                $rec.outfitStatus | Should -Be 'skipped'
                $result.Skipped | Should -Be 1
            }
        }

        It 'marks outfitStatus=skipped when artStatus is art' {
            InModuleScope MediaProcessing {
                $script:GateBatch.folders[0].files[0].pendingMeta = [ordered]@{
                    'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                }
                $script:GateBatch.folders[0].files[0] | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'art' -Force

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:GateBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing { throw 'should not be called' }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:GateBatch.folders[0].files[0]
                $rec.outfitStatus | Should -Be 'skipped'
                $result.Skipped | Should -Be 1
            }
        }

        It 'is idempotent — does not call inference on already-classified records' {
            InModuleScope MediaProcessing {
                $script:GateBatch.folders[0].files[0].pendingMeta = [ordered]@{
                    'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                }
                $script:GateBatch.folders[0].files[0] | Add-Member -NotePropertyName 'outfitStatus' -NotePropertyValue 'not-outfit' -Force

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:GateBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing { throw 'should not be called on second run' }

                Detect-OutfitMedia -BatchJsonPath 'fake.json'

                # outfitStatus remains unchanged
                $script:GateBatch.folders[0].files[0].outfitStatus | Should -Be 'not-outfit'
            }
        }

        It 'skips video extensions — mp4 records are never added to classify list' {
            InModuleScope MediaProcessing {
                $script:GateBatch.folders[0].files[0].originalFileName = 'video.mp4'
                $script:GateBatch.folders[0].files[0].resolvedPath = 'C:\fake\video.mp4'
                $script:GateBatch.folders[0].files[0].pendingMeta = [ordered]@{
                    'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                }

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:GateBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing { throw 'should not be called for video' }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $result.TotalFiles | Should -Be 0
                $result.Skipped | Should -Be 0
            }
        }
    }

    Context 'Detect-OutfitMedia - ONNX classification' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:OnnxBatch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath    = 'C:\fake\photo.jpg'
                                    originalFileName = 'photo.jpg'
                                    sourcePath      = 'C:\fake'
                                    corrupt         = $false
                                    duplicate       = $false
                                    pendingMeta     = [ordered]@{
                                        'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                                    }
                                    updatedMeta     = $null
                                }
                            )
                        }
                    )
                }
            }
        }

        It 'classifies as outfit when ONNX returns score >= 0.45 with no heuristic boosts' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.80; Flags = @() }
                }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.outfitStatus      | Should -Be 'outfit'
                $rec.outfitConfidence  | Should -BeGreaterOrEqual 0.45
                $rec.outfitClassifiedBy | Should -Be 'onnx'
                $result.Outfit | Should -Be 1
            }
        }

        It 'classifies as outfit when low base score + portrait + plain-bg heuristics push score over threshold' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $true }
                # entropy=4.2 (<5.5 → +0.05), w=600 h=900 → AspectRatio=0.67 (<1.0 → +0.05), face y=0.1 (<0.40 → +0.05)
                # Total boost = 0.15; base 0.30 + 0.15 = 0.45 → outfit
                Mock -CommandName Invoke-ImageMagick -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ ExitCode = 0; Output = @('600 900 4.2') }
                }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.30; Flags = @() }
                }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.outfitStatus     | Should -Be 'outfit'
                $rec.outfitConfidence | Should -BeGreaterOrEqual 0.45
            }
        }

        It 'classifies as not-outfit when score + single heuristic boost stays below threshold' {
            InModuleScope MediaProcessing {
                # face y=0.1 → +0.05 only (no ImageMagick). base 0.25 + 0.05 = 0.30 < 0.45
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.25; Flags = @() }
                }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.outfitStatus | Should -Be 'not-outfit'
                $result.NotOutfit | Should -Be 1
            }
        }

        It 'adds mirror-selfie flag for matching filename regardless of final classification' {
            InModuleScope MediaProcessing {
                $script:OnnxBatch.folders[0].files[0].originalFileName = 'mirror_selfie_001.jpg'
                $script:OnnxBatch.folders[0].files[0].resolvedPath = 'C:\fake\mirror_selfie_001.jpg'

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                # Score 0.20: base 0.20 + face-y(0.05) + mirror-selfie(0.08) = 0.33 < 0.45 → not-outfit
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.20; Flags = @() }
                }

                Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.outfitFlags | Should -Contain 'mirror-selfie'
            }
        }

        It 'adds fashion-context flag for ootd filename' {
            InModuleScope MediaProcessing {
                $script:OnnxBatch.folders[0].files[0].originalFileName = 'daily-outfit-2024.jpg'
                $script:OnnxBatch.folders[0].files[0].resolvedPath = 'C:\fake\daily-outfit-2024.jpg'

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.20; Flags = @() }
                }

                Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.outfitFlags | Should -Contain 'fashion-context'
            }
        }

        It 'marks outfitStatus=error and increments Errors when inference throws' {
            InModuleScope MediaProcessing {
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:OnnxBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    throw 'inference exploded'
                }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $rec = $script:OnnxBatch.folders[0].files[0]
                $rec.outfitStatus | Should -Be 'error'
                $result.Errors   | Should -Be 1
            }
        }
    }

    Context 'Detect-OutfitMedia - keyword output' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:KeywordBatch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath    = 'C:\fake\outfit.jpg'
                                    originalFileName = 'outfit.jpg'
                                    sourcePath      = 'C:\fake'
                                    corrupt         = $false
                                    duplicate       = $false
                                    pendingMeta     = [ordered]@{
                                        'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                                    }
                                    updatedMeta     = $null
                                }
                            )
                        }
                    )
                }
            }
        }

        It 'calls Set-PendingMeta with outfit and ootd keywords when outfitStatus is outfit' {
            InModuleScope MediaProcessing {
                $script:capturedKeywords = $null
                $script:capturedUsedAppend = $false

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:KeywordBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.80; Flags = @() }
                }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing {
                    $script:capturedKeywords = $AppendKeywords
                }

                Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $script:capturedKeywords | Should -Contain 'outfit'
                $script:capturedKeywords | Should -Contain 'ootd'
                $null -ne $script:capturedKeywords | Should -BeTrue
            }
        }

        It 'writes outfit:<flag> sub-keywords for each flag in outfitFlags' {
            InModuleScope MediaProcessing {
                $script:capturedKeywords = $null

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:KeywordBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.80; Flags = @('full-body') }
                }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing {
                    $script:capturedKeywords = $AppendKeywords
                }

                Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $script:capturedKeywords | Should -Contain 'outfit:full-body'
            }
        }

        It 'does not call Set-PendingMeta when outfitStatus is not-outfit' {
            InModuleScope MediaProcessing {
                $script:setPendingCalled = $false

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:KeywordBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.10; Flags = @() }
                }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing {
                    $script:setPendingCalled = $true
                }

                Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $script:setPendingCalled | Should -BeFalse
            }
        }

        It 'uses -AppendKeywords (not -Fields) so existing keywords are preserved' {
            InModuleScope MediaProcessing {
                $script:usedFieldsParam = $false
                $script:usedAppendParam = $false

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $script:KeywordBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ Score = 0.80; Flags = @() }
                }
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing {
                    # AppendKeywords is populated; Fields should not be passed by Write-OutfitPendingMeta
                    $script:usedAppendParam = ($null -ne $AppendKeywords)
                    $script:usedFieldsParam = ($null -ne $Fields -and @($Fields).Count -gt 0)
                }

                Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $script:usedAppendParam | Should -BeTrue
                $script:usedFieldsParam | Should -BeFalse
            }
        }
    }

    Context 'Detect-OutfitMedia - return object' {
        It 'return object contains TotalFiles, Outfit, NotOutfit, Skipped, Errors, BatchJsonPath properties' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @(
                                [PSCustomObject]@{
                                    resolvedPath    = 'C:\fake\photo.jpg'
                                    originalFileName = 'photo.jpg'
                                    sourcePath      = 'C:\fake'
                                    corrupt         = $false
                                    duplicate       = $false
                                    pendingMeta     = $null
                                    updatedMeta     = $null
                                }
                            )
                        }
                    )
                }

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $batch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }

                $result = Detect-OutfitMedia -BatchJsonPath 'test.json'

                $result.PSObject.Properties.Name | Should -Contain 'TotalFiles'
                $result.PSObject.Properties.Name | Should -Contain 'Outfit'
                $result.PSObject.Properties.Name | Should -Contain 'NotOutfit'
                $result.PSObject.Properties.Name | Should -Contain 'Skipped'
                $result.PSObject.Properties.Name | Should -Contain 'Errors'
                $result.PSObject.Properties.Name | Should -Contain 'BatchJsonPath'
                $result.BatchJsonPath | Should -Be 'test.json'
            }
        }

        It 'Skipped count is correct when multiple gate conditions fire across records' {
            InModuleScope MediaProcessing {
                $rec1 = [PSCustomObject]@{
                    resolvedPath    = 'C:\fake\no-face.jpg'
                    originalFileName = 'no-face.jpg'
                    sourcePath      = 'C:\fake'
                    corrupt         = $false
                    duplicate       = $false
                    pendingMeta     = $null
                    updatedMeta     = $null
                }
                $rec2 = [PSCustomObject]@{
                    resolvedPath    = 'C:\fake\nsfw.jpg'
                    originalFileName = 'nsfw.jpg'
                    sourcePath      = 'C:\fake'
                    corrupt         = $false
                    duplicate       = $false
                    pendingMeta     = [ordered]@{
                        'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                    }
                    updatedMeta     = $null
                }
                $rec2 | Add-Member -NotePropertyName 'nsfwStatus' -NotePropertyValue 'flagged' -Force

                $rec3 = [PSCustomObject]@{
                    resolvedPath    = 'C:\fake\art.jpg'
                    originalFileName = 'art.jpg'
                    sourcePath      = 'C:\fake'
                    corrupt         = $false
                    duplicate       = $false
                    pendingMeta     = [ordered]@{
                        'XMP-mwg-rs:Regions' = @(@{ x = 0.4; y = 0.1; w = 0.2; h = 0.3 })
                    }
                    updatedMeta     = $null
                }
                $rec3 | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'art' -Force

                $multiBatch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            files = @($rec1, $rec2, $rec3)
                        }
                    )
                }

                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing { return $multiBatch }
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                Mock -CommandName Test-OutfitModelAvailable -ModuleName MediaProcessing { return $true }
                Mock -CommandName Get-OutfitModelPath -ModuleName MediaProcessing { return 'fake.onnx' }
                Mock -CommandName Initialize-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Complete-StepProgressBar -ModuleName MediaProcessing { }
                Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing { return $false }
                Mock -CommandName Invoke-SegformerOutfitInference -ModuleName MediaProcessing { throw 'should not be called' }

                $result = Detect-OutfitMedia -BatchJsonPath 'fake.json'

                $result.Skipped | Should -Be 3
                $result.TotalFiles | Should -Be 0
            }
        }
    }

    Context 'console-correctness — Detect-OutfitMedia' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tempRoot = $tempRoot } {
                    Detect-OutfitMedia -BatchJsonPath $batchPath -Path $tempRoot | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-OutfitMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'processes a real JPEG and emits FunctionSummary with scored file count' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'outfit_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path $tmp 'test_file_01.jpg') | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Detect-OutfitMedia -BatchJsonPath $b -Path $p | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-OutfitMedia'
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

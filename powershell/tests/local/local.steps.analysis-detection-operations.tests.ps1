# PSScriptAnalyzer: disable=PSReviewUnusedParameter
. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
Describe 'local.steps.blur-detection' {
    BeforeAll {
 try { $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
 . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
 . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
}
    BeforeEach {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        $script:OrigLocation = Get-Location
        $script:TestCwd = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\tmp') -ErrorAction SilentlyContinue
        if (-not $script:TestCwd) {
            New-Item -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ItemType Directory -Force | Out-Null
            $script:TestCwd = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\tmp')
        }
        Push-Location -Path $script:TestCwd | Out-Null
    }
    AfterEach {
        Pop-Location | Out-Null
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
    }

    Context 'Laplacian variance scoring' {
        It 'classifies image with variance >= 60 as usable' {
            InModuleScope MediaProcessing {
                Mock Invoke-ImageMagick -ModuleName MediaProcessing { return [PSCustomObject]@{ ExitCode = 0; Output = @('85.3') } }

                $tmp = Join-Path $env:TEMP "blur_test_$PID"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $imgPath = Join-Path $tmp 'sharp.jpg'
                $bitmap = New-Object System.Drawing.Bitmap 1, 1
                $bitmap.SetPixel(0, 0, [System.Drawing.Color]::White)
                $bitmap.Save($imgPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $bitmap.Dispose()

                $batch = [PSCustomObject]@{
                    folders = @([PSCustomObject]@{
                        files = @([PSCustomObject]@{
                            resolvedPath     = $imgPath
                            originalFileName = 'sharp.jpg'
                            corrupt          = $false
                            duplicate        = $false
                            blurStatus       = $null
                        })
                    })
                }

                Mock Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock Write-BatchJson -ModuleName MediaProcessing { }
                Mock Set-PendingMeta -ModuleName MediaProcessing { }

                Detect-BlurImages -BatchJsonPath 'fake.json' -SkipLlmConfirmation

                $rec = $batch.folders[0].files[0]
                $rec.blurStatus | Should -Be 'usable'
                $rec.blurVariance | Should -Be 85.3

                Remove-Item $tmp -Recurse -Force
            }
        }

        It 'skips blur detection for filter-effects quality keywords' {
            InModuleScope MediaProcessing {
                Mock Invoke-ImageMagick -ModuleName MediaProcessing { throw 'Invoke-ImageMagick should not be called for filter-effects gated files' }

                $tmp = Join-Path $env:TEMP "blur_filter_effects_$PID"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $imgPath = Join-Path $tmp 'filtered.jpg'
                $bitmap = New-Object System.Drawing.Bitmap 1, 1
                $bitmap.SetPixel(0, 0, [System.Drawing.Color]::White)
                $bitmap.Save($imgPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $bitmap.Dispose()

                $batch = [PSCustomObject]@{
                    folders = @([PSCustomObject]@{
                        files = @([PSCustomObject]@{
                            resolvedPath     = $imgPath
                            originalFileName = 'filtered.jpg'
                            corrupt          = $false
                            duplicate        = $false
                            pendingKeywords  = @('pipeline:quality:filter-effects')
                        })
                    })
                }

                Mock Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock Write-BatchJson -ModuleName MediaProcessing { }
                Mock Set-PendingMeta -ModuleName MediaProcessing { }

                { Detect-BlurImages -BatchJsonPath 'fake.json' -SkipLlmConfirmation } | Should -Not -Throw
                $rec = $batch.folders[0].files[0]
                $rec.PSObject.Properties.Name | Should -Not -Contain 'blurVariance'

                Remove-Item $tmp -Recurse -Force
            }
        }

        It 'classifies image with variance < 15 as unrecoverable' {
            InModuleScope MediaProcessing {
                Mock Invoke-ImageMagick -ModuleName MediaProcessing { return [PSCustomObject]@{ ExitCode = 0; Output = @('8.3') } }

                $tmp = Join-Path $env:TEMP "blur_unrec_$PID"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $imgPath = Join-Path $tmp 'blurry.jpg'
                $bitmap = New-Object System.Drawing.Bitmap 1, 1
                $bitmap.SetPixel(0, 0, [System.Drawing.Color]::White)
                $bitmap.Save($imgPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $bitmap.Dispose()

                $batch = [PSCustomObject]@{
                    folders = @([PSCustomObject]@{
                        files = @([PSCustomObject]@{
                            resolvedPath     = $imgPath
                            originalFileName = 'blurry.jpg'
                            corrupt          = $false
                            duplicate        = $false
                            blurStatus       = $null
                        })
                    })
                }
                Mock Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock Write-BatchJson -ModuleName MediaProcessing { }
                Mock Set-PendingMeta -ModuleName MediaProcessing { }

                Detect-BlurImages -BatchJsonPath 'fake.json' -SkipLlmConfirmation
                $rec = $batch.folders[0].files[0]
                $rec.blurStatus | Should -Be 'unrecoverable'
                $rec.blurVariance | Should -Be 8.3

                Remove-Item $tmp -Recurse -Force
            }
        }

        It 'moves unrecoverable blur files into Rejects' {
            InModuleScope MediaProcessing {
                Mock Invoke-ImageMagick -ModuleName MediaProcessing { return [PSCustomObject]@{ ExitCode = 0; Output = @('8.3') } }
                Mock Write-BatchJson -ModuleName MediaProcessing { }
                Mock Set-PendingMeta -ModuleName MediaProcessing { }

                $tmp = Join-Path $env:TEMP "blur_rejects_$PID"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $imgPath = Join-Path $tmp 'blurry.jpg'
                $bitmap = New-Object System.Drawing.Bitmap 1, 1
                $bitmap.SetPixel(0, 0, [System.Drawing.Color]::White)
                $bitmap.Save($imgPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $bitmap.Dispose()

                $batch = [PSCustomObject]@{
                    folders = @([PSCustomObject]@{
                        files = @([PSCustomObject]@{
                            resolvedPath     = $imgPath
                            originalFileName = 'blurry.jpg'
                            corrupt          = $false
                            duplicate        = $false
                            blurStatus       = $null
                        })
                    })
                }
                Mock Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()

                Detect-BlurImages -BatchJsonPath 'fake.json' -SkipLlmConfirmation

                $rejectsPath = Join-Path $tmp 'Rejects\blurry.jpg'
                Test-Path -LiteralPath $rejectsPath | Should -BeTrue
                $batch.folders[0].files[0].blurMoved | Should -BeTrue

                Remove-Item $tmp -Recurse -Force
            }
        }
    }

    Context 'LLM confirmation pass' {
        It 'upgrades borderline to mild when LLM returns intentional-blur flag' {
            InModuleScope MediaProcessing {
                Mock Invoke-ImageMagick -ModuleName MediaProcessing { return [PSCustomObject]@{ ExitCode = 0; Output = @('22.5') } }
                Mock Invoke-LocalLlm -ModuleName MediaProcessing {
                    param($Requests)
                    $Requests | ForEach-Object {
                        [PSCustomObject]@{
                            Request      = $_
                            Status       = 'ok'
                            Task         = 'quality-assess'
                            QualityFlags = @('intentional-blur')
                            Confidence   = 'medium'
                        }
                    }
                }

                $tmp = Join-Path $env:TEMP "blur_bokeh_$PID"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $imgPath = Join-Path $tmp 'bokeh.jpg'
                [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))

                $batch = [PSCustomObject]@{
                    folders = @([PSCustomObject]@{
                        files = @([PSCustomObject]@{
                            resolvedPath     = $imgPath
                            originalFileName = 'bokeh.jpg'
                            corrupt          = $false
                            duplicate        = $false
                            blurStatus       = $null
                        })
                    })
                }
                Mock Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock Write-BatchJson -ModuleName MediaProcessing { }
                Mock Set-PendingMeta -ModuleName MediaProcessing { }

                Detect-BlurImages -BatchJsonPath 'fake.json'
                $rec = $batch.folders[0].files[0]
                $rec.blurStatus | Should -Be 'mild'
                $rec.blurLlmConfirmed | Should -BeFalse

                Remove-Item $tmp -Recurse -Force
            }
        }
    }

    Context 'Near-duplicate gate' {
        It 'excludes records with blurMoved = true from dedup candidates' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "blur_dedup_$PID"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $img1 = Join-Path $tmp 'keep.jpg'
                $img2 = Join-Path $tmp 'rejected.jpg'
                $bitmap = New-Object System.Drawing.Bitmap 1, 1
                $bitmap.SetPixel(0, 0, [System.Drawing.Color]::White)
                $bitmap.Save($img1, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $bitmap.Save($img2, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                $bitmap.Dispose()

                $batch = [PSCustomObject]@{
                    folders = @([PSCustomObject]@{
                        files = @(
                            [PSCustomObject]@{ resolvedPath = $img1; originalFileName = 'keep.jpg'; corrupt = $false; duplicate = $false; blurMoved = $false },
                            [PSCustomObject]@{ resolvedPath = $img2; originalFileName = 'rejected.jpg'; corrupt = $false; duplicate = $false; blurMoved = $true }
                        )
                    })
                }

                $batchJsonPath = Join-Path $tmp 'fake.json'
                New-Item -Path $batchJsonPath -ItemType File -Force | Out-Null

                Mock Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
                Mock Write-BatchJson -ModuleName MediaProcessing { }
                Mock Initialize-PHashLibrary -ModuleName MediaProcessing { return $true }

                $candidates = [System.Collections.ArrayList]::new()
                Mock Get-ContentHashBatch -ModuleName MediaProcessing {
                    param([string[]]$FilePaths, [string]$Algorithm)
                    $null = $Algorithm
                    foreach ($fp in $FilePaths) { [void]$candidates.Add($fp) }
                    $result = @{}
                    foreach ($fp in $FilePaths) { $result[$fp] = 'aabbcc' }
                    return $result
                }

                # Directly load the internal near-duplicate helper so the test doesn't depend on module export visibility.
                $findNearDuplicatesPath = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\steps\Find-NearDuplicates.ps1')
                try {
                    . $findNearDuplicatesPath.Path
                }
                catch {
                    Skip "Could not load Find-NearDuplicates helper: $($_.Exception.Message)"
                }

                Find-NearDuplicates -Path $tmp -BatchJsonPath $batchJsonPath -DisableParallel

                $candidates | Should -Not -Contain $img2
                $candidates | Should -Contain $img1

                Remove-Item $tmp -Recurse -Force
            }
        }
    }

    Context 'console-correctness — Detect-BlurImages' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tempRoot = $tempRoot } {
                    Detect-BlurImages -BatchJsonPath $batchPath -Path $tempRoot -SkipLlmConfirmation | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-BlurImages'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'processes a real JPEG and emits FunctionSummary with scored file count' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'blur_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path $tmp 'test_file_01.jpg') | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Detect-BlurImages -BatchJsonPath $b -Path $p -SkipLlmConfirmation | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Detect-BlurImages'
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

. "$PSScriptRoot/..\helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.detect-scene.model' {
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

    It 'Get-SceneModelPath returns a non-empty path string' {
        InModuleScope MediaProcessing {
            $path = Get-SceneModelPath
            $path | Should -Not -BeNullOrEmpty
        }
    }

    It 'Test-SceneModelAvailable returns a boolean' {
        InModuleScope MediaProcessing {
            $result = Test-SceneModelAvailable
            $result | Should -BeOfType [bool]
        }
    }

    It 'Convert-OnnxSceneOutput returns scene group and top labels for 365-class logits' {
        InModuleScope MediaProcessing {
            $flat = [single[]]::new(365)
            $flat[5] = 10.0
            $flat[9] = 8.0
            $flat[2] = 6.0
            $r = Convert-OnnxSceneOutput -FlatValues $flat -Count 365
            $r | Should -Not -BeNullOrEmpty
            $r.SceneGroup | Should -BeOfType [string]
            $r.SceneLabels.Count | Should -Be 3
            $r.TopScores.Count | Should -Be 3
            ($r.TopScores | Measure-Object -Sum).Sum | Should -BeLessThan 1.01
        }
    }

    It 'Invoke-OnnxSceneInference returns null when model path is missing' {
        InModuleScope MediaProcessing {
            $r = Invoke-OnnxSceneInference -ImagePath 'C:\does\not\exist.jpg' -ModelPath 'C:\no-model.onnx'
            $r | Should -BeNullOrEmpty
        }
    }
}

Describe 'local.steps.detect-scene.classify' {
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Classify-SceneMedia command is available in module scope' {
        InModuleScope MediaProcessing {
            (Get-Command Classify-SceneMedia -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
        }
    }

    It 'returns zero totals when batch has no images' {
        InModuleScope MediaProcessing {
            $tmpDir = Join-Path $TestDrive 'scene-empty'
            New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null
            $batch = [PSCustomObject]@{
                folders = @([PSCustomObject]@{ path = $tmpDir; files = @() })
                settings = [PSCustomObject]@{ processing = [PSCustomObject]@{} }
            }
            $bjPath = Join-Path $tmpDir 'batch.json'
            $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $bjPath

            Mock -CommandName Test-SceneModelAvailable -ModuleName MediaProcessing -MockWith { return $true }
            $r = Classify-SceneMedia -BatchJsonPath $bjPath
            $r.TotalImages | Should -Be 0
            $r.Classified | Should -Be 0
            $r.Errors | Should -Be 0
        }
    }

    It 'writes scene metadata from batch inference results' {
        InModuleScope MediaProcessing {
            $tmpDir = Join-Path $TestDrive 'scene-one'
            New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null

            $rec = [PSCustomObject]@{
                originalFileName = 'sample.jpg'
                resolvedPath = 'C:\fake\sample.jpg'
                corrupt = $false
                duplicate = $false
            }
            $batch = [PSCustomObject]@{
                folders = @([PSCustomObject]@{ path = $tmpDir; files = @($rec) })
                settings = [PSCustomObject]@{ processing = [PSCustomObject]@{} }
            }

            Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
            Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
            Mock -CommandName Test-SceneModelAvailable -ModuleName MediaProcessing { return $true }
            Mock -CommandName Invoke-OnnxSceneInferenceBatch -ModuleName MediaProcessing {
                return @(
                    [PSCustomObject]@{
                        Path = 'C:\fake\sample.jpg'
                        Error = $false
                        SceneGroup = 'indoor-cultural'
                        SceneLabels = @('art-gallery', 'museum-indoor', 'library-indoor')
                    }
                )
            }

            $r = Classify-SceneMedia -BatchJsonPath 'fake.json' -ThrottleLimit 4

            $r.TotalImages | Should -Be 1
            $r.Classified | Should -Be 1
            $r.Errors | Should -Be 0
            $rec.sceneGroup | Should -Be 'indoor-cultural'
            $rec.sceneLabels.Count | Should -Be 3
            Assert-MockCalled -CommandName Invoke-OnnxSceneInferenceBatch -ModuleName MediaProcessing -Times 1
        }
    }

    Context 'console-correctness — Classify-SceneMedia' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tempRoot = $tempRoot } {
                    Classify-SceneMedia -BatchJsonPath $batchPath -Path $tempRoot | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Classify-SceneMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'processes a real JPEG and emits FunctionSummary with classified file count' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'scene_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path $tmp 'test_file_01.jpg') | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Classify-SceneMedia -BatchJsonPath $b -Path $p | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Classify-SceneMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits ClassificationSkipped warning and outcome=success-with-warnings when resolvedPath is empty' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'scene_skip'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = Join-Path $tmp 'batch.json'

            try {
                $rec = [PSCustomObject]@{
                    originalFileName = 'no_path.jpg'
                    resolvedPath     = ''
                    corrupt          = $false
                    duplicate        = $false
                }
                $batch = [PSCustomObject]@{
                    folders  = @([PSCustomObject]@{ path = $tmp; files = @($rec) })
                    settings = [PSCustomObject]@{ processing = [PSCustomObject]@{} }
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath

                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; batch = $batch } {
                    param($b, $batch)
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { $batch }.GetNewClosure()
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                    Mock -CommandName Test-SceneModelAvailable -ModuleName MediaProcessing -MockWith { return $true }
                    Classify-SceneMedia -BatchJsonPath $b | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=ClassificationSkipped'
                $content | Should -Match 'level=Warning'
                $content | Should -Match 'outcome=success-with-warnings'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits ClassificationError warning when inference returns an error for a file' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'scene_err'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $fakePath = Join-Path $tmp 'img.jpg'
            $batchPath = Join-Path $tmp 'batch.json'

            try {
                $rec = [PSCustomObject]@{
                    originalFileName = 'img.jpg'
                    resolvedPath     = $fakePath
                    corrupt          = $false
                    duplicate        = $false
                }
                $batch = [PSCustomObject]@{
                    folders  = @([PSCustomObject]@{ path = $tmp; files = @($rec) })
                    settings = [PSCustomObject]@{ processing = [PSCustomObject]@{} }
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath

                $inferenceResult = @([PSCustomObject]@{ Path = $fakePath; Error = 'ONNX runtime failure'; SceneGroup = $null; SceneLabels = $null })

                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; batch = $batch; ir = $inferenceResult } {
                    param($b, $batch, $ir)
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { $batch }.GetNewClosure()
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                    Mock -CommandName Test-SceneModelAvailable -ModuleName MediaProcessing -MockWith { return $true }
                    Mock -CommandName Invoke-OnnxSceneInferenceBatch -ModuleName MediaProcessing -MockWith { $ir }.GetNewClosure()
                    Classify-SceneMedia -BatchJsonPath $b | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=ClassificationError'
                $content | Should -Match 'level=Warning'
                $content | Should -Match 'outcome=success-with-warnings'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits ClassificationMissing warning when inference returns no result for a file' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'scene_miss'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $fakePath = Join-Path $tmp 'img.jpg'
            $batchPath = Join-Path $tmp 'batch.json'

            try {
                $rec = [PSCustomObject]@{
                    originalFileName = 'img.jpg'
                    resolvedPath     = $fakePath
                    corrupt          = $false
                    duplicate        = $false
                }
                $batch = [PSCustomObject]@{
                    folders  = @([PSCustomObject]@{ path = $tmp; files = @($rec) })
                    settings = [PSCustomObject]@{ processing = [PSCustomObject]@{} }
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath

                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; batch = $batch } {
                    param($b, $batch)
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { $batch }.GetNewClosure()
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
                    Mock -CommandName Test-SceneModelAvailable -ModuleName MediaProcessing -MockWith { return $true }
                    Mock -CommandName Invoke-OnnxSceneInferenceBatch -ModuleName MediaProcessing -MockWith { return @() }
                    Classify-SceneMedia -BatchJsonPath $b | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=ClassificationMissing'
                $content | Should -Match 'level=Warning'
                $content | Should -Match 'outcome=success-with-warnings'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

Describe 'local.steps.detect-scene.gate-art' {
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'skips ONNX for outdoor scene groups and marks scene-gate' {
        InModuleScope MediaProcessing {
            $rec = [PSCustomObject]@{
                originalFileName = 'test.jpg'
                resolvedPath     = 'C:\fake\test.jpg'
                corrupt          = $false
                duplicate        = $false
                sceneGroup       = 'outdoor-nature'
            }
            $batch = [PSCustomObject]@{
                folders = @([PSCustomObject]@{ path = 'C:\fake'; files = @($rec) })
                settings = [PSCustomObject]@{ processing = [PSCustomObject]@{} }
            }

            Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }.GetNewClosure()
            Mock -CommandName Write-BatchJson -ModuleName MediaProcessing { }
            Mock -CommandName Test-ArtModelAvailable -ModuleName MediaProcessing -MockWith { return $true }
            Mock -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing -MockWith { @() }

            $null = Detect-ArtMedia -BatchJsonPath 'fake.json' -SkipPhiFallback

            $rec.artStatus | Should -Be 'not-art'
            $rec.artClassifiedBy | Should -Be 'scene-gate'
            Assert-MockCalled -CommandName Invoke-ArtOnnxInference -ModuleName MediaProcessing -Times 0
        }
    }
}

. "$PSScriptRoot/..\helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

Describe 'local.helpers.system.face-detection' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:modulePath = (Resolve-Path -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1')).Path
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module $script:modulePath -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module $script:modulePath -Force
    }

    Context 'Test-FaceDetectionAvailable' {
        It 'returns false when ModelPath is specified but does not exist' {
            InModuleScope MediaProcessing {
                $result = Test-FaceDetectionAvailable -ModelPath 'C:\does\not\exist\model.onnx'
                $result | Should -BeFalse
            }
        }

        It 'returns true when Python is available and ModelPath is omitted' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }

                $result = Test-FaceDetectionAvailable
                $result | Should -BeTrue
            }
        }

        It 'returns true when Python is available and ModelPath exists on disk' {
            InModuleScope MediaProcessing {
                $tmpModel = Join-Path $env:TEMP "mock_model_$PID.onnx"
                New-Item -Path $tmpModel -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }

                    $result = Test-FaceDetectionAvailable -ModelPath $tmpModel
                    $result | Should -BeTrue
                }
                finally { Remove-Item -LiteralPath $tmpModel -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns true when Python is absent but Test-OnnxRuntimeAvailable returns true' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith { $null }

                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'Test-OnnxRuntimeAvailable' } `
                    -MockWith { [PSCustomObject]@{ Name = 'Test-OnnxRuntimeAvailable' } }

                Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing `
                    -MockWith { return $true }

                $result = Test-FaceDetectionAvailable
                $result | Should -BeTrue
            }
        }
    }

    Context 'Get-FaceDetectionResults' {
        It 'throws when the input image file does not exist' {
            InModuleScope MediaProcessing {
                { $null = Get-FaceDetectionResults -ImagePath 'C:\does\not\exist\face.jpg' 2>&1 } | Should -Throw
            }
        }

        It 'returns empty array when Python is not available' {
            $tmpImage = Join-Path $env:TEMP "face_detect_input_$PID.jpg"
            $launcher = Join-Path $env:TEMP "face_detect_no_python_$PID.ps1"
            New-Item -Path $tmpImage -ItemType File -Force | Out-Null
            $helperPath = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\FaceDetection.ps1')).Path
            $systemRoot = $env:SystemRoot
            $systemPath = "$systemRoot\System32;$systemRoot;$systemRoot\System32\WindowsPowerShell\v1.0"
            $launcherScript = (@'
$helperPath = '{0}'
$env:Path = '{1}'
. $helperPath
$result = Get-FaceDetectionResults -ImagePath '{2}'
Write-Output (ConvertTo-Json -Compress -InputObject $result)
'@ -f $helperPath, $systemPath, $tmpImage)
            Set-Content -LiteralPath $launcher -Encoding UTF8 -Value $launcherScript
            try {
                $childOutput = pwsh -NoProfile -File $launcher
                $result = $childOutput | ConvertFrom-Json
                $result | Should -BeNull
            }
            finally {
                Remove-Item -LiteralPath $tmpImage,$launcher -Force -ErrorAction SilentlyContinue
            }
        }

        It 'returns parsed JSON when the Python helper exits successfully' {
            $tmpImage = Join-Path $env:TEMP "face_detect_input_$PID.jpg"
            $pythonStubDir = Join-Path $env:TEMP "face_detect_python_stub_$PID"
            $pythonStub = Join-Path $pythonStubDir 'python.ps1'
            $launcher = Join-Path $env:TEMP "face_detect_python_success_$PID.ps1"
            New-Item -Path $tmpImage -ItemType File -Force | Out-Null
            New-Item -Path $pythonStubDir -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath $pythonStub -Encoding UTF8 -Value @'
Write-Output '[{"label":"face","confidence":0.99}]'
exit 0
'@
            $helperPath = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\FaceDetection.ps1')).Path
            $systemRoot = $env:SystemRoot
            $systemPath = "$systemRoot\System32;$systemRoot;$systemRoot\System32\WindowsPowerShell\v1.0"
            $launcherScript = (@'
$helperPath = '{0}'
$env:Path = '{1}'
. $helperPath
$result = Get-FaceDetectionResults -ImagePath '{2}'
Write-Output (ConvertTo-Json -Compress -InputObject $result)
'@ -f $helperPath, "$pythonStubDir;$systemPath", $tmpImage)
            Set-Content -LiteralPath $launcher -Encoding UTF8 -Value $launcherScript
            try {
                $childOutput = pwsh -NoProfile -File $launcher
                $result = $childOutput | ConvertFrom-Json
                $faces = @($result)
                $faces.Count | Should -Be 1
                $faces[0].label | Should -Be 'face'
                $faces[0].confidence | Should -Be 0.99
            }
            finally {
                Remove-Item -LiteralPath $tmpImage,$pythonStub,$launcher -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $pythonStubDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Queues XMP-mwg-rs:Regions via Write-FaceRegionsToExif' {
        $rec = InModuleScope MediaProcessing {
            $rec = [PSCustomObject]@{ resolvedPath = 'fake.jpg'; steps = ''; updatedMeta = $null }
            $regions = @(
                [ordered]@{ x = 0.2; y = 0.3; w = 0.1; h = 0.15 },
                [ordered]@{ x = 0.6; y = 0.2; w = 0.12; h = 0.18 }
            )

            Write-FaceRegionsToExif -Record $rec -Regions $regions
            return $rec
        }

        $rec.pendingMeta | Should -Not -BeNullOrEmpty
        $rec.pendingMeta['XMP-mwg-rs:Regions'].Count | Should -Be 2
        $rec.pendingMeta['XMP-mwg-rs:Regions'][0].x | Should -Be 0.2
        $rec.pendingMeta['XMP-mwg-rs:Regions'][1].h | Should -Be 0.18
    }

    It 'Serializes XMP-mwg-rs:Regions into the exiftool argfile' {
        $tmp = Join-Path $env:TEMP "face_detection_test_$PID"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $file = Join-Path $tmp 'img.jpg'
            New-Item -Path $file -ItemType File -Force | Out-Null
            Set-Variable -Name pendingArgContent -Value $null -Scope Global

            $result = InModuleScope MediaProcessing {
                function Invoke-ExifTool {
                    param($arg1, $arg2)
                    if ($arg1 -eq '-@' -and (Test-Path -Path $arg2)) {
                        Set-Variable -Name pendingArgContent -Value ([System.IO.File]::ReadAllText($arg2)) -Scope Global
                        Set-Variable -Name LASTEXITCODE -Value 0 -Scope Global
                    }
                }

                $file = Join-Path $env:TEMP "face_detection_test_$PID\img.jpg"
                $rec = [PSCustomObject]@{ resolvedPath = $file; originalFileName = 'img.jpg'; updatedMeta = $null; steps = '' }
                Set-PendingMeta -Record $rec -Fields ([ordered]@{
                    'XMP-mwg-rs:Regions' = @(
                        [ordered]@{ x = 0.1; y = 0.2; w = 0.3; h = 0.4 }
                    )
                })

                Write-PendingMeta -Records @($rec)
            }

            $result.Errors | Should -Be 0
            $pendingArgContent = Get-Variable -Name pendingArgContent -Scope Global -ValueOnly
            $pendingArgContent | Should -Match '-XMP-mwg-rs:Regions=\{RegionList=\[\{Area=\{X=0\.1,Y=0\.2,W=0\.3,H=0\.4,Unit=normalized\},Name=,Type=Face\}\]\}'
        }
        finally {
            Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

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

Describe 'Get-CameraLensInfo (spec tests 32-33)' {
    It 'returns back-wide and lens for iPhone 8 at 4032x3024 (test 32)' {
        InModuleScope MediaProcessing {
            $result = Get-CameraLensInfo -Make 'Apple' -Model 'iPhone 8' -PixelCount (4032L * 3024L)
            $result                 | Should -Not -BeNullOrEmpty
            $result.inferredCamera  | Should -Be 'back-wide'
            $result.lensModel       | Should -BeLike '*4.0mm*'
            $result.focalLength35mm | Should -Be 28
            $result.inferenceSource | Should -Be 'resolution'
        }
    }
    It 'returns front camera for iPhone 8 at 3088x2316 (test 32)' {
        InModuleScope MediaProcessing {
            $result = Get-CameraLensInfo -Make 'Apple' -Model 'iPhone 8' -PixelCount (3088L * 2316L)
            $result.inferredCamera  | Should -Be 'front'
            $result.inferenceSource | Should -Be 'resolution'
        }
    }
    It 'returns null when ExistingLensModel is set (do not overwrite, test 32)' {
        InModuleScope MediaProcessing {
            $result = Get-CameraLensInfo -Make 'Apple' -Model 'iPhone 8' -PixelCount (4032L * 3024L) -ExistingLensModel 'Existing Lens'
            $result | Should -BeNullOrEmpty
        }
    }
    It 'returns back-tele for iPhone 13 Pro at FocalLength 7.7mm (test 33)' {
        InModuleScope MediaProcessing {
            $result = Get-CameraLensInfo -Make 'Apple' -Model 'iPhone 13 Pro' -FocalLength 7.7
            $result.inferredCamera  | Should -Be 'back-tele'
            $result.inferenceSource | Should -Be 'focal-length'
        }
    }
    It 'returns back-ultrawide for iPhone 13 Pro at FocalLength 1.57mm (test 33)' {
        InModuleScope MediaProcessing {
            $result = Get-CameraLensInfo -Make 'Apple' -Model 'iPhone 13 Pro' -FocalLength 1.57
            $result.inferredCamera | Should -Be 'back-ultrawide'
        }
    }
    It 'returns back-unknown when resolution is ambiguous and FocalLength absent (test 33)' {
        InModuleScope MediaProcessing {
            # iPhone 13 Pro has three 12MP sensors — same resolution cannot disambiguate
            $result = Get-CameraLensInfo -Make 'Apple' -Model 'iPhone 13 Pro' -PixelCount (4032L * 3024L)
            $result.inferredCamera    | Should -Be 'back-unknown'
            $result.inferenceSource   | Should -Be 'ambiguous'
        }
    }
    It 'returns null for unknown Make/Model' {
        InModuleScope MediaProcessing {
            $result = Get-CameraLensInfo -Make 'Unknown' -Model 'Unknown Model' -PixelCount 12000000L
            $result | Should -BeNullOrEmpty
        }
    }
    It 'accepts injectable LookupTable for tests' {
        InModuleScope MediaProcessing {
            $fakeTable = @{
                'TestMake|TestModel' = @{
                    Sensors = @(
                        @{ Camera='back-wide'; Megapixels=12; FocalLength=5.0; FocalLength35mm=28; Aperture='f/1.8'; LensModel='Test 5.0mm f/1.8' }
                    )
                }
            }
            $result = Get-CameraLensInfo -Make 'TestMake' -Model 'TestModel' -PixelCount 12000000L -LookupTable $fakeTable
            $result.inferredCamera | Should -Be 'back-wide'
            $result.lensModel      | Should -Be 'Test 5.0mm f/1.8'
        }
    }
}

. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe 'local.helpers.system.local-llm-wrapper' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'exports Invoke-LocalLlm' {
        InModuleScope MediaProcessing {
            (Get-Command Invoke-LocalLlm -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
        }
    }

    It 'returns structured multi-task results' {
        InModuleScope MediaProcessing {
            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }
            $request = [PSCustomObject]@{
                task    = 'multi-task'
                prompt  = 'Describe this image'
                context = [ordered]@{ FileName = 'sample.jpg' }
            }
            $results = Invoke-LocalLlm -Requests @($request)
            $results.Count | Should -Be 1
            $result = $results[0]
            $result.Status | Should -Be 'ok'
            $result.Keywords | Should -Contain 'ai-generated'
            $result.QualityFlags | Should -Contain 'usable'
            $result.IsNsfw | Should -BeFalse
            $result.PlaceCategory | Should -Be 'unknown'
        }
    }

    It 'returns an AI caption for caption-generate tasks' {
        InModuleScope MediaProcessing {
            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }
            $request = [PSCustomObject]@{
                task    = 'caption-generate'
                prompt  = 'Write a caption for this photo'
                context = [ordered]@{ FileName = 'holiday.png' }
            }
            $results = Invoke-LocalLlm -Requests @($request)
            $result = $results[0]
            $result.Status | Should -Be 'ok'
            $result.Caption | Should -Match 'holiday.png'
        }
    }

    It 'returns a boolean when bundled model path is overridden' {
        InModuleScope MediaProcessing {
            $script:BundledLlmModelPath = Join-Path $PSScriptRoot ('llm-missing-{0}.gguf' -f ([guid]::NewGuid()))
            $result = Test-LocalLlmAvailable
            $result | Should -BeOfType [bool]
            $script:BundledLlmModelPath = $null
        }
    }

    It 'returns error results when LLM is unavailable' {
        InModuleScope MediaProcessing {
            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $false }
            $request = [PSCustomObject]@{
                task   = 'content-tag'
                prompt = 'Tag the image'
            }
            $results = Invoke-LocalLlm -Requests @($request)
            $results[0].Status | Should -Be 'error'
            $results[0].Error  | Should -Be 'Local LLM unavailable'
        }
    }

    It 'uses the bundled model path for all tasks' {
        InModuleScope MediaProcessing {
            $capturedModel = $null
            Mock -CommandName Invoke-LocalLlmCompletion -ModuleName MediaProcessing -MockWith {
                param($Prompt, $MaxTokens)
                $null = $Prompt
                $script:capturedModel = script:Get-BundledLlmModelPath
                return [PSCustomObject]@{ completion = 'ok'; tokens = $MaxTokens }
            }
            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }

            $requests = @(
                [PSCustomObject]@{ task = 'multi-task';      prompt = 'Analyze image' },
                [PSCustomObject]@{ task = 'caption-generate'; prompt = 'Write a caption' }
            )

            $results = Invoke-LocalLlm -Requests $requests
            $results[0].ModelUsed | Should -Be (InModuleScope MediaProcessing { script:Get-BundledLlmModelPath })
            $results[1].ModelUsed | Should -Be (InModuleScope MediaProcessing { script:Get-BundledLlmModelPath })
        }
    }
}

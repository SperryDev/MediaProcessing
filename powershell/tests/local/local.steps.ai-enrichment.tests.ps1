. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.ai-enrichment' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'exports Invoke-AiEnrichment' {
        InModuleScope MediaProcessing {
            (Get-Command Invoke-AiEnrichment -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
        }
    }

    It 'queues AI keywords and caption metadata in batch pendingMeta' {
        InModuleScope MediaProcessing {
            $tmp = Join-Path $env:TEMP "ai_enrichment_test_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $tmp 'photo.jpg'
            New-Item -Path $filePath -ItemType File -Force | Out-Null

            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath = $tmp
                settings = [PSCustomObject]@{ ai = [PSCustomObject]@{ enabled = $true; modelPath = 'model.gguf'; fastModelPath = 'fast.gguf' } }
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = 'photo.jpg'
                                originalFolder = $null
                                fileType = 'image'
                                fileSizeInKb = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate = $null
                                originalMeta = [PSCustomObject]@{}
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                                resolvedPath = $filePath
                            })
                    })
            }

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }

            $script:LlmCalled = $false
            $LlmInvoke = {
                param($Requests, $ModelPath, $FastModelPath)
                [void]$ModelPath
                [void]$FastModelPath
                $script:LlmCalled = $true
                return @(
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'multi-task'
                        Request = $Requests[0]
                        Keywords = @('sunset','beach')
                        QualityFlags = @('blurry')
                        PlaceCategory = 'beach'
                        IsNsfw = $false
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'caption-generate'
                        Request = $Requests[1]
                        Caption = 'A beautiful sunset over the ocean.'
                    }
                )
            }

            try {
                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $batchPath -LlmInvoke $LlmInvoke
                $result.Enriched | Should -Be 2
                $result.KeywordsAdded | Should -Be 1
                $result.CaptionsGenerated | Should -Be 1
                $result.NsfwFlagged | Should -Be 0
                $result.Errors | Should -Be 0
                $result.BatchJsonPath | Should -Be $batchPath
                $script:LlmCalled | Should -BeTrue

                $loaded = Read-BatchJson -Path $batchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.PSObject.Properties.Name | Should -Contain 'pendingMeta'
                $fileRecord.PSObject.Properties.Name | Should -Contain 'pendingKeywords'
                $fileRecord.pendingMeta.'IPTC:Caption-Abstract' | Should -Be 'A beautiful sunset over the ocean.'
                $fileRecord.pendingMeta.'XMP:Description' | Should -Be 'A beautiful sunset over the ocean.'
                $fileRecord.pendingKeywords | Should -Contain 'sunset'
                $fileRecord.pendingKeywords | Should -Contain 'beach'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:ai-tagged'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:quality:blurry'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:place:beach'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:ai-captioned'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    It 'queues quality assessment keywords for blurry/out-of-focus and meme images' {
        InModuleScope MediaProcessing {
            $tmp = Join-Path $env:TEMP "ai_enrichment_quality_assess_test_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $tmp 'photo.jpg'
            New-Item -Path $filePath -ItemType File -Force | Out-Null

            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath = $tmp
                settings = [PSCustomObject]@{ ai = [PSCustomObject]@{ enabled = $true; modelPath = 'model.gguf'; fastModelPath = 'fast.gguf' } }
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = 'photo.jpg'
                                originalFolder = $null
                                fileType = 'image'
                                fileSizeInKb = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate = $null
                                originalMeta = [PSCustomObject]@{}
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                                resolvedPath = $filePath
                            })
                    })
            }

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }

            $LlmInvoke = {
                param($Requests, $ModelPath, $FastModelPath)
                [void]$ModelPath
                [void]$FastModelPath
                return @(
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'multi-task'
                        Request = $Requests[0]
                        Keywords = @('sunset')
                        QualityFlags = @()
                        PlaceCategory = 'beach'
                        IsNsfw = $false
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'quality-assess'
                        Request = $Requests[1]
                        QualityFlags = @('blurry','out-of-focus')
                        Keywords = @('meme')
                        IsMeme = $true
                    }
                )
            }

            try {
                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $batchPath -LlmInvoke $LlmInvoke
                $result.QualityAssessed | Should -Be 1

                $loaded = Read-BatchJson -Path $batchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:quality:blurry'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:quality:out-of-focus'
                $fileRecord.pendingKeywords | Should -Contain 'meme'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:quality:meme'

                $filterBatchPath = Join-Path $tmp 'MediaProcessing-Batch_filter.json'
                $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $filterBatchPath -Encoding UTF8

                $LlmInvokeFilter = {
                    param($Requests, $ModelPath, $FastModelPath)
                    [void]$ModelPath
                    [void]$FastModelPath
                    return @(
                        [PSCustomObject]@{
                            Status = 'ok'
                            Task = 'quality-assess'
                            Request = $Requests | Where-Object { $_.Task -eq 'quality-assess' } | Select-Object -First 1
                            QualityFlags = @('filter')
                            Keywords = @('vintage')
                        }
                    )
                }

                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $filterBatchPath -LlmInvoke $LlmInvokeFilter
                $result.QualityAssessed | Should -Be 1

                $loaded = Read-BatchJson -Path $filterBatchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:quality:filter'
                $fileRecord.pendingKeywords | Should -Contain 'vintage'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    It 'uses ONNX-based NSFW classification when configured' {
        InModuleScope MediaProcessing {
            $tmp = Join-Path $env:TEMP "ai_enrichment_nsfw_test_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $tmp 'photo.jpg'
            New-Item -Path $filePath -ItemType File -Force | Out-Null

            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath = $tmp
                settings = [PSCustomObject]@{
                    ai = [PSCustomObject]@{
                        enabled = $true; modelPath = 'model.gguf'; fastModelPath = 'fast.gguf'
                        models = [PSCustomObject]@{
                            nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = 'nsfw.onnx'; provider = 'cpu'; confidenceThreshold = 0.5 }
                        }
                    }
                }
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = 'photo.jpg'
                                originalFolder = $null
                                fileType = 'image'
                                fileSizeInKb = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate = $null
                                originalMeta = [PSCustomObject]@{}
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                                resolvedPath = $filePath
                            })
                    })
            }

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }
            Mock -CommandName Invoke-LocalLlm -ModuleName MediaProcessing -MockWith {
                param($Requests, $ModelPath, $FastModelPath)
                [void]$ModelPath
                [void]$FastModelPath
                return @(
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'multi-task'
                        Request = $Requests[0]
                        Keywords = @('sunset')
                        QualityFlags = @()
                        PlaceCategory = 'beach'
                        IsNsfw = $true
                    }
                )
            }
            Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing -MockWith { return $true }
            Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -MockWith {
                return @(
                    [PSCustomObject]@{ path = $filePath; status = 'positive'; score = 0.92 }
                )
            }

            try {
                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $batchPath
                $result.NsfwFlagged | Should -Be 1

                $loaded = Read-BatchJson -Path $batchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:ai-nsfw'
                $fileRecord.pendingKeywords | Should -Contain 'NSFW'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    It 'skips ONNX NSFW detection when phi marks the image safe' {
        InModuleScope MediaProcessing {
            $tmp = Join-Path $env:TEMP "ai_enrichment_nsfw_prefilter_test_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $tmp 'photo.jpg'
            New-Item -Path $filePath -ItemType File -Force | Out-Null

            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath = $tmp
                settings = [PSCustomObject]@{
                    ai = [PSCustomObject]@{
                        enabled = $true; modelPath = 'model.gguf'; fastModelPath = 'fast.gguf'
                        models = [PSCustomObject]@{
                            nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = 'nsfw.onnx'; provider = 'cpu'; confidenceThreshold = 0.5 }
                        }
                    }
                }
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = 'photo.jpg'
                                originalFolder = $null
                                fileType = 'image'
                                fileSizeInKb = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate = $null
                                originalMeta = [PSCustomObject]@{}
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                                resolvedPath = $filePath
                            })
                    })
            }

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }
            Mock -CommandName Invoke-LocalLlm -ModuleName MediaProcessing -MockWith {
                param($Requests, $ModelPath, $FastModelPath)
                [void]$ModelPath
                [void]$FastModelPath
                return @(
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'multi-task'
                        Request = $Requests[0]
                        Keywords = @('sunset')
                        QualityFlags = @()
                        PlaceCategory = 'beach'
                        IsNsfw = $false
                    }
                )
            }
            Mock -CommandName Get-ContentModerationResults -ModuleName MediaProcessing -MockWith {
                throw 'Get-ContentModerationResults should not be called when phi marks the image safe'
            }

            try {
                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $batchPath
                $result.NsfwFlagged | Should -Be 0

                $loaded = Read-BatchJson -Path $batchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.pendingKeywords | Should -Not -Contain 'pipeline:ai-nsfw'
                $fileRecord.pendingKeywords | Should -Not -Contain 'NSFW'
                $fileRecord.aiNsfw | Should -BeFalse
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    It 'applies scan-detect and scene-classify AI responses to batch metadata' {
        InModuleScope MediaProcessing {
            $tmp = Join-Path $env:TEMP "ai_enrichment_scan_test_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $tmp 'photo.jpg'
            New-Item -Path $filePath -ItemType File -Force | Out-Null

            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath = $tmp
                settings = [PSCustomObject]@{ ai = [PSCustomObject]@{ enabled = $true; modelPath = 'model.gguf'; fastModelPath = 'fast.gguf' } }
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = 'photo.jpg'
                                originalFolder = $null
                                fileType = 'image'
                                fileSizeInKb = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate = $null
                                originalMeta = [PSCustomObject]@{ }
                                isScannedPrint = $false
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                                resolvedPath = $filePath
                            })
                    })
            }

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }

            $LlmInvoke = {
                param($Requests, $ModelPath, $FastModelPath)
                [void]$ModelPath
                [void]$FastModelPath
                return @(
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'multi-task'
                        Request = $Requests[0]
                        Keywords = @('sunny')
                        QualityFlags = @('sharp')
                        PlaceCategory = 'park'
                        IsNsfw = $false
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'scene-classify'
                        Request = $Requests[1]
                        PlaceCategory = 'forest'
                        Keywords = @('trees','outdoors')
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'scan-detect'
                        Request = $Requests[2]
                        IsScannedPrint = $true
                        EraEstimate = '1980s'
                    }
                )
            }

            try {
                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $batchPath -LlmInvoke $LlmInvoke
                $result.SceneClassified | Should -Be 1
                $result.ScanDetected | Should -Be 1
                $result.Enriched | Should -Be 3

                $loaded = Read-BatchJson -Path $batchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:place:forest'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:ai-scanned-print'
                $fileRecord.aiScannedPrint | Should -BeTrue
                $fileRecord.aiScanEraEstimate | Should -Be '1980s'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    It 'stores OCR text on scanned print records when OCR extraction runs' {
        InModuleScope MediaProcessing {
            $tmp = Join-Path $env:TEMP "ai_enrichment_ocr_test_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $tmp 'scan.jpg'
            New-Item -Path $filePath -ItemType File -Force | Out-Null

            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath = $tmp
                settings = [PSCustomObject]@{ ai = [PSCustomObject]@{ enabled = $true; modelPath = 'model.gguf'; fastModelPath = 'fast.gguf' } }
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = 'scan.jpg'
                                originalFolder = $null
                                fileType = 'image'
                                fileSizeInKb = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate = $null
                                originalMeta = [PSCustomObject]@{ }
                                isScannedPrint = $true
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                                resolvedPath = $filePath
                            })
                    })
            }

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }
            $LlmInvoke = {
                param($Requests, $ModelPath, $FastModelPath)
                [void]$ModelPath
                [void]$FastModelPath
                return @(
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'multi-task'
                        Request = $Requests[0]
                        Keywords = @('document')
                        QualityFlags = @()
                        PlaceCategory = 'office'
                        IsNsfw = $false
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'scene-classify'
                        Request = $Requests[1]
                        PlaceCategory = 'office'
                        Keywords = @('paper','document')
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'ocr-extract'
                        Request = $Requests[2]
                        OcrText = 'Total: $12.50'
                    }
                )
            }

            try {
                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $batchPath -LlmInvoke $LlmInvoke
                $result.OcrExtracted | Should -Be 1

                $loaded = Read-BatchJson -Path $batchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.aiOcrText | Should -Be 'Total: $12.50'
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:ai-ocr'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    It 'detects semantic corruption with AI enrichment and stores the reason' {
        InModuleScope MediaProcessing {
            $tmp = Join-Path $env:TEMP "ai_enrichment_semantic_corrupt_test_$PID"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $tmp 'image.jpg'
            New-Item -Path $filePath -ItemType File -Force | Out-Null

            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath = $tmp
                settings = [PSCustomObject]@{ ai = [PSCustomObject]@{ enabled = $true; modelPath = 'model.gguf'; fastModelPath = 'fast.gguf' } }
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders = @(
                    [PSCustomObject]@{
                        relativePath = '.'
                        mediaFileCount = 1
                        files = @(
                            [PSCustomObject]@{
                                id = [guid]::NewGuid().ToString()
                                originalFileName = 'image.jpg'
                                originalFolder = $null
                                fileType = 'image'
                                fileSizeInKb = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate = $null
                                originalMeta = [PSCustomObject]@{ }
                                steps = ''
                                corrupt = $false
                                duplicate = $false
                                resolvedPath = $filePath
                            })
                    })
            }

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-LocalLlmAvailable -ModuleName MediaProcessing -MockWith { return $true }
            $LlmInvoke = {
                param($Requests, $ModelPath, $FastModelPath)
                [void]$ModelPath
                [void]$FastModelPath
                return @(
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'multi-task'
                        Request = $Requests[0]
                        Keywords = @('document')
                        QualityFlags = @()
                        PlaceCategory = 'office'
                        IsNsfw = $false
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'scene-classify'
                        Request = $Requests[1]
                        PlaceCategory = 'office'
                        Keywords = @('paper','document')
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'scan-detect'
                        Request = $Requests[2]
                        IsScannedPrint = $false
                    },
                    [PSCustomObject]@{
                        Status = 'ok'
                        Task = 'semantic-corrupt'
                        Request = $Requests[3]
                        IsCorrupt = $true
                        Reason = 'Broken JPEG header'
                    }
                )
            }

            try {
                $result = Invoke-AiEnrichment -Path $tmp -BatchJsonPath $batchPath -LlmInvoke $LlmInvoke
                $result.SemanticCorruptDetected | Should -Be 1
                $result.Enriched | Should -Be 4

                $loaded = Read-BatchJson -Path $batchPath
                $fileRecord = $loaded.folders[0].files[0]
                $fileRecord.pendingKeywords | Should -Contain 'pipeline:ai-corrupt'
                $fileRecord.aiSemanticCorrupt | Should -BeTrue
                $fileRecord.aiSemanticCorruptReason | Should -Be 'Broken JPEG header'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    Context 'console-correctness — Invoke-AiEnrichment' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tempRoot = $tempRoot } {
                    Invoke-AiEnrichment -Path $tempRoot -BatchJsonPath $batchPath | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Invoke-AiEnrichment'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'processes a real JPEG and emits FunctionSummary with processed file count' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'ai_enrich_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path -Path $tmp -ChildPath 'test_file_01.jpg') | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Invoke-AiEnrichment -Path $p -BatchJsonPath $b | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Invoke-AiEnrichment'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Describe 'Get-AiEnrichmentSettings reads ai.models' {
        It 'reads nsfwDetector from ai.models not processing' {
            InModuleScope MediaProcessing {
                $s = Get-AiEnrichmentSettings -Settings ([PSCustomObject]@{
                    ai = [PSCustomObject]@{
                        defaultProvider = 'auto'
                        models = [PSCustomObject]@{
                            nsfwDetector = [PSCustomObject]@{ enabled=$true; modelPath='C:\nsfw.onnx'; provider='auto'; confidenceThreshold=0.7 }
                        }
                    }
                })
                $s.nsfwEnabled             | Should -Be $true
                $s.nsfwModelPath           | Should -Be 'C:\nsfw.onnx'
                $s.nsfwConfidenceThreshold | Should -Be 0.7
            }
        }

        It 'returns nsfwEnabled=false when ai.models.nsfwDetector.enabled=false' {
            InModuleScope MediaProcessing {
                $s = Get-AiEnrichmentSettings -Settings ([PSCustomObject]@{
                    ai = [PSCustomObject]@{
                        models = [PSCustomObject]@{
                            nsfwDetector = [PSCustomObject]@{ enabled=$false; modelPath=$null; provider='auto'; confidenceThreshold=0.5 }
                        }
                    }
                })
                $s.nsfwEnabled | Should -Be $false
            }
        }

        It 'falls back to defaults when ai.models absent' {
            InModuleScope MediaProcessing {
                $s = Get-AiEnrichmentSettings -Settings ([PSCustomObject]@{
                    ai = [PSCustomObject]@{ defaultProvider='auto' }
                })
                $s.nsfwEnabled | Should -Be $false
                $s.nsfwConfidenceThreshold | Should -Be 0.5
            }
        }
    }
}


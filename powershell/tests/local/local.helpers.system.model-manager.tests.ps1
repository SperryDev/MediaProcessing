. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
Describe 'local.helpers.system.model-manager' {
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

    # -------------------------------------------------------------------------
    # Get-ModelManifest
    # -------------------------------------------------------------------------
    Context 'Get-ModelManifest' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:ModelManifestCache    = $null
                $script:ModelManifestCachedAt = [datetime]::MinValue
            }
        }

        It 'returns parsed manifest hashtable on success' {
            InModuleScope MediaProcessing {
                $fixture = '{"version":1,"models":{"nsfw":{"filename":"nsfw.onnx","sha256":"abc","downloadUrl":"https://example.com/nsfw.onnx","bundledPath":"src/requirements/models/nsfw.onnx"}}}'
                Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200; Content = $fixture } }
                $cacheDir = Join-Path $env:TEMP "mmtest_$PID"
                New-Item -Path $cacheDir -ItemType Directory -Force | Out-Null
                $cachePath = Join-Path $cacheDir 'model-manifest.cached.json'
                Mock script:Get-ModelManifestCachePath { $cachePath }
                $result = Get-ModelManifest
                $result | Should -Not -BeNullOrEmpty
                $result.version | Should -Be 1
                $result.models.nsfw.sha256 | Should -Be 'abc'
                Remove-Item $cacheDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'writes cache on successful fetch' {
            InModuleScope MediaProcessing {
                $fixture = '{"version":1,"models":{}}'
                Mock Invoke-WebRequest { [PSCustomObject]@{ StatusCode = 200; Content = $fixture } }
                $cacheDir = Join-Path $env:TEMP "mmtest_cache_$PID"
                New-Item -Path $cacheDir -ItemType Directory -Force | Out-Null
                $cachePath = Join-Path $cacheDir 'model-manifest.cached.json'
                Mock script:Get-ModelManifestCachePath { $cachePath }
                Get-ModelManifest | Out-Null
                (Test-Path -LiteralPath $cachePath) | Should -BeTrue
                Remove-Item $cacheDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'falls back to cache when Invoke-WebRequest throws' {
            InModuleScope MediaProcessing {
                Mock Invoke-WebRequest { throw 'network error' }
                $cacheDir = Join-Path $env:TEMP "mmtest_fb_$PID"
                New-Item -Path $cacheDir -ItemType Directory -Force | Out-Null
                $cachePath = Join-Path $cacheDir 'model-manifest.cached.json'
                '{"version":1,"models":{"nsfw":{"sha256":"cached123"}}}' | Set-Content -LiteralPath $cachePath
                Mock script:Get-ModelManifestCachePath { $cachePath }
                $result = Get-ModelManifest
                $result.models.nsfw.sha256 | Should -Be 'cached123'
                Remove-Item $cacheDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'returns $null when both remote and cache fail' {
            InModuleScope MediaProcessing {
                Mock Invoke-WebRequest { throw 'network error' }
                $cachePath = Join-Path $env:TEMP "mmtest_nocache_$PID.json"
                Mock Get-ModelManifestCachePath { $cachePath }
                Mock Get-ModelManifestPath { Join-Path $env:TEMP "mmtest_repo_$PID.json" }
                $result = Get-ModelManifest
                $result | Should -BeNullOrEmpty
            }
        }

        It 'falls back to repo manifest when remote and cache fail' {
            InModuleScope MediaProcessing {
                Mock Invoke-WebRequest { throw 'network error' }
                $cachePath = Join-Path $env:TEMP "mmtest_nocache_$PID.json"
                $repoPath = Join-Path $env:TEMP "mmtest_repo_$PID.json"
                '{"version":1,"models":{"nsfw":{"sha256":"repo123"}}}' | Set-Content -LiteralPath $repoPath -Encoding UTF8
                Mock Get-ModelManifestCachePath { $cachePath }
                Mock Get-ModelManifestPath { $repoPath }
                $result = Get-ModelManifest
                $result.models.nsfw.sha256 | Should -Be 'repo123'
                Remove-Item $repoPath -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # -------------------------------------------------------------------------
    # Test-ModelIsCustomPath
    # -------------------------------------------------------------------------
    Context 'Test-ModelIsCustomPath' {
        It 'returns $false when modelPath is null' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ modelPath = $null }
                            }
                        }
                    }
                }
                Test-ModelIsCustomPath -ModelName 'nsfw' -Batch $batch | Should -BeFalse
            }
        }

        It 'returns $false when modelPath is empty string' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ modelPath = '' }
                            }
                        }
                    }
                }
                Test-ModelIsCustomPath -ModelName 'nsfw' -Batch $batch | Should -BeFalse
            }
        }

        It 'returns $true when modelPath is a non-empty string' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ modelPath = 'C:\custom\nsfw.onnx' }
                            }
                        }
                    }
                }
                Test-ModelIsCustomPath -ModelName 'nsfw' -Batch $batch | Should -BeTrue
            }
        }
    }

    # -------------------------------------------------------------------------
    # Get-ModelOnDiskHash
    # -------------------------------------------------------------------------
    Context 'Get-ModelOnDiskHash' {
        It 'returns $null for a non-existent file' {
            InModuleScope MediaProcessing {
                $result = Get-ModelOnDiskHash -FilePath 'C:\does\not\exist\model.onnx'
                $result | Should -BeNullOrEmpty
            }
        }

        It 'returns SHA-256 hex for an existing file' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "mmhash_$PID.onnx"
                [System.IO.File]::WriteAllBytes($tmp, [byte[]]@(1, 2, 3))
                $expected = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLower()
                $result = Get-ModelOnDiskHash -FilePath $tmp
                $result | Should -Be $expected
                Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            }
        }

        It 'returns cached hash from sidecar for .gguf files when LastWriteTime matches' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "mmhash_$PID.gguf"
                [System.IO.File]::WriteAllBytes($tmp, [byte[]]@(10, 20, 30))
                $lwt = (Get-Item -LiteralPath $tmp).LastWriteTime.Ticks
                $sidecar = "$tmp.sha256"
                "deadbeef $lwt" | Set-Content -LiteralPath $sidecar
                $result = Get-ModelOnDiskHash -FilePath $tmp
                $result | Should -Be 'deadbeef'
                Remove-Item $tmp, $sidecar -Force -ErrorAction SilentlyContinue
            }
        }

        It 'recomputes hash for .gguf when sidecar LastWriteTime does not match' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "mmhash2_$PID.gguf"
                [System.IO.File]::WriteAllBytes($tmp, [byte[]]@(10, 20, 30))
                $sidecar = "$tmp.sha256"
                "deadbeef 999999" | Set-Content -LiteralPath $sidecar
                $expected = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLower()
                $result = Get-ModelOnDiskHash -FilePath $tmp
                $result | Should -Be $expected
                Remove-Item $tmp, $sidecar -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # -------------------------------------------------------------------------
    # Invoke-ModelPreflight
    # -------------------------------------------------------------------------
    Context 'Invoke-ModelPreflight' {
        It 'returns $null state when on-disk hash matches manifest' {
            InModuleScope MediaProcessing {
                $tmpName = "mmpf_$PID.onnx"
                $tmp = Join-Path $env:TEMP $tmpName
                [System.IO.File]::WriteAllBytes($tmp, [byte[]]@(1, 2, 3))
                $hash = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLower()
                Mock Get-ModelManifest {
                    @{ version = 1; models = @{
                        nsfw = @{ sha256 = $hash; bundledPath = 'src/requirements/models/nsfw_image_detection.onnx'; downloadUrl = 'https://example.com'; filename = $tmpName }
                    }}
                }
                Mock Resolve-ModelBundledPath { $tmp }
                Mock Test-ModelIsCustomPath { $false }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $false
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = $null }
                                artClassification = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                                faceDetection = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                            }
                        }
                    }
                }
                $state = Invoke-ModelPreflight -Batch $batch
                $state['nsfw'] | Should -BeNullOrEmpty
                Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            }
        }

        It 'returns a ThreadJob when hash mismatches manifest' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "mmpf_mismatch_$PID.onnx"
                [System.IO.File]::WriteAllBytes($tmp, [byte[]]@(1, 2, 3))
                Mock Get-ModelManifest {
                    @{ version = 1; models = @{
                        nsfw = @{ sha256 = 'differenthash'; bundledPath = 'src/requirements/models/nsfw.onnx'; downloadUrl = 'https://example.com/nsfw.onnx'; filename = 'nsfw.onnx' }
                    }}
                }
                Mock Resolve-ModelBundledPath { $tmp }
                Mock Test-ModelIsCustomPath { $false }
                Mock Invoke-ModelUpdateJob { Start-ThreadJob -ScriptBlock { 'ok' } }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $false
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = $null }
                                artClassification = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                                faceDetection = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                            }
                        }
                    }
                }
                $state = Invoke-ModelPreflight -Batch $batch
                $state['nsfw'] | Should -Not -BeNullOrEmpty
                $state['nsfw'] | Stop-Job -ErrorAction SilentlyContinue
                $state['nsfw'] | Remove-Job -ErrorAction SilentlyContinue
                Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            }
        }

        It 'skips model when custom path is set and the file exists' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "mmpf_custom_path_exists_$PID.onnx"
                [System.IO.File]::WriteAllBytes($tmp, [byte[]]@(1,2,3))
                Mock Get-ModelManifest { @{ version = 1; models = @{ nsfw = @{ sha256 = 'abc' } } } }
                Mock Test-ModelIsCustomPath { $true }
                Mock Invoke-ModelUpdateJob { throw 'should not be called' }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $false
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = $tmp }
                                artClassification = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                                faceDetection = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                            }
                        }
                    }
                }
                $state = Invoke-ModelPreflight -Batch $batch
                $state['nsfw'] | Should -BeNullOrEmpty
                Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            }
        }

        It 'skips update checks when manifest is $null and bundled model exists' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "mmpf_manifest_null_exists_$PID.onnx"
                [System.IO.File]::WriteAllBytes($tmp, [byte[]]@(1,2,3))
                Mock Get-ModelManifest { $null }
                Mock Resolve-ModelBundledPath { $tmp }
                Mock Invoke-ModelUpdateJob { throw 'should not be called' }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $false
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = $null }
                                artClassification = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                                faceDetection = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                            }
                        }
                    }
                }
                $state = Invoke-ModelPreflight -Batch $batch
                $state['nsfw'] | Should -BeNullOrEmpty
                Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            }
        }

        It 'fails when manifest is $null and bundled model is missing' {
            InModuleScope MediaProcessing {
                Mock Get-ModelManifest { $null }
                Mock Resolve-ModelBundledPath { Join-Path $env:TEMP "does-not-exist_$PID.onnx" }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $false
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = $null }
                                artClassification = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                                faceDetection = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                            }
                        }
                    }
                }
                # Suppress Write-Error from the deliberate error path so Pester doesn't treat it as a test failure
                $state = Invoke-ModelPreflight -Batch $batch 2>$null
                $state['nsfw'] | Should -Not -BeNullOrEmpty
                { $null = Wait-ModelReady -ModelName 'nsfw' -State $state 2>&1 } | Should -Throw -ExpectedMessage '*nsfw*'
            }
        }

        It 'fails when custom model path is set but missing' {
            InModuleScope MediaProcessing {
                Mock Get-ModelManifest { @{ version = 1; models = @{ nsfw = @{ sha256 = 'abc' } } } }
                Mock Resolve-ModelBundledPath { Join-Path $env:TEMP "does-not-exist_$PID.onnx" }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $false
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true; modelPath = 'C:\missing\nsfw.onnx' }
                                artClassification = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                                faceDetection = [PSCustomObject]@{ enabled = $false; modelPath = $null }
                            }
                        }
                    }
                }
                # Suppress Write-Error from the deliberate error path so Pester doesn't treat it as a test failure
                $state = Invoke-ModelPreflight -Batch $batch 2>$null
                $state['nsfw'] | Should -Not -BeNullOrEmpty
                { $null = Wait-ModelReady -ModelName 'nsfw' -State $state 2>&1 } | Should -Throw -ExpectedMessage '*nsfw*'
            }
        }

        It 'returns the largest enabled model memory reserve from the manifest' {
            InModuleScope MediaProcessing {
                Mock Get-ModelManifest {
                    @{ version = 1; models = @{
                        nsfw = @{ memoryBytes = 524288000 }
                        llm  = @{ memoryBytes = 4294967296 }
                    }}
                }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $true
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true }
                            }
                        }
                    }
                }
                $result = Get-ModelMemoryReserveBytes -Batch $batch
                $result | Should -Be 4294967296
            }
        }

        It 'falls back to a default reserve when manifest memoryBytes is absent' {
            InModuleScope MediaProcessing {
                Mock Get-ModelManifest { @{ version = 1; models = @{} } }
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            enabled = $false
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ enabled = $true }
                            }
                        }
                    }
                }
                $result = Get-ModelMemoryReserveBytes -Batch $batch
                $result | Should -Be 536870912
            }
        }
    }

    # -------------------------------------------------------------------------
    # Wait-ModelReady
    # -------------------------------------------------------------------------
    Context 'Wait-ModelReady' {
        It 'returns immediately when state entry is $null' {
            InModuleScope MediaProcessing {
                $state = @{ nsfw = $null }
                { Wait-ModelReady -ModelName 'nsfw' -State $state } | Should -Not -Throw
            }
        }

        It 'returns when the background job succeeds' {
            InModuleScope MediaProcessing {
                $job = Start-ThreadJob -ScriptBlock { @{ Success = $true; Error = $null } }
                $state = @{ nsfw = $job }
                { Wait-ModelReady -ModelName 'nsfw' -State $state } | Should -Not -Throw
            }
        }

        It 'throws a terminating error when the background job reports failure' {
            InModuleScope MediaProcessing {
                $job = Start-ThreadJob -ScriptBlock { @{ Success = $false; Error = 'download failed: 404' } }
                $state = @{ nsfw = $job }
                # Suppress Write-Error from the deliberate error path so Pester doesn't treat it as a test failure
                { Wait-ModelReady -ModelName 'nsfw' -State $state 2>$null } | Should -Throw -ExpectedMessage '*nsfw*'
            }
        }
    }

    # -------------------------------------------------------------------------
    # New-ModelFailureJob
    # -------------------------------------------------------------------------
    Context 'New-ModelFailureJob' {
        It 'returns a ThreadJob object' {
            InModuleScope MediaProcessing {
                $job = New-ModelFailureJob -ModelName 'nsfw' -Message 'Test failure message'
                $job | Should -Not -BeNull
                $job.GetType().Name | Should -Match 'Job'
                $job | Stop-Job -ErrorAction SilentlyContinue
                $job | Remove-Job -Force -ErrorAction SilentlyContinue
            }
        }
        It 'job transitions to Failed or Completed state after waiting' {
            InModuleScope MediaProcessing {
                $job = New-ModelFailureJob -ModelName 'nsfw' -Message 'Test failure'
                $job | Wait-Job -Timeout 10 | Out-Null
                $job.State | Should -BeIn @('Failed', 'Completed')
                $job | Remove-Job -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # -------------------------------------------------------------------------
    # Resolve-ModelBundledPath
    # -------------------------------------------------------------------------
    Context 'Resolve-ModelBundledPath' {
        It 'returns a string path when bundled model file exists' {
            InModuleScope MediaProcessing {
                $manifest = @{ models = @{ nsfw = @{ bundledPath = 'src/requirements/models/nsfw_image_detection.onnx' } } }

                $result = Resolve-ModelBundledPath -ModelName 'nsfw' -Manifest $manifest
                $result | Should -Not -BeNullOrEmpty
                (Test-Path -LiteralPath $result) | Should -Be $true
            }
        }
        It 'returns default bundled path when manifest entry is missing' {
            InModuleScope MediaProcessing {
                $manifest = @{ models = @{} }
                $result = Resolve-ModelBundledPath -ModelName 'nsfw' -Manifest $manifest
                $result | Should -Not -BeNullOrEmpty
                $result | Should -Match 'nsfw_image_detection\.onnx$'
            }
        }
    }

    # -------------------------------------------------------------------------
    # Get-ModelManifestMemoryBytes
    # -------------------------------------------------------------------------
    Context 'Get-ModelManifestMemoryBytes' {
        It 'returns 4 GB (4294967296) for llm model type by default' {
            InModuleScope MediaProcessing {
                $manifest = @{ models = @{ llm = @{ modelType = 'llm' } } }
                $result = Get-ModelManifestMemoryBytes -ModelName 'llm' -Manifest $manifest
                $result | Should -Be 4294967296L
            }
        }
        It 'returns 512 MB (536870912) for nsfw model type by default' {
            InModuleScope MediaProcessing {
                $manifest = @{ models = @{ nsfw = @{ modelType = 'nsfw' } } }
                $result = Get-ModelManifestMemoryBytes -ModelName 'nsfw' -Manifest $manifest
                $result | Should -Be 536870912L
            }
        }
        It 'returns 512 MB for artClassifier model type by default' {
            InModuleScope MediaProcessing {
                $manifest = @{ models = @{ artClassifier = @{ modelType = 'artClassifier' } } }
                $result = Get-ModelManifestMemoryBytes -ModelName 'artClassifier' -Manifest $manifest
                $result | Should -Be 536870912L
            }
        }
        It 'returns 256 MB (268435456) for faceDetection model type by default' {
            InModuleScope MediaProcessing {
                $manifest = @{ models = @{ faceDetection = @{ modelType = 'faceDetection' } } }
                $result = Get-ModelManifestMemoryBytes -ModelName 'faceDetection' -Manifest $manifest
                $result | Should -Be 268435456L
            }
        }
        It 'returns manifest memoryBytes override when present' {
            InModuleScope MediaProcessing {
                $manifest = @{ models = @{ nsfw = @{ modelType = 'nsfw'; memoryBytes = 1073741824L } } }
                $result = Get-ModelManifestMemoryBytes -ModelName 'nsfw' -Manifest $manifest
                $result | Should -Be 1073741824L
            }
        }
    }

    # -------------------------------------------------------------------------
    # Get-DefaultModelMemoryReserveBytes
    # -------------------------------------------------------------------------
    Context 'Get-DefaultModelMemoryReserveBytes' {
        It 'returns a positive long value' {
            InModuleScope MediaProcessing {
                $result = Get-DefaultModelMemoryReserveBytes -ModelName 'nsfw'
                $result | Should -BeGreaterThan 0
            }
        }
        It 'returns at least 256 MB (268435456)' {
            InModuleScope MediaProcessing {
                $result = Get-DefaultModelMemoryReserveBytes -ModelName 'faceDetection'
                $result | Should -BeGreaterOrEqual 268435456L
            }
        }
        It 'returns the same value on repeated calls (deterministic)' {
            InModuleScope MediaProcessing {
                $first  = Get-DefaultModelMemoryReserveBytes -ModelName 'artClassifier'
                $second = Get-DefaultModelMemoryReserveBytes -ModelName 'artClassifier'
                $first | Should -Be $second
            }
        }
    }

    # -------------------------------------------------------------------------
    # Get-ModelCustomPath
    # -------------------------------------------------------------------------
    Context 'Get-ModelCustomPath' {
        It 'returns $null when no custom path configured for model' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{}
                            }
                        }
                    }
                }
                $result = Get-ModelCustomPath -ModelName 'nsfw' -Batch $batch
                $result | Should -BeNull
            }
        }
        It 'returns configured path when settings entry present and path exists' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "mm_custom_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $fakePath = Join-Path $tmpDir 'custom-nsfw.onnx'
                [IO.File]::WriteAllText($fakePath, 'fake')
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ modelPath = $fakePath }
                            }
                        }
                    }
                }

                $result = Get-ModelCustomPath -ModelName 'nsfw' -Batch $batch
                $result | Should -Be $fakePath
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'returns the configured path even when the file does not exist on disk' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    settings = [PSCustomObject]@{
                        ai = [PSCustomObject]@{
                            models = [PSCustomObject]@{
                                nsfwDetector = [PSCustomObject]@{ modelPath = 'C:\NonExistent\model.onnx' }
                            }
                        }
                    }
                }
                $result = Get-ModelCustomPath -ModelName 'nsfw' -Batch $batch
                $result | Should -Be 'C:\NonExistent\model.onnx'
            }
        }
    }

    # -------------------------------------------------------------------------
    # Invoke-ModelUpdateJob
    # -------------------------------------------------------------------------
    Context 'Invoke-ModelUpdateJob' {
        It 'returns a background ThreadJob object' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "mm_update_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $destPath = Join-Path $tmpDir 'nsfw.onnx'
                $manifest = @{ downloadUrl = 'https://example.com/nsfw.onnx'; sha256 = 'abc123' }

                Mock Start-ThreadJob {
                    Start-Job -ScriptBlock { @{ Success = $true; Error = $null } }
                }

                $job = Invoke-ModelUpdateJob -ModelName 'nsfw' -ManifestEntry $manifest -DestPath $destPath
                $job | Should -Not -BeNull
                $job.GetType().Name | Should -Match 'Job'
                $job | Stop-Job -ErrorAction SilentlyContinue
                $job | Remove-Job -Force -ErrorAction SilentlyContinue
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}


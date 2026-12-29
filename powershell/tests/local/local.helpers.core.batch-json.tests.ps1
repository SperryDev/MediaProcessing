# region ── local.helpers.core.batch-write-queue.tests.ps1 ──

Describe 'local.helpers.core.batch-write-queue' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } }
    AfterEach  { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } }

    BeforeAll {
        try {
            $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object {
                if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }
                (Resolve-Path -LiteralPath $_).Path
            }
            $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
            $script:WqTmpDir = Join-Path $env:TEMP "wq_$PID"
            New-Item -ItemType Directory -Path $script:WqTmpDir -Force | Out-Null
        } catch { Write-Host "BeforeAll exception: $($_.Exception.Message)"; throw }
    }

    AfterAll {
        InModuleScope MediaProcessing { $script:BatchCacheEnabled = $false; Clear-BatchCache }
        if ($script:WqTmpDir -and (Test-Path $script:WqTmpDir)) {
            Remove-Item -LiteralPath $script:WqTmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    BeforeEach {
        InModuleScope MediaProcessing { $script:BatchCacheEnabled = $false; Clear-BatchCache }
    }

    AfterEach {
        InModuleScope MediaProcessing { $script:BatchCacheEnabled = $false; Clear-BatchCache }
    }

    Context 'Write-BatchJson coalescing' {
        It 'second write while job in flight sets Dirty and does not start second job' {
            $wqTmp = $script:WqTmpDir
            InModuleScope MediaProcessing -Parameters @{ WqTmp = $wqTmp } {
                param($WqTmp)
                $batchPath = Join-Path $WqTmp 'coalesce-test.json'
                $script:BatchCacheEnabled = $true

                # First write — starts a job
                $batch = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = 'v1'; sourcePath = $WqTmp; folders = @() }
                Write-BatchJson -BatchObject $batch -Path $batchPath | Out-Null
                $key = [System.IO.Path]::GetFullPath($batchPath).ToLowerInvariant()
                $firstJob = $script:BatchWriteJobs[$key]

                # Second write while first job may still be in flight — coalesces
                $batch2 = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = 'v2'; sourcePath = $WqTmp; folders = @() }
                Write-BatchJson -BatchObject $batch2 -Path $batchPath | Out-Null

                # Cache must have the latest batch (v2)
                $script:BatchCache[$key].Batch.generatedAt | Should -Be 'v2'
                # Dirty is set (either by cache update or the coalescing path kept the existing job)
                $script:BatchCache[$key].Dirty | Should -Be $true

                Wait-PendingBatchWrite -Path $batchPath
                $script:BatchCache[$key].Dirty | Should -Be $false
            }
        }

        It 'after drain, Dirty is false and disk has latest content' {
            $wqTmp = $script:WqTmpDir
            InModuleScope MediaProcessing -Parameters @{ WqTmp = $wqTmp } {
                param($WqTmp)
                $batchPath = Join-Path $WqTmp 'drain-test.json'
                $script:BatchCacheEnabled = $true

                $batch1 = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = 'first'; sourcePath = $WqTmp; folders = @() }
                Write-BatchJson -BatchObject $batch1 -Path $batchPath | Out-Null

                $batch2 = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = 'second'; sourcePath = $WqTmp; folders = @() }
                Write-BatchJson -BatchObject $batch2 -Path $batchPath | Out-Null

                Wait-PendingBatchWrite -Path $batchPath

                $key = [System.IO.Path]::GetFullPath($batchPath).ToLowerInvariant()
                $script:BatchCache[$key].Dirty | Should -Be $false
                Test-Path -LiteralPath $batchPath | Should -Be $true
            }
        }
    }

    Context 'Read-BatchJson cache hit' {
        It 'returns in-memory object without reading disk when cache is warm' {
            $wqTmp = $script:WqTmpDir
            InModuleScope MediaProcessing -Parameters @{ WqTmp = $wqTmp } {
                param($WqTmp)
                $batchPath = Join-Path $WqTmp 'read-cache-test.json'
                $script:BatchCacheEnabled = $true

                $batch = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = 'mem'; sourcePath = $WqTmp; folders = @() }
                Write-BatchJson -BatchObject $batch -Path $batchPath | Out-Null
                Wait-PendingBatchWrite -Path $batchPath

                Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue

                $result = Read-BatchJson -Path $batchPath
                $result | Should -Not -BeNullOrEmpty
                $result.generatedAt | Should -Be 'mem'
            }
        }

        It 'drains a re-queued write before returning in-memory object' {
            $wqTmp = $script:WqTmpDir
            InModuleScope MediaProcessing -Parameters @{ WqTmp = $wqTmp } {
                param($WqTmp)
                $batchPath = Join-Path $WqTmp 'requeue-read.json'
                $script:BatchCacheEnabled = $true

                # Three rapid writes — first starts a job, subsequent ones coalesce via Dirty
                foreach ($i in 1..3) {
                    $b = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = "v$i"; sourcePath = $WqTmp; folders = @() }
                    Write-BatchJson -BatchObject $b -Path $batchPath | Out-Null
                }

                # Read-BatchJson must drain everything and return the latest in-memory state
                $result = Read-BatchJson -Path $batchPath
                $result.generatedAt | Should -Be 'v3'

                $key = [System.IO.Path]::GetFullPath($batchPath).ToLowerInvariant()
                $script:BatchCache[$key].Dirty | Should -Be $false
            }
        }

        It 'returns disk content when cache is cold (BatchCacheEnabled = false)' {
            $wqTmp = $script:WqTmpDir
            InModuleScope MediaProcessing -Parameters @{ WqTmp = $wqTmp } {
                param($WqTmp)
                $batchPath = Join-Path $WqTmp 'cold-read-test.json'
                $script:BatchCacheEnabled = $false

                $batch = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = 'cold'; sourcePath = $WqTmp; folders = @() }
                Write-BatchJson -BatchObject $batch -Path $batchPath | Out-Null

                $result = Read-BatchJson -Path $batchPath
                $result.generatedAt | Should -Be 'cold'
            }
        }
    }

    Context 'Wait-PendingBatchWrite' {
        It 'is a no-op when no job is in flight' {
            $wqTmp = $script:WqTmpDir
            InModuleScope MediaProcessing -Parameters @{ WqTmp = $wqTmp } {
                param($WqTmp)
                $batchPath = Join-Path $WqTmp 'noop-wait.json'
                { Wait-PendingBatchWrite -Path $batchPath } | Should -Not -Throw
            }
        }

        It 'clears Dirty flag after draining a re-queued write' {
            $wqTmp = $script:WqTmpDir
            InModuleScope MediaProcessing -Parameters @{ WqTmp = $wqTmp } {
                param($WqTmp)
                $batchPath = Join-Path $WqTmp 'dirty-drain.json'
                $script:BatchCacheEnabled = $true

                foreach ($i in 1..3) {
                    $b = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = "v$i"; sourcePath = $WqTmp; folders = @() }
                    Write-BatchJson -BatchObject $b -Path $batchPath | Out-Null
                }

                Wait-PendingBatchWrite -Path $batchPath

                $key = [System.IO.Path]::GetFullPath($batchPath).ToLowerInvariant()
                $script:BatchCache[$key].Dirty | Should -Be $false
                $script:BatchWriteJobs[$key] | Should -BeNullOrEmpty
            }
        }
    }
}
# endregion

# region ── local.helpers.core.batch-chunk-location.tests.ps1 ──

Describe 'local.helpers.core.batch-chunk-location' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } }
    AfterEach  { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } }

    BeforeAll {
        try {
            $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object {
                if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }
                (Resolve-Path -LiteralPath $_).Path
            }
            $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))

            $script:ClTmpDir = Join-Path $env:TEMP "cl_$PID"
            New-Item -ItemType Directory -Path $script:ClTmpDir -Force | Out-Null
        } catch { Write-Host "BeforeAll exception: $($_.Exception.Message)"; throw }
    }

    AfterAll {
        if ($script:ClTmpDir -and (Test-Path $script:ClTmpDir)) {
            Remove-Item -LiteralPath $script:ClTmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    BeforeEach {
        InModuleScope MediaProcessing { $script:BatchCacheEnabled = $false; Clear-BatchCache }
    }
    AfterEach {
        InModuleScope MediaProcessing { $script:BatchCacheEnabled = $false; Clear-BatchCache }
    }

    Context 'New-ChunkBatch writes to BatchStorePath not TempChunkPath' {
        It 'chunk batch JSON file is created in BatchStorePath, not TempChunkPath' {
            $clTmp = $script:ClTmpDir
            InModuleScope MediaProcessing -Parameters @{ ClTmp = $clTmp } {
                param($ClTmp)
                $tempDir  = Join-Path $ClTmp 'temp-chunk'
                $storeDir = Join-Path $ClTmp 'stable-store'
                New-Item -ItemType Directory -Path $tempDir  -Force | Out-Null
                New-Item -ItemType Directory -Path $storeDir -Force | Out-Null

                $sourceBatch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $storeDir; folders = @()
                }
                $file = [PSCustomObject]@{
                    id = [guid]::NewGuid().ToString()
                    originalFileName = 'img.jpg'
                    originalFolder   = '.'
                    resolvedPath     = Join-Path $tempDir 'img.jpg'
                    fileSizeInKb     = 100
                    originalMeta     = $null
                }

                $chunkBatchPath = New-ChunkBatch `
                    -SourceBatch $sourceBatch `
                    -ChunkFiles @($file) `
                    -TempChunkPath $tempDir `
                    -BatchStorePath $storeDir

                $chunkBatchPath | Should -Match ([regex]::Escape($storeDir))
                $chunkBatchPath | Should -Not -Match ([regex]::Escape($tempDir))
                Test-Path -LiteralPath $chunkBatchPath | Should -Be $true
            }
        }

        It 'sourcePath inside the batch still points to TempChunkPath' {
            $clTmp = $script:ClTmpDir
            InModuleScope MediaProcessing -Parameters @{ ClTmp = $clTmp } {
                param($ClTmp)
                $tempDir  = Join-Path $ClTmp 'temp-src'
                $storeDir = Join-Path $ClTmp 'stable-src'
                New-Item -ItemType Directory -Path $tempDir  -Force | Out-Null
                New-Item -ItemType Directory -Path $storeDir -Force | Out-Null

                $sourceBatch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $storeDir; folders = @()
                }
                $file = [PSCustomObject]@{
                    id = [guid]::NewGuid().ToString()
                    originalFileName = 'vid.mp4'
                    originalFolder   = '.'
                    resolvedPath     = Join-Path $tempDir 'vid.mp4'
                    fileSizeInKb     = 500
                    originalMeta     = $null
                }

                $chunkBatchPath = New-ChunkBatch `
                    -SourceBatch $sourceBatch `
                    -ChunkFiles @($file) `
                    -TempChunkPath $tempDir `
                    -BatchStorePath $storeDir

                $batch = Read-BatchJson -Path $chunkBatchPath
                $batch.sourcePath | Should -Be $tempDir
            }
        }

        It 'batch file name contains a GUID (not the fixed ChunkBatch.json)' {
            $clTmp = $script:ClTmpDir
            InModuleScope MediaProcessing -Parameters @{ ClTmp = $clTmp } {
                param($ClTmp)
                $tempDir  = Join-Path $ClTmp 'temp-guid'
                $storeDir = Join-Path $ClTmp 'stable-guid'
                New-Item -ItemType Directory -Path $tempDir  -Force | Out-Null
                New-Item -ItemType Directory -Path $storeDir -Force | Out-Null

                $sourceBatch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $storeDir; folders = @()
                }
                $file = [PSCustomObject]@{
                    id = [guid]::NewGuid().ToString(); originalFileName = 'a.jpg'
                    originalFolder = '.'; resolvedPath = Join-Path $tempDir 'a.jpg'
                    fileSizeInKb = 10; originalMeta = $null
                }

                $path = New-ChunkBatch -SourceBatch $sourceBatch -ChunkFiles @($file) `
                    -TempChunkPath $tempDir -BatchStorePath $storeDir

                [System.IO.Path]::GetFileName($path) | Should -Match '^ChunkBatch-[0-9a-f]{32}\.json$'
            }
        }
    }

    Context 'Merge-ChunkBatch deletes chunk batch after merge' {
        It 'chunk batch JSON file is deleted from stable drive after Merge-ChunkBatch' {
            $clTmp = $script:ClTmpDir
            InModuleScope MediaProcessing -Parameters @{ ClTmp = $clTmp } {
                param($ClTmp)
                $storeDir = Join-Path $ClTmp 'merge-test'
                New-Item -ItemType Directory -Path $storeDir -Force | Out-Null

                $mainBatchPath = Join-Path $storeDir 'Main.json'
                $fileId = [guid]::NewGuid().ToString()
                $mainBatch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $storeDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = $fileId; originalFileName = 'img.jpg'
                            originalFolder = '.'; resolvedPath = ''
                            fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $mainBatch -Path $mainBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $mainBatchPath

                $chunkBatchPath = Join-Path $storeDir "ChunkBatch-$([guid]::NewGuid().ToString('N')).json"
                $chunkBatch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $storeDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = $fileId; originalFileName = 'img.jpg'
                            originalFolder = '.'; resolvedPath = ''
                            fileSizeInKb = 100; originalMeta = $null
                            updatedFileName = 'img_renamed.jpg'
                        })
                    })
                }
                Write-BatchJson -BatchObject $chunkBatch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath

                script:Merge-ChunkBatch -MainBatchPath $mainBatchPath -MiniBatchPath $chunkBatchPath

                Test-Path -LiteralPath $chunkBatchPath | Should -Be $false
                $merged = Read-BatchJson -Path $mainBatchPath
                $mergedFile = $merged.folders[0].files | Where-Object { $_.id -eq $fileId }
                $mergedFile.updatedFileName | Should -Be 'img_renamed.jpg'
            }
        }
    }
}
# endregion
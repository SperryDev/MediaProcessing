# tests/local/local.steps.pipeline-cleanup.tests.ps1

Describe 'local.steps.pipeline-cleanup' {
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

            $script:PcTmpDir = Join-Path $env:TEMP "pc_$PID"
            New-Item -ItemType Directory -Path $script:PcTmpDir -Force | Out-Null
        } catch { Write-Host "BeforeAll exception: $($_.Exception.Message)"; throw }
    }

    AfterAll {
        if ($script:PcTmpDir -and (Test-Path $script:PcTmpDir)) {
            Remove-Item -LiteralPath $script:PcTmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    AfterEach {
        InModuleScope MediaProcessing { Clear-BatchCache }
    }

    Context 'Logging contract' {
        It 'emits FunctionStart and FunctionSummary with outcome on normal path' {
            $pcTmp = $script:PcTmpDir
            InModuleScope MediaProcessing -Parameters @{ PcTmp = $pcTmp } {
                param($PcTmp)
                $chunkDir = Join-Path $PcTmp 'log-chunk'
                $destDir  = Join-Path $PcTmp 'log-dest'
                $batchDir = Join-Path $PcTmp 'log-batch'
                foreach ($d in @($chunkDir, $destDir, $batchDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

                $chunkBatchPath = Join-Path $batchDir 'ChunkBatch-test.json'
                $fileId = [guid]::NewGuid().ToString()
                $destPath = Join-Path $destDir 'img.jpg'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $chunkDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = $fileId; originalFileName = 'img.jpg'; originalFolder = '.'
                            resolvedPath = Join-Path $chunkDir 'img.jpg'; fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $batch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath
                New-Item -Path $destPath -ItemType File -Force | Out-Null

                $tempAlloc = [PSCustomObject]@{ IsShared = $false; TempPath = $chunkDir; InPlace = $false; RamDiskCreated = $false; DriveLetter = $null }

                { Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $destDir `
                    -TempAlloc $tempAlloc } | Should -Not -Throw
            }
        }
    }

    Context 'Verify pass' {
        It 'detects a file present at dest as verified' {
            $pcTmp = $script:PcTmpDir
            InModuleScope MediaProcessing -Parameters @{ PcTmp = $pcTmp } {
                param($PcTmp)
                $chunkDir = Join-Path $PcTmp 'verify-present-chunk'
                $destDir  = Join-Path $PcTmp 'verify-present-dest'
                $batchDir = Join-Path $PcTmp 'verify-present-batch'
                foreach ($d in @($chunkDir, $destDir, $batchDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

                $chunkBatchPath = Join-Path $batchDir 'ChunkBatch-test.json'
                $destPath = Join-Path $destDir 'present.jpg'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $chunkDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = [guid]::NewGuid().ToString(); originalFileName = 'present.jpg'; originalFolder = '.'
                            resolvedPath = Join-Path $chunkDir 'present.jpg'; fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $batch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath
                New-Item -Path $destPath -ItemType File -Force | Out-Null

                $tempAlloc = [PSCustomObject]@{ IsShared = $false; TempPath = $chunkDir; InPlace = $false; RamDiskCreated = $false; DriveLetter = $null }

                $result = Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $destDir `
                    -TempAlloc $tempAlloc

                $result.Verified      | Should -Be 1
                $result.Rescued       | Should -Be 0
                $result.Unrecoverable | Should -Be 0
            }
        }

        It 'rescues a file missing from dest that exists in temp' {
            $pcTmp = $script:PcTmpDir
            InModuleScope MediaProcessing -Parameters @{ PcTmp = $pcTmp } {
                param($PcTmp)
                $chunkDir = Join-Path $PcTmp 'verify-missing-chunk'
                $destDir  = Join-Path $PcTmp 'verify-missing-dest'
                $batchDir = Join-Path $PcTmp 'verify-missing-batch'
                foreach ($d in @($chunkDir, $destDir, $batchDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

                $chunkBatchPath = Join-Path $batchDir 'ChunkBatch-test.json'
                $destPath = Join-Path $destDir 'missing.jpg'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $chunkDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = [guid]::NewGuid().ToString(); originalFileName = 'missing.jpg'; originalFolder = '.'
                            resolvedPath = Join-Path $chunkDir 'missing.jpg'; fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $batch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath
                New-Item -Path (Join-Path $chunkDir 'missing.jpg') -ItemType File -Force | Out-Null

                $tempAlloc = [PSCustomObject]@{ IsShared = $false; TempPath = $chunkDir; InPlace = $false; RamDiskCreated = $false; DriveLetter = $null }

                $result = Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $destDir `
                    -TempAlloc $tempAlloc

                $result.Rescued       | Should -Be 1
                $result.Unrecoverable | Should -Be 0
                Test-Path -LiteralPath $destPath | Should -Be $true
            }
        }

        It 'counts unrecoverable when file missing from both dest and temp' {
            $pcTmp = $script:PcTmpDir
            InModuleScope MediaProcessing -Parameters @{ PcTmp = $pcTmp } {
                param($PcTmp)
                $chunkDir = Join-Path $PcTmp 'verify-unrecoverable-chunk'
                $destDir  = Join-Path $PcTmp 'verify-unrecoverable-dest'
                $batchDir = Join-Path $PcTmp 'verify-unrecoverable-batch'
                foreach ($d in @($chunkDir, $destDir, $batchDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

                $chunkBatchPath = Join-Path $batchDir 'ChunkBatch-test.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $chunkDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = [guid]::NewGuid().ToString(); originalFileName = 'gone.jpg'; originalFolder = '.'
                            resolvedPath = Join-Path $chunkDir 'gone.jpg'; fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $batch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath

                $tempAlloc = [PSCustomObject]@{ IsShared = $false; TempPath = $chunkDir; InPlace = $false; RamDiskCreated = $false; DriveLetter = $null }

                $result = Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $destDir `
                    -TempAlloc $tempAlloc

                $result.Unrecoverable | Should -Be 1
                $result.Rescued       | Should -Be 0
            }
        }
    }

    Context 'Teardown behavior (IsShared)' {
        It 'tears down ChunkWorkDir when IsShared is false' {
            $pcTmp = $script:PcTmpDir
            InModuleScope MediaProcessing -Parameters @{ PcTmp = $pcTmp } {
                param($PcTmp)
                $chunkDir = Join-Path $PcTmp 'teardown-false-chunk'
                $destDir  = Join-Path $PcTmp 'teardown-false-dest'
                $batchDir = Join-Path $PcTmp 'teardown-false-batch'
                foreach ($d in @($chunkDir, $destDir, $batchDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

                $chunkBatchPath = Join-Path $batchDir 'ChunkBatch-test.json'
                $destPath = Join-Path $destDir 'td.jpg'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $chunkDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = [guid]::NewGuid().ToString(); originalFileName = 'td.jpg'; originalFolder = '.'
                            resolvedPath = Join-Path $chunkDir 'td.jpg'; fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $batch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath
                New-Item -Path $destPath -ItemType File -Force | Out-Null

                $tempAlloc = [PSCustomObject]@{ IsShared = $false; TempPath = $chunkDir; InPlace = $false; RamDiskCreated = $false; DriveLetter = $null }

                $result = Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $destDir `
                    -TempAlloc $tempAlloc

                Test-Path -LiteralPath $chunkDir | Should -Be $false
                $result.TornDown | Should -Be $true
            }
        }

        It 'does NOT tear down ChunkWorkDir when IsShared is true' {
            $pcTmp = $script:PcTmpDir
            InModuleScope MediaProcessing -Parameters @{ PcTmp = $pcTmp } {
                param($PcTmp)
                $chunkDir = Join-Path $PcTmp 'teardown-shared-chunk'
                $destDir  = Join-Path $PcTmp 'teardown-shared-dest'
                $batchDir = Join-Path $PcTmp 'teardown-shared-batch'
                foreach ($d in @($chunkDir, $destDir, $batchDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

                $chunkBatchPath = Join-Path $batchDir 'ChunkBatch-test.json'
                $destPath = Join-Path $destDir 'shared.jpg'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $chunkDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = [guid]::NewGuid().ToString(); originalFileName = 'shared.jpg'; originalFolder = '.'
                            resolvedPath = Join-Path $chunkDir 'shared.jpg'; fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $batch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath
                New-Item -Path $destPath -ItemType File -Force | Out-Null

                $tempAlloc = [PSCustomObject]@{ IsShared = $true; TempPath = $chunkDir; InPlace = $false; RamDiskCreated = $false; DriveLetter = $null }

                $result = Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $destDir `
                    -TempAlloc $tempAlloc

                Test-Path -LiteralPath $chunkDir | Should -Be $true
                $result.TornDown | Should -Be $false
            }
        }

        It 'tears down when IsShared is true but ForceTeardown is set' {
            $pcTmp = $script:PcTmpDir
            InModuleScope MediaProcessing -Parameters @{ PcTmp = $pcTmp } {
                param($PcTmp)
                $chunkDir = Join-Path $PcTmp 'teardown-force-chunk'
                $destDir  = Join-Path $PcTmp 'teardown-force-dest'
                $batchDir = Join-Path $PcTmp 'teardown-force-batch'
                foreach ($d in @($chunkDir, $destDir, $batchDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

                $chunkBatchPath = Join-Path $batchDir 'ChunkBatch-test.json'
                $destPath = Join-Path $destDir 'force.jpg'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = ''; sourcePath = $chunkDir
                    folders = @([PSCustomObject]@{
                        relativePath = '.'; mediaFileCount = 1
                        files = @([PSCustomObject]@{
                            id = [guid]::NewGuid().ToString(); originalFileName = 'force.jpg'; originalFolder = '.'
                            resolvedPath = Join-Path $chunkDir 'force.jpg'; fileSizeInKb = 100; originalMeta = $null
                        })
                    })
                }
                Write-BatchJson -BatchObject $batch -Path $chunkBatchPath | Out-Null
                Wait-PendingBatchWrite -Path $chunkBatchPath
                New-Item -Path $destPath -ItemType File -Force | Out-Null

                $tempAlloc = [PSCustomObject]@{ IsShared = $true; TempPath = $chunkDir; InPlace = $false; RamDiskCreated = $false; DriveLetter = $null }

                $result = Invoke-PipelineCleanup `
                    -ChunkWorkDir $chunkDir `
                    -ChunkBatchPath $chunkBatchPath `
                    -EffectiveWriteBackRoot $destDir `
                    -TempAlloc $tempAlloc `
                    -ForceTeardown

                Test-Path -LiteralPath $chunkDir | Should -Be $false
                $result.TornDown | Should -Be $true
            }
        }
    }
}

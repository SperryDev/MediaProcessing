   # tests/local/local.orchestrators.pipeline-engine.tests.ps1
# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars,PSUseShouldProcessForStateChangingFunctions
. "$PSScriptRoot/../helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30
$script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestTempRoot)) {
    New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null
}

Describe 'local.orchestrators.pipeline-engine.ref-batch' {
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

            $script:PeTmpDir = Join-Path $env:TEMP "pe_$PID"
            New-Item -ItemType Directory -Path $script:PeTmpDir -Force | Out-Null
        } catch { Write-Host "BeforeAll exception: $($_.Exception.Message)"; throw }
    }

    AfterAll {
        if ($script:PeTmpDir -and (Test-Path $script:PeTmpDir)) {
            Remove-Item -LiteralPath $script:PeTmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    AfterEach {
        InModuleScope MediaProcessing { Clear-BatchCache }
    }

    Context 'Invoke-MediaPipeline passes [ref]$Batch to step groups' {
        It 'Invoke-MediaPipeline passes Batch to step groups (write step receives ref)' {
            $peTmp = $script:PeTmpDir
            InModuleScope MediaProcessing -Parameters @{ PeTmp = $peTmp } {
                param($PeTmp)
                $dir = Join-Path $PeTmp 'pipe-test'
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                $batchPath = Join-Path $dir 'TestBatch.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = 'test'; sourcePath = $dir
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 0; files = @() })
                }
                Write-BatchJson -BatchObject $batch -Path $batchPath | Out-Null
                Wait-PendingBatchWrite -Path $batchPath

                $script:WriteStepBatchReceived = $null

                Mock Invoke-PipelineDedupAndIntegritySteps {}
                Mock Invoke-PipelineRenameSteps {}
                Mock Invoke-PipelineAnalysisSteps { return [PSCustomObject]@{ BatchJsonPath = $BatchJsonPath.Value; EnrichBatchPath = $null } }
                Mock Invoke-PipelineWriteAndConversionSteps {
                    # Capture whether Batch was passed (as ref or plain object)
                    $script:WriteStepBatchReceived = $Batch
                    return [PSCustomObject]@{ BatchJsonPath = $BatchJsonPath.Value }
                }
                Mock Repair-ExifMetadata { return [PSCustomObject]@{ Fixed = 0; Errors = 0 } }
                Mock Read-BatchChunkMetadata { return $BatchJsonPath }

                $cancelled = $false
                $stepIdx = 0
                $pipeBatch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = 'test'; sourcePath = $dir
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 0; files = @() })
                }
                Invoke-MediaPipeline `
                    -BatchJsonPath $batchPath `
                    -Batch ([ref]$pipeBatch) `
                    -WorkDir $dir `
                    -Cancelled ([ref]$cancelled) `
                    -StepIndex ([ref]$stepIdx) `
                    -StepTotal 1 | Out-Null

                # Batch must have been forwarded to the write step
                $script:WriteStepBatchReceived | Should -Not -BeNullOrEmpty
            }
        }
    }

    Context 'Leaf step [ref]$Batch resolution' {
        It 'Detect-BlurImages uses Batch.Value when provided and no disk file exists' {
            $peTmp = $script:PeTmpDir
            InModuleScope MediaProcessing -Parameters @{ PeTmp = $peTmp } {
                param($PeTmp)
                $dir = Join-Path $PeTmp 'leaf-blur'
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                $batchPath = Join-Path $dir 'leaf.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = 'memory-only'; sourcePath = $dir
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 0; files = @() })
                }
                # Deliberately do NOT write to disk — ref path only

                Mock Write-ProcessingLog {}
                Mock Complete-StepProgressBar {}
                Mock Initialize-StepProgressBar {}
                Mock Update-StepProgressBar {}

                { Detect-BlurImages -BatchJsonPath $batchPath -Batch ([ref]$batch) } `
                    | Should -Not -Throw
            }
        }

        It 'Repair-ExifMetadata uses Batch.Value when provided' {
            $peTmp = $script:PeTmpDir
            InModuleScope MediaProcessing -Parameters @{ PeTmp = $peTmp } {
                param($PeTmp)
                $dir = Join-Path $PeTmp 'leaf-repair'
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                $batchPath = Join-Path $dir 'repair.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = 'memory-only'; sourcePath = $dir
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 0; files = @() })
                }

                Mock Write-ProcessingLog {}
                Mock Complete-StepProgressBar {}
                Mock Initialize-StepProgressBar {}
                Mock Update-StepProgressBar {}

                { Repair-ExifMetadata -BatchJsonPath $batchPath -Batch ([ref]$batch) -Path $dir } `
                    | Should -Not -Throw
            }
        }

        It 'fallback to Read-BatchJson when Batch ref is not provided' {
            $peTmp = $script:PeTmpDir
            InModuleScope MediaProcessing -Parameters @{ PeTmp = $peTmp } {
                param($PeTmp)
                $dir = Join-Path $PeTmp 'leaf-fallback'
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                $batchPath = Join-Path $dir 'fallback.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = 'on-disk'; sourcePath = $dir
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 0; files = @() })
                }
                Write-BatchJson -BatchObject $batch -Path $batchPath | Out-Null
                Wait-PendingBatchWrite -Path $batchPath

                Mock Write-ProcessingLog {}
                Mock Complete-StepProgressBar {}
                Mock Initialize-StepProgressBar {}
                Mock Update-StepProgressBar {}
                Mock Test-ImageMagickAvailable { return $true }

                # Omitting -Batch falls back to disk read — should not throw
                { Detect-BlurImages -BatchJsonPath $batchPath } | Should -Not -Throw
            }
        }
    }
}

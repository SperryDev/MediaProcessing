# PSScriptAnalyzer: disable=PSAvoidGlobalVars

BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
    . "$PSScriptRoot/../helpers/ErrorReportTestHelpers.ps1"
    $script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
    if (-not (Test-Path -LiteralPath $script:TestTempRoot)) {
        New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null
    }
    . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"
    # Hoist to script scope so It blocks across all Describe blocks can call it
    Set-Item 'Function:script:Assert-ErrorReportValid' (Get-Command Assert-ErrorReportValid).ScriptBlock
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

Describe 'integration.system.error-reports' {
    Write-Information '[TEST] Starting error reports integration tests'

    BeforeAll {
        try {
        $script:modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\helpers\ErrorReportTestHelpers.ps1'))
        Write-Information '[SETUP] Loaded ErrorReportTestHelpers'
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $script:modulePath).Path -Force
        Write-Information '[SETUP] Module reloaded'
    }

    Context 'File Operation Errors' {
        It 'Captures file not found errors' {
            $setup = Initialize-ErrorReportTestData
            try {
                $result = New-TestOrchestrationPipeline `
                    -SourcePath $setup.SourcePath -DestPath $setup.DestPath `
                    -ErrorInjectionPoints @{ 'FileOperations' = $true } -Pipeline 'TestPipeline'

                $result.ErrorCount | Should -Be 1
                $result.HardCount  | Should -Be 1

                Assert-ErrorReportValid -ReportPath $result.ReportPath -ExpectedHardCount 1 -ExpectedSoftCount 0

                $doc   = Get-Content -LiteralPath $result.ReportPath -Raw | ConvertFrom-Json
                $entry = $doc.hardErrors | Select-Object -First 1
                $entry.errorDescription | Should -Match 'file not found'
                $result.ReportPath | Should -Match 'error_reports'
            }
            finally { Remove-ErrorReportTestData $setup.WorkingDir }
        }
    }

    Context 'Metadata Errors' {
        It 'Captures invalid metadata errors' {
            $setup = Initialize-ErrorReportTestData
            try {
                $result = New-TestOrchestrationPipeline `
                    -SourcePath $setup.SourcePath -DestPath $setup.DestPath `
                    -ErrorInjectionPoints @{ 'Metadata' = $true } -Pipeline 'TestPipeline'

                $result.ErrorCount | Should -Be 1
                Assert-ErrorReportValid -ReportPath $result.ReportPath -ExpectedHardCount 1 -ExpectedSoftCount 0

                $doc   = Get-Content -LiteralPath $result.ReportPath -Raw | ConvertFrom-Json
                $entry = $doc.hardErrors | Select-Object -First 1
                $entry.errorDescription | Should -Match 'Invalid date format'
            }
            finally { Remove-ErrorReportTestData $setup.WorkingDir }
        }
    }

    Context 'Video Conversion Errors' {
        It 'Captures ffmpeg conversion failures' {
            $setup = Initialize-ErrorReportTestData
            try {
                $result = New-TestOrchestrationPipeline `
                    -SourcePath $setup.SourcePath -DestPath $setup.DestPath `
                    -ErrorInjectionPoints @{ 'Conversion' = $true } -Pipeline 'TestPipeline'

                $result.ErrorCount | Should -Be 1
                Assert-ErrorReportValid -ReportPath $result.ReportPath -ExpectedHardCount 1 -ExpectedSoftCount 0

                $doc   = Get-Content -LiteralPath $result.ReportPath -Raw | ConvertFrom-Json
                $entry = $doc.hardErrors | Select-Object -First 1
                $entry.errorDescription | Should -Match 'ffmpeg failed|Invalid data'
            }
            finally { Remove-ErrorReportTestData $setup.WorkingDir }
        }
    }

    Context 'Soft Errors' {
        It 'Captures batch validation as a soft error with resolution' {
            $setup = Initialize-ErrorReportTestData
            try {
                $result = New-TestOrchestrationPipeline `
                    -SourcePath $setup.SourcePath -DestPath $setup.DestPath `
                    -ErrorInjectionPoints @{ 'BatchProcessing' = $true } -Pipeline 'TestPipeline'

                $result.SoftCount  | Should -Be 1
                $result.HardCount  | Should -Be 0
                Assert-ErrorReportValid -ReportPath $result.ReportPath -ExpectedHardCount 0 -ExpectedSoftCount 1

                $doc   = Get-Content -LiteralPath $result.ReportPath -Raw | ConvertFrom-Json
                $entry = $doc.softErrors | Select-Object -First 1
                $entry.errorDescription | Should -Match 'Batch JSON|missing required field'
                $entry.resolution       | Should -Not -BeNullOrEmpty -Because 'soft errors must carry a resolution'
            }
            finally { Remove-ErrorReportTestData $setup.WorkingDir }
        }
    }

    Context 'Pipeline Logic Errors' {
        It 'Captures duplicate detection errors' {
            $setup = Initialize-ErrorReportTestData
            try {
                $result = New-TestOrchestrationPipeline `
                    -SourcePath $setup.SourcePath -DestPath $setup.DestPath `
                    -ErrorInjectionPoints @{ 'PipelineLogic' = $true } -Pipeline 'TestPipeline'

                $result.ErrorCount | Should -Be 1
                Assert-ErrorReportValid -ReportPath $result.ReportPath -ExpectedHardCount 1 -ExpectedSoftCount 0

                $doc   = Get-Content -LiteralPath $result.ReportPath -Raw | ConvertFrom-Json
                $entry = $doc.hardErrors | Select-Object -First 1
                $entry.errorDescription | Should -Match 'Duplicate|identical content'
            }
            finally { Remove-ErrorReportTestData $setup.WorkingDir }
        }
    }

    Context 'Multiple Errors' {
        It 'Captures mixed hard and soft errors in a single pipeline run' {
            $setup = Initialize-ErrorReportTestData
            try {
                $result = New-TestOrchestrationPipeline `
                    -SourcePath $setup.SourcePath -DestPath $setup.DestPath `
                    -ErrorInjectionPoints @{
                        'FileOperations'  = $true
                        'Metadata'        = $true
                        'Conversion'      = $true
                        'BatchProcessing' = $true
                        'PipelineLogic'   = $true
                    } -Pipeline 'TestPipeline'

                $result.ErrorCount | Should -Be 5
                $result.HardCount  | Should -Be 4
                $result.SoftCount  | Should -Be 1

                Assert-ErrorReportValid -ReportPath $result.ReportPath -ExpectedHardCount 4 -ExpectedSoftCount 1

                $doc = Get-Content -LiteralPath $result.ReportPath -Raw | ConvertFrom-Json
                $allDescs = (@($doc.hardErrors) + @($doc.softErrors)) | Select-Object -ExpandProperty errorDescription
                $combined = $allDescs -join '|'

                $combined | Should -Match 'file not found'
                $combined | Should -Match 'Invalid date'
                $combined | Should -Match 'ffmpeg'
                $combined | Should -Match 'Batch JSON'
                $combined | Should -Match 'Duplicate'
            }
            finally { Remove-ErrorReportTestData $setup.WorkingDir }
        }
    }

    Context 'Live file — immediately readable at pipeline start' {

        It 'JSON file exists before any errors are added' {
            $outDir = Join-Path $TestDrive 'live_start'

            InModuleScope MediaProcessing -Parameters @{ OutDir = $outDir } {
                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                try {
                    Test-Path -LiteralPath $handle.FilePath | Should -BeTrue -Because 'file must exist immediately at pipeline start'

                    $doc = Get-Content -LiteralPath $handle.FilePath -Raw | ConvertFrom-Json
                    $doc.status         | Should -Be 'running'
                    $doc.schemaVersion  | Should -Be '2.0'
                    $doc.hardErrorCount | Should -Be 0
                    $doc.softErrorCount | Should -Be 0
                }
                finally {
                    Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
                }
            }
        }

        It 'JSON file is updated before Complete-ErrorReport is called' {
            $outDir  = Join-Path $TestDrive 'live_update'
            $capture = @{ FilePath = ''; HardCount = -1 }

            InModuleScope MediaProcessing -Parameters @{ OutDir = $outDir; Capture = $capture } {
                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                $Capture.FilePath = $handle.FilePath

                Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 1 -StepDescription 'TestStep' `
                    -SourcePath 'C:\test\file.jpg' -ErrorDescription 'Simulated error'

                $deadline = [DateTime]::UtcNow.AddSeconds(10)
                while ($true) {
                    Start-Sleep -Milliseconds 200
                    $raw = Get-Content -LiteralPath $handle.FilePath -Raw -ErrorAction SilentlyContinue
                    if ($raw) {
                        $d = $raw | ConvertFrom-Json
                        if ($d.hardErrorCount -gt 0) {
                            $Capture.HardCount = $d.hardErrorCount
                            break
                        }
                    }
                    if ([DateTime]::UtcNow -gt $deadline) { break }
                }

                Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
            }

            $capture.HardCount | Should -Be 1 -Because 'background writer should flush before Complete-ErrorReport'
        }
    }

    Context 'Error count invariant' {

        It 'hardErrorCount equals the number of hard entries added' {
            $n       = 7
            $capture = @{ ReportPath = $null }
            $outDir  = Join-Path $TestDrive 'errcount_basic'

            InModuleScope MediaProcessing -Parameters @{ N = $n; OutDir = $outDir; Capture = $capture } {
                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                for ($i = 0; $i -lt $N; $i++) {
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                        -StepNumber ($i + 1) -StepDescription 'TestStep' `
                        -SourcePath "file_$i.jpg" -ErrorDescription "Simulated error $i"
                }
                $Capture.ReportPath = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $capture.ReportPath | Should -Not -BeNullOrEmpty
            Test-Path -LiteralPath $capture.ReportPath | Should -BeTrue

            $doc = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            $doc.hardErrorCount  | Should -Be $n -Because 'hardErrorCount must equal the number of hard entries'
            $doc.hardErrors.Count | Should -Be $n
            $doc.softErrorCount  | Should -Be 0
        }

        It 'pipeline summary Errors count matches hardErrorCount when errors have Details entries' {
            $n       = 4
            $capture = @{ PipelineErrors = 0; ReportPath = $null }
            $outDir  = Join-Path $TestDrive 'errcount_pipeline'

            InModuleScope MediaProcessing -Parameters @{ N = $n; OutDir = $outDir; Capture = $capture } {
                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'Repair-InstagramMedia' -ContextLabel 'run'

                $fakeResult = [PSCustomObject]@{
                    Renamed = 0
                    Errors  = $N
                    Details = @(1..$N | ForEach-Object {
                        [PSCustomObject]@{
                            Old    = "src_$_.jpg"
                            New    = $null
                            Action = 'Error'
                            Reason = "Simulated rename failure $_"
                        }
                    })
                    BatchJsonPath = $null
                }

                Add-ErrorReportEntriesFromResult -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 1 -StepDescription 'Rename-Photos' `
                    -SourcePath 'C:\test\section' -Result $fakeResult

                $Capture.PipelineErrors = $fakeResult.Errors
                $Capture.ReportPath     = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $capture.PipelineErrors | Should -Be $n
            $capture.ReportPath     | Should -Not -BeNullOrEmpty

            $doc = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            $doc.hardErrorCount   | Should -Be $capture.PipelineErrors `
                -Because 'hardErrorCount must equal the pipeline summary Errors field'
            $doc.hardErrors.Count | Should -Be $capture.PipelineErrors

            $entry = $doc.hardErrors | Select-Object -First 1
            $entry.stepDescription  | Should -Be 'Rename-Photos'
            $entry.errorDescription | Should -Not -BeNullOrEmpty
        }

        It 'writes pipelineErrorCount into the report when explicit pipeline errors are set' {
            $n       = 12
            $capture = @{ ReportPath = $null }
            $outDir  = Join-Path $TestDrive 'errcount_pipeline_field'

            InModuleScope MediaProcessing -Parameters @{ OutDir = $outDir; Capture = $capture } {
                $handle = Initialize-ErrorReport -OutputRoot $outDir -Pipeline 'Repair-InstagramMedia' -ContextLabel 'run'
                Set-ErrorReportPipelineErrors -ErrorReportHandle $handle -PipelineErrors 12
                $capture.ReportPath = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $doc = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            $doc.pipelineErrorCount | Should -Be 12
        }
    }

    Context 'Error entry field completeness' {

        It 'Required fields are never empty when entry is created with valid arguments' {
            $capture = @{ ReportPath = $null }
            $outDir  = Join-Path $TestDrive 'field_completeness'

            InModuleScope MediaProcessing -Parameters @{ OutDir = $outDir; Capture = $capture } {
                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 3 -StepDescription 'Rename-Photos' `
                    -SourcePath 'C:\source\IMG_001.jpg' `
                    -ErrorDescription 'File already exists at destination'
                $Capture.ReportPath = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $doc   = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            $entry = $doc.hardErrors | Select-Object -First 1

            $entry.timestampUtc     | Should -Not -BeNullOrEmpty -Because 'timestamp must always be set'
            $entry.stepDescription  | Should -Not -BeNullOrEmpty -Because 'stepDescription must identify the failing step'
            $entry.sourcePath       | Should -Not -BeNullOrEmpty -Because 'sourcePath must identify the file that failed'
            $entry.sourceFileName   | Should -Not -BeNullOrEmpty -Because 'sourceFileName must be derived from sourcePath'
            $entry.errorDescription | Should -Not -BeNullOrEmpty -Because 'errorDescription must explain what failed'
            $entry.stepNumber       | Should -BeGreaterThan 0    -Because 'stepNumber should reflect the actual pipeline step'

            $entry.PSObject.Properties.Name | Should -Not -Contain 'pipeline'       -Because 'pipeline is report-level in v2.0'
            $entry.PSObject.Properties.Name | Should -Not -Contain 'batchNumber'    -Because 'batchNumber removed in v2.0'
            $entry.PSObject.Properties.Name | Should -Not -Contain 'destinationPath' -Because 'destinationPath removed in v2.0'
            $entry.PSObject.Properties.Name | Should -Not -Contain 'fullError'      -Because 'fullError removed in v2.0'
        }

        It 'Details path propagates sourcePath from Old property into each entry' {
            $n       = 3
            $capture = @{ ReportPath = $null }
            $outDir  = Join-Path $TestDrive 'field_details_path'

            InModuleScope MediaProcessing -Parameters @{ N = $n; OutDir = $outDir; Capture = $capture } {
                $handle     = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                $fakeResult = [PSCustomObject]@{
                    Renamed = 0
                    Errors  = $N
                    Details = @(1..$N | ForEach-Object {
                        [PSCustomObject]@{
                            Old    = ('/source/IMG_00{0}.jpg' -f $_)
                            New    = $null
                            Action = 'Error'
                            Reason = 'Collision: file exists'
                        }
                    })
                }

                Add-ErrorReportEntriesFromResult -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 2 -StepDescription 'Rename-Photos' `
                    -SourcePath 'C:\source' -Result $fakeResult

                $Capture.ReportPath = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $doc = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            foreach ($entry in $doc.hardErrors) {
                $entry.sourcePath       | Should -Not -BeNullOrEmpty -Because 'sourcePath must come from Details.Old'
                $entry.sourceFileName   | Should -Not -BeNullOrEmpty -Because 'sourceFileName must be derived from per-item sourcePath'
                $entry.stepDescription  | Should -Be 'Rename-Photos'
                $entry.errorDescription | Should -Match 'Collision'
            }
        }

        It 'Log-based entries carry sourcePath extracted from the file= log field' {
            $capture = @{ ReportPath = $null }
            $outDir  = Join-Path $TestDrive 'field_log_path'
            $logFile = Join-Path $TestDrive 'test_log_completeness.log'

            $logLine = 'ts=2026-04-23T20:30:15Z | level=Error | event=MetadataWriteFailed | function=Write-PendingMeta | file=/source/IMG_001.jpg | message=exiftool exited with code 1'
            Set-Content -LiteralPath $logFile -Value $logLine -Encoding UTF8

            InModuleScope MediaProcessing -Parameters @{ LogFile = $logFile; OutDir = $outDir; Capture = $capture } {
                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                Add-LogErrorsToCollector -LogPath $LogFile -ErrorReportHandle $handle
                $Capture.ReportPath = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $doc   = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            $entry = $doc.hardErrors | Select-Object -First 1

            $entry.sourcePath       | Should -Be '/source/IMG_001.jpg' -Because 'sourcePath must come from file= log field'
            $entry.sourceFileName   | Should -Be 'IMG_001.jpg'
            $entry.stepDescription  | Should -Be 'Write-PendingMeta'
            $entry.errorDescription | Should -Match 'exiftool'
        }

        It 'Warning-level log entries become soft errors' {
            $capture = @{ ReportPath = $null }
            $outDir  = Join-Path $TestDrive 'field_log_soft'
            $logFile = Join-Path $TestDrive 'test_log_soft.log'

            $logLine = 'ts=2026-04-23T20:30:15Z | level=Warning | event=TimezoneFixed | function=Repair-ExifMetadata | file=/source/IMG_002.jpg | message=Missing TZ; defaulted to GPS TZ'
            Set-Content -LiteralPath $logFile -Value $logLine -Encoding UTF8

            InModuleScope MediaProcessing -Parameters @{ LogFile = $logFile; OutDir = $outDir; Capture = $capture } {
                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                Add-LogErrorsToCollector -LogPath $LogFile -ErrorReportHandle $handle
                $Capture.ReportPath = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $doc = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            $doc.softErrorCount | Should -Be 1 -Because 'Warning log lines become soft errors'
            $doc.hardErrorCount | Should -Be 0

            $entry = $doc.softErrors | Select-Object -First 1
            $entry.sourcePath       | Should -Be '/source/IMG_002.jpg'
            $entry.errorDescription | Should -Match 'Missing TZ'
        }
    }

    Context 'Error Report Batch Linking' {
        It 'Complete-ErrorReport writes logs.errorJsonFile into batch JSON' {
            $setup = Initialize-ErrorReportTestData
            try {
                $result = New-TestOrchestrationPipeline `
                    -SourcePath $setup.SourcePath -DestPath $setup.DestPath `
                    -ErrorInjectionPoints @{ 'FileOperations' = $true } -Pipeline 'TestPipeline'

                $batchJson = Get-Content -LiteralPath $result.BatchJsonPath -Raw | ConvertFrom-Json
                $batchJson.PSObject.Properties.Name | Should -Not -Contain 'errorReports' `
                    -Because 'Complete-ErrorReport no longer writes legacy errorReports into batch JSON'

                $batchJson.logs.errorJsonFile | Should -Match 'ErrorReport-'
            }
            finally { Remove-ErrorReportTestData $setup.WorkingDir }
        }

        It 'batchJsonPath is set in the report when Set-ErrorReportBatchPath is called' {
            $outDir = Join-Path $TestDrive 'batch_link'
            New-Item -Path $outDir -ItemType Directory -Force | Out-Null
            $capture = @{ ReportPath = '' }

            InModuleScope MediaProcessing -Parameters @{ OutDir = $outDir; Capture = $capture } {
                $fakeBatchPath = Join-Path $OutDir 'fake-batch.json'
                '{}' | Set-Content -LiteralPath $fakeBatchPath -Encoding UTF8

                $handle = Initialize-ErrorReport -OutputRoot $OutDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                Set-ErrorReportBatchPath -ErrorReportHandle $handle -BatchJsonPath $fakeBatchPath
                Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 1 -StepDescription 'TestStep' -ErrorDescription 'dummy'
                $Capture.ReportPath = Complete-ErrorReport -ErrorReportHandle $handle
            }

            $doc = Get-Content -LiteralPath $capture.ReportPath -Raw | ConvertFrom-Json
            $doc.PSObject.Properties.Name | Should -Contain 'batchJsonPath' `
                -Because 'batchJsonPath must appear in report when Set-ErrorReportBatchPath was called'
            $doc.batchJsonPath | Should -Match 'fake-batch'
        }
    }
}

Describe 'integration.system.error-reports.gallery' {
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"

        $script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
        if (-not (Test-Path -LiteralPath $script:TestTempRoot)) { New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null }

        $script:TempWork = Join-Path $script:TestTempRoot ('errreport_{0}' -f ([guid]::NewGuid().ToString('N')))
        $script:GalleryPath = Join-Path $script:TempWork 'gallery'
        $script:DestDir = Join-Path $script:TempWork 'dest'
        New-Item -Path $script:GalleryPath -ItemType Directory -Force | Out-Null
        New-Item -Path $script:DestDir -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $script:DestDir 'library') -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $script:GalleryPath 'photo.jpg') -ItemType File -Force | Out-Null

        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$false) | Out-Null

        $galPath = $script:GalleryPath
        Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return (Join-Path $galPath 'batch.json') }
        Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return [PSCustomObject]@{ batchId = 'test'; sourcePath = $galPath; folders = @(); files = @() } }
        Mock -CommandName Find-BatchJson -ModuleName MediaProcessing -MockWith { return $null }
        Mock -CommandName Get-OrCreate-PipelineBatchFilePath -ModuleName MediaProcessing -MockWith { return (Join-Path $galPath 'batch.json') }
        Mock -CommandName Read-BatchChunkMetadata -ModuleName MediaProcessing -MockWith {}
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() } }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $null } }
        Mock -CommandName Enrich-MediaMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Enriched = 0; GPSGeocoded = 0; SourceTagged = 0; SelfieTagged = 0; LivePhotoSynced = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; BatchJsonPath = $null } }
        Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; BatchJsonPath = $null } }
        Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
        Mock -CommandName Write-MediaMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Written = 0; Skipped = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Add-EmbeddedThumbnail -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ EmbeddedImages = 0; EmbeddedVideos = 0; Skipped = 0; Failed = 0 } }
        Mock -CommandName Start-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { $null }
        Mock -CommandName Wait-GeoPreClusterJob -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $null } }
        Mock -CommandName Get-LibraryDuplicatesOfGallery -ModuleName MediaProcessing -MockWith { @() }
        Mock -CommandName Find-MediaDuplicates -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ TotalFiles = 0; DuplicateGroups = 0; DuplicatesFound = 0; DuplicatesMoved = 0; FilesKept = 0; BytesSaved = 0; Errors = 0; Details = @(); BatchJsonPath = $null } }
        Mock -CommandName Find-NearDuplicates -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ NearDuplicatesFound = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Sync-StackMetadata -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Synced = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Invoke-AiEnrichment -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Enriched = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Invoke-SessionBackfill -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Backfilled = 0; Errors = 0; BatchJsonPath = $null } }
        Mock -CommandName Invoke-OutputLayout -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ SidecarsWritten = 0; Skipped = 0; Errors = 0; OutputLayout = 'None'; SidecarFormat = 'None' } }
        Mock -CommandName Get-ContentHash -ModuleName MediaProcessing -MockWith { return 'abc123' }
        Mock -CommandName Move-ChunkFilesToSource -ModuleName MediaProcessing -MockWith {}
    }

    BeforeAll {
        try {
        function script:Invoke-GalleryPipelineInScope {
            param([string]$GalleryPath, [string]$DestDir)
            InModuleScope MediaProcessing -Parameters @{ GalleryPath = $GalleryPath; DestDir = $DestDir } {
                Mock -CommandName Test-ExifToolAvailable { return $true }
                Mock -CommandName Test-ImageMagickAvailable { return $false }
                Mock -CommandName Test-DefenderAvailable { return $false }
                Mock -CommandName Initialize-DestDir {
                    return [PSCustomObject]@{
                        EffectivePath = (Join-Path $DestDir 'library')
                        Settings      = [PSCustomObject]@{ folders = @() }
                        SettingsPath  = ''
                        GpuSettings   = $null
                    }
                }
                Mock -CommandName Complete-DestDir {}
                Mock -CommandName Initialize-ProcessingLogging {}
                Mock -CommandName Register-ProcessingCancellationHandler {}
                Mock -CommandName Unregister-ProcessingCancellationHandler {}
                Mock -CommandName Suspend-FolderIndexing { return $null }
                Mock -CommandName Resume-FolderIndexing {}
                Mock -CommandName Initialize-OrchestratorProgressBar {}
                Mock -CommandName Advance-OrchestratorProgressBar {}
                Mock -CommandName Clear-AllProgressBars {}
                Mock -CommandName Write-ProcessingLog {}
                Mock -CommandName New-ProcessingTempFolder { return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true } }
                Mock -CommandName Remove-ProcessingTempFolder {}

                Repair-GalleryMedia -SourcePath $GalleryPath -DestDir $DestDir | Out-Null
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterEach {
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
        Remove-MockInvokeFFmpeg -ModuleName 'MediaProcessing'
        if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'writes ErrorReport JSON to DestDir/error_reports when a pipeline step reports errors' {
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 1 }
        }

        script:Invoke-GalleryPipelineInScope -GalleryPath $script:GalleryPath -DestDir $script:DestDir

        $reportDir = Join-Path $script:DestDir 'error_reports'
        (Test-Path -LiteralPath $reportDir) | Should -BeTrue -Because 'error_reports folder should be created on pipeline errors'

        $reportFiles = @(Get-ChildItem -LiteralPath $reportDir -Filter 'ErrorReport-Repair-GalleryMedia-*.json' -File -ErrorAction SilentlyContinue)
        $reportFiles.Count | Should -BeGreaterOrEqual 1 -Because 'at least one error report JSON should be written'
    }

    It 'error report JSON contains correct pipeline field, errorCount, and a non-empty errors array' {
        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 2 }
        }

        script:Invoke-GalleryPipelineInScope -GalleryPath $script:GalleryPath -DestDir $script:DestDir

        $reportDir = Join-Path $script:DestDir 'error_reports'
        $reportFiles = @(Get-ChildItem -LiteralPath $reportDir -Filter 'ErrorReport-Repair-GalleryMedia-*.json' -File -ErrorAction SilentlyContinue)
        $reportFiles.Count | Should -BeGreaterOrEqual 1 -Because 'error report file must exist before parsing'

        $doc = Get-Content -LiteralPath $reportFiles[0].FullName -Raw | ConvertFrom-Json
        $doc.pipeline | Should -Be 'Repair-GalleryMedia' -Because 'pipeline field must name the orchestrator'
        $doc.hardErrorCount | Should -BeGreaterOrEqual 1 -Because 'hardErrorCount must reflect reported errors'
        $doc.PSObject.Properties.Name | Should -Contain 'hardErrors' -Because 'v2.0 schema must have hardErrors array'
        $doc.hardErrors.Count | Should -BeGreaterOrEqual 1 -Because 'hardErrors array must contain at least one entry'
    }

    It 'writes error report with zero hard errors when all pipeline steps succeed' {
        script:Invoke-GalleryPipelineInScope -GalleryPath $script:GalleryPath -DestDir $script:DestDir

        $reportDir = Join-Path $script:DestDir 'error_reports'
        (Test-Path -LiteralPath $reportDir) | Should -BeTrue -Because 'v2.0 always creates the error_reports folder'
        $reportFiles = @(Get-ChildItem -LiteralPath $reportDir -Filter 'ErrorReport-*.json' -File -ErrorAction SilentlyContinue)
        $reportFiles.Count | Should -BeGreaterOrEqual 1 -Because 'v2.0 always writes an error report file'
        $doc = Get-Content -LiteralPath $reportFiles[0].FullName -Raw | ConvertFrom-Json
        $doc.hardErrorCount | Should -Be 0 -Because 'no hard errors should be recorded on a clean run'
        $doc.status | Should -Be 'complete' -Because 'report must be finalized after pipeline completes'
    }
}

Describe 'integration.system.error-reports.instagram' {

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot/../helpers/ErrorReportTestHelpers.ps1"
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"

        function script:Invoke-InstagramPipelineInScope {
            param(
                [string]   $ExportPath,
                [string]   $DestDir,
                [hashtable]$ExtraMocks = @{}
            )
            $installMockInvokeFFmpeg = Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$false
            & $installMockInvokeFFmpeg

            InModuleScope MediaProcessing -Parameters @{
                ExportPath = $ExportPath
                DestDir    = $DestDir
                ExtraMocks = $ExtraMocks
            } {
                Mock Test-ExifToolAvailable { $true }
                Mock Test-ImageMagickAvailable { $false }
                Mock Test-DefenderAvailable { $false }

                Mock Initialize-DestDir {
                    [PSCustomObject]@{
                        EffectivePath = (Join-Path $DestDir 'media\instagram')
                        Settings      = [PSCustomObject]@{ folders = @(); logging = [PSCustomObject]@{} }
                        SettingsPath  = ''
                        GpuSettings   = $null
                    }
                }
                Mock Complete-DestDir {}
                Mock Initialize-ProcessingLogging { $null }
                Mock Register-ProcessingCancellationHandler {}
                Mock Unregister-ProcessingCancellationHandler {}
                Mock Suspend-FolderIndexing { [PSCustomObject]@{ Path = 'mocked'; Suspended = $false } }
                Mock Resume-FolderIndexing {}
                Mock Initialize-OrchestratorProgressBar {}
                Mock Advance-OrchestratorProgressBar {}
                Mock Initialize-ChunkProgressBar {}
                Mock Advance-ChunkProgressBar {}
                Mock Complete-StepProgressBar {}
                Mock Update-StepProgressBar {}
                Mock Clear-AllProgressBars {}
                Mock Write-ProcessingLog {}
                Mock Test-ProcessingCancellationRequested { $false }
                Mock Get-ProcessingCancellationSignal { $null }

                Mock Get-ProcessingTempAllocation {
                    [PSCustomObject]@{ Success = $false; TempPath = $null; InPlace = $true; DiskType = 'local'; Error = 'mocked' }
                }
                Mock Remove-ProcessingTempFolder {}
                Mock Save-TempFolderOnFailure {}
                Mock Measure-ZipUncompressedBytes { 0L }

                Mock Get-PipelineCapabilities {
                    [PSCustomObject]@{
                        CanConvertMov      = $false
                        CanConvertStill    = $false
                        CanConvertRaw      = $false
                        CanEmbedThumbnails = $false
                        DefenderAvailable  = $false
                    }
                }

                Mock Repair-FileExtensions { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
                Mock Add-InstagramMediaMetadata {}
                Mock Read-InstagramJsonFiles { @{} }
                Mock Invoke-GeoPreCluster {}
                Mock Export-GeoCaches {}
                Mock Initialize-GeoCaches {}

                Mock Write-BatchJson {
                    [CmdletBinding()]
                    param($BatchObject, $Path)
                    if ($Path) {
                        $dir = Split-Path -Path $Path -Parent -ErrorAction SilentlyContinue
                        if ($dir -and -not (Test-Path -LiteralPath $dir -ErrorAction SilentlyContinue)) {
                            New-Item -Path $dir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
                        }
                        '{"folders":[]}' | Set-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction SilentlyContinue
                    }
                    return $Path
                }
                Mock Read-BatchJson {
                    [CmdletBinding()]
                    param($Path, [switch]$IncludeCorrupt, [switch]$IncludeDuplicates)
                    return [PSCustomObject]@{
                        folders = @(
                            [PSCustomObject]@{
                                path  = (Join-Path $ExportPath 'media\posts')
                                files = @(
                                    [PSCustomObject]@{
                                        originalFileName = 'IMG_001.jpg'
                                        originalFolder   = '.'
                                        sourcePath       = (Join-Path $ExportPath 'media\posts')
                                        resolvedPath     = 'C:\__nonexistent__\IMG_001.jpg'
                                        originalMeta     = [PSCustomObject]@{}
                                        updatedMeta      = [PSCustomObject]@{}
                                        pendingMeta      = [PSCustomObject]@{}
                                        updatedFileName  = $null
                                        corrupt          = $false
                                        duplicate        = $false
                                    }
                                )
                            }
                        )
                    }
                }

                Mock Invoke-MediaPipeline {
                    param([string]$BatchJsonPath)
                    return $BatchJsonPath
                }
                Mock Rename-Photos {
                    param($BatchJsonPath, $Path, $BasePath)
                    return [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
                }
                Mock Rename-Videos {
                    param($BatchJsonPath, $Path, $BasePath)
                    return [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $BatchJsonPath }
                }
                Mock Copy-PipelineSourceFiles { [PSCustomObject]@{ Errors = 0; Copied = 0 } }
                Mock Sync-FileDates { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
                Mock Invoke-OutputLayout { [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 0 } }
                Mock Find-MediaDuplicates { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0 } }
                Mock Get-RelativePath { 'media/posts/IMG_001.jpg' }

                foreach ($k in $ExtraMocks.Keys) {
                    Mock -CommandName $k -MockWith $ExtraMocks[$k]
                }

                Repair-InstagramMedia `
                    -SourcePath $ExportPath `
                    -DestDir $DestDir | Out-Null
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:ExportRoot = Join-Path $TestDrive ('insta_err_{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
        $script:DestRoot = Join-Path $TestDrive ('insta_dest_{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
        $postsDir = Join-Path $script:ExportRoot 'media\posts'
        New-Item -Path $postsDir -ItemType Directory -Force | Out-Null
        New-Item -Path $script:DestRoot -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllBytes(
            (Join-Path $postsDir 'IMG_001.jpg'),
            [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01))
    }

    It 'announces at least 5 StepStart entries per section (always-on floor)' {
        Set-StepCountMocks -ModuleName MediaProcessing

        InModuleScope MediaProcessing -ArgumentList $script:ExportRoot, $script:DestRoot {
            param($ExportRoot, $DestRoot)
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanConvertRaw = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) return $BatchJsonPath }
            Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
            Mock Invoke-OutputLayout { return [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 0 } }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = '' } }
            Mock Resume-FolderIndexing { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; InPlace = $true; DiskType = 'local'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Save-TempFolderOnFailure { }
            Mock Measure-ZipUncompressedBytes { 0L }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Initialize-ChunkProgressBar { }
            Mock Advance-ChunkProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $script:TempWork 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = (Join-Path $DestRoot 'media\instagram'); GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload { param($DestPath) [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0)); return [PSCustomObject]@{ Success = $true; Error = $null } }

            Repair-InstagramMedia -SourcePath $ExportRoot -DestDir $DestRoot | Out-Null
        }

        $result = Get-StepCountResult

        $result.AdvanceCount | Should -BeGreaterOrEqual 5 `
            -Because 'always-on orchestrator floor (with pipeline mocked) is 5'
        $result.Actions | Should -Contain 'Write-Back' `
            -Because 'Write-Back must always be announced'
        $result.Actions | Should -Contain 'Invoke-OutputLayout' `
            -Because 'Invoke-OutputLayout must always be announced after Write-Back'

        $writeBackIdx = [array]::IndexOf($result.Actions, 'Write-Back')
        $outputLayoutIdx = [array]::IndexOf($result.Actions, 'Invoke-OutputLayout')
        $outputLayoutIdx | Should -BeGreaterThan $writeBackIdx `
            -Because 'Invoke-OutputLayout must follow Write-Back'
    }

    It 'Sync-FileDates errors appear in the hard error report' {
        $extra = @{ 'Sync-FileDates' = { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 5 } } }
        script:Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot -ExtraMocks $extra

        $reportDir = Join-Path $script:DestRoot 'error_reports'
        $reportFiles = @(Get-ChildItem -LiteralPath $reportDir -Filter 'ErrorReport-*.json' -File -ErrorAction SilentlyContinue)
        $reportFiles.Count | Should -BeGreaterOrEqual 1 -Because 'error report file must exist'
        $doc = Get-Content -LiteralPath $reportFiles[0].FullName -Raw | ConvertFrom-Json
        $doc.hardErrorCount | Should -BeGreaterOrEqual 1 `
            -Because 'Sync-FileDates.Errors must produce at least one hard error report entry'
        $doc.hardErrors[0].stepDescription | Should -Be 'Sync-FileDates' `
            -Because 'entry must identify the failing step'
    }

    It 'Invoke-OutputLayout errors appear in the hard error report' {
        $extra = @{ 'Invoke-OutputLayout' = { [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 3 } } }
        script:Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot -ExtraMocks $extra

        $reportDir = Join-Path $script:DestRoot 'error_reports'
        $reportFiles = @(Get-ChildItem -LiteralPath $reportDir -Filter 'ErrorReport-*.json' -File -ErrorAction SilentlyContinue)
        $reportFiles.Count | Should -BeGreaterOrEqual 1
        $doc = Get-Content -LiteralPath $reportFiles[0].FullName -Raw | ConvertFrom-Json
        $doc.hardErrorCount | Should -BeGreaterOrEqual 1 `
            -Because 'Invoke-OutputLayout.Errors must produce at least one hard error report entry'
        ($doc.hardErrors | Where-Object { $_.stepDescription -eq 'Invoke-OutputLayout' }).Count |
        Should -BeGreaterOrEqual 1 -Because 'entry must identify the failing step'
    }

    It 'Repair-FileExtensions errors appear in the hard error report' {
        $extra = @{ 'Repair-FileExtensions' = { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 2 } } }
        script:Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot -ExtraMocks $extra

        $reportDir = Join-Path $script:DestRoot 'error_reports'
        $reportFiles = @(Get-ChildItem -LiteralPath $reportDir -Filter 'ErrorReport-*.json' -File -ErrorAction SilentlyContinue)
        $reportFiles.Count | Should -BeGreaterOrEqual 1
        $doc = Get-Content -LiteralPath $reportFiles[0].FullName -Raw | ConvertFrom-Json
        $doc.hardErrorCount | Should -BeGreaterOrEqual 1 `
            -Because 'Repair-FileExtensions.Errors must produce at least one hard error report entry'
        ($doc.hardErrors | Where-Object { $_.stepDescription -eq 'Repair-FileExtensions' }).Count |
        Should -BeGreaterOrEqual 1 -Because 'entry must identify the failing step'
    }

    It 'Copy-PipelineSourceFiles errors appear in the hard error report' {
        $extra = @{ 'Copy-PipelineSourceFiles' = { [PSCustomObject]@{ Errors = 4; Copied = 0 } } }
        script:Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot -ExtraMocks $extra

        $reportDir = Join-Path $script:DestRoot 'error_reports'
        $reportFiles = @(Get-ChildItem -LiteralPath $reportDir -Filter 'ErrorReport-*.json' -File -ErrorAction SilentlyContinue)
        $reportFiles.Count | Should -BeGreaterOrEqual 1
        $doc = Get-Content -LiteralPath $reportFiles[0].FullName -Raw | ConvertFrom-Json
        $doc.hardErrorCount | Should -BeGreaterOrEqual 1 `
            -Because 'Copy-PipelineSourceFiles.Errors must produce at least one hard error report entry'
        ($doc.hardErrors | Where-Object { $_.stepDescription -eq 'Copy-PipelineSourceFiles' }).Count |
        Should -BeGreaterOrEqual 1 -Because 'entry must identify the failing step'
    }
}

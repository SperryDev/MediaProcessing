. "$PSScriptRoot/../helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

Describe 'integration.pipeline.instagram' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force -DisableNameChecking

        . "$PSScriptRoot/../helpers/TestDataHelpers.ps1"
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force

        $script:ExportRoot = New-TestTempPath -Prefix 'insta_export'
        $script:DestRoot = New-TestTempPath -Prefix 'insta_dest'
        $script:BatchPath = Join-Path $script:ExportRoot 'batch.json'
        $postsDir = Join-Path $script:ExportRoot 'media\posts'
        New-Item -Path $postsDir -ItemType Directory -Force | Out-Null
        New-Item -Path $script:DestRoot -ItemType Directory -Force | Out-Null

        [System.IO.File]::WriteAllBytes(
            (Join-Path $postsDir 'IMG_001.jpg'),
            [byte[]]@(0xFF,0xD8,0xFF,0xE0,0x00,0x10,0x4A,0x46,0x49,0x46,0x00,0x01)
        )
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:ExportRoot) { Remove-Item -LiteralPath $script:ExportRoot -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $script:DestRoot) { Remove-Item -LiteralPath $script:DestRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    function global:Invoke-InstagramPipelineInScope {
        param(
            [string]$ExportPath,
            [string]$DestDir,
            [hashtable]$ExtraMocks = @{}
        )

        InModuleScope MediaProcessing -Parameters @{ ExportPath = $ExportPath; DestDir = $DestDir; ExtraMocks = $ExtraMocks } {
            param($ExportPath, $DestDir, $ExtraMocks)

            $batchPath = Join-Path $ExportPath 'batch.json'

            Mock Test-ExifToolAvailable { return $true }
            Mock Test-ImageMagickAvailable { return $false }
            Mock Test-DefenderAvailable { return $false }
            Mock Initialize-DestDir { [PSCustomObject]@{ EffectivePath = (Join-Path $DestDir 'media\instagram'); GpuSettings = $null } }
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Suspend-FolderIndexing { [PSCustomObject]@{ Path = $ExportPath; Suspended = $false } }
            Mock Resume-FolderIndexing { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Advance-OrchestratorProgressBar { }
            Mock Initialize-ChunkProgressBar { }
            Mock Advance-ChunkProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingTempAllocation {
                [PSCustomObject]@{ Success = $false; TempPath = $null; InPlace = $true; DiskType = 'local'; Error = 'mocked' }
            }
            Mock Remove-ProcessingTempFolder { }
            Mock Save-TempFolderOnFailure { }
            Mock Measure-ZipUncompressedBytes { 0L }
            Mock Get-PipelineCapabilities {
                [PSCustomObject]@{
                    CanConvertMov = $false
                    CanConvertStill = $false
                    CanConvertRaw = $false
                    CanEmbedThumbnails = $false
                    DefenderAvailable = $false
                }
            }
            Mock Get-FileListBatch { return $batchPath }
            Mock Write-BatchJson {
                param($BatchObject, $Path)
                $null = $BatchObject
                if ($Path) {
                    $dir = Split-Path -Path $Path -Parent -ErrorAction SilentlyContinue
                    if ($dir -and -not (Test-Path -LiteralPath $dir -ErrorAction SilentlyContinue)) {
                        New-Item -Path $dir -ItemType Directory -Force | Out-Null
                    }
                    '{"folders":[]}' | Set-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction SilentlyContinue
                }
                return $Path
            }
            Mock Read-BatchJson {
                [CmdletBinding()]
                param($Path, [switch]$IncludeCorrupt, [switch]$IncludeDuplicates)
                $null = $Path
                $null = $IncludeCorrupt
                $null = $IncludeDuplicates
                return [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path = $ExportPath
                            files = @(
                                [PSCustomObject]@{
                                    originalFileName = 'IMG_001.jpg'
                                    originalFolder = '.'
                                    sourcePath = $ExportPath
                                    resolvedPath = (Join-Path $ExportPath 'media\posts\IMG_001.jpg')
                                    originalMeta = [PSCustomObject]@{}
                                    updatedMeta = [PSCustomObject]@{}
                                    pendingMeta = [PSCustomObject]@{}
                                    updatedFileName = $null
                                    corrupt = $false
                                    duplicate = $false
                                }
                            )
                        }
                    )
                }
            }
            Mock Find-MediaDuplicates { [PSCustomObject]@{ DuplicatesFound = 0; Errors = 0; BatchJsonPath = $batchPath } }
            Mock Check-Integrity { [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; Errors = 0; BatchJsonPath = $batchPath; Details = @() } }
            Mock Repair-FileExtensions { [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 } }
            Mock Add-InstagramMediaMetadata { }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) return $BatchJsonPath }
            Mock Rename-LivePhotos { [PSCustomObject]@{ Renamed = 0; Paired = 0; Errors = 0; BatchJsonPath = $batchPath } }
            Mock Rename-Photos { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
            Mock Rename-Screenshots { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
            Mock Rename-Videos { [PSCustomObject]@{ Renamed = 0; Errors = 0; BatchJsonPath = $batchPath } }
            Mock Convert-MovToMp4 { [PSCustomObject]@{ Converted = 0; Errors = 0; BatchJsonPath = $batchPath } }
            Mock Sync-FileDates { [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 } }
            Mock Write-MediaMetadata { [PSCustomObject]@{ Written = 0; Errors = 0 } }
            Mock Invoke-OutputLayout { [PSCustomObject]@{ OutputLayout = 'flat'; SidecarsWritten = 0; Skipped = 0; Errors = 0 } }
            Mock Move-ChunkFilesToSource { }

            foreach ($k in $ExtraMocks.Keys) {
                Mock -CommandName $k -MockWith $ExtraMocks[$k]
            }

            Repair-InstagramMedia -SourcePath $ExportPath -DestDir $DestDir | Out-Null
            return $true
        }
    }

    It 'has an internal Repair-InstagramMedia entrypoint inside the module' {
        InModuleScope MediaProcessing {
            (Get-Command -Name Repair-InstagramMedia -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
        }
    }

    It 'runs Repair-InstagramMedia successfully with mocked dependencies' {
        Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot | Should -BeTrue
    }

    It 'announces a gap-free StepStart sequence for Repair-InstagramMedia' {
        Set-StepCountMocks -ModuleName MediaProcessing

        Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot | Should -BeTrue

        $result = Get-StepCountResult
        $result.InvalidStepBounds | Should -BeNullOrEmpty -Because 'Step X of Y is invalid when X > Y; every StepStart must satisfy X <= Y'
        $stepCount = $result.Indices.Count
        if ($stepCount -eq 0) {
            $result.AdvanceCount | Should -Be 0 -Because 'No announced steps should produce no orchestrator progress advances'
            return
        }

        $result.Totals.Count | Should -BeLessOrEqual 2 -Because 'Repair-InstagramMedia can emit two StepTotal phases (section processing and final single-pass sync/layout)'
        $phaseEntries = @($result.Entries | Group-Object -Property StepTotal)
        foreach ($phase in $phaseEntries) {
            $phaseIndices = @($phase.Group | ForEach-Object { [int]$_.StepIndex } | Sort-Object -Unique)
            $phaseIndices | Should -Be (1..$phaseIndices.Count) -Because 'StepIndex must be a gap-free sequence within each StepTotal phase'
        }
        $result.AdvanceCount | Should -BeIn @($stepCount, 0) -Because 'Progress callbacks may be suppressed in some hosts, but when emitted they should match announced steps'
        $stepStartMessages = @($result.Entries | ForEach-Object { $_.Message })
        (Get-StepMessagesZeroOrSkipMatch -Messages $stepStartMessages) | Should -BeNullOrEmpty -Because 'No StepStart message should claim zero files or skipped pipeline behavior'
        $result.PipelineWarnings | Should -BeNullOrEmpty `
            -Because 'PipelineSkipped error means Invoke-MediaPipeline was called with cancellation already set — pipeline steps were silently dropped'
    }

    It 'emits BatchStart log with file count before Step 1' {
        $logLines = [System.Collections.ArrayList]::new()
        $captureLog = { param($Level, $EventType, $Function, $Message)
            $null = $Level; $null = $Function
            [void]$logLines.Add([PSCustomObject]@{ EventType = $EventType; Message = $Message })
        }.GetNewClosure()
        Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot `
            -ExtraMocks @{ 'Write-ProcessingLog' = $captureLog } | Out-Null

        $batchStartLines = @($logLines | Where-Object { $_.EventType -eq 'BatchStart' })
        $batchStartLines | Should -Not -BeNullOrEmpty -Because 'A BatchStart log must be emitted at the start of each section'
        $batchStartLines[0].Message | Should -Match '1 file\(s\)' -Because 'BatchStart must include the file count from step 1'
    }

    It 'emits Step 1 pre-action count line with file count' {
        $output = & {
            Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot | Out-Null
        } 6>&1

        $infoMessages = @(
            $output |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                ForEach-Object { [string]$_.MessageData }
        )

        $countLine = $infoMessages | Where-Object { $_ -match 'Starting match for \d+ file\(s\)' }
        $countLine | Should -Not -BeNullOrEmpty -Because 'Step 1 must emit a pre-action count line before matching files'
        $countLine | Should -Match 'Starting match for 1 file\(s\)' -Because 'Pre-action count must match the batch file count'
    }

    It 'emits Step 1 StepSummary with matched and orphan counts' {
        $logLines = [System.Collections.ArrayList]::new()
        $captureLog = { param($Level, $EventType, $Function, $Message, $Outcome)
            $null = $Level; $null = $Function
            [void]$logLines.Add([PSCustomObject]@{ EventType = $EventType; Message = $Message; Outcome = $Outcome })
        }.GetNewClosure()
        Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot `
            -ExtraMocks @{ 'Write-ProcessingLog' = $captureLog } | Out-Null

        $step1Summary = @($logLines | Where-Object { $_.EventType -eq 'StepSummary' -and $_.Message -match 'Match-' })
        $step1Summary | Should -Not -BeNullOrEmpty -Because 'Step 1 must emit a StepSummary with match results'
        $step1Summary[0].Message | Should -Match '\d+ file\(s\) in' -Because 'StepSummary must include total file count in'
        $step1Summary[0].Outcome | Should -Be 'success'
    }

    It 'emits section summary block with NonMediaFiles row' {
        $output = & {
            Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot | Out-Null
        } 6>&1

        $infoMessages = @(
            $output |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                ForEach-Object { [string]$_.MessageData }
        )

        $nonMediaRow = $infoMessages | Where-Object { $_ -match 'Non-media files' }
        $nonMediaRow | Should -Not -BeNullOrEmpty -Because 'Section summary block must include a Non-media files row'
    }

    It 'emits a trailing blank line after Repair-InstagramMedia FunctionSummary' {
        $output = & {
            Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot | Out-Null
        } 6>&1

        $messages = @(
            $output |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                ForEach-Object { [string]$_.MessageData }
        )

        $summaryIdx = [array]::FindLastIndex(
            $messages,
            [Predicate[string]]{ param($m) $m -match '\[INFO\].*Repair-InstagramMedia complete\.' }
        )

        ($summaryIdx -ge 0) | Should -BeTrue -Because 'FunctionSummary line should be present in integration output.'
        $blankIdx = $summaryIdx + 1
        while ($blankIdx -lt $messages.Count -and -not [string]::IsNullOrWhiteSpace($messages[$blankIdx])) { $blankIdx++ }
        ($blankIdx -lt $messages.Count) | Should -BeTrue -Because 'A trailing blank line record should exist after FunctionSummary.'
        [string]::IsNullOrWhiteSpace($messages[$blankIdx]) | Should -BeTrue -Because 'Write-ProcessingLog should emit a trailing blank line after FunctionSummary.'
    }

    It 'FunctionSummary contains no uninterpolated {N} format placeholders' {
        $output = & {
            Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot | Out-Null
        } 6>&1

        $messages = @(
            $output |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                ForEach-Object { [string]$_.MessageData }
        )

        $summaryLine = $messages | Where-Object { $_ -match '\[INFO\].*Repair-InstagramMedia complete\.' } | Select-Object -First 1
        ($summaryLine -match '\{\d+\}') | Should -BeFalse -Because 'FunctionSummary must contain interpolated values, not raw {N} format placeholders'
    }

    It 'emits no [ERROR] lines on the happy path' {
        $output = & {
            Invoke-InstagramPipelineInScope -ExportPath $script:ExportRoot -DestDir $script:DestRoot | Out-Null
        } 6>&1

        $messages = @(
            $output |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                ForEach-Object { [string]$_.MessageData }
        )

        @($messages | Where-Object { $_ -match '\[ERROR\]' }) | Should -BeNullOrEmpty -Because 'Happy path must produce no ERROR-level log lines'
    }
}

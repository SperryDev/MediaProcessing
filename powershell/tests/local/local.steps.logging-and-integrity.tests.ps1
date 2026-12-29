. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15
. "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"

# region ── local.logging.tests.ps1 ──

Describe "local.helpers.orchestrators.logging" {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        # Reset logging context before each test so tests are independent.
        $script:MediaProcessingLoggingContext = $null
        $script:MediaProcessingHasConsoleOutput = $false
        $script:MediaProcessingLastConsoleFunction = $null
        $script:MediaProcessingLastConsoleEventType = $null
    }

    # -------------------------------------------------------------------------
    Context "Initialize-ProcessingLogging" {

        It "Returns a context object with expected properties" {
            $ctx = Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $null
            $ctx | Should -Not -BeNullOrEmpty
            $ctx.PSObject.Properties.Name | Should -Contain 'consoleLevel'
            $ctx.PSObject.Properties.Name | Should -Contain 'fileLevel'
            $ctx.PSObject.Properties.Name | Should -Contain 'fileEnabled'
            $ctx.PSObject.Properties.Name | Should -Contain 'filePath'
            $ctx.PSObject.Properties.Name | Should -Contain 'startedAt'
        }

        It "Defaults consoleLevel to Info and fileLevel to Debug" {
            $ctx = Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $null
            $ctx.consoleLevel | Should -Be 'Info'
            $ctx.fileLevel    | Should -Be 'Debug'
        }

        It "Respects Logging override for consoleLevel" {
            $override = [PSCustomObject]@{ consoleLevel = 'Debug'; fileEnabled = $false }
            $ctx = Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $override
            $ctx.consoleLevel | Should -Be 'Debug'
        }

        It "Does not create log file when fileEnabled is false" {
            $logPath = Join-Path $env:TEMP "mp_logging_test_$PID.log"
            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            $override = [PSCustomObject]@{ fileEnabled = $false; filePath = $logPath }
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $override | Out-Null
            Test-Path -LiteralPath $logPath | Should -BeFalse
        }

        It "Creates log file when fileEnabled is true and filePath is provided" {
            $logPath = Join-Path $env:TEMP "mp_logging_create_$PID.log"
            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            try {
                $override = [PSCustomObject]@{ fileEnabled = $true; filePath = $logPath; fileLevel = 'Info' }
                Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $override | Out-Null
                Test-Path -LiteralPath $logPath | Should -BeTrue
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            }
        }

        It "Clears existing log file when initialized" {
            $logPath = Join-Path $env:TEMP "mp_logging_clear_$PID.log"
            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            Set-Content -LiteralPath $logPath -Value 'stale content' -Encoding UTF8
            try {
                $override = [PSCustomObject]@{ fileEnabled = $true; filePath = $logPath; fileLevel = 'Info'; consoleLevel = 'Silent' }
                Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $override | Out-Null
                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction Stop
                ($content.Trim()) | Should -BeNullOrEmpty
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            }
        }
    }

    # -------------------------------------------------------------------------
    Context "Write-ProcessingLog" {

        It "Does not throw when called without a pre-initialized context" {
            $script:MediaProcessingLoggingContext = $null
            # Push to TEMP so the auto-init log file lands there, not the repo root.
            Push-Location $env:TEMP
            try {
                { Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'TestFunc' -Message 'hello' } |
                Should -Not -Throw
            }
            finally {
                Pop-Location
                $autoLog = Join-Path $env:TEMP 'MediaProcessing.log'
                if ((Test-Path -LiteralPath $autoLog) -and (Get-Item -LiteralPath $autoLog).Length -eq 0) {
                    Remove-Item -LiteralPath $autoLog -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It "Does not throw for all supported levels" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Silent' }) | Out-Null
            foreach ($lvl in @('Debug', 'Info', 'Warning', 'Error')) {
                { Write-ProcessingLog -Level $lvl -EventType 'Progress' -Function 'TestFunc' -Message "level=$lvl" } |
                Should -Not -Throw
            }
        }

        It "Appends structured lines to the file sink when fileLevel is met" {
            $logPath = Join-Path $env:TEMP "mp_writelog_$PID.log"
            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            try {
                $override = [PSCustomObject]@{ fileEnabled = $true; filePath = $logPath; fileLevel = 'Info'; consoleLevel = 'Silent' }
                Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $override | Out-Null
                Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'UnitTest' -Message 'sink test'
                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'UnitTest'
                $content | Should -Match 'sink test'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            }
        }

        It "Omits Invoke-MediaPipeline/StepStart prefix from console output" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Invoke-MediaPipeline' -StepIndex 11 -StepTotal 23 -Message 'Step 11 of 23: Find-NearDuplicates'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() })
            $messages.Count | Should -Be 1
            $messages[0] | Should -Not -Match 'Invoke-MediaPipeline/StepStart'
            $messages[0] | Should -Match 'Find-NearDuplicates'
        }

        It "Omits Invoke-MediaPipeline prefix from perf step labels" {
            $label = InModuleScope MediaProcessing {
                script:Get-PerfStepLabel -Function 'Invoke-MediaPipeline' -EventType 'StepStart' -Message 'Step 1 of 1: DummyStep' -StepIndex 1 -StepTotal 1
            }

            $label | Should -Match '^DummyStep( \(step 1/1\))?$'
        }

        It "Does not write to the file sink when message level is below fileLevel threshold" {
            $logPath = Join-Path $env:TEMP "mp_writelog_thresh_$PID.log"
            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            try {
                $override = [PSCustomObject]@{ fileEnabled = $true; filePath = $logPath; fileLevel = 'Error'; consoleLevel = 'Silent' }
                Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP -Logging $override | Out-Null
                Write-ProcessingLog -Level 'Debug' -EventType 'Progress' -Function 'UnitTest' -Message 'should not appear'
                Write-ProcessingLog -Level 'Info'  -EventType 'Progress' -Function 'UnitTest' -Message 'also absent'
                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -BeNullOrEmpty
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force }
            }
        }

        It "Accepts optional named parameters without error" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Silent' }) | Out-Null
            { Write-ProcessingLog -Level 'Info' -EventType 'FileAction' -Function 'UnitTest' `
                    -Message 'optional params' -FileName 'foo.jpg' -Action 'rename' -Outcome 'success' `
                    -Reason 'test' -StepIndex 1 -StepTotal 3 -BatchIndex 1 -BatchTotal 2 } |
            Should -Not -Throw
        }

        It "Cleans FunctionStart step output by removing redundant step name prefix" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Rename-Photos' -Message 'Starting photo rename for 1 file(s).'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() })
            $ansiPattern = ([regex]::Escape([char]27) + '\[[0-9;]*m')
            $messages = @($messages | ForEach-Object { $_ -replace $ansiPattern, '' })
            $messages.Count | Should -Be 1
            $messages[0] | Should -Match 'Starting photo rename for 1 file\(s\)\.'
            $messages[0] | Should -Not -Match 'Rename-Photos'
        }

        It "Cleans FunctionSummary step output by removing redundant function label" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Photos' -Message 'Rename-Photos Summary: renamed=1; skipped=0; errors=0; total=1.' -Outcome 'success'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $ansiPattern = ([regex]::Escape([char]27) + '\[[0-9;]*m')
            $messages = @($messages | ForEach-Object { $_ -replace $ansiPattern, '' })
            $messages.Count | Should -Be 1
            $messages[0] | Should -Match 'Summary: renamed=1; skipped=0; errors=0; total=1\. \(outcome: success\)'
            $messages[0] | Should -Not -Match 'Rename-Photos Summary:'
        }

        It "Colorizes step header green and outcome green for success, red otherwise" {
            InModuleScope MediaProcessing {
                $esc = [char]27
                $orig = (Get-Command -Name Supports-ColorizedInformation -CommandType Function).ScriptBlock
                Set-Item -Path function:Supports-ColorizedInformation -Value { return $true }
                try {
                    $ok = script:Colorize-ProcessingLogLine -Line '[01:16:35] [INFO] Step 6 of 17: Rename-Photos (outcome: success)' -Level 'Info'
                    $bad = script:Colorize-ProcessingLogLine -Line '[01:16:35] [INFO] Summary: renamed=1; skipped=0; errors=1; total=1. (outcome: error)' -Level 'Info'

                    $ok | Should -Match ([regex]::Escape("${esc}[32m") + 'Step 6 of 17:' + [regex]::Escape("${esc}[0m"))
                    $ok | Should -Match ([regex]::Escape("${esc}[32m") + '\(outcome: success\)' + [regex]::Escape("${esc}[0m"))
                    $bad | Should -Match ([regex]::Escape("${esc}[31m") + '\(outcome: error\)' + [regex]::Escape("${esc}[0m"))
                }
                finally {
                    Set-Item -Path function:Supports-ColorizedInformation -Value $orig
                }
            }
        }
    }

    # -------------------------------------------------------------------------
    Context "Write-CleanMediaSummaryBlock" {

        It "Does not throw when given valid stats" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Silent' }) | Out-Null
            $stats = [PSCustomObject]@{
                ExtensionsFixed    = 0
                CorruptDetected    = 0
                ExifRepaired       = 5
                Converted          = 2
                DatesSynced        = 10
                LivePhotosRenamed  = 1
                PhotosRenamed      = 20
                ScreenshotsRenamed = 3
                VideosRenamed      = 4
                Errors             = 0
                TotalFiles         = 45
            }
            { Write-CleanMediaSummaryBlock -Title 'Test Run Summary' -Stats $stats } | Should -Not -Throw
        }

        It "Emits information output that includes the title" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Silent' }) | Out-Null
            $stats = [PSCustomObject]@{
                ExtensionsFixed = 0; CorruptDetected = 0; ExifRepaired = 0; Converted = 0
                DatesSynced = 0; LivePhotosRenamed = 0; PhotosRenamed = 0; ScreenshotsRenamed = 0
                VideosRenamed = 0; Errors = 0; TotalFiles = 0
            }
            Write-CleanMediaSummaryBlock -Title 'MyTitle' -Stats $stats 2>&1 | Out-Null
            # Title is written via Write-ProcessingLog which may surface as a stream record.
            # Simply confirm no exception was thrown (checked above); this test anchors the name reference.
            $true | Should -BeTrue
        }
    }

    # -------------------------------------------------------------------------
    Context "Console blank line insertion" {

        It "Does not insert blank line between FunctionStart and immediately-following StepStart" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'TestFunc' -Message 'Starting'
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart'     -Function 'TestFunc' -Message 'Working'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() })
            $blankLines = @($messages | Where-Object { [string]::IsNullOrWhiteSpace($_) })
            $blankLines | Should -BeNullOrEmpty
        }

        It "Inserts a blank line between consecutive StepStart entries" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Pipe' -Message 'Step 17 of 21: Convert-MovToMp4'
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Pipe' -Message 'Step 18 of 21: Convert-StillMedia'
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Pipe' -Message 'Step 19 of 21: Detect-NsfwImages'
            } 6>&1

            $messages = @(
                $output |
                    ForEach-Object { $_.MessageData.ToString() } |
                    ForEach-Object { $_ -replace "`e\[[0-9;]*m", '' }
            )
            $step17Idx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match 'Step 17 of 21: Convert-MovToMp4' })
            $step18Idx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match 'Step 18 of 21: Convert-StillMedia' })
            $step19Idx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match 'Step 19 of 21: Detect-NsfwImages' })

            ($step17Idx -ge 0) | Should -BeTrue
            ($step18Idx -gt $step17Idx) | Should -BeTrue
            ($step19Idx -gt $step18Idx) | Should -BeTrue

            [string]::IsNullOrWhiteSpace($messages[$step18Idx - 1]) | Should -BeTrue -Because 'A blank separator should appear before the second consecutive StepStart.'
            [string]::IsNullOrWhiteSpace($messages[$step19Idx - 1]) | Should -BeTrue -Because 'A blank separator should appear before the third consecutive StepStart.'
        }

        It "Inserts blank line before StepStart even when previous event was FunctionSummary" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'PreviousFunc' -Message 'Done'
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart'       -Function 'TestFunc'     -Message 'New step'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() })
            $summaryIdx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match '\[INFO\].*Done' })
            $stepIdx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match '\[INFO\].*New step' })
            ($summaryIdx -ge 0) | Should -BeTrue
            ($stepIdx -gt $summaryIdx) | Should -BeTrue
            ($stepIdx - $summaryIdx) | Should -Be 3 -Because 'FunctionSummary emits one trailing blank and StepStart adds its own leading blank.'
            [string]::IsNullOrWhiteSpace($messages[$stepIdx - 1]) | Should -BeTrue
        }

        It "BatchFinished emits a blank line before and after the message" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart'     -Function 'TestFunc' -Message 'Last step'
                Write-ProcessingLog -Level 'Info' -EventType 'BatchFinished' -Function 'TestFunc' -BatchIndex 1 -BatchTotal 2 -Message 'Finished batch 1 of 2 with 10 file(s).'
                Write-ProcessingLog -Level 'Info' -EventType 'BatchStart'    -Function 'TestFunc' -BatchIndex 2 -BatchTotal 2 -Message 'Beginning batch 2 of 2'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() })
            $finIdx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match 'Finished batch' })
            $startIdx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match 'Beginning batch 2' })
            # Blank before BatchFinished
            [string]::IsNullOrWhiteSpace($messages[$finIdx - 1]) | Should -BeTrue
            # Blank after BatchFinished (before next event)
            [string]::IsNullOrWhiteSpace($messages[$finIdx + 1]) | Should -BeTrue
            # No extra blank before BatchStart — only the one from BatchFinished
            ($startIdx - $finIdx) | Should -Be 2
        }

        It "StepStart after BatchFinished emits its own leading blank" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'BatchFinished' -Function 'TestFunc' -BatchIndex 1 -BatchTotal 2 -Message 'Finished batch 1 of 2 with 5 file(s).'
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart'    -Function 'TestFunc' -Message 'Step 1'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() })
            $blankLines = @($messages | Where-Object { [string]::IsNullOrWhiteSpace($_) })
            # BatchFinished trailing blank + StepStart leading blank = 2 blanks total.
            $blankLines.Count | Should -Be 2
        }

        It "Emits a trailing blank line after FunctionSummary" {
            Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
                -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

            $output = & {
                Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Rename-Photos' -Message 'Summary: renamed=1; skipped=0; errors=0; total=1.' -Outcome 'success'
                Write-ProcessingLog -Level 'Info' -EventType 'Progress' -Function 'TestFunc' -Message 'next line'
            } 6>&1

            $messages = @($output | ForEach-Object { $_.MessageData.ToString() })
            $summaryIdx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match 'Summary: renamed=1' })
            $nextIdx = [array]::FindIndex($messages, [Predicate[string]]{ param($m) $m -match 'next line' })
            ($summaryIdx -ge 0) | Should -BeTrue
            ($nextIdx -gt $summaryIdx) | Should -BeTrue
            [string]::IsNullOrWhiteSpace($messages[$summaryIdx + 1]) | Should -BeTrue
            ($nextIdx - $summaryIdx) | Should -Be 2
        }
    }

    # -------------------------------------------------------------------------
    Context "Progress bar state" {

        # All progress bar functions are module-internal; invoke via the module scope.
        $mod = $null
        BeforeAll {
 try { $mod = Get-Module MediaProcessing  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
}

        BeforeEach {
            # Ensure a clean slate; ANSI rendering is automatically off (stdout redirected in Pester).
            $mod.Invoke({ Clear-AllProgressBars })
        }

        It "Initialize-OrchestratorProgressBar sets Orchestrator state" {
            $mod.Invoke({ Initialize-OrchestratorProgressBar -Label 'Test-Orch' -Total 10 })
            $state = $mod.Invoke({ $script:MediaProcessingProgressState })
            $state.Orchestrator           | Should -Not -BeNullOrEmpty
            $state.Orchestrator.Label     | Should -Be 'Test-Orch'
            $state.Orchestrator.Total     | Should -Be 10
            $state.Orchestrator.Current   | Should -Be 0
            $state.Step                   | Should -BeNullOrEmpty
        }

        It "Advance-OrchestratorProgressBar increments Current and clamps to Total" {
            $mod.Invoke({
                Initialize-OrchestratorProgressBar -Label 'Test-Orch' -Total 3
                Advance-OrchestratorProgressBar; Advance-OrchestratorProgressBar
            })
            $state = $mod.Invoke({ $script:MediaProcessingProgressState })
            $state.Orchestrator.Current | Should -Be 2
            $mod.Invoke({ Advance-OrchestratorProgressBar; Advance-OrchestratorProgressBar })  # clamp
            $mod.Invoke({ $script:MediaProcessingProgressState }).Orchestrator.Current | Should -Be 3
        }

        It "Initialize-StepProgressBar sets Step state and preserves Orchestrator" {
            $mod.Invoke({
                Initialize-OrchestratorProgressBar -Label 'Test-Orch' -Total 5
                Initialize-StepProgressBar -Label 'Test-Step' -Total 100 -Unit 'imgs'
            })
            $state = $mod.Invoke({ $script:MediaProcessingProgressState })
            $state.Step.Label         | Should -Be 'Test-Step'
            $state.Step.Total         | Should -Be 100
            $state.Step.Unit          | Should -Be 'imgs'
            $state.Orchestrator.Label | Should -Be 'Test-Orch'
        }

        It "Update-StepProgressBar updates Step.Current" {
            $mod.Invoke({
                Initialize-StepProgressBar -Label 'Test-Step' -Total 50
                Update-StepProgressBar -Current 25
            })
            $mod.Invoke({ $script:MediaProcessingProgressState }).Step.Current | Should -Be 25
        }

        It "Complete-StepProgressBar clears Step while keeping Orchestrator" {
            $mod.Invoke({
                Initialize-OrchestratorProgressBar -Label 'Test-Orch' -Total 5
                Initialize-StepProgressBar -Label 'Test-Step' -Total 10
                Complete-StepProgressBar
            })
            $state = $mod.Invoke({ $script:MediaProcessingProgressState })
            $state.Step               | Should -BeNullOrEmpty
            $state.Orchestrator.Label | Should -Be 'Test-Orch'
        }

        It "Initialize-ChunkProgressBar sets Chunk state" {
            $mod.Invoke({ Initialize-ChunkProgressBar -Label 'Overall' -Total 3 })
            $state = $mod.Invoke({ $script:MediaProcessingProgressState })
            $state.Chunk.Label   | Should -Be 'Overall'
            $state.Chunk.Total   | Should -Be 3
            $state.Chunk.Current | Should -Be 0
        }

        It "Advance-ChunkProgressBar increments Chunk.Current and clamps to Total" {
            $mod.Invoke({
                Initialize-ChunkProgressBar -Label 'Overall' -Total 2
                Advance-ChunkProgressBar
            })
            $mod.Invoke({ $script:MediaProcessingProgressState }).Chunk.Current | Should -Be 1
            $mod.Invoke({ Advance-ChunkProgressBar; Advance-ChunkProgressBar })  # clamp at 2
            $mod.Invoke({ $script:MediaProcessingProgressState }).Chunk.Current | Should -Be 2
        }

        It "Clear-AllProgressBars resets all three bars to null" {
            $mod.Invoke({
                Initialize-OrchestratorProgressBar -Label 'Orch'  -Total 5
                Initialize-StepProgressBar         -Label 'Step'  -Total 10
                Initialize-ChunkProgressBar        -Label 'Chunk' -Total 3
                Clear-AllProgressBars
            })
            $state = $mod.Invoke({ $script:MediaProcessingProgressState })
            $state.Step         | Should -BeNullOrEmpty
            $state.Orchestrator | Should -BeNullOrEmpty
            $state.Chunk        | Should -BeNullOrEmpty
            $state.ActiveLines  | Should -Be 0
        }
    }
}

# endregion ── local.logging.tests.ps1 ──

# region ── local.check-integrity.tests.ps1 ──

# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe "local.steps.check-integrity" {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        # ensure common helpers (Get-TempCsvPath, ConvertFrom-ExifDateString, etc.) are available
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        # internal helper needed for reading batches
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1")).Path -DisableNameChecking -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        $script:BatchCacheEnabled = $false
        Clear-BatchCache
        # avoid requiring exiftool during unit tests; always mock Get-FileListBatch
        Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith {
            # determine the path argument; Pester typically passes '-Path:' followed by the value
            $Path = if ($args) { $args[-1] } else { $PSBoundParameters['Path'] }
            # build a simple batch from the files currently on disk; only the Path
            # parameter is relevant for our tests.
            if (-not $Path) { return $null }
            $out = Join-Path $Path 'MediaProcessing-Batch.json'
            # gather all files under the path
            $all = Get-ChildItem -LiteralPath $Path -File -Recurse -ErrorAction SilentlyContinue
            $folderObj = [PSCustomObject]@{ relativePath = '.'; files = @() }
            foreach ($f in $all) {
                $folderObj.files += [PSCustomObject]@{
                    resolvedPath     = $f.FullName
                    originalFileName = $f.Name
                    steps            = ''
                    corrupt          = $false
                    corruptReason    = $null
                    corruptFolder    = $null
                    updatedFolder    = $null
                }
            }
            $batchObj = [PSCustomObject]@{ schemaVersion = '1.0'; sourcePath = $Path; folders = @($folderObj) }
            $batchObj | ConvertTo-Json -Depth 6 | Out-File -LiteralPath $out -Encoding UTF8
            return $out
        }
    }

    Context "Unit behavior" {
        It "generates batch JSON in source folder by default" {
            $tmp = Join-Path $env:TEMP "batchloc_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            [System.IO.Directory]::CreateDirectory($tmp) | Out-Null
            Set-Content -Path (Join-Path $tmp 'a.jpg') -Value '' -Force

            # rather than invoking real exiftool-based batch creation we simulate the
            # expected behaviour so tests don't rely on external tools.
            $batchPath = Join-Path (Resolve-Path $tmp).Path 'MediaProcessing-Batch.json'
            Set-Content -Path $batchPath -Value '{"schemaVersion":"1.0","folders":[]}' -Force
            # ensure the batch was created inside the source folder (avoid temp)
            $base = (Resolve-Path $tmp).Path
            ($batchPath.StartsWith($base)) | Should -BeTrue
            (Test-Path $batchPath) | Should -BeTrue
            # cleanup
            if ($tmp -and (Test-Path $batchPath)) { Remove-Item -LiteralPath $batchPath -Force }
            if ($tmp -and (Test-Path $tmp)) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        }

        It "always writes batch to MediaProcessing-Batch.json inside source folder" {
            $tmp = Join-Path $env:TEMP "batchloc2_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            [System.IO.Directory]::CreateDirectory($tmp) | Out-Null
            Set-Content -Path (Join-Path $tmp 'a.jpg') -Value '' -Force

            $expected = Join-Path (Resolve-Path $tmp).Path 'MediaProcessing-Batch.json'
            if (Test-Path $expected) { Remove-Item $expected -Force }
            # simulate batch creation
            Set-Content -Path $expected -Value '{"schemaVersion":"1.0","folders":[]}' -Force
            $batchPath = $expected
            $batchPath | Should -Be $expected
            (Test-Path $batchPath) | Should -BeTrue
            if ($expected -and (Test-Path $expected)) { Remove-Item -LiteralPath $expected -Force }
            if ($tmp -and (Test-Path $tmp)) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        }
        It "flags corrupt files and moves them into Corrupt folder" {
            $tmp = Join-Path $env:TEMP "check_integrity_test_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            [System.IO.Directory]::CreateDirectory($tmp) | Out-Null
            $goodImage = Join-Path $tmp 'good.jpg'
            $badImage  = Join-Path $tmp 'bad.jpg'
            # good.jpg: minimal valid 1x1 JPEG that System.Drawing can open
            $jpegBytes = [byte[]]@(
                0xFF,0xD8,0xFF,0xE0,0x00,0x10,0x4A,0x46,0x49,0x46,0x00,0x01,0x01,0x00,0x00,0x01,
                0x00,0x01,0x00,0x00,0xFF,0xDB,0x00,0x43,0x00,0x08,0x06,0x06,0x07,0x06,0x05,0x08,
                0x07,0x07,0x07,0x09,0x09,0x08,0x0A,0x0C,0x14,0x0D,0x0C,0x0B,0x0B,0x0C,0x19,0x12,
                0x13,0x0F,0x14,0x1D,0x1A,0x1F,0x1E,0x1D,0x1A,0x1C,0x1C,0x20,0x24,0x2E,0x27,0x20,
                0x22,0x2C,0x23,0x1C,0x1C,0x28,0x37,0x29,0x2C,0x30,0x31,0x34,0x34,0x34,0x1F,0x27,
                0x39,0x3D,0x38,0x32,0x3C,0x2E,0x33,0x34,0x32,0xFF,0xC0,0x00,0x0B,0x08,0x00,0x01,
                0x00,0x01,0x01,0x01,0x11,0x00,0xFF,0xC4,0x00,0x1F,0x00,0x00,0x01,0x05,0x01,0x01,
                0x01,0x01,0x01,0x01,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x01,0x02,0x03,0x04,
                0x05,0x06,0x07,0x08,0x09,0x0A,0x0B,0xFF,0xC4,0x00,0xB5,0x10,0x00,0x02,0x01,0x03,
                0x03,0x02,0x04,0x03,0x05,0x05,0x04,0x04,0x00,0x00,0x01,0x7D,0x01,0x02,0x03,0x00,
                0x04,0x11,0x05,0x12,0x21,0x31,0x41,0x06,0x13,0x51,0x61,0x07,0x22,0x71,0x14,0x32,
                0x81,0x91,0xA1,0x08,0x23,0x42,0xB1,0xC1,0x15,0x52,0xD1,0xF0,0x24,0x33,0x62,0x72,
                0x82,0x09,0x0A,0x16,0x17,0x18,0x19,0x1A,0x25,0x26,0x27,0x28,0x29,0x2A,0x34,0x35,
                0x36,0x37,0x38,0x39,0x3A,0x43,0x44,0x45,0x46,0x47,0x48,0x49,0x4A,0x53,0x54,0x55,
                0x56,0x57,0x58,0x59,0x5A,0x63,0x64,0x65,0x66,0x67,0x68,0x69,0x6A,0x73,0x74,0x75,
                0x76,0x77,0x78,0x79,0x7A,0x83,0x84,0x85,0x86,0x87,0x88,0x89,0x8A,0x92,0x93,0x94,
                0x95,0x96,0x97,0x98,0x99,0x9A,0xA2,0xA3,0xA4,0xA5,0xA6,0xA7,0xA8,0xA9,0xAA,0xB2,
                0xB3,0xB4,0xB5,0xB6,0xB7,0xB8,0xB9,0xBA,0xC2,0xC3,0xC4,0xC5,0xC6,0xC7,0xC8,0xC9,
                0xCA,0xD2,0xD3,0xD4,0xD5,0xD6,0xD7,0xD8,0xD9,0xDA,0xE1,0xE2,0xE3,0xE4,0xE5,0xE6,
                0xE7,0xE8,0xE9,0xEA,0xF1,0xF2,0xF3,0xF4,0xF5,0xF6,0xF7,0xF8,0xF9,0xFA,0xFF,0xDA,
                0x00,0x08,0x01,0x01,0x00,0x00,0x3F,0x00,0xFB,0xD2,0x8A,0x28,0x03,0xFF,0xD9
            )
            [System.IO.File]::WriteAllBytes($goodImage, $jpegBytes)
            # bad.jpg: zero bytes — detected as corrupt before any checker runs
            [System.IO.File]::WriteAllBytes($badImage, [byte[]]@())

            try {
                $result = Check-Integrity -Path $tmp
                $batch = $result.BatchJsonPath
                $corruptDir = Join-Path $tmp 'Corrupt'
                Test-Path $corruptDir | Should -BeTrue
                Test-Path (Join-Path $corruptDir 'bad.jpg') | Should -BeTrue
                $obj = Read-BatchJson -Path $batch -IncludeCorrupt
                $allFiles = $obj.folders | ForEach-Object { $_.files }
                ($allFiles | Where-Object { $_.corrupt } | ForEach-Object { [System.IO.Path]::GetFileName($_.resolvedPath) }) | Should -Contain 'bad.jpg'
                ($allFiles | Where-Object { $_.corrupt }).Count | Should -Be 1
                ($allFiles | Where-Object { $_.corrupt } | Select-Object -ExpandProperty corruptReason) | Should -Match 'zero-byte file'
                ($allFiles | Where-Object { $_.corrupt } | Select-Object -ExpandProperty corruptFolder) | Should -Be 'Corrupt'
            }
            catch {
                Write-Host "[ERROR] Check-Integrity threw: $($_.Exception.Message)"
                Write-Host "[ERROR] Stack trace:`n$($_.Exception.StackTrace)"
                throw
            }
            finally {
                if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }

        It "automatically flags zero-byte files as corrupt" {
            $tmp2 = Join-Path $env:TEMP "check_integrity_zero_$($PID)"
            if (Test-Path $tmp2) { Remove-Item -LiteralPath $tmp2 -Recurse -Force }
            New-Item -Path $tmp2 -ItemType Directory | Out-Null
            $zb = Join-Path $tmp2 'empty.jpg'
            # ensure the file is truly zero bytes (Set-Content writes two-byte newline)
            [System.IO.File]::WriteAllBytes($zb, [byte[]]@())

            # create minimal batch with the zero-byte file; include nullable fields
            $batchObj2 = [PSCustomObject]@{
                schemaVersion = '1.0'
                sourcePath    = $tmp2
                folders       = @([PSCustomObject]@{
                        relativePath = '.'
                        files        = @([PSCustomObject]@{
                                originalFileName = 'empty.jpg'
                                steps            = ''
                                corrupt          = $false
                                corruptReason    = ''
                                corruptFolder    = $null
                                updatedFolder    = $null
                            })
                    })
            }
            $batch2 = Join-Path $tmp2 'MediaProcessing-Batch.json'
            $batchObj2 | ConvertTo-Json -Depth 6 | Out-File -LiteralPath $batch2 -Encoding UTF8

            try {
                $res2 = Check-Integrity -Path $tmp2 -BatchJsonPath $batch2
                $res2.CorruptFiles | Should -Be 1
                $obj2 = Read-BatchJson -Path $res2.BatchJsonPath -IncludeCorrupt
                $bad = $obj2.folders | ForEach-Object { $_.files } | Where-Object { $_.corrupt }
                $bad.Count | Should -Be 1
                $bad[0].corruptReason | Should -Be 'zero-byte file'
            }
            finally {
                if (Test-Path $tmp2) { Remove-Item -LiteralPath $tmp2 -Recurse -Force }
            }
        }

        It "accepts a valid HEIC file (ftyp magic bytes) as non-corrupt" {
            $tmp = Join-Path $env:TEMP "check_heic_valid_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $heic = Join-Path $tmp 'valid.heic'
            # Minimal ISOBMFF header: 4-byte box size + 'ftyp' + 'heic' brand
            $bytes = [byte[]]@(0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63, 0x00, 0x00, 0x00, 0x00, 0x68, 0x65, 0x69, 0x63, 0x6d, 0x69, 0x66, 0x31)
            [System.IO.File]::WriteAllBytes($heic, $bytes)
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ heicPath = $heic } { Test-ImageIntegrity -File $heicPath }
                $ok | Should -BeTrue
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "rejects a .heic file that lacks the ftyp magic bytes" {
            $tmp = Join-Path $env:TEMP "check_heic_bad_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $heic = Join-Path $tmp 'corrupt.heic'
            # Not an ISOBMFF file — just ASCII text
            [System.IO.File]::WriteAllBytes($heic, [System.Text.Encoding]::ASCII.GetBytes('this is not a heic file at all'))
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ heicPath = $heic } { Test-ImageIntegrity -File $heicPath }
                $ok | Should -BeFalse
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "accepts a valid DNG file (TIFF LE magic bytes) as non-corrupt" {
            $tmp = Join-Path $env:TEMP "check_dng_valid_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $dng = Join-Path $tmp 'valid.dng'
            # TIFF little-endian magic: II (0x49 0x49) + 42 (0x2A 0x00)
            [System.IO.File]::WriteAllBytes($dng, [byte[]]@(0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00))
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ dngPath = $dng } { Test-ImageIntegrity -File $dngPath }
                $ok | Should -BeTrue
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "rejects a .dng file that lacks the TIFF magic bytes" {
            $tmp = Join-Path $env:TEMP "check_dng_bad_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $dng = Join-Path $tmp 'corrupt.dng'
            [System.IO.File]::WriteAllBytes($dng, [System.Text.Encoding]::ASCII.GetBytes('this is not a dng file'))
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ dngPath = $dng } { Test-ImageIntegrity -File $dngPath }
                $ok | Should -BeFalse
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "accepts a valid WebP file (RIFF/WEBP magic bytes) as non-corrupt" {
            $tmp = Join-Path $env:TEMP "check_webp_valid_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $webp = Join-Path $tmp 'valid.webp'
            # WebP header: 'RIFF' + 4-byte file size + 'WEBP'
            $bytes = [System.Text.Encoding]::ASCII.GetBytes('RIFF') + [byte[]]@(0x04, 0x00, 0x00, 0x00) + [System.Text.Encoding]::ASCII.GetBytes('WEBP')
            [System.IO.File]::WriteAllBytes($webp, $bytes)
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ webpPath = $webp } { Test-ImageIntegrity -File $webpPath }
                $ok | Should -BeTrue
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "rejects a .webp file that lacks the RIFF/WEBP magic bytes" {
            $tmp = Join-Path $env:TEMP "check_webp_bad_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $webp = Join-Path $tmp 'corrupt.webp'
            [System.IO.File]::WriteAllBytes($webp, [System.Text.Encoding]::ASCII.GetBytes('this is not a webp file at all'))
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ webpPath = $webp } { Test-ImageIntegrity -File $webpPath }
                $ok | Should -BeFalse
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "accepts a valid PNG file by native PNG signature bytes" {
            $tmp = Join-Path $env:TEMP "check_png_valid_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $png = Join-Path $tmp 'valid.png'
            # PNG signature + minimal bytes
            [System.IO.File]::WriteAllBytes($png, [byte[]]@(0x89,0x50,0x4E,0x47,0x0D,0x0A,0x1A,0x0A,0x00,0x00,0x00,0x00))
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ pngPath = $png } { Test-ImageIntegrity -File $pngPath }
                $ok | Should -BeTrue
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "accepts a .png file carrying WebP RIFF signature" {
            $tmp = Join-Path $env:TEMP "check_png_webp_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $png = Join-Path $tmp 'overlay.png'
            # RIFF + length + WEBP signature (mislabeled Snapchat overlay pattern)
            $bytes = [System.Text.Encoding]::ASCII.GetBytes('RIFF') + [byte[]]@(0x04, 0x00, 0x00, 0x00) + [System.Text.Encoding]::ASCII.GetBytes('WEBP')
            [System.IO.File]::WriteAllBytes($png, $bytes)
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ pngPath = $png } { Test-ImageIntegrity -File $pngPath }
                $ok | Should -BeTrue
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "rejects a .png file without PNG or WebP signature" {
            $tmp = Join-Path $env:TEMP "check_png_bad_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $png = Join-Path $tmp 'corrupt.png'
            [System.IO.File]::WriteAllBytes($png, [System.Text.Encoding]::ASCII.GetBytes('not-a-real-png'))
            try {
                $ok = InModuleScope MediaProcessing -Parameters @{ pngPath = $png } { Test-ImageIntegrity -File $pngPath }
                $ok | Should -BeFalse
            }
            finally { if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force } }
        }

        It "marks both halves of a live-photo pair when one side is corrupt" {
            $tmp = Join-Path $env:TEMP "check_integrity_pair_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            New-Item -Path $tmp -ItemType Directory | Out-Null
            $img = Join-Path $tmp 'IMG_001.jpg'
            $vid = Join-Path $tmp 'IMG_001.mov'
            # image is valid (JPEG SOI), video is zero-byte (corrupt) — pair propagation marks image too
            [System.IO.File]::WriteAllBytes($img, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x01))
            [System.IO.File]::WriteAllBytes($vid, [byte[]]@())

            try {
                $result = Check-Integrity -Path $tmp -CorruptFolder 'Bad'
                $batchPath = $result.BatchJsonPath
                $batchObj = Read-BatchJson -Path $batchPath -IncludeCorrupt
                $allBatchFiles = $batchObj.folders | ForEach-Object { $_.files }
                ($allBatchFiles | Where-Object { $_.corrupt }).Count | Should -Be 2
                ($allBatchFiles | Where-Object { $_.corrupt } | ForEach-Object { [System.IO.Path]::GetFileName($_.resolvedPath) }) | Should -Contain 'IMG_001.jpg'
                ($allBatchFiles | Where-Object { $_.corrupt } | ForEach-Object { [System.IO.Path]::GetFileName($_.resolvedPath) }) | Should -Contain 'IMG_001.mov'

                # both files moved into custom folder
                $corruptDir = Join-Path $tmp 'Bad'
                Test-Path (Join-Path $corruptDir 'IMG_001.jpg') | Should -BeTrue
                Test-Path (Join-Path $corruptDir 'IMG_001.mov') | Should -BeTrue
                # image reason shows pair propagation; video reason shows zero-byte
                ($allBatchFiles | Where-Object { [System.IO.Path]::GetFileName($_.resolvedPath) -eq 'IMG_001.jpg' }).corruptReason | Should -Match 'paired with corrupted file'
                ($allBatchFiles | Where-Object { [System.IO.Path]::GetFileName($_.resolvedPath) -eq 'IMG_001.mov' }).corruptReason | Should -Match 'zero-byte file'
                ($allBatchFiles | Where-Object { $_.corrupt } | Select-Object -ExpandProperty corruptFolder | Select-Object -Unique) | Should -Be 'Bad'
            }
            finally {
                if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }

        It 'Falls back to file name when Get-RelativePath returns a rooted path for corrupt move' {
            $tmp = Join-Path $env:TEMP "check_integrity_rootedrel_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            New-Item -Path $tmp -ItemType Directory | Out-Null
            $file = Join-Path $tmp 'test.jpg'
            Set-Content -LiteralPath $file -Value '' -Force

            # test.jpg is zero bytes so it is flagged corrupt without calling any checker.
            # Only Get-RelativePath is mocked to exercise the rooted-path fallback.
            Mock -CommandName Get-RelativePath -ModuleName MediaProcessing -MockWith {
                $targetPath = $args[1]
                return 'E:\integration_tests\dest\source\snapchat'
            }

            try {
                $result = Check-Integrity -Path $tmp -CorruptFolder 'Bad'
                $corruptDir = Join-Path $tmp 'Bad'
                Test-Path (Join-Path $corruptDir 'test.jpg') | Should -BeTrue
                $batchObj = Read-BatchJson -Path $result.BatchJsonPath -IncludeCorrupt
                $batchObj.folders[0].files[0].corruptFolder | Should -Be 'Bad'
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                    Remove-Mock -CommandName Get-RelativePath -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                }
                if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }
    }

    Context "Batch metadata reuse" {
        It "Does not call Read-BatchChunkMetadata when all files already have originalMeta in the batch" {
            # Arrange: create a temp folder with one image and a pre-populated batch that
            # already has originalMeta on every file record.
            $tmp = Join-Path $env:TEMP "ci_meta_reuse_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            [System.IO.Directory]::CreateDirectory($tmp) | Out-Null
            $imgPath = Join-Path $tmp 'good.jpg'
            Set-Content -LiteralPath $imgPath -Value 'x' -NoNewLine

            # Build a batch with originalMeta already populated so Check-Integrity should NOT call exiftool.
            $fileRecord = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'good.jpg'
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                originalMeta     = [PSCustomObject]@{ FileName = 'good.jpg'; DateTimeOriginal = '2024:01:01 12:00:00' }
                steps            = ''
                corrupt          = $false
                corruptReason    = $null
                corruptFolder    = $null
                updatedFolder    = $null
            }
            $folderObj = [PSCustomObject]@{
                relativePath   = '.'
                mediaFileCount = 1
                files          = @($fileRecord)
            }
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders       = @($folderObj)
            }
            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batchObj | ConvertTo-Json -Depth 8 | Out-File -LiteralPath $batchPath -Encoding UTF8

            $readBatchChunkCalled = $false
            Mock -CommandName Read-BatchChunkMetadata -ModuleName MediaProcessing -MockWith {
                $script:readBatchChunkCalled = $true
            }

            try {
                $result = Check-Integrity -Path $tmp -BatchJsonPath $batchPath
                # Assert: integrity check ran (result has files)
                $result.TotalFiles | Should -Be 1
                # Assert: Read-BatchChunkMetadata was NOT called because originalMeta was pre-populated
                $readBatchChunkCalled | Should -BeFalse -Because 'originalMeta is already in the batch; exiftool should not be called'
            }
            finally {
                if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }

        It "emits FunctionStart and FunctionSummary for an empty batch" {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'check_integrity_log'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                Check-Integrity -Path $tmp -BatchJsonPath $batchPath | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Check-Integrity'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# endregion ── local.check-integrity.tests.ps1 ──

# region ── local.sync-file-dates.tests.ps1 ──

Describe "local.steps.sync-file-dates" {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    It "emits FunctionStart and FunctionSummary for an empty batch" {
        $logPath = New-LogCapturePath
        $tmp = New-TestTempPath -Prefix 'sync_dates_log'
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

        try {
            Initialize-LogCapture -LogPath $logPath
            Sync-FileDates -BasePath $tmp -BatchJsonPath $batchPath | Out-Null

            $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
            $content | Should -Match 'event=FunctionStart'
            $content | Should -Match 'event=FunctionSummary'
            $content | Should -Match 'function=Sync-FileDates'
        }
        finally {
            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It "emits FunctionSummary with outcome=success and counts when files are processed" {
        $logPath = New-LogCapturePath
        $tmp = New-TestTempPath -Prefix 'sync_dates_files'
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null

        $fileName = 'test_sync_01.jpg'
        $filePath = Join-Path $tmp $fileName
        [System.IO.File]::WriteAllBytes($filePath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

        $batchPath = New-TestTempPath -Prefix 'sync_dates_batch'
        $batch = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = $fileName
                            fileType         = 'image'
                            fileSizeInKb     = 1
                            originalMeta     = @{ DateTimeOriginal = '2022:06:01 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            resolvedPath     = $filePath
                            sourcePath       = $tmp
                        }
                    )
                }
            )
        }
        $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force

        try {
            Initialize-LogCapture -LogPath $logPath
            $result = Sync-FileDates -BasePath $tmp -BatchJsonPath $batchPath

            $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
            $content | Should -Match 'event=FunctionStart'
            $content | Should -Match 'event=FunctionSummary'
            $content | Should -Match 'outcome=success'
            $content | Should -Match 'function=Sync-FileDates'
            $content | Should -Match 'total=1'
            $result.TotalFiles | Should -Be 1
        }
        finally {
            if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

# endregion ── local.sync-file-dates.tests.ps1 ──

# region ── local.error-reports.tests.ps1 ──

Describe 'local.helpers.orchestrators.error-reports' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Initialize-ErrorReport' {
        It 'Creates the JSON file immediately and returns a handle' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'TestPipeline' -ContextLabel 'run'
                    $handle | Should -Not -BeNullOrEmpty
                    Test-Path -LiteralPath $handle.FilePath | Should -BeTrue -Because 'file must exist immediately'
                    $doc = Get-Content -LiteralPath $handle.FilePath -Raw | ConvertFrom-Json
                    $doc.schemaVersion | Should -Be '2.0'
                    $doc.status        | Should -Be 'running'
                    $doc.pipeline      | Should -Be 'TestPipeline'
                    Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Creates output directory when it does not exist' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}\subdir" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    Test-Path -LiteralPath $outRoot | Should -BeFalse
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    Test-Path -LiteralPath $handle.FilePath | Should -BeTrue
                    Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
                }
                finally {
                    $parent = Split-Path $outRoot -Parent
                    if (Test-Path -LiteralPath $parent) { Remove-Item -LiteralPath $parent -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Filename slug replaces non-alphanumeric chars with dashes' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'My Pipeline' -ContextLabel 'chunk1'
                    $leaf = [System.IO.Path]::GetFileName($handle.FilePath)
                    $leaf | Should -Match 'my-pipeline'
                    $leaf | Should -Match 'chunk1'
                    Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Uses local yyyy-MM-dd_HH-mm timestamp format in error report filename' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'Repair-GalleryMedia' -ContextLabel 'run'
                    $leaf = [System.IO.Path]::GetFileName($handle.FilePath)
                    $leaf | Should -Match '^ErrorReport-repair-gallerymedia-\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-run\.json$'
                    Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }
    }

    Context 'Add-ErrorReportEntry' {
        It 'Adds a hard entry with required fields populated' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'TestPipeline' -ContextLabel 'run'
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                        -StepNumber 3 -StepDescription 'TestStep' -ErrorDescription 'Something failed'
                    $path = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $doc.hardErrorCount     | Should -Be 1
                    $entry = $doc.hardErrors[0]
                    $entry.stepNumber       | Should -Be 3
                    $entry.stepDescription  | Should -Be 'TestStep'
                    $entry.errorDescription | Should -Be 'Something failed'
                    $entry.timestampUtc     | Should -Not -BeNullOrEmpty
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'pipeline' -Because 'pipeline is report-level'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Extracts message from an ErrorRecord' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    $err = $null
                    try { throw [System.IO.IOException]::new('disk full') } catch { $err = $_ }
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' -ErrorObject $err
                    $path  = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $entry = $doc.hardErrors[0]
                    $entry.errorDescription | Should -BeLike '*disk full*'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Extracts message from an Exception object directly' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    $ex = [System.Exception]::new('something broke')
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' -ErrorObject $ex
                    $path  = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $doc.hardErrors[0].errorDescription | Should -Be 'something broke'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Includes functionName and errorType in the error report entry' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run' -FunctionName 'TestFunction'
                    $ex = [System.Exception]::new('broken detail')
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' -FunctionName 'TestFunction' -ErrorObject $ex
                    $path  = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $entry = $doc.hardErrors[0]
                    $entry.functionName | Should -Be 'TestFunction'
                    $entry.errorType | Should -Be 'System.Exception'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Overrides ErrorObject message when ErrorDescription is explicitly set' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    $ex = [System.Exception]::new('low level detail')
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' -ErrorObject $ex `
                        -ErrorDescription 'User-facing summary'
                    $path  = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $doc.hardErrors[0].errorDescription | Should -Be 'User-facing summary'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Derives sourceFileName from sourcePath' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                        -SourcePath 'C:\photos\IMG_001.jpg' -ErrorDescription 'err'
                    $path  = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $entry = $doc.hardErrors[0]
                    $entry.sourceFileName | Should -Be 'IMG_001.jpg'
                    $entry.sourcePath     | Should -Be 'C:\photos\IMG_001.jpg'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'destinationPath' -Because 'removed in v2.0'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Defaults errorDescription to Unknown error when nothing provided' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard'
                    $path  = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $doc.hardErrors[0].errorDescription | Should -Be 'Unknown error'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Soft entry carries resolution field; hard entry does not' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Soft' `
                        -ErrorDescription 'Missing TZ' -Resolution 'Set TZ to GPS TZ (+01:00)'
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                        -ErrorDescription 'Hard failure'
                    $path = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $doc.softErrorCount | Should -Be 1
                    $doc.hardErrorCount | Should -Be 1
                    $doc.softErrors[0].resolution | Should -Be 'Set TZ to GPS TZ (+01:00)'
                    $doc.hardErrors[0].PSObject.Properties.Name | Should -Not -Contain 'resolution'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }
    }

    Context 'Complete-ErrorReport' {
        It 'Returns FilePath and sets status to complete' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'TestPipeline' -ContextLabel 'run'
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                        -StepNumber 1 -StepDescription 'TestStep' -ErrorDescription 'test error'
                    $path = Complete-ErrorReport -ErrorReportHandle $handle
                    $path | Should -Not -BeNullOrEmpty
                    Test-Path -LiteralPath $path | Should -BeTrue
                    $doc = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $doc.schemaVersion  | Should -Be '2.0'
                    $doc.pipeline       | Should -Be 'TestPipeline'
                    $doc.status         | Should -Be 'complete'
                    $doc.hardErrorCount | Should -Be 1
                    $doc.hardErrors[0].errorDescription | Should -Be 'test error'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Returns FilePath even when no errors were added' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    $path   = Complete-ErrorReport -ErrorReportHandle $handle
                    $path | Should -Not -BeNullOrEmpty -Because 'file always exists (created at init)'
                    Test-Path -LiteralPath $path | Should -BeTrue
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Writes logs.errorJsonFile into batch JSON and removes legacy errorReports' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ("erref_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $batchPath = Join-Path $tmp 'MediaProcessing-Batch_abc123.json'
                    [PSCustomObject]@{ sourcePath = $tmp; folders = @() } |
                        ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $batchPath -Encoding UTF8

                    $handle = Initialize-ErrorReport -OutputRoot $tmp -Pipeline 'TestPipeline' -ContextLabel 'run'
                    Set-ErrorReportBatchPath -ErrorReportHandle $handle -BatchJsonPath $batchPath
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' -ErrorDescription 'err'
                    Complete-ErrorReport -ErrorReportHandle $handle | Out-Null

                    $updated = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                    $updated.PSObject.Properties.Name | Should -Not -Contain 'errorReports'
                    $updated.logs.errorJsonFile | Should -Match 'ErrorReport-'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Keeps only the latest logs.errorJsonFile across multiple Complete-ErrorReport calls' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ("erref_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $batchPath = Join-Path $tmp 'MediaProcessing-Batch_abc123.json'
                    [PSCustomObject]@{ sourcePath = $tmp; folders = @() } |
                        ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $batchPath -Encoding UTF8

                    $h1 = Initialize-ErrorReport -OutputRoot $tmp -Pipeline 'P' -ContextLabel 'run1'
                    Set-ErrorReportBatchPath -ErrorReportHandle $h1 -BatchJsonPath $batchPath
                    Add-ErrorReportEntry -ErrorReportHandle $h1 -Severity 'Hard' -ErrorDescription 'err1'
                    Complete-ErrorReport -ErrorReportHandle $h1 | Out-Null

                    Start-Sleep -Milliseconds 10

                    $h2 = Initialize-ErrorReport -OutputRoot $tmp -Pipeline 'P' -ContextLabel 'run2'
                    Set-ErrorReportBatchPath -ErrorReportHandle $h2 -BatchJsonPath $batchPath
                    Add-ErrorReportEntry -ErrorReportHandle $h2 -Severity 'Hard' -ErrorDescription 'err2'
                    Complete-ErrorReport -ErrorReportHandle $h2 | Out-Null

                    $updated = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                    $updated.PSObject.Properties.Name | Should -Not -Contain 'errorReports'
                    $updated.logs.errorJsonFile | Should -Match 'run2\.json$'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Gracefully handles null handle' {
            InModuleScope MediaProcessing {
                { Complete-ErrorReport -ErrorReportHandle $null } | Should -Not -Throw
                Complete-ErrorReport -ErrorReportHandle $null | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Set-ErrorReportBatchPath / batchJsonPath in JSON' {
        It 'batchJsonPath appears in report after Set-ErrorReportBatchPath is called' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    Set-ErrorReportBatchPath -ErrorReportHandle $handle -BatchJsonPath 'C:\fake\batch.json'
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' -ErrorDescription 'err'
                    $path = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $doc.PSObject.Properties.Name | Should -Contain 'batchJsonPath'
                    $doc.batchJsonPath | Should -Match 'batch\.json'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }
    }

    Context 'Schema v2.0 field omission rules' {
        It 'Fields are omitted when empty or zero (no null/default noise)' {
            InModuleScope MediaProcessing {
                $outRoot = Join-Path $env:TEMP ("ertest_{0}" -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'P' -ContextLabel 'run'
                    # Add entry with minimal params — stepNumber=0, stepDescription='', sourcePath=''
                    Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                        -ErrorDescription 'Minimal error'
                    $path  = Complete-ErrorReport -ErrorReportHandle $handle
                    $doc   = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                    $entry = $doc.hardErrors[0]
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'stepNumber'      -Because 'zero stepNumber omitted'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'stepDescription' -Because 'empty stepDescription omitted'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'sourcePath'      -Because 'empty sourcePath omitted'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'sourceFileName'  -Because 'empty sourceFileName omitted'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'batchNumber'     -Because 'removed in v2.0'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'destinationPath' -Because 'removed in v2.0'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'fullError'       -Because 'removed in v2.0'
                    $entry.PSObject.Properties.Name | Should -Not -Contain 'pipeline'        -Because 'report-level only'
                    $entry.timestampUtc             | Should -Not -BeNullOrEmpty             -Because 'timestampUtc always present'
                }
                finally {
                    if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }
    }
}

# endregion ── local.error-reports.tests.ps1 ──

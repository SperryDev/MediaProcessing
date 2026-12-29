. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.helpers' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\StepCountHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Invoke-OrchestratorStep logging contract' {
        It 'logs StepStart, StepSummary, and perf duration without skip/no-media wording on success' {
            $run = InModuleScope MediaProcessing {
                $script:CapturedLogs = [System.Collections.ArrayList]::new()
                Mock Advance-OrchestratorProgressBar { }
                Mock Write-ProcessingLog {
                    param($Level, $EventType, $Function, $StepIndex, $StepTotal, $Action, $Message, $Outcome)
                    [void]$script:CapturedLogs.Add([PSCustomObject]@{
                        Level     = $Level
                        EventType = $EventType
                        Function  = $Function
                        StepIndex = $StepIndex
                        StepTotal = $StepTotal
                        Action    = $Action
                        Message   = $Message
                        Outcome   = $Outcome
                    })
                }

                $stepIndex = 0
                $result = Invoke-OrchestratorStep -FunctionName 'TestOrchestrator' -StepIndex ([ref]$stepIndex) -StepTotal 5 -Action 'Test-Step' -ScriptBlock { 'ok' }

                Should -Invoke Advance-OrchestratorProgressBar -Times 1
                Should -Invoke Write-ProcessingLog -Times 1 -ParameterFilter { $EventType -eq 'StepStart' }
                Should -Invoke Write-ProcessingLog -Times 1 -ParameterFilter { $EventType -eq 'StepSummary' -and $Outcome -eq 'success' }

                return [PSCustomObject]@{
                    Result    = $result
                    StepIndex = $stepIndex
                    Messages  = @($script:CapturedLogs | ForEach-Object { $_.Message })
                }
            }

            $run.Result | Should -Be 'ok'
            $run.StepIndex | Should -Be 1
            (Get-StepMessagesZeroOrSkipMatch -Messages $run.Messages) | Should -BeNullOrEmpty -Because 'successful step logs should not imply skipped/no-media behavior'
            @($run.Messages | Where-Object { $_ -match '\([0-9]+(\.[0-9]+)? ms\)' }).Count | Should -BeGreaterThan 0 -Because 'StepSummary should include perf duration'
        }

        It 'logs StepError and StepSummary(status=error) when continue-on-error is enabled' {
            $run = InModuleScope MediaProcessing {
                $script:CapturedLogs = [System.Collections.ArrayList]::new()
                Mock Advance-OrchestratorProgressBar { }
                Mock Write-ProcessingLog {
                    param($Level, $EventType, $Function, $StepIndex, $StepTotal, $Action, $Message, $Outcome)
                    [void]$script:CapturedLogs.Add([PSCustomObject]@{
                        Level     = $Level
                        EventType = $EventType
                        Function  = $Function
                        StepIndex = $StepIndex
                        StepTotal = $StepTotal
                        Action    = $Action
                        Message   = $Message
                        Outcome   = $Outcome
                    })
                }

                $stepIndex = 0
                $result = Invoke-OrchestratorStep -FunctionName 'TestOrchestrator' -StepIndex ([ref]$stepIndex) -StepTotal 5 -Action 'Test-Step' -ContinueOnError $true -ScriptBlock { throw 'boom' }

                Should -Invoke Write-ProcessingLog -Times 1 -ParameterFilter { $EventType -eq 'StepStart' }
                Should -Invoke Write-ProcessingLog -Times 1 -ParameterFilter { $EventType -eq 'StepError' -and $Outcome -eq 'error' }
                Should -Invoke Write-ProcessingLog -Times 1 -ParameterFilter { $EventType -eq 'StepSummary' -and $Outcome -eq 'error' }

                return [PSCustomObject]@{
                    Result    = $result
                    StepIndex = $stepIndex
                    Messages  = @($script:CapturedLogs | ForEach-Object { $_.Message })
                }
            }

            $run.StepIndex | Should -Be 1
            $run.Result | Should -BeNullOrEmpty
            (Get-StepMessagesZeroOrSkipMatch -Messages $run.Messages) | Should -BeNullOrEmpty -Because 'error logs should still represent a processed step, not a skipped/no-media step'
        }

        It 'throws a clear error when no script block is provided' {
            InModuleScope MediaProcessing {
                Mock Advance-OrchestratorProgressBar { }
                Mock Write-ProcessingLog { }

                $stepIndex = 0
                { $null = Invoke-OrchestratorStep -FunctionName 'TestOrchestrator' -StepIndex ([ref]$stepIndex) -StepTotal 5 -Action 'Test-Step' 2>&1 } | Should -Throw '*requires a script block*'
            }
        }
    }

    Context 'StepCount helper skip/no-media detection' {
        It 'does not treat skipped=0 summary text as a skip event' {
            $messages = @(
                'Repair-InstagramMedia complete: processed=10 skipped=0 errors=0',
                'Step 2 of 5: Rename-Videos'
            )

            $result = Get-StepMessagesZeroOrSkipMatch -Messages $messages
            $result | Should -BeNullOrEmpty -Because 'skipped=0 in summary text should not be treated as an actual skipped step marker'
        }

        It 'detects explicit skip text when a step was actually skipped' {
            $messages = @(
                'Step 3 of 5: Convert-MovToMp4',
                'Repair-GalleryMedia: skipped due to no eligible videos'
            )

            $result = Get-StepMessagesZeroOrSkipMatch -Messages $messages
            $result.Count | Should -BeGreaterThan 0 -Because 'explicit skip/no-eligible wording must be detected'
        }
    }
}

# Step count helper for integration tests.
# Captures Advance-OrchestratorProgressBar calls and StepStart log entries.

$script:_stepCountResult = $null
$script:_skipPattern = '(?i)\b(?:0\s+(?:image|video|raw|file|files?|eligible|media|memory|chat)|no eligible|no files?)\b|Files to enrich:\s*0\s+of\s+0|disabled(?: in .*settings)?|\bskip(?:ped|ping)?\b(?![=0-9:])'

function Set-StepCountMocks {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$ModuleName = 'MediaProcessing'
    )
    if (-not $PSCmdlet.ShouldProcess($ModuleName, 'Install step count mocks')) { return }

    $script:_advanceCount = 0
    $script:_stepEntries = [System.Collections.ArrayList]::new()
    $script:_skipEntries = [System.Collections.ArrayList]::new()
    $script:_allMessages = [System.Collections.ArrayList]::new()
    $script:_stepStartActions = [System.Collections.ArrayList]::new()
    $script:_stepSummaryActions = [System.Collections.ArrayList]::new()
    $script:_functionSummaryFunctions = [System.Collections.ArrayList]::new()
    $script:_skippedFunctionSummaryFunctions = [System.Collections.ArrayList]::new()
    $script:_pipelineWarnings = [System.Collections.ArrayList]::new()

    Mock -CommandName Advance-OrchestratorProgressBar -ModuleName $ModuleName -MockWith {
        $script:_advanceCount++
    }

    Mock -CommandName Write-ProcessingLog -ModuleName $ModuleName -MockWith {
        param(
            $Level,
            $EventType,
            $Function,
            $StepIndex,
            $StepTotal,
            $Action,
            $Message,
            [Parameter(ValueFromRemainingArguments = $true)] $Remaining
        )

        $null = $Remaining

        if ($Level -eq 'Error' -and $EventType -eq 'PipelineSkipped') {
            [void]$script:_pipelineWarnings.Add([PSCustomObject]@{
                EventType = $EventType
                Function  = $Function
                Message   = $Message
            })
            [void]$script:_allMessages.Add($Message)
            return
        }

        $null = $Level

        if ($EventType -eq 'StepStart' -and $StepTotal -gt 0) {
            [void]$script:_stepEntries.Add([PSCustomObject]@{
                StepIndex = $StepIndex
                StepTotal = $StepTotal
                Action    = $Action
                Message   = $Message
            })
            if ($Action) { [void]$script:_stepStartActions.Add($Action) }
            [void]$script:_allMessages.Add($Message)
            return
        }

        if ($EventType -eq 'StepSummary') {
            if ($Action) { [void]$script:_stepSummaryActions.Add($Action) }
            [void]$script:_allMessages.Add($Message)
            return
        }

        if ($EventType -eq 'StepSkipped' -or $EventType -eq 'NoFilesFound') {
            [void]$script:_skipEntries.Add([PSCustomObject]@{
                EventType = $EventType
                Function  = $Function
                Message   = $Message
            })
            [void]$script:_allMessages.Add($Message)
            return
        }

        if ($EventType -eq 'FunctionSummary') {
            if ($Function) { [void]$script:_functionSummaryFunctions.Add($Function) }
            [void]$script:_allMessages.Add($Message)

            if ($Message -match $script:_skipPattern) {
                [void]$script:_skipEntries.Add([PSCustomObject]@{
                    EventType = $EventType
                    Function  = $Function
                    Message   = $Message
                })
                if ($Function) { [void]$script:_skippedFunctionSummaryFunctions.Add($Function) }
            }
            return
        }

        $null = $Function
        $null = $Message
    }
}

function Get-StepCountResult {
    $invalidBounds = @($script:_stepEntries | Where-Object {
            ($_.StepIndex -is [int]) -and ($_.StepTotal -is [int]) -and ($_.StepTotal -gt 0) -and ($_.StepIndex -gt $_.StepTotal)
        })

    return [PSCustomObject]@{
        AdvanceCount              = $script:_advanceCount
        Entries                   = $script:_stepEntries.ToArray()
        SkippedEntries            = $script:_skipEntries.ToArray()
        Actions                   = @($script:_stepEntries | ForEach-Object { $_.Action })
        Indices                   = @($script:_stepEntries | ForEach-Object { $_.StepIndex })
        Totals                    = @($script:_stepEntries | ForEach-Object { $_.StepTotal } | Select-Object -Unique)
        Messages                  = @($script:_allMessages.ToArray())
        SkippedMessages           = @($script:_skipEntries | ForEach-Object { $_.Message })
        StepStartActions          = @($script:_stepStartActions.ToArray())
        StepSummaryActions        = @($script:_stepSummaryActions.ToArray())
        FunctionSummaryFunctions  = @($script:_functionSummaryFunctions.ToArray())
        InvalidStepBounds         = @($invalidBounds)
        StepStartsWithoutSummary  = @($script:_stepStartActions | Where-Object {
            ($_ -notin $script:_stepSummaryActions) -and ($_ -notin $script:_functionSummaryFunctions)
        })
        StepStartsWithSkippedOutput = @($script:_stepStartActions | Where-Object {
            $_ -in $script:_skippedFunctionSummaryFunctions
        })
        PipelineWarnings            = @($script:_pipelineWarnings.ToArray())
    }
}

function Get-StepMessageMatches {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Messages,

        [Parameter(Mandatory = $true)]
        [string]$Pattern
    )

    if (-not $Messages) { return @() }
    return @($Messages | Where-Object { $_ -match $Pattern })
}

function Get-StepMessagesZeroOrSkipMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Messages
    )

    return Get-StepMessageMatches -Messages $Messages -Pattern $script:_skipPattern
}

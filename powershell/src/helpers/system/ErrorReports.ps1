<#
.SYNOPSIS
    Error report helpers for orchestrator pipelines.
.DESCRIPTION
    Creates a live-updating error report JSON file at pipeline start.
    Errors are written incrementally via a background thread (Start-ThreadJob).
    Hard (fatal) and soft (auto-corrected) errors are kept in separate sections.
    Requires PowerShell 7+ (Start-ThreadJob).
#>

function Initialize-ErrorReport {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][string]$OutputRoot,
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $false)][string]$ContextLabel = 'run',
        [Parameter(Mandatory = $false)][string]$FunctionName = ''
    )

    if (-not $PSCmdlet.ShouldProcess($OutputRoot, 'initialize error report')) {
        return $null
    }

    if (-not (Test-Path -LiteralPath $OutputRoot)) {
        New-Item -Path $OutputRoot -ItemType Directory -Force | Out-Null
    }

    $slug     = ($Pipeline.ToLowerInvariant() -replace '[^a-z0-9-]', '-')
    $ts       = (Get-Date).ToString('yyyy-MM-dd_HH-mm')
    $fileName = 'ErrorReport-{0}-{1}-{2}.json' -f $slug, $ts, $ContextLabel
    $filePath = Join-Path $OutputRoot $fileName
    $genAt    = (Get-Date).ToUniversalTime().ToString('o')

    $handle = [PSCustomObject]@{
        FilePath         = $filePath
        Pipeline         = $Pipeline
        FunctionName     = $FunctionName
        GeneratedAt      = $genAt
        Status           = 'running'
        BatchJsonPath    = ''
        BatchDescription = ''
        PipelineErrors   = 0
        HardErrors       = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        SoftErrors       = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        WriteSignal      = [System.Threading.ManualResetEventSlim]::new($false)
        ShutdownSignal   = [System.Threading.ManualResetEventSlim]::new($false)
        WriterJob        = $null
    }

    # Write the initial file immediately so it exists even before any errors are added.
    $initDoc = [ordered]@{
        schemaVersion      = '2.0'
        generatedAt        = $genAt
        updatedAt          = $genAt
        pipeline           = $Pipeline
        status             = 'running'
        pipelineErrorCount = 0
        hardErrorCount     = 0
        softErrorCount     = 0
        hardErrors         = [object[]]@()
        softErrors         = [object[]]@()
    }
    if (-not [string]::IsNullOrWhiteSpace($FunctionName)) { $initDoc['functionName'] = $FunctionName }
    $tmpInit = "$filePath.tmp"
    [System.IO.File]::WriteAllText($tmpInit, ($initDoc | ConvertTo-Json -Depth 10), [System.Text.Encoding]::UTF8)
    Move-Item -LiteralPath $tmpInit -Destination $filePath -Force

    # Background writer: drains queues and rewrites the file atomically on each flush.
    # Uses $using: to share .NET reference-type objects with the calling scope.
    $writerJob = Start-ThreadJob -ScriptBlock {
        $h = $using:handle

        $hardList = [System.Collections.Generic.List[object]]::new()
        $softList = [System.Collections.Generic.List[object]]::new()

        while ($true) {
            $null = [System.Threading.WaitHandle]::WaitAny(
                [System.Threading.WaitHandle[]]@($h.WriteSignal.WaitHandle, $h.ShutdownSignal.WaitHandle),
                5000
            )
            $h.WriteSignal.Reset()

            $newItems = $false
            $item = $null
            while ($h.HardErrors.TryDequeue([ref]$item)) { $hardList.Add($item) | Out-Null; $newItems = $true; $item = $null }
            while ($h.SoftErrors.TryDequeue([ref]$item)) { $softList.Add($item) | Out-Null; $newItems = $true; $item = $null }

            if ($newItems -or $h.ShutdownSignal.IsSet) {
                $flushDoc = [ordered]@{
                    schemaVersion      = '2.0'
                    generatedAt        = $h.GeneratedAt
                    updatedAt          = [DateTime]::UtcNow.ToString('o')
                    pipeline           = $h.Pipeline
                    status             = $h.Status
                    pipelineErrorCount = $h.PipelineErrors
                    hardErrorCount     = $hardList.Count
                    softErrorCount     = $softList.Count
                    hardErrors         = $hardList.ToArray()
                    softErrors         = $softList.ToArray()
                }
                if (-not [string]::IsNullOrWhiteSpace($h.FunctionName)) { $flushDoc['functionName'] = $h.FunctionName }
                $bp = $h.BatchJsonPath
                if (-not [string]::IsNullOrEmpty($bp)) { $flushDoc['batchJsonPath'] = $bp }
                $bd = $h.BatchDescription
                if (-not [string]::IsNullOrEmpty($bd)) { $flushDoc['batchDescription'] = $bd }

                $tmpFlush = "$($h.FilePath).tmp"
                try {
                    $json = $flushDoc | ConvertTo-Json -Depth 10
                    [System.IO.File]::WriteAllText($tmpFlush, $json, [System.Text.Encoding]::UTF8)
                    Move-Item -LiteralPath $tmpFlush -Destination $h.FilePath -Force
                }
                catch {
                    if (Test-Path -LiteralPath $tmpFlush -ErrorAction SilentlyContinue) {
                        Remove-Item -LiteralPath $tmpFlush -Force -ErrorAction SilentlyContinue
                    }
                }
            }

            if ($h.ShutdownSignal.IsSet -and $h.HardErrors.IsEmpty -and $h.SoftErrors.IsEmpty) {
                break
            }
        }
    }

    $handle.WriterJob = $writerJob
    return $handle
}

function Set-ErrorReportBatchPath {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath = ''
    )
    if ($null -eq $ErrorReportHandle) { return }
    if ([string]::IsNullOrEmpty($BatchJsonPath)) { return }
    if (-not $PSCmdlet.ShouldProcess('error report', 'set batch path')) { return }
    $ErrorReportHandle.BatchJsonPath = $BatchJsonPath
    $ErrorReportHandle.WriteSignal.Set()
}

function Set-ErrorReportBatchDescription {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle,
        [Parameter(Mandatory = $false)][string]$BatchDescription = ''
    )
    if ($null -eq $ErrorReportHandle) { return }
    if ([string]::IsNullOrEmpty($BatchDescription)) { return }
    if (-not $PSCmdlet.ShouldProcess('error report', 'set batch description')) { return }
    $ErrorReportHandle.BatchDescription = $BatchDescription
    $ErrorReportHandle.WriteSignal.Set()
}

function Set-ErrorReportPipelineErrors {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle,
        [Parameter(Mandatory = $true)][int]$PipelineErrors
    )
    if ($null -eq $ErrorReportHandle) { return }
    if (-not $PSCmdlet.ShouldProcess('error report', 'set pipeline errors')) { return }
    $ErrorReportHandle.PipelineErrors = [math]::Max($PipelineErrors, 0)
    $ErrorReportHandle.WriteSignal.Set()
}

function Add-ErrorReportEntry {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param(
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle,
        [Parameter(Mandatory = $false)][ValidateSet('Hard', 'Soft')][string]$Severity = 'Hard',
        [Parameter(Mandatory = $false)][int]$StepNumber = 0,
        [Parameter(Mandatory = $false)][string]$StepDescription = '',
        [Parameter(Mandatory = $false)][string]$SourcePath = '',
        [Parameter(Mandatory = $false)][string]$FunctionName = '',
        [Parameter(Mandatory = $false)][string]$ErrorDescription = '',
        [Parameter(Mandatory = $false)][string]$Resolution = '',
        [Parameter(Mandatory = $false)][object]$ErrorObject = $null
    )

    if ($null -eq $ErrorReportHandle) { return }
    if ([string]::IsNullOrWhiteSpace($FunctionName) -and $ErrorReportHandle.PSObject.Properties.Name -contains 'FunctionName') {
        $FunctionName = $ErrorReportHandle.FunctionName
    }

    $basicError = $ErrorDescription
    if ($ErrorObject -is [System.Management.Automation.ErrorRecord]) {
        $errRec = $ErrorObject
        if ([string]::IsNullOrWhiteSpace($basicError) -and $errRec.Exception) {
            $basicError = $errRec.Exception.Message
        }
        if ($null -ne $errRec.Exception) {
            $errorType  = $errRec.Exception.GetType().FullName
            $errorStack = $errRec.Exception.StackTrace
        }
        if (-not [string]::IsNullOrWhiteSpace($errRec.FullyQualifiedErrorId)) {
            $errorId = $errRec.FullyQualifiedErrorId
        }
        if ($null -ne $errRec.CategoryInfo -and -not [string]::IsNullOrWhiteSpace([string]$errRec.CategoryInfo.Category)) {
            $errorCategory = $errRec.CategoryInfo.Category.ToString()
        }
    }
    elseif ($ErrorObject -is [System.Exception]) {
        if ([string]::IsNullOrWhiteSpace($basicError)) { $basicError = $ErrorObject.Message }
        if (-not [string]::IsNullOrWhiteSpace($ErrorObject.GetType().FullName)) { $errorType = $ErrorObject.GetType().FullName }
        if (-not [string]::IsNullOrWhiteSpace($ErrorObject.StackTrace)) { $errorStack = $ErrorObject.StackTrace }
    }
    elseif ($null -ne $ErrorObject) {
        if ([string]::IsNullOrWhiteSpace($basicError)) { $basicError = [string]$ErrorObject }
    }
    if ([string]::IsNullOrWhiteSpace($basicError)) { $basicError = 'Unknown error' }

    # Build sparse entry — omit fields that are empty/zero so JSON has no null/default noise.
    $entry = [ordered]@{
        timestampUtc = (Get-Date).ToUniversalTime().ToString('o')
    }
    if ($StepNumber -gt 0)                                    { $entry['stepNumber']      = $StepNumber }
    if (-not [string]::IsNullOrEmpty($StepDescription))       { $entry['stepDescription'] = $StepDescription }
    if (-not [string]::IsNullOrEmpty($SourcePath)) {
        $entry['sourcePath']     = $SourcePath
        $entry['sourceFileName'] = [System.IO.Path]::GetFileName($SourcePath)
    }
    $entry['errorDescription'] = $basicError
    if (-not [string]::IsNullOrWhiteSpace($FunctionName)) { $entry['functionName'] = $FunctionName }
    if (-not [string]::IsNullOrWhiteSpace($errorType))     { $entry['errorType']     = $errorType }
    if (-not [string]::IsNullOrWhiteSpace($errorId))       { $entry['errorId']       = $errorId }
    if (-not [string]::IsNullOrWhiteSpace($errorCategory)) { $entry['errorCategory'] = $errorCategory }
    if (-not [string]::IsNullOrWhiteSpace($errorStack))    { $entry['stackTrace']   = $errorStack }
    if ($Severity -eq 'Soft' -and -not [string]::IsNullOrEmpty($Resolution)) {
        $entry['resolution'] = $Resolution
    }

    $entryObj = [PSCustomObject]$entry

    if (-not $PSCmdlet.ShouldProcess('error report', 'add entry')) { return }

    if ($Severity -eq 'Hard') {
        $ErrorReportHandle.HardErrors.Enqueue($entryObj)
    }
    else {
        $ErrorReportHandle.SoftErrors.Enqueue($entryObj)
    }
    $ErrorReportHandle.WriteSignal.Set()
}

function Add-ErrorReportEntriesFromResult {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param(
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle,
        [Parameter(Mandatory = $false)][ValidateSet('Hard', 'Soft')][string]$Severity = 'Hard',
        [Parameter(Mandatory = $true)][int]$StepNumber,
        [Parameter(Mandatory = $true)][string]$StepDescription,
        [Parameter(Mandatory = $false)][string]$SourcePath = '',
        [Parameter(Mandatory = $false)][string]$Resolution = '',
        [Parameter(Mandatory = $false)][object]$Result
    )

    if ($null -eq $ErrorReportHandle -or $null -eq $Result) { return }

    $details = [System.Collections.ArrayList]::new()
    if ($Result.PSObject.Properties.Name -contains 'Details') {
        foreach ($item in @($Result.Details)) { [void]$details.Add($item) }
    }
    if ($Result.PSObject.Properties.Name -contains 'Failures') {
        foreach ($item in @($Result.Failures)) { [void]$details.Add($item) }
    }

    if ($details.Count -gt 0) {
        foreach ($item in $details) {
            if ($item -and $item.PSObject.Properties.Name -contains 'Action') {
                if ($item.Action -ne 'Error') { continue }
            }
            # Skip non-failure outcomes: only 'failed-*' and 'error' entries belong in the error report.
            if ($item -and $item.PSObject.Properties.Name -contains 'Outcome') {
                $oc = [string]$item.Outcome
                if (-not ($oc -like 'failed*' -or $oc -eq 'error')) { continue }
            }

            $itemSource = ''
            if ($item -and $item.PSObject.Properties.Name -contains 'SourcePath')      { $itemSource = $item.SourcePath }
            elseif ($item -and $item.PSObject.Properties.Name -contains 'Source')      { $itemSource = $item.Source }
            elseif ($item -and $item.PSObject.Properties.Name -contains 'File')        { $itemSource = $item.File }
            elseif ($item -and $item.PSObject.Properties.Name -contains 'Old')         { $itemSource = $item.Old }

            $itemDesc = if ($item -and $item.PSObject.Properties.Name -contains 'Reason') {
                [string]$item.Reason
            }
            elseif ($item -and $item.PSObject.Properties.Name -contains 'Message') {
                [string]$item.Message
            }
            elseif ($item -and $item.PSObject.Properties.Name -contains 'ErrorDescription') {
                [string]$item.ErrorDescription
            }
            else {
                if (-not ($item -and $item.PSObject.Properties.Name -contains 'Action') -and
                    -not ($item -and $item.PSObject.Properties.Name -contains 'Outcome') -and
                    -not ($item -and $item.PSObject.Properties.Name -contains 'Reason') -and
                    -not ($item -and $item.PSObject.Properties.Name -contains 'Message') -and
                    -not ($item -and $item.PSObject.Properties.Name -contains 'ErrorDescription')) {
                    continue
                }
                $itemDesc = [string]$item
            }

            $reportSource = if ($itemSource) { $itemSource } else { $SourcePath }

            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity $Severity `
                -StepNumber $StepNumber -StepDescription $StepDescription `
                -SourcePath $reportSource -ErrorDescription $itemDesc `
                -Resolution $Resolution -ErrorObject $item
        }
        return
    }

    if ($Result.PSObject.Properties.Name -contains 'ErrorDetails' -and $Result.ErrorDetails) {
        foreach ($detail in @($Result.ErrorDetails)) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity $Severity `
                -StepNumber $StepNumber -StepDescription $StepDescription `
                -SourcePath $SourcePath -ErrorDescription ([string]$detail) `
                -Resolution $Resolution -ErrorObject $detail
        }
        return
    }

    if ($Result.PSObject.Properties.Name -contains 'Errors' -and $Result.Errors -and
        ($Result.Errors -is [System.Collections.IEnumerable]) -and -not ($Result.Errors -is [string])) {
        foreach ($detail in @($Result.Errors)) {
            Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity $Severity `
                -StepNumber $StepNumber -StepDescription $StepDescription `
                -SourcePath $SourcePath -ErrorDescription ([string]$detail) `
                -Resolution $Resolution -ErrorObject $detail
        }
        return
    }

    $errors = 0
    if ($Result.PSObject.Properties.Name -contains 'Errors') {
        if ($Result.Errors -is [int]) { $errors = $Result.Errors }
        elseif ($Result.Errors -is [System.Collections.IEnumerable] -and -not ($Result.Errors -is [string])) {
            $errors = @($Result.Errors).Count
        }
        elseif ($Result.Errors) { $errors = 1 }
    }

    if ($errors -gt 0) {
        Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity $Severity `
            -StepNumber $StepNumber -StepDescription $StepDescription `
            -SourcePath $SourcePath -Resolution $Resolution `
            -ErrorDescription ('{0} reported {1} error(s).' -f $StepDescription, $errors)
    }
}

function Complete-ErrorReport {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle
    )

    if ($null -eq $ErrorReportHandle) { return $null }

    if (-not $PSCmdlet.ShouldProcess($ErrorReportHandle.FilePath, 'complete error report')) {
        return $ErrorReportHandle.FilePath
    }

    $ErrorReportHandle.Status = 'complete'
    $ErrorReportHandle.ShutdownSignal.Set()

    # Wait for background writer to do its final flush (30 second timeout).
    if ($null -ne $ErrorReportHandle.WriterJob) {
        $null = Wait-Job -Job $ErrorReportHandle.WriterJob -Timeout 30
        Remove-Job -Job $ErrorReportHandle.WriterJob -Force -ErrorAction SilentlyContinue
        $ErrorReportHandle.WriterJob = $null
    }

    if ($ErrorReportHandle.PSObject.Properties.Name -contains 'PipelineErrors' -and
        $null -ne $ErrorReportHandle.PipelineErrors -and
        (Test-Path -LiteralPath $ErrorReportHandle.FilePath)) {
        try {
            $doc = Get-Content -LiteralPath $ErrorReportHandle.FilePath -Raw | ConvertFrom-Json
            $doc.pipelineErrorCount = $ErrorReportHandle.PipelineErrors
            $tmpPipe = "$($ErrorReportHandle.FilePath).tmp2"
            [System.IO.File]::WriteAllText($tmpPipe, ($doc | ConvertTo-Json -Depth 10), [System.Text.Encoding]::UTF8)
            Move-Item -LiteralPath $tmpPipe -Destination $ErrorReportHandle.FilePath -Force
        }
        catch {
            Write-Verbose "Complete-ErrorReport: failed to persist pipelineErrorCount — $($_.Exception.Message)"
        }
    }

    # Stamp the error JSON path into batch.logs.errorJsonFile and preserve
    # the legacy errorReports array for back-compat with any tooling that reads it.
    $batchPath = $ErrorReportHandle.BatchJsonPath
    if (-not [string]::IsNullOrEmpty($batchPath) -and (Test-Path -LiteralPath $batchPath)) {
        try {
            $batch = Read-BatchJson -Path $batchPath -IncludeCorrupt -IncludeDuplicates
            $newRef = $ErrorReportHandle.FilePath -replace '\\', '/'
            if ($batch.PSObject.Properties.Name -contains 'errorReports') {
                $batch.PSObject.Properties.Remove('errorReports') | Out-Null
            }
            # Stamp into batch.logs.errorJsonFile (canonical location per schema).
            if (-not ($batch.PSObject.Properties.Name -contains 'logs') -or $null -eq $batch.logs) {
                $batch | Add-Member -NotePropertyName 'logs' -NotePropertyValue ([PSCustomObject]@{ logFile = ''; errorJsonFile = '' }) -Force
            }
            $batch.logs | Add-Member -NotePropertyName 'errorJsonFile' -NotePropertyValue $newRef -Force
            [void](Write-BatchJson -BatchObject $batch -Path $batchPath)
        }
        catch {
            Write-Verbose "Complete-ErrorReport: could not link report to batch JSON — $($_.Exception.Message)"
        }
    }

    return $ErrorReportHandle.FilePath
}

function Add-LogErrorsToCollector {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [Parameter(Mandatory = $true)][AllowNull()][PSCustomObject]$ErrorReportHandle,
        [Parameter(Mandatory = $false)][string]$Pipeline = ''
    )
    [void]$Pipeline

    if ($null -eq $ErrorReportHandle) { return }
    if (-not (Test-Path -LiteralPath $LogPath)) { return }

    $logContent = Get-Content -LiteralPath $LogPath -Raw -ErrorAction SilentlyContinue
    if ([string]::IsNullOrWhiteSpace($logContent)) { return }

    $lines = $logContent -split "`n"

    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        # Parse pipe-delimited log format: ts=... | level=... | event=... | function=... | file=... | message=...
        $fields = @{}
        $parts  = $line -split '\s*\|\s*'
        foreach ($part in $parts) {
            if ($part -match '^(\w+)=(.*)$') { $fields[$matches[1]] = $matches[2] }
        }

        if ($fields['level'] -notmatch '^(Warning|Error)$') { continue }

        $timestamp = if ($fields['ts']) {
            try { [DateTime]::Parse($fields['ts']).ToUniversalTime().ToString('o') }
            catch { (Get-Date).ToUniversalTime().ToString('o') }
        }
        else { (Get-Date).ToUniversalTime().ToString('o') }

        $sourcePath = if ($fields['file']) { $fields['file'] } else { '' }
        $errorDesc  = if ($fields['message']) { $fields['message'] } else { $fields['event'] }
        $severity   = if ($fields['level'] -eq 'Error') { 'Hard' } else { 'Soft' }
        $stepDesc   = if ($fields['function']) { $fields['function'] } else { 'Pipeline' }

        Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity $severity `
            -StepDescription $stepDesc `
            -SourcePath $sourcePath `
            -FunctionName $fields['function'] `
            -ErrorDescription $errorDesc
    }
}

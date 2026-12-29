# tests/helpers/ErrorReportTestHelpers.ps1

<#
.SYNOPSIS
    Helper functions for error reporting integration tests (schema v2.0).
#>

function Initialize-ErrorReportTestData {
    [CmdletBinding()]
    param()

    $workingDir = $null
    if (Get-Command -Name New-TestTempPath -ErrorAction SilentlyContinue) {
        $workingDir = New-TestTempPath -Prefix 'ErrorReportTest'
    }
    else {
        $tempRoot = Join-Path $PSScriptRoot '..\temp'
        if (-not (Test-Path -LiteralPath $tempRoot)) {
            New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null
        }
        $workingDir = Join-Path $tempRoot ("ErrorReportTest_{0}" -f [guid]::NewGuid().ToString('N'))
    }
    $sourcePath = Join-Path $workingDir 'source'
    $destPath   = Join-Path $workingDir 'dest'

    New-Item -Path $sourcePath -ItemType Directory -Force | Out-Null
    New-Item -Path $destPath   -ItemType Directory -Force | Out-Null

    return [PSCustomObject]@{
        WorkingDir    = $workingDir
        SourcePath    = $sourcePath
        DestPath      = $destPath
        BatchJsonPath = $null
        TestFileMap   = @{}
    }
}

function Remove-ErrorReportTestData {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$WorkingDir
    )

    if (-not $PSCmdlet.ShouldProcess($WorkingDir, 'Remove error report test data')) { return }
    if (Test-Path -LiteralPath $WorkingDir) {
        Remove-Item -LiteralPath $WorkingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function New-TestOrchestrationPipeline {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestPath,
        [Parameter(Mandatory = $false)][hashtable]$ErrorInjectionPoints = @{},
        [Parameter(Mandatory = $false)][string]$Pipeline = 'TestPipeline'
    )

    $modulePath = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')
    if (-not (Get-Module -Name MediaProcessing -ErrorAction SilentlyContinue)) {
        Import-Module $modulePath.Path -Force
    }

    if (-not $PSCmdlet.ShouldProcess($DestPath, 'Initialize test orchestration pipeline')) { return $null }
    $errorReportDir = Join-Path $DestPath 'error_reports'
    New-Item -Path $errorReportDir -ItemType Directory -Force | Out-Null

    $batchPath = Join-Path $DestPath 'test-batch.json'
    $batch = [PSCustomObject]@{
        schemaVersion = '2.0'
        generatedAt   = (Get-Date).ToString('o')
        sourcePath    = $SourcePath
        description   = $null
        settings      = [PSCustomObject]@{}
        logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
        folders       = @([PSCustomObject]@{
            relativePath   = '.'
            mediaFileCount = 1
            files          = @([PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                folder           = '.'
                fileType         = 'image'
                originalFileName = 'test.jpg'
                resolvedPath     = (Join-Path $SourcePath 'test.jpg')
                originalMeta     = $null
                updatedMeta      = $null
                status           = 'pending'
            })
        })
    }
    $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding UTF8

    # Run all private error-report API calls inside module scope so private functions are accessible.
    $mod = Get-Module MediaProcessing
    $reportPath = & $mod {
        param($errorReportDir, $Pipeline, $batchPath, $ErrorInjectionPoints, $SourcePath)

        $errorHandle = Initialize-ErrorReport -OutputRoot $errorReportDir -Pipeline $Pipeline -ContextLabel 'test'
        try {
            Set-ErrorReportBatchPath -ErrorReportHandle $errorHandle -BatchJsonPath $batchPath

            # Use ($stepNum++) with parentheses to force expression-mode evaluation in argument position.
            $stepNum = 1
            if ($ErrorInjectionPoints['FileOperations']) {
                Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                    -StepNumber ($stepNum++) -StepDescription 'FileOperation' `
                    -SourcePath 'C:\missing\file.jpg' `
                    -ErrorDescription 'Source file not found: C:\missing\file.jpg'
            }
            if ($ErrorInjectionPoints['Metadata']) {
                Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                    -StepNumber ($stepNum++) -StepDescription 'MetadataValidation' `
                    -SourcePath (Join-Path $SourcePath 'bad-meta.jpg') `
                    -ErrorDescription 'Invalid date format in metadata: 9999:99:99 99:99:99'
            }
            if ($ErrorInjectionPoints['Conversion']) {
                Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                    -StepNumber ($stepNum++) -StepDescription 'VideoConversion' `
                    -SourcePath (Join-Path $SourcePath 'corrupt.mp4') `
                    -ErrorDescription 'ffmpeg failed: Invalid data found when processing input'
            }
            if ($ErrorInjectionPoints['BatchProcessing']) {
                Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Soft' `
                    -StepNumber ($stepNum++) -StepDescription 'BatchValidation' `
                    -ErrorDescription 'Batch JSON missing required field: sourcePath' `
                    -Resolution 'Field defaulted to empty string'
            }
            if ($ErrorInjectionPoints['PipelineLogic']) {
                Add-ErrorReportEntry -ErrorReportHandle $errorHandle -Severity 'Hard' `
                    -StepNumber ($stepNum++) -StepDescription 'DuplicateDetection' `
                    -SourcePath (Join-Path $SourcePath 'dup1.jpg') `
                    -ErrorDescription 'Duplicate detected: identical content hash'
            }

            return Complete-ErrorReport -ErrorReportHandle $errorHandle
        }
        catch {
            # Ensure the background writer thread is always shut down to avoid throttle-limit exhaustion.
            Complete-ErrorReport -ErrorReportHandle $errorHandle -ErrorAction SilentlyContinue | Out-Null
            throw
        }
    } $errorReportDir $Pipeline $batchPath $ErrorInjectionPoints $SourcePath

    $hardCount = 0; $softCount = 0
    if ($ErrorInjectionPoints['FileOperations']) { $hardCount++ }
    if ($ErrorInjectionPoints['Metadata'])       { $hardCount++ }
    if ($ErrorInjectionPoints['Conversion'])     { $hardCount++ }
    if ($ErrorInjectionPoints['BatchProcessing']) { $softCount++ }
    if ($ErrorInjectionPoints['PipelineLogic'])  { $hardCount++ }

    return [PSCustomObject]@{
        ReportPath    = $reportPath
        HardCount     = $hardCount
        SoftCount     = $softCount
        ErrorCount    = $hardCount + $softCount
        BatchJsonPath = $batchPath
    }
}

function Assert-ErrorReportValid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ReportPath,
        [Parameter(Mandatory = $false)][int]$ExpectedHardCount = -1,
        [Parameter(Mandatory = $false)][int]$ExpectedSoftCount = -1,
        [Parameter(Mandatory = $false)][int]$ExpectedErrorCount = -1
    )

    Test-Path -LiteralPath $ReportPath | Should -Be $true -Because 'Error report file must exist'

    $json = Get-Content -LiteralPath $ReportPath -Raw -ErrorAction Stop
    $doc  = $json | ConvertFrom-Json -ErrorAction Stop

    $doc.schemaVersion  | Should -Be '2.0'         -Because 'Schema version must be 2.0'
    $doc.generatedAt    | Should -Not -BeNullOrEmpty -Because 'Report must have generatedAt'
    $doc.updatedAt      | Should -Not -BeNullOrEmpty -Because 'Report must have updatedAt'
    $doc.pipeline       | Should -Not -BeNullOrEmpty -Because 'Report must have pipeline'
    $doc.status         | Should -BeIn @('running', 'complete') -Because 'Status must be running or complete'
    $doc.hardErrorCount | Should -Not -BeNullOrEmpty -Because 'Report must have hardErrorCount'
    $doc.softErrorCount | Should -Not -BeNullOrEmpty -Because 'Report must have softErrorCount'
    $doc.PSObject.Properties.Name | Should -Contain 'hardErrors' -Because 'Report must have hardErrors field'
    $doc.PSObject.Properties.Name | Should -Contain 'softErrors' -Because 'Report must have softErrors field'

    $timestamp = [DateTime]::Parse($doc.generatedAt)
    ((Get-Date) - $timestamp).TotalSeconds | Should -BeLessThan 120 -Because 'Generated timestamp must be recent'

    $doc.hardErrorCount | Should -Be $doc.hardErrors.Count -Because 'hardErrorCount must match array length'
    $doc.softErrorCount | Should -Be $doc.softErrors.Count -Because 'softErrorCount must match array length'

    if ($ExpectedHardCount -ge 0) {
        $doc.hardErrors.Count | Should -Be $ExpectedHardCount -Because "Expected $ExpectedHardCount hard errors"
    }
    if ($ExpectedSoftCount -ge 0) {
        $doc.softErrors.Count | Should -Be $ExpectedSoftCount -Because "Expected $ExpectedSoftCount soft errors"
    }
    if ($ExpectedErrorCount -ge 0) {
        ($doc.hardErrors.Count + $doc.softErrors.Count) | Should -Be $ExpectedErrorCount -Because "Expected $ExpectedErrorCount total errors"
    }

    foreach ($entry in @($doc.hardErrors) + @($doc.softErrors)) {
        $entry.timestampUtc    | Should -Not -BeNullOrEmpty -Because 'Each entry must have timestampUtc'
        $entry.errorDescription | Should -Not -BeNullOrEmpty -Because 'Each entry must have errorDescription'
        [string]::IsNullOrWhiteSpace($entry.errorDescription) | Should -BeFalse -Because 'Error description must not be empty'

        $entry.PSObject.Properties.Name | Should -Not -Contain 'pipeline'      -Because 'pipeline is a report-level field only'
        $entry.PSObject.Properties.Name | Should -Not -Contain 'batchNumber'   -Because 'batchNumber removed from v2.0 schema'
        $entry.PSObject.Properties.Name | Should -Not -Contain 'destinationPath'   -Because 'destinationPath removed from v2.0 schema'
        $entry.PSObject.Properties.Name | Should -Not -Contain 'fullError'     -Because 'fullError removed from v2.0 schema'

        if ($entry.PSObject.Properties.Name -contains 'stepNumber') {
            $entry.stepNumber | Should -BeGreaterThan 0 -Because 'stepNumber must be > 0 if present'
        }
        if ($entry.PSObject.Properties.Name -contains 'sourcePath') {
            [string]::IsNullOrEmpty($entry.sourcePath) | Should -BeFalse -Because 'sourcePath must not be empty if present'
        }
        if ($entry.PSObject.Properties.Name -contains 'sourceFileName') {
            [string]::IsNullOrEmpty($entry.sourceFileName) | Should -BeFalse -Because 'sourceFileName must not be empty if present'
        }
    }
}

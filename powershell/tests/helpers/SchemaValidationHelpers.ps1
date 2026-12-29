function Find-BatchRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Batch,
        [Parameter(Mandatory = $true)][string]$FileName
    )

    if (-not $Batch -or -not $Batch.folders) { return $null }

    foreach ($folder in $Batch.folders) {
        if (-not $folder -or -not $folder.files) { continue }
        foreach ($file in $folder.files) {
            if (-not $file) { continue }
            if ($file.originalFileName -eq $FileName) { return $file }
            if ($file.fileName -eq $FileName) { return $file }
            if ($file.resolvedPath) {
                try {
                    $leaf = [System.IO.Path]::GetFileName([string]$file.resolvedPath)
                    if ($leaf -eq $FileName) { return $file }
                }
                catch {
                    continue
                }
            }
        }
    }

    return $null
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

    $doc.schemaVersion | Should -Be '2.0' -Because 'Schema version must be 2.0'
    $doc.generatedAt | Should -Not -BeNullOrEmpty -Because 'Report must have generatedAt'
    $doc.updatedAt | Should -Not -BeNullOrEmpty -Because 'Report must have updatedAt'
    $doc.pipeline | Should -Not -BeNullOrEmpty -Because 'Report must have pipeline'
    $doc.status | Should -BeIn @('running', 'complete', 'cancelled') -Because 'Status must be a valid report state'
    $doc.hardErrorCount | Should -Not -BeNullOrEmpty -Because 'Report must have hardErrorCount'
    $doc.softErrorCount | Should -Not -BeNullOrEmpty -Because 'Report must have softErrorCount'
    $doc.PSObject.Properties.Name | Should -Contain 'hardErrors' -Because 'Report must have hardErrors field'
    $doc.PSObject.Properties.Name | Should -Contain 'softErrors' -Because 'Report must have softErrors field'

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
        $entry.timestampUtc | Should -Not -BeNullOrEmpty -Because 'Each entry must have timestampUtc'
        $entry.errorDescription | Should -Not -BeNullOrEmpty -Because 'Each entry must have errorDescription'
        [string]::IsNullOrWhiteSpace($entry.errorDescription) | Should -BeFalse -Because 'Error description must not be empty'

        $entry.PSObject.Properties.Name | Should -Not -Contain 'pipeline' -Because 'pipeline is a report-level field only'
        $entry.PSObject.Properties.Name | Should -Not -Contain 'batchNumber' -Because 'batchNumber removed from v2.0 schema'
        $entry.PSObject.Properties.Name | Should -Not -Contain 'destinationPath' -Because 'destinationPath removed from v2.0 schema'
        $entry.PSObject.Properties.Name | Should -Not -Contain 'fullError' -Because 'fullError removed from v2.0 schema'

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

function Assert-BatchValid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    Test-Path -LiteralPath $Path | Should -Be $true -Because 'Batch file must exist'

    $json = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    $batch = $json | ConvertFrom-Json -ErrorAction Stop

    $batch.schemaVersion | Should -Not -BeNullOrEmpty -Because 'Batch must have schemaVersion'
    $batch.sourcePath | Should -Not -BeNullOrEmpty -Because 'Batch must have sourcePath'
    $batch.folders | Should -Not -Be $null -Because 'Batch must have folders'
}

function Assert-PipelineBatchValid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    Test-Path -LiteralPath $Path | Should -Be $true -Because 'Pipeline batch file must exist'

    $json = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    $batch = $json | ConvertFrom-Json -ErrorAction Stop

    $batch.schemaVersion | Should -Not -BeNullOrEmpty -Because 'Pipeline batch must have schemaVersion'
    $batch.pipelineType | Should -Not -BeNullOrEmpty -Because 'Pipeline batch must have pipelineType'
    $batch.subBatches | Should -Not -Be $null -Because 'Pipeline batch must have subBatches'
}

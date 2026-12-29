<#
.SYNOPSIS
    Pipeline step functions for Defender scan execution and batch recording.
#>

function Get-ScanThreatRecordsForBatch {
    [CmdletBinding()]
    [OutputType([array])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][array]$Threats,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][array]$ChunkFiles
    )

    # Build a lowercased temp path → file record index.
    $pathIndex = [ordered]@{}
    foreach ($rec in $ChunkFiles) {
        if ($null -eq $rec -or [string]::IsNullOrWhiteSpace($rec.resolvedPath)) { continue }
        $key = $rec.resolvedPath.ToLowerInvariant()
        if (-not $pathIndex.Contains($key)) { $pathIndex[$key] = $rec }
    }

    $results = [System.Collections.ArrayList]::new()
    foreach ($threat in $Threats) {
        if ($null -eq $threat) { continue }
        $tempPath = $threat.TempFilePath
        $matchedRec = $null

        # Try exact path match first (lowercased).
        if ($tempPath) {
            $lowKey = $tempPath.ToLowerInvariant()
            if ($pathIndex.Contains($lowKey)) { $matchedRec = $pathIndex[$lowKey] }
        }

        # Stamp scanThreat on the matched record.
        if ($null -ne $matchedRec) {
            $matchedRec | Add-Member -NotePropertyName 'scanThreat' -NotePropertyValue ([PSCustomObject]@{
                threatName  = $threat.ThreatName
                detectedAt  = $threat.Action
                action      = $threat.Action
            }) -Force
        }

        [void]$results.Add([PSCustomObject]@{
            tempFilePath   = $tempPath
            sourceFileId   = if ($null -ne $matchedRec) { $matchedRec.id } else { $null }
            sourceFileName = if ($null -ne $matchedRec) { $matchedRec.originalFileName } else { [System.IO.Path]::GetFileName($tempPath) }
            sourcePath     = if ($null -ne $matchedRec) { $matchedRec.resolvedPath } else { $null }
            threatName     = $threat.ThreatName
            action         = $threat.Action
        })
    }

    return $results.ToArray()
}

function Invoke-DefenderScanForBatch {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $false)][object]$Batch,
        [Parameter(Mandatory = $true)][int]$ChunkIndex,
        [Parameter(Mandatory = $true)][int]$Files,
        [Parameter(Mandatory = $true)][string]$ScanPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][array]$ChunkFiles
    )

    if ($Files -ne $ChunkFiles.Count) {
        throw ("Invoke-DefenderScanForBatch: file count mismatch — pipeline expected {0} file(s) but scan was passed {1}. Aborting to prevent unscanned files entering the pipeline." -f $ChunkFiles.Count, $Files)
    }

    $scanResult = Invoke-DefenderScan -ScanPath $ScanPath -Files $Files
    $threatDetails = Get-ScanThreatRecordsForBatch -Threats $scanResult.Threats -ChunkFiles $ChunkFiles

    if ($null -ne $Batch) {
        Add-VirusScanResultToBatch -Batch $Batch -ChunkIndex $ChunkIndex -Files $Files -ScanResult $scanResult -ThreatDetails $threatDetails
    }

    return [PSCustomObject]@{
        ScanResult    = $scanResult
        ThreatDetails = $threatDetails
    }
}

function Add-VirusScanResultToBatch {
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory = $true)][object]$Batch,
        [Parameter(Mandatory = $true)][int]$ChunkIndex,
        [Parameter(Mandatory = $true)][int]$Files,
        [Parameter(Mandatory = $true)][PSCustomObject]$ScanResult,
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][array]$ThreatDetails = @()
    )

    if (-not ($Batch.PSObject.Properties.Name -contains 'virusScanResults') -or $null -eq $Batch.virusScanResults) {
        $Batch | Add-Member -NotePropertyName 'virusScanResults' -NotePropertyValue ([System.Collections.ArrayList]::new()) -Force
    }

    $threatCount = if ($null -ne $ScanResult.Threats) { $ScanResult.Threats.Count } else { 0 }
    [void]$Batch.virusScanResults.Add([PSCustomObject]@{
        chunkIndex  = $ChunkIndex
        files       = $Files
        scannedAt   = $ScanResult.ScannedAt
        scannedPath = $ScanResult.ScannedPath
        clean       = $ScanResult.Clean
        threatCount = $threatCount
        threats     = $ThreatDetails
    })
}

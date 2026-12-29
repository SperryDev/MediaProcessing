<#
.SYNOPSIS
    Verifies processed files reached dest, rescues any missing files from temp,
    then conditionally tears down the chunk working directory.
#>

function Invoke-PipelineCleanup {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][string]$ChunkWorkDir,
        [Parameter(Mandatory = $false)][string]$ChunkBatchPath,
        [Parameter(Mandatory = $false)][ref]$Batch,
        [Parameter(Mandatory = $true)][string]$EffectiveWriteBackRoot,
        [Parameter(Mandatory = $true)][pscustomobject]$TempAlloc,
        [Parameter(Mandatory = $false)][switch]$ForceTeardown,
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle
    )

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Invoke-PipelineCleanup' `
        -Message "Starting pipeline cleanup. ChunkWorkDir='$ChunkWorkDir' IsShared=$($TempAlloc.IsShared) ForceTeardown=$ForceTeardown"

    $verified      = 0
    $rescued       = 0
    $unrecoverable = 0
    $tornDown      = $false

    # ── 1. Build file list from batch ──────────────────────────────────────────
    $allFiles = [System.Collections.ArrayList]::new()
    if ($ChunkBatchPath -or ($Batch -is [ref] -and $null -ne $Batch.Value)) {
        try {
            $batchObj = if ($Batch -is [ref] -and $null -ne $Batch.Value) {
                $Batch.Value
            } else {
                Read-BatchJson -Path $ChunkBatchPath
            }
            foreach ($folder in $batchObj.folders) {
                if (-not $folder) { continue }
                foreach ($f in $folder.files) {
                    if ($null -eq $f -or $f.corrupt -eq $true) { continue }
                    [void]$allFiles.Add($f)
                }
            }
        } catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'CleanupBatchReadFailed' -Function 'Invoke-PipelineCleanup' `
                -Message "Could not read chunk batch for verify pass — skipping verify. Error: $($_.Exception.Message)"
        }
    }

    # ── 2. Verify pass + rescue pass ───────────────────────────────────────────
    foreach ($rec in $allFiles) {
        $effectiveName = if ($rec.PSObject.Properties.Name -contains 'updatedFileName' -and $rec.updatedFileName) {
            $rec.updatedFileName
        } else { $rec.originalFileName }
        $destPath = Join-Path $EffectiveWriteBackRoot $effectiveName

        if (Test-Path -LiteralPath $destPath) {
            $verified++
        } else {
            # File missing from dest — attempt rescue from temp.
            $tempPath = Join-Path $ChunkWorkDir $effectiveName
            if (-not (Test-Path -LiteralPath $tempPath)) {
                $tempPath = Join-Path $ChunkWorkDir $rec.originalFileName
            }

            if (Test-Path -LiteralPath $tempPath) {
                try {
                    $destParent = Split-Path -Parent $destPath
                    if (-not (Test-Path -LiteralPath $destParent)) {
                        New-Item -Path $destParent -ItemType Directory -Force | Out-Null
                    }
                    Copy-Item -LiteralPath $tempPath -Destination $destPath -Force -ErrorAction Stop
                    $rescued++
                    Write-ProcessingLog -Level 'Warning' -EventType 'RescueCopy' -Function 'Invoke-PipelineCleanup' `
                        -Message "Rescued missing file '$effectiveName' from temp to dest."
                    if ($null -ne $ErrorReportHandle -and (Get-Command Add-ErrorReportEntry -ErrorAction SilentlyContinue)) {
                        Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Soft' `
                            -StepNumber 0 -StepDescription 'Invoke-PipelineCleanup' `
                            -SourcePath $tempPath -ErrorDescription "File rescued from temp: '$effectiveName'"
                    }
                } catch {
                    $unrecoverable++
                    Write-ProcessingLog -Level 'Error' -EventType 'UnrecoverableFile' -Function 'Invoke-PipelineCleanup' `
                        -Message "Failed to rescue '$effectiveName': $($_.Exception.Message)"
                    if ($null -ne $ErrorReportHandle -and (Get-Command Add-ErrorReportEntry -ErrorAction SilentlyContinue)) {
                        Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                            -StepNumber 0 -StepDescription 'Invoke-PipelineCleanup' `
                            -SourcePath $tempPath -ErrorDescription "Rescue copy failed: $($_.Exception.Message)" -ErrorObject $_
                    }
                }
            } else {
                $unrecoverable++
                Write-ProcessingLog -Level 'Error' -EventType 'UnrecoverableFile' -Function 'Invoke-PipelineCleanup' `
                    -Message "File '$effectiveName' missing from both dest and temp — unrecoverable."
                if ($null -ne $ErrorReportHandle -and (Get-Command Add-ErrorReportEntry -ErrorAction SilentlyContinue)) {
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                        -StepNumber 0 -StepDescription 'Invoke-PipelineCleanup' `
                        -SourcePath $destPath -ErrorDescription "File unrecoverable: '$effectiveName' not in dest or temp"
                }
            }
        }
    }

    # ── 3. Conditional teardown ────────────────────────────────────────────────
    $isShared = $TempAlloc.PSObject.Properties.Name -contains 'IsShared' -and $TempAlloc.IsShared
    $shouldTeardown = (-not $isShared) -or $ForceTeardown
    if ($shouldTeardown -and $ChunkWorkDir -and ($ChunkWorkDir -ne $EffectiveWriteBackRoot) -and (Test-Path -LiteralPath $ChunkWorkDir)) {
        $oldPref = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try {
            Remove-Item -LiteralPath $ChunkWorkDir -Recurse -Force -ErrorAction SilentlyContinue
            $tornDown = $true
            Write-Verbose "Invoke-PipelineCleanup: torn down '$ChunkWorkDir'"
        } finally {
            $ProgressPreference = $oldPref
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-PipelineCleanup' `
        -Outcome 'success' `
        -Message ("Pipeline cleanup complete. verified={0} rescued={1} unrecoverable={2} torn_down={3}" -f $verified, $rescued, $unrecoverable, $tornDown)

    return [PSCustomObject]@{
        Verified      = $verified
        Rescued       = $rescued
        Unrecoverable = $unrecoverable
        TornDown      = $tornDown
    }
}

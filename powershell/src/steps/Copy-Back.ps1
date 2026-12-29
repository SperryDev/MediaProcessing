<#
.SYNOPSIS
    Shared gallery copy-back step.
#>

function Invoke-CopyBackStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][bool]$UseTemp,
        [Parameter(Mandatory = $false)][string]$ChunkBatchPath,
        [Parameter(Mandatory = $true)][string]$ChunkWorkDir,
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string]$EffectiveSourceRoot,
        [Parameter(Mandatory = $false)][string]$EffectiveWriteBackRoot,
        [Parameter(Mandatory = $true)][string]$CorruptFolder,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $true)][int]$ChunkFileCount,
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle,
        [Parameter(Mandatory = $false)][int]$StepNumber = 0
    )

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Copy-Back' -Message "Moving $ChunkFileCount file(s) back to source."

    if ($UseTemp -and $ChunkBatchPath -and ($ChunkWorkDir -ne $SourcePath)) {
        Write-Verbose "Moving processed files back to source..."
        $corruptRoot = if ($EffectiveSourceRoot) { Join-Path $EffectiveSourceRoot $CorruptFolder } else { '' }
        $duplicateRoot = if ($EffectiveSourceRoot) { Join-Path $EffectiveSourceRoot $DuplicatesFolder } else { '' }
        Move-ChunkFilesToSource -MiniBatchPath $ChunkBatchPath -SourcePath $SourcePath -CorruptFolder $CorruptFolder `
            -DuplicateRoot $duplicateRoot -CorruptRoot $corruptRoot -DestPath $EffectiveWriteBackRoot `
            -ErrorReportHandle $ErrorReportHandle `
            -StepNumber $StepNumber -StepDescription 'Copy-Back'
        # Note: remaining non-media files are moved in the subsequent Invoke-BatchCleanup step.
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Copy-Back' -Outcome 'success' -Message 'Processed files returned to source.'
}

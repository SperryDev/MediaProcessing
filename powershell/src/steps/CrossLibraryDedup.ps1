<#
.SYNOPSIS
    Cross-library dedup step for gallery pipeline.
#>

function Invoke-CrossLibraryDedup {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][string]$PrevLibBatchPath,
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $true)][bool]$IsSubGallery,
        [Parameter(Mandatory = $true)][ref]$PipelineStats,
        [Parameter(Mandatory = $true)][pscustomobject]$ErrorHandle,
        [Parameter(Mandatory = $false)][string]$FunctionName = 'Repair-GalleryMedia'
    )

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'CrossLibraryDedup' -Message 'Starting cross-library deduplication.'

    try {
        $dupMatches = Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $BatchJsonPath -LibraryBatchJsonPath $PrevLibBatchPath
        if ($dupMatches -and $dupMatches.Count -gt 0) {
            $moveResult = Move-GalleryDuplicatesFromLibrary `
                -LibraryBatchJsonPath $PrevLibBatchPath `
                -GalleryBatchJsonPath $BatchJsonPath `
                -DuplicateMatches $dupMatches `
                -DuplicatesFolder $DuplicatesFolder `
                -SubGalleryWins:$IsSubGallery

            $PipelineStats.Value.LibraryDuplicatesMoved += $moveResult.DuplicatesMoved
            $PipelineStats.Value.LibraryMetadataTransferred += $moveResult.MetadataTransferred
            $PipelineStats.Value.Errors += $moveResult.Errors
            [void]$PipelineStats.Value.Details.Add([PSCustomObject]@{
                Step                = 'CrossLibraryDedup'
                DuplicatesMoved     = $moveResult.DuplicatesMoved
                MetadataTransferred = $moveResult.MetadataTransferred
                Errors              = $moveResult.Errors
            })

            Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function $FunctionName `
                -Action 'CrossLibraryDedup' `
                -Message ('Cross-library dedup: {0} library duplicate(s) moved to "{1}"; {2} metadata transfer(s).' -f $moveResult.DuplicatesMoved, $DuplicatesFolder, $moveResult.MetadataTransferred)

            Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'CrossLibraryDedup' -Outcome 'success' -Message 'Cross-library dedup completed with matches.'
            return [PSCustomObject]@{ HasMatches = $true; Matches = $dupMatches.Count }
        }

        Write-ProcessingLog -Level 'Info' -EventType 'StepSummary' -Function $FunctionName `
            -Action 'CrossLibraryDedup' -Message 'Cross-library dedup: no library duplicates found.'
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'CrossLibraryDedup' -Outcome 'success' -Message 'Cross-library dedup completed with no matches.'
        return [PSCustomObject]@{ HasMatches = $false; Matches = 0 }
    }
    catch {
        Write-Warning "Repair-GalleryMedia: cross-library dedup failed: $_"
        $PipelineStats.Value.Errors++
        Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
            -StepNumber 0 -StepDescription 'CrossLibraryDedup' `
            -SourcePath $PrevLibBatchPath -ErrorDescription 'Cross-library dedup failed' -ErrorObject $_

        Write-ProcessingLog -Level 'Error' -EventType 'FunctionSummary' -Function 'CrossLibraryDedup' -Outcome 'error' -Message "Cross-library dedup failed: $($_.Exception.Message)"
        throw
    }
}

<#
.SYNOPSIS
    Per-batch cleanup step: copies remaining non-media files to dest/source, then
    conditionally removes Defender exclusions and resumes indexing for paths that are
    not shared with the next batch.
#>

function Invoke-BatchCleanup {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        # Chunk working directory that was processed this batch.
        [Parameter(Mandatory = $true)][string]$ChunkWorkDir,
        # Absolute source path for the gallery (used to guard against moving on in-place runs).
        [Parameter(Mandatory = $true)][string]$AbsPath,
        # Effective write-back root (DestDir/library or AbsPath when no DestDir).
        [Parameter(Mandatory = $false)][string]$EffectiveWriteBackRoot,
        # Effective source root (DestDir/source/<pipeline>) for non-media file preservation.
        [Parameter(Mandatory = $false)][string]$EffectiveSourceRoot,
        # Special sub-folder names routed back to EffectiveSourceRoot instead of EffectiveWriteBackRoot.
        [Parameter(Mandatory = $false)][string[]]$SpecialFolders = @(),
        # Working directory that WILL be used by the next batch (or $null / empty when this is the last batch).
        # Defender exclusions and indexing suspensions for paths equal to NextChunkWorkDir are preserved.
        [Parameter(Mandatory = $false)][string]$NextChunkWorkDir,
        # Defender exclusion path list maintained by the orchestrator context.
        [Parameter(Mandatory = $false)][System.Collections.ArrayList]$DefenderExclusionPaths,
        # Indexing suspension states maintained by the orchestrator context.
        [Parameter(Mandatory = $false)][System.Collections.ArrayList]$IndexStates,
        # File-type breakdown from batch start, used for sanity-checking dest file counts.
        [Parameter(Mandatory = $false)][PSCustomObject]$FileBreakdown,
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle
    )

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Invoke-BatchCleanup' `
        -Message "Starting batch cleanup. ChunkWorkDir='$ChunkWorkDir'"

    $filesCopied = 0
    $exclusionsRemoved = 0
    $indexingResumed = 0
    $sanityMissing = 0

    # ── 1. Copy remaining non-media files from chunk work dir to dest/source ──────
    if ($ChunkWorkDir -ne $AbsPath -and -not [string]::IsNullOrWhiteSpace($EffectiveWriteBackRoot) -and (Test-Path -LiteralPath $ChunkWorkDir)) {
        $remainingFiles = @(Get-ChildItem -LiteralPath $ChunkWorkDir -Recurse -File -ErrorAction SilentlyContinue)
        foreach ($rf in $remainingFiles) {
            $rel = Get-RelativePath -BasePath $ChunkWorkDir -TargetPath $rf.FullName
            $topSegment = ($rel -split '[/\\]')[0]
            $rootDest = if ($EffectiveSourceRoot -and ($topSegment -in $SpecialFolders)) { $EffectiveSourceRoot } else { $EffectiveWriteBackRoot }
            $destFile = Join-Path $rootDest $rel
            if (Test-Path -LiteralPath $destFile) { continue }
            $destParent = [System.IO.Path]::GetDirectoryName($destFile)
            if (-not (Test-Path -LiteralPath $destParent)) {
                try { New-Item -Path $destParent -ItemType Directory -Force | Out-Null } catch { Write-Verbose "Invoke-BatchCleanup: mkdir failed for '$destParent': $($_.Exception.Message)" }
            }
            try {
                Move-Item -LiteralPath $rf.FullName -Destination $destFile -Force -ErrorAction Stop
                $filesCopied++
            }
            catch {
                Write-Verbose "Invoke-BatchCleanup: move failed for '$($rf.FullName)': $($_.Exception.Message)"
                if ($null -ne $ErrorReportHandle) {
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Soft' `
                        -StepNumber 0 -StepDescription 'Invoke-BatchCleanup' `
                        -SourcePath $rf.FullName -ErrorDescription 'Remaining file move failed' -ErrorObject $_
                }
            }
        }
    }

    # ── 2. Sanity-check dest against expected file-type breakdown ────────────────
    if ($null -ne $FileBreakdown -and $FileBreakdown.Total -gt 0 -and -not [string]::IsNullOrWhiteSpace($EffectiveWriteBackRoot) -and (Test-Path -LiteralPath $EffectiveWriteBackRoot)) {
        $imgPat = Get-ImageExtensionPattern
        $vidPat = Get-VideoExtensionPattern
        $destFiles = @(Get-ChildItem -LiteralPath $EffectiveWriteBackRoot -Recurse -File -ErrorAction SilentlyContinue)
        $destImages = @($destFiles | Where-Object { $_.Extension.TrimStart('.') -imatch $imgPat }).Count
        $destVideos = @($destFiles | Where-Object { $_.Extension.TrimStart('.') -imatch $vidPat }).Count
        $destTotal  = $destImages + $destVideos

        # Sanity: dest should have at least as many media files as we started with
        # (conversions can change counts, so we allow dest >= expected * 0.5 as a soft floor).
        $expectedMedia = $FileBreakdown.Images + $FileBreakdown.Videos
        if ($expectedMedia -gt 0 -and $destTotal -lt [int]($expectedMedia * 0.5)) {
            $sanityMissing = $expectedMedia - $destTotal
            Write-ProcessingLog -Level 'Warning' -EventType 'SanityCheckFailed' -Function 'Invoke-BatchCleanup' `
                -Message ("Dest media count ($destTotal) is less than half of expected ($expectedMedia) — $sanityMissing file(s) may be missing.")
            if ($null -ne $ErrorReportHandle) {
                Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Soft' `
                    -StepNumber 0 -StepDescription 'Invoke-BatchCleanup' `
                    -SourcePath $EffectiveWriteBackRoot `
                    -ErrorDescription "Sanity check: dest has $destTotal media files, expected ~$expectedMedia"
            }
        }
        else {
            Write-ProcessingLog -Level 'Info' -EventType 'SanityCheck' -Function 'Invoke-BatchCleanup' `
                -Message ("Dest sanity OK: $destTotal media file(s) in dest (expected ~$expectedMedia; images=$($FileBreakdown.Images) videos=$($FileBreakdown.Videos)).")
        }
    }

    # ── 3. Remove Defender exclusions not needed by the next batch ───────────────
    if ($null -ne $DefenderExclusionPaths -and $DefenderExclusionPaths.Count -gt 0) {
        $toRemove = @($DefenderExclusionPaths | Where-Object {
            -not [string]::IsNullOrWhiteSpace($_) -and
            (
                [string]::IsNullOrWhiteSpace($NextChunkWorkDir) -or
                -not $_.Equals($NextChunkWorkDir, [StringComparison]::OrdinalIgnoreCase)
            )
        })
        foreach ($exclPath in $toRemove) {
            try {
                Remove-DefenderExclusion -Path $exclPath | Out-Null
                [void]$DefenderExclusionPaths.Remove($exclPath)
                $exclusionsRemoved++
                Write-ProcessingLog -Level 'Info' -EventType 'SecurityExclusionRemoved' -Function 'Invoke-BatchCleanup' `
                    -Message "[AV] Real-time protection re-enabled for: '$exclPath'."
            }
            catch {
                Write-Verbose "Invoke-BatchCleanup: Remove-DefenderExclusion failed for '$exclPath': $($_.Exception.Message)"
            }
        }
    }

    # ── 3. Resume indexing for paths not shared with the next batch ──────────────
    if ($null -ne $IndexStates -and $IndexStates.Count -gt 0) {
        $toResume = @($IndexStates | Where-Object {
            $state = $_
            if (-not $state -or [string]::IsNullOrWhiteSpace($state.Path)) { return $false }
            if ([string]::IsNullOrWhiteSpace($NextChunkWorkDir)) { return $false }  # last batch — outer finally handles all
            -not $state.Path.Equals($NextChunkWorkDir, [StringComparison]::OrdinalIgnoreCase)
        })
        foreach ($state in $toResume) {
            try {
                Resume-FolderIndexing -State $state
                [void]$IndexStates.Remove($state)
                $indexingResumed++
            }
            catch {
                Write-Verbose "Invoke-BatchCleanup: Resume-FolderIndexing failed for '$($state.Path)': $($_.Exception.Message)"
            }
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-BatchCleanup' -Outcome 'success' `
        -Message ("Batch cleanup complete. filesMoved={0}; exclusionsRemoved={1}; indexingResumed={2}; sanityMissing={3}" -f $filesCopied, $exclusionsRemoved, $indexingResumed, $sanityMissing)

    return [PSCustomObject]@{
        FilesMoved        = $filesCopied
        ExclusionsRemoved = $exclusionsRemoved
        IndexingResumed   = $indexingResumed
        SanityMissing     = $sanityMissing
    }
}

# ---------------------------------------------------------------------------
# Public: Sync-StackMetadata
# ---------------------------------------------------------------------------
function Sync-StackMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $basePath = (Resolve-Path -LiteralPath $Path).Path

    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path $basePath
        $BatchJsonPath = if ($existing) { $existing } else { Get-FileListBatch -Path $basePath }
    }
    elseif (-not (Test-Path -LiteralPath $BatchJsonPath)) {
        throw "Batch JSON path '$BatchJsonPath' does not exist."
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
    $groups = [ordered]@{}
    foreach ($folder in $batch.folders) {
        if (-not $folder) { continue }
        foreach ($rec in $folder.files) {
            if (-not $rec -or -not $rec.PSObject.Properties.Name -contains 'pHashGroup' -or -not $rec.pHashGroup) { continue }
            if (-not $groups.Contains($rec.pHashGroup)) { $groups[$rec.pHashGroup] = [System.Collections.ArrayList]::new() }
            [void]$groups[$rec.pHashGroup].Add($rec)
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Sync-StackMetadata' `
        -Message "Starting stack metadata sync for $($groups.Count) pHash group(s)."

    $stats = @{ TotalGroups = 0; Synced = 0; Errors = 0 }
    $fieldsToSync = @(
        'DateTimeOriginal', 'CreateDate', 'MediaCreateDate',
        'XMP:DateCreated', 'IPTC:DateCreated', 'IPTC:TimeCreated',
        'XMP:Source', 'IPTC:Source', 'XMP:Creator', 'IPTC:By-line',
        'XMP:Description', 'IPTC:Caption-Abstract', 'GPSLatitude',
        'GPSLongitude', 'GPSLatitudeRef', 'GPSLongitudeRef', 'XMP:Subject'
    )

    foreach ($groupId in $groups.Keys) {
        $members = @($groups[$groupId])
        if ($members.Count -lt 2) { continue }

        $stats.TotalGroups++
        $winner = $members[0]
        for ($idx = 1; $idx -lt $members.Count; $idx++) {
            $winner = Select-DuplicateWinner -RecordA $winner -RecordB $members[$idx]
        }

        $winnerMeta = if ($winner.PSObject.Properties.Name -contains 'updatedMeta' -and $winner.updatedMeta) { $winner.updatedMeta }
                      elseif ($winner.PSObject.Properties.Name -contains 'originalMeta') { $winner.originalMeta } else { $null }
        if (-not $winnerMeta) { continue }

        foreach ($member in $members | Where-Object { $_.id -ne $winner.id }) {
            $pending = [ordered]@{}
            foreach ($field in $fieldsToSync) {
                $hasField = $false
                $existingValue = $null
                if ($member.PSObject.Properties.Name -contains 'pendingMeta' -and $member.pendingMeta) {
                    if ($member.pendingMeta -is [System.Collections.IDictionary]) {
                        $hasField = $member.pendingMeta.Contains($field)
                    }
                    elseif ($member.pendingMeta.PSObject.Properties.Name -contains $field) {
                        $hasField = $true
                    }
                }
                elseif ($member.PSObject.Properties.Name -contains 'updatedMeta' -and $member.updatedMeta) {
                    if ($member.updatedMeta -is [System.Collections.IDictionary]) {
                        $hasField = $member.updatedMeta.Contains($field)
                    }
                    elseif ($member.updatedMeta.PSObject.Properties.Name -contains $field) {
                        $hasField = $true
                    }
                }
                elseif ($member.PSObject.Properties.Name -contains 'originalMeta' -and $member.originalMeta) {
                    if ($member.originalMeta -is [System.Collections.IDictionary]) {
                        if ($member.originalMeta.Contains($field)) {
                            $existingValue = $member.originalMeta[$field]
                            if ($existingValue) { $hasField = $true }
                        }
                    }
                    elseif ($member.originalMeta.PSObject.Properties.Name -contains $field) {
                        $existingValue = $member.originalMeta.$field
                        if ($existingValue) { $hasField = $true }
                    }
                }

                if ($hasField) { continue }

                $value = $null
                if ($winnerMeta -is [System.Collections.IDictionary]) {
                    if ($winnerMeta.Contains($field)) { $value = $winnerMeta[$field] }
                }
                elseif ($winnerMeta -and $winnerMeta.PSObject.Properties.Name -contains $field) {
                    $value = $winnerMeta.$field
                }

                if ($null -ne $value -and $value -ne '') {
                    $pending[$field] = $value
                }
            }

            if ($pending.Count -gt 0) {
                try {
                    Set-PendingMeta -Record $member -Fields $pending
                    $stats.Synced++
                }
                catch {
                    Write-ProcessingLog -Level 'Warning' -EventType 'MetadataSyncFailed' -Function 'Sync-StackMetadata' `
                        -FileName $member.originalFileName -Message "Failed to queue metadata sync for '$($member.resolvedPath)': $($_.Exception.Message)"
                    $stats.Errors++
                }
            }
        }
    }

    [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)
    $resolvedBatchPath = [System.IO.Path]::GetFullPath($BatchJsonPath)

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Sync-StackMetadata' -Outcome 'success' `
        -Message "Stack metadata sync complete. groups=$($stats.TotalGroups); synced=$($stats.Synced); errors=$($stats.Errors)."

    return [PSCustomObject]@{
        TotalGroups = $stats.TotalGroups
        Synced = $stats.Synced
        Errors = $stats.Errors
        BatchJsonPath = $resolvedBatchPath
    }
}

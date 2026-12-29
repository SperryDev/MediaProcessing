# ---------------------------------------------------------------------------
# Helper: near-duplicate detection helpers
# ---------------------------------------------------------------------------
$script:EditorPattern = [regex]::new('lightroom|photoshop|capture\s*one|darktable|rawtherape|gimp|luminar|affinity|snapseed|vsco|topaz|photopea|photoscape|pixelmator', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
function Process-PHashPair {
    param(
        [Parameter(Mandatory=$true)][object]$RecordA,
        [Parameter(Mandatory=$true)][object]$RecordB,
        [Parameter(Mandatory=$true)][object]$ProcessedPairs,
        [Parameter(Mandatory=$true)][object]$GroupIds,
        [Parameter(Mandatory=$true)][string]$SourceRoot,
        [Parameter(Mandatory=$true)][string]$BasePath,
        [Parameter(Mandatory=$true)][string]$DuplicatesFolder,
        [Parameter(Mandatory=$true)][int]$HammingThreshold,
        [Parameter(Mandatory=$true)][double]$HistogramCorrelationMin,
        [Parameter(Mandatory=$true)][object]$Stats,
        [Parameter(Mandatory=$false)][object]$HistogramCache
    )

    $key = "${($RecordA.id)}|${($RecordB.id)}"
    if ($ProcessedPairs.Contains($key)) { return }
    $ProcessedPairs.Add($key) | Out-Null

    if ($RecordA.pHashError -or $RecordB.pHashError) { return }
    if ($null -eq $RecordA.pHash -or $null -eq $RecordB.pHash) { return }

    $hamming = Get-HammingDistance -HashA $RecordA.pHash -HashB $RecordB.pHash
    if ($hamming -gt $HammingThreshold -and (Test-CanAttemptRotationMatch -RecordA $RecordA -RecordB $RecordB)) {
        $smaller = $RecordA
        $larger = $RecordB
        if (($RecordA.PSObject.Properties.Match('fileSizeInKb').Count -gt 0) -and ($RecordB.PSObject.Properties.Match('fileSizeInKb').Count -gt 0)) {
            $sizeA = if ($RecordA.fileSizeInKb -as [double]) { [double]$RecordA.fileSizeInKb } else { 0.0 }
            $sizeB = if ($RecordB.fileSizeInKb -as [double]) { [double]$RecordB.fileSizeInKb } else { 0.0 }
            if ($sizeA -gt $sizeB) { $smaller = $RecordB; $larger = $RecordA }
        }

        $rotationMatch = $false
        foreach ($angle in 90, 180, 270) {
            try {
                $rotatedHash = Get-PerceptualHash -FilePath $smaller.resolvedPath -Rotate $angle
            }
            catch {
                continue
            }

            if ($null -eq $rotatedHash) { continue }
            $rotatedHamming = Get-HammingDistance -HashA $rotatedHash -HashB $larger.pHash
            if ($rotatedHamming -le $HammingThreshold) {
                $smaller | Add-Member -NotePropertyName 'pHashRotation' -NotePropertyValue $angle -Force
                $hamming = $rotatedHamming
                $rotationMatch = $true
                break
            }
        }

        if (-not $rotationMatch) {
            $metricA = if (($RecordA.PSObject.Properties.Match('pHashMetric').Count -gt 0) -and $RecordA.pHashMetric) { $RecordA.pHashMetric } else { Get-RecordResolutionMetric -Record $RecordA }
            $metricB = if (($RecordB.PSObject.Properties.Match('pHashMetric').Count -gt 0) -and $RecordB.pHashMetric) { $RecordB.pHashMetric } else { Get-RecordResolutionMetric -Record $RecordB }
            $widthA  = if ($metricA.Width -as [double])  { [double]$metricA.Width }  else { 0.0 }
            $heightA = if ($metricA.Height -as [double]) { [double]$metricA.Height } else { 0.0 }
            $widthB  = if ($metricB.Width -as [double])  { [double]$metricB.Width }  else { 0.0 }
            $heightB = if ($metricB.Height -as [double]) { [double]$metricB.Height } else { 0.0 }

            $widthTranspose = [math]::Abs($widthA - $heightB) / [math]::Max(1.0, $heightB)
            $heightTranspose = [math]::Abs($heightA - $widthB) / [math]::Max(1.0, $widthB)
            if ($widthTranspose -le 0.02 -and $heightTranspose -le 0.02 -and $null -ne $HistogramCache) {
                if (-not $HistogramCache.ContainsKey($RecordA.resolvedPath)) { $HistogramCache[$RecordA.resolvedPath] = Get-ColorHistogramVector -FilePath $RecordA.resolvedPath }
                if (-not $HistogramCache.ContainsKey($RecordB.resolvedPath)) { $HistogramCache[$RecordB.resolvedPath] = Get-ColorHistogramVector -FilePath $RecordB.resolvedPath }
                $correlation = Get-ColorHistogramCorrelation -VectorA $HistogramCache[$RecordA.resolvedPath] -VectorB $HistogramCache[$RecordB.resolvedPath]
                if ($correlation -ge $HistogramCorrelationMin) {
                    $angle = if ($widthA -gt $heightA) { 90 } else { 270 }
                    $smaller | Add-Member -NotePropertyName 'pHashRotation' -NotePropertyValue $angle -Force
                    $hamming = $HammingThreshold
                }
            }
        }
    }

    if ($hamming -gt $HammingThreshold) { return }

    $histA = $null
    $histB = $null
    if ($null -ne $HistogramCache) {
        if (-not $HistogramCache.ContainsKey($RecordA.resolvedPath)) {
            $HistogramCache[$RecordA.resolvedPath] = Get-ColorHistogramVector -FilePath $RecordA.resolvedPath
        }
        if (-not $HistogramCache.ContainsKey($RecordB.resolvedPath)) {
            $HistogramCache[$RecordB.resolvedPath] = Get-ColorHistogramVector -FilePath $RecordB.resolvedPath
        }
        $histA = $HistogramCache[$RecordA.resolvedPath]
        $histB = $HistogramCache[$RecordB.resolvedPath]
    }

    if ($null -ne $histA -and $null -ne $histB) {
        $correlation = Get-ColorHistogramCorrelation -VectorA $histA -VectorB $histB
    } else {
        $correlation = Get-ColorHistogramCorrelation -FilePathA $RecordA.resolvedPath -FilePathB $RecordB.resolvedPath
    }

    if ($correlation -lt $HistogramCorrelationMin) { return }

    $metricA = if (($RecordA.PSObject.Properties.Match('pHashMetric').Count -gt 0) -and $RecordA.pHashMetric) { $RecordA.pHashMetric } else { Get-RecordResolutionMetric -Record $RecordA }
    $metricB = if (($RecordB.PSObject.Properties.Match('pHashMetric').Count -gt 0) -and $RecordB.pHashMetric) { $RecordB.pHashMetric } else { Get-RecordResolutionMetric -Record $RecordB }

    if ($metricA.HasResolution -and $metricB.HasResolution) {
        $widthA  = if ($metricA.Width -as [double])  { [double]$metricA.Width }  else { 0.0 }
        $heightA = if ($metricA.Height -as [double]) { [double]$metricA.Height } else { 0.0 }
        $widthB  = if ($metricB.Width -as [double])  { [double]$metricB.Width }  else { 0.0 }
        $heightB = if ($metricB.Height -as [double]) { [double]$metricB.Height } else { 0.0 }

        if ($widthA -gt 0 -and $heightA -gt 0 -and $widthB -gt 0 -and $heightB -gt 0) {
            $widthSame  = [math]::Abs($widthA - $widthB) / [math]::Max(1.0, $widthB)
            $heightSame = [math]::Abs($heightA - $heightB) / [math]::Max(1.0, $heightB)
            if (-not ($widthSame -le 0.02 -and $heightSame -le 0.02)) {
                $widthTranspose = [math]::Abs($widthA - $heightB) / [math]::Max(1.0, $heightB)
                $heightTranspose = [math]::Abs($heightA - $widthB) / [math]::Max(1.0, $widthB)
                if ($widthTranspose -le 0.02 -and $heightTranspose -le 0.02) {
                    $groupId = if (($RecordA.PSObject.Properties.Match('pHashGroup').Count -gt 0) -and $RecordA.pHashGroup) { $RecordA.pHashGroup }
                    elseif (($RecordB.PSObject.Properties.Match('pHashGroup').Count -gt 0) -and $RecordB.pHashGroup) { $RecordB.pHashGroup }
                    else { [guid]::NewGuid().ToString() }

                    $RecordA | Add-Member -NotePropertyName 'pHashGroup' -NotePropertyValue $groupId -Force
                    $RecordB | Add-Member -NotePropertyName 'pHashGroup' -NotePropertyValue $groupId -Force
                    [void]$GroupIds.Add($groupId)
                    $RecordA | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue 'rotation' -Force
                    $RecordB | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue 'rotation' -Force
                    if ($metricA.DimensionMismatch) { $RecordA | Add-Member -NotePropertyName 'dimensionMismatch' -NotePropertyValue $true -Force }
                    if ($metricB.DimensionMismatch) { $RecordB | Add-Member -NotePropertyName 'dimensionMismatch' -NotePropertyValue $true -Force }
                    return
                }
            }

            $widthNorm = [math]::Max(1.0, ([math]::Max($widthA, $widthB)))
            $heightNorm = [math]::Max(1.0, ([math]::Max($heightA, $heightB)))
            $widthDiff  = [math]::Abs($widthA - $widthB) / $widthNorm
            $heightDiff = [math]::Abs($heightA - $heightB) / $heightNorm
            if ($widthDiff -gt 0.05 -or $heightDiff -gt 0.05) {
                $areaA = $widthA * $heightA
                $areaB = $widthB * $heightB
                $smallerArea = [math]::Min($areaA, $areaB)
                $largerArea  = [math]::Max($areaA, $areaB)
                $coverage    = if ($largerArea -gt 0) { $smallerArea / $largerArea } else { 0.0 }
                $RecordA | Add-Member -NotePropertyName 'cropCoverage' -NotePropertyValue $coverage -Force
                $RecordB | Add-Member -NotePropertyName 'cropCoverage' -NotePropertyValue $coverage -Force

                if ($coverage -lt 0.95) {
                    $RecordA | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue 'crop' -Force
                    $RecordB | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue 'crop' -Force
                    return
                }
            }
        }
    }

    $groupId = if (($RecordA.PSObject.Properties.Match('pHashGroup').Count -gt 0) -and $RecordA.pHashGroup) { $RecordA.pHashGroup }
    elseif (($RecordB.PSObject.Properties.Match('pHashGroup').Count -gt 0) -and $RecordB.pHashGroup) { $RecordB.pHashGroup }
    else { [guid]::NewGuid().ToString() }

    $RecordA | Add-Member -NotePropertyName 'pHashGroup' -NotePropertyValue $groupId -Force
    $RecordB | Add-Member -NotePropertyName 'pHashGroup' -NotePropertyValue $groupId -Force
    [void]$GroupIds.Add($groupId)

    $editA = (Test-HasEditSignal -Record $RecordA)
    $editB = (Test-HasEditSignal -Record $RecordB)
    if ($editA -or $editB) {
        if ($editA -and $editB) {
            $roleA = 'ambiguous'
            $roleB = 'ambiguous'
        }
        elseif ($editA) {
            $roleA = 'edit'
            $roleB = 'original'
        }
        else {
            $roleA = 'original'
            $roleB = 'edit'
        }

        $RecordA | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue $roleA -Force
        $RecordB | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue $roleB -Force
        return
    }

    $keeper = Select-DuplicateWinner -RecordA $RecordA -RecordB $RecordB
    $loser = if ($keeper.id -eq $RecordA.id) { $RecordB } else { $RecordA }
    $winner = if ($keeper.id -eq $RecordA.id) { $RecordA } else { $RecordB }

    $loser | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue 'near-duplicate' -Force
    $winner | Add-Member -NotePropertyName 'pHashRole' -NotePropertyValue 'winner' -Force

    Commit-NearDuplicateMove -Loser $loser -Winner $winner -SourceRoot $SourceRoot -BasePath $BasePath `
        -DuplicatesFolder $DuplicatesFolder -Stats $Stats -HammingDistance $hamming -Correlation $correlation -GroupId $groupId
}

function Test-HasEditSignal {
    param(
        [Parameter(Mandatory = $true)][object]$Record
    )

    if (-not $Record) { return $false }
    foreach ($tier in @('originalMeta', 'updatedMeta')) {
        if (-not ($Record.PSObject.Properties.Match($tier).Count -gt 0)) { continue }
        $meta = $Record.$tier
        if (-not $meta) { continue }
        if ($meta -is [System.Collections.IDictionary]) {
            if ($meta.Contains('Software') -and $meta['Software'] -and $script:EditorPattern.IsMatch([string]$meta['Software'])) { return $true }
            if ($meta.Contains('History') -and $meta['History']) { return $true }
            if ($meta.Contains('XMP:HistoryAction') -and $meta['XMP:HistoryAction']) { return $true }
        }
        else {
            if (($meta.PSObject.Properties.Match('Software').Count -gt 0) -and $meta.Software -and $script:EditorPattern.IsMatch([string]$meta.Software)) { return $true }
            if (($meta.PSObject.Properties.Match('History').Count -gt 0) -and $meta.History) { return $true }
            if (($meta.PSObject.Properties.Match('XMP:HistoryAction').Count -gt 0) -and $meta.'XMP:HistoryAction') { return $true }
        }
    }
    return $false
}

function Get-RecordCameraIdentity {
    param([Parameter(Mandatory=$true)][object]$Record)

    foreach ($tier in @('originalMeta', 'updatedMeta')) {
        if (-not $Record.PSObject.Properties[$tier]) { continue }
        $meta = $Record.$tier
        if (-not $meta) { continue }

        $make = $null
        $model = $null
        if ($meta -is [System.Collections.IDictionary]) {
            if ($meta.Contains('Make')) { $make = [string]$meta['Make'] }
            if ($meta.Contains('Model')) { $model = [string]$meta['Model'] }
        }
        else {
            if (($meta.PSObject.Properties.Match('Make').Count -gt 0))  { $make = [string]$meta.Make }
            if (($meta.PSObject.Properties.Match('Model').Count -gt 0)) { $model = [string]$meta.Model }
        }

        if (-not [string]::IsNullOrWhiteSpace($make) -and -not [string]::IsNullOrWhiteSpace($model)) {
            return ("{0}|{1}" -f $make.Trim().ToLowerInvariant(), $model.Trim().ToLowerInvariant())
        }
    }
    return $null
}

function Commit-NearDuplicateMove {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Loser,
        [Parameter(Mandatory = $true)][object]$Winner,
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$BasePath,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $true)][int]$HammingDistance,
        [Parameter(Mandatory = $true)][double]$Correlation,
        [Parameter(Mandatory = $false)][string]$GroupId
    )

    $rel = Get-RelativePath -BasePath $SourceRoot -TargetPath $Loser.resolvedPath
    $dest = Join-Path -Path (Join-Path -Path $SourceRoot -ChildPath $DuplicatesFolder) -ChildPath $rel
    $destDir = Split-Path -Path $dest -Parent
    if (-not (Test-Path -LiteralPath $destDir)) { New-Item -Path $destDir -ItemType Directory -Force | Out-Null }

    try {
        Move-Item -LiteralPath $Loser.resolvedPath -Destination $dest -Force -ErrorAction Stop
        $Loser | Add-Member -NotePropertyName 'duplicate' -NotePropertyValue $true -Force
        $Loser | Add-Member -NotePropertyName 'duplicateOf' -NotePropertyValue $Winner.id -Force
        $Loser | Add-Member -NotePropertyName 'duplicateFolder' -NotePropertyValue $DuplicatesFolder -Force
        $Loser | Add-Member -NotePropertyName 'updatedFolder' -NotePropertyValue (Get-RelativePath -BasePath $BasePath -TargetPath $destDir) -Force
        $Loser | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $dest -Force
        $Stats.NearDuplicatesFound++
        $Stats.DuplicatesMoved++
        $Stats.Details.Add([PSCustomObject]@{
            KeptFile = $Winner.resolvedPath
            Duplicate = $dest
            HammingDistance = $HammingDistance
            Correlation = $Correlation
            GroupId = $GroupId
        }) | Out-Null
        return $true
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'MoveFailed' -Function 'Find-NearDuplicates' `
            -FileName $Loser.resolvedPath -Message "Failed to move near-duplicate to '$dest': $($_.Exception.Message)"
        $Stats.Errors++
        return $false
    }
}

function Test-CanAttemptRotationMatch {
    param(
        [Parameter(Mandatory=$true)][object]$RecordA,
        [Parameter(Mandatory=$true)][object]$RecordB
    )

    $identityA = Get-RecordCameraIdentity -Record $RecordA
    $identityB = Get-RecordCameraIdentity -Record $RecordB
    if (-not $identityA -or -not $identityB -or $identityA -ne $identityB) { return $false }

    $dateA = Get-RecordDateTimeOriginal -Record $RecordA
    $dateB = Get-RecordDateTimeOriginal -Record $RecordB
    if (-not $dateA -or -not $dateB) { return $false }

    $days = [math]::Abs(($dateA - $dateB).TotalDays)
    return ($days -le 30)
}

function Build-PHashBKTree {
    param([Parameter(Mandatory=$true)][object[]]$Records)

    if (-not $Records -or $Records.Count -eq 0) { return $null }
    $root = [PSCustomObject]@{
        Hash = $Records[0].pHash
        Record = $Records[0]
        Children = [hashtable]::Synchronized(@{})
    }
    for ($i = 1; $i -lt $Records.Count; $i++) {
        Add-RecordToBKTree -Root $root -Record $Records[$i]
    }
    return $root
}

function Add-RecordToBKTree {
    param(
        [Parameter(Mandatory=$true)][object]$Root,
        [Parameter(Mandatory=$true)][object]$Record
    )

    $distance = Get-HammingDistance -HashA $Record.pHash -HashB $Root.Hash
    if ($Root.Children.ContainsKey($distance)) {
        Add-RecordToBKTree -Root $Root.Children[$distance] -Record $Record
    }
    else {
        $Root.Children[$distance] = [PSCustomObject]@{
            Hash = $Record.pHash
            Record = $Record
            Children = [hashtable]::Synchronized(@{})
        }
    }
}

function Search-PHashBKTree {
    param(
        [Parameter(Mandatory=$true)][object]$Root,
        [Parameter(Mandatory=$true)][ulong]$Hash,
        [Parameter(Mandatory=$true)][int]$Threshold
    )

    $results = [System.Collections.ArrayList]::new()
    if (-not $Root) { return $results }

    $distance = Get-HammingDistance -HashA $Hash -HashB $Root.Hash
    if ($distance -le $Threshold) { [void]$results.Add($Root.Record) }

    $min = [math]::Max(0, $distance - $Threshold)
    $max = $distance + $Threshold
    foreach ($childDistance in $Root.Children.Keys) {
        if ($childDistance -ge $min -and $childDistance -le $max) {
            $results.AddRange((Search-PHashBKTree -Root $Root.Children[$childDistance] -Hash $Hash -Threshold $Threshold))
        }
    }

    return $results
}

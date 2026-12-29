<#
.SYNOPSIS
    In-memory metadata accumulation helpers for the MediaProcessing pipeline.

.DESCRIPTION
    Provides Set-PendingMeta / Get-PendingMeta / Clear-PendingMeta — a queue
    layer between metadata analysis steps (Repair, Enrich, Snapchat import) and
    the single disk-write commit performed by Write-PendingMeta or
    Invoke-MediaConvert.

    No disk I/O occurs in this file.  Analysis steps call Set-PendingMeta to
    stage changes into the batch record's pendingMeta / pendingKeywords fields.
    A flush step (Write-PendingMeta or Invoke-MediaConvert) drains the queue in
    one argfile exiftool invocation, then calls Clear-PendingMeta to promote the
    written data into updatedMeta and stamp the 'metawritten' step token.

    pendingMeta persists in the batch JSON between pipeline runs, enabling
    resume after interruption.
#>

function Set-PendingMeta {
    [CmdletBinding(SupportsShouldProcess = $true)]
    <#
    .SYNOPSIS
        Queues metadata fields and keywords for deferred write on a batch record.
        No disk I/O — accumulates into pendingMeta / pendingKeywords only.
    .PARAMETER Record
        The file record PSCustomObject from the batch JSON.
    .PARAMETER Fields
        Ordered hashtable of ExifTool tag-name → value pairs to set (= semantics).
    .PARAMETER AppendKeywords
        Keywords to append (+= semantics for IPTC:Keywords and XMP:Subject).
    #>
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $false)][System.Collections.IDictionary]$Fields,
        [Parameter(Mandatory = $false)][string[]]$AppendKeywords,
        [Parameter(Mandatory = $false)][string[]]$AppendPeopleInImage,
        [Parameter(Mandatory = $false)][string[]]$AppendHierarchicalSubjects
    )
    if (-not $PSCmdlet.ShouldProcess('Set-PendingMeta', "Queue metadata for file $($Record.resolvedPath)")) { return }


    # Merge fields into pendingMeta
    if ($Fields -and $Fields.Count -gt 0) {
        if ($null -eq $Record.pendingMeta -or
            -not ($Record.PSObject.Properties.Name -contains 'pendingMeta')) {
            $Record | Add-Member -NotePropertyName 'pendingMeta' -NotePropertyValue ([ordered]@{}) -Force
        }
        elseif ($Record.pendingMeta -isnot [System.Collections.IDictionary]) {
            # JSON deserialization produces PSCustomObject — convert to OrderedDictionary
            $conv = [ordered]@{}
            foreach ($p in $Record.pendingMeta.PSObject.Properties) { $conv[$p.Name] = $p.Value }
            $Record | Add-Member -NotePropertyName 'pendingMeta' -NotePropertyValue $conv -Force
        }
        foreach ($kv in $Fields.GetEnumerator()) {
            $Record.pendingMeta[$kv.Key] = $kv.Value
        }
    }

    # Merge keywords into pendingKeywords (dedup)
    if ($AppendKeywords -and $AppendKeywords.Count -gt 0) {
        if ($null -eq $Record.pendingKeywords -or
            -not ($Record.PSObject.Properties.Name -contains 'pendingKeywords')) {
            $Record | Add-Member -NotePropertyName 'pendingKeywords' -NotePropertyValue ([System.Collections.Generic.List[string]]::new()) -Force
        }
        elseif ($Record.pendingKeywords -isnot [System.Collections.Generic.List[string]]) {
            # JSON deserialization produces string[] — convert to List<string>
            $list = [System.Collections.Generic.List[string]]::new()
            foreach ($kw in $Record.pendingKeywords) { if ($kw) { $list.Add([string]$kw) } }
            $Record | Add-Member -NotePropertyName 'pendingKeywords' -NotePropertyValue $list -Force
        }
        foreach ($kw in $AppendKeywords) {
            if (-not [string]::IsNullOrWhiteSpace($kw) -and
                -not $Record.pendingKeywords.Contains($kw)) {
                $Record.pendingKeywords.Add($kw)
            }
        }
    }

    # Merge people into pendingPeopleInImage (dedup)
    if ($AppendPeopleInImage -and $AppendPeopleInImage.Count -gt 0) {
        if ($null -eq $Record.pendingPeopleInImage -or
            -not ($Record.PSObject.Properties.Name -contains 'pendingPeopleInImage')) {
            $Record | Add-Member -NotePropertyName 'pendingPeopleInImage' -NotePropertyValue ([System.Collections.Generic.List[string]]::new()) -Force
        }
        elseif ($Record.pendingPeopleInImage -isnot [System.Collections.Generic.List[string]]) {
            # JSON deserialization produces string[] — convert to List<string>
            $list = [System.Collections.Generic.List[string]]::new()
            foreach ($p in $Record.pendingPeopleInImage) { if ($p) { $list.Add([string]$p) } }
            $Record | Add-Member -NotePropertyName 'pendingPeopleInImage' -NotePropertyValue $list -Force
        }
        foreach ($person in $AppendPeopleInImage) {
            if (-not [string]::IsNullOrWhiteSpace($person) -and
                -not $Record.pendingPeopleInImage.Contains($person)) {
                $Record.pendingPeopleInImage.Add($person)
            }
        }
    }

    # Merge hierarchical subjects into pendingHierarchicalSubjects (dedup)
    if ($AppendHierarchicalSubjects -and $AppendHierarchicalSubjects.Count -gt 0) {
        if ($null -eq $Record.pendingHierarchicalSubjects -or
            -not ($Record.PSObject.Properties.Name -contains 'pendingHierarchicalSubjects')) {
            $Record | Add-Member -NotePropertyName 'pendingHierarchicalSubjects' -NotePropertyValue ([System.Collections.Generic.List[string]]::new()) -Force
        }
        elseif ($Record.pendingHierarchicalSubjects -isnot [System.Collections.Generic.List[string]]) {
            # JSON deserialization produces string[] — convert to List<string>
            $list = [System.Collections.Generic.List[string]]::new()
            foreach ($hs in $Record.pendingHierarchicalSubjects) { if ($hs) { $list.Add([string]$hs) } }
            $Record | Add-Member -NotePropertyName 'pendingHierarchicalSubjects' -NotePropertyValue $list -Force
        }
        foreach ($hs in $AppendHierarchicalSubjects) {
            if (-not [string]::IsNullOrWhiteSpace($hs) -and
                -not $Record.pendingHierarchicalSubjects.Contains($hs)) {
                $Record.pendingHierarchicalSubjects.Add($hs)
            }
        }
    }

    # Stamp 'metascheduled' step token
    $existingSteps = if ($Record.PSObject.Properties.Name -contains 'steps' -and $Record.steps) {
        @($Record.steps -split ',' | Where-Object { $_ })
    }
    else { @() }
    if ($existingSteps -notcontains 'metascheduled') {
        $Record | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($existingSteps + 'metascheduled') -join ',') -Force
    }
}

function Get-PendingMeta {
    <#
    .SYNOPSIS
        Returns the pending metadata dict for a batch record without mutating it.
        Returns an empty ordered hashtable when nothing is queued.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object]$Record)

    if ($Record.PSObject.Properties.Name -contains 'pendingMeta' -and
        $null -ne $Record.pendingMeta) {
        $copy = [ordered]@{}
        foreach ($kv in $Record.pendingMeta.GetEnumerator()) { $copy[$kv.Key] = $kv.Value }
        return $copy
    }
    return [ordered]@{}
}

function Clear-PendingMeta {
    <#
    .SYNOPSIS
        Promotes pendingMeta / pendingKeywords into updatedMeta and zeros the queue.
        Called by Write-PendingMeta and Invoke-MediaConvert after a successful flush.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object]$Record)

    # Build or extend updatedMeta from what was pending
    if ($null -eq $Record.updatedMeta -or
        -not ($Record.PSObject.Properties.Name -contains 'updatedMeta')) {
        $Record | Add-Member -NotePropertyName 'updatedMeta' -NotePropertyValue ([ordered]@{}) -Force
    }
    elseif ($Record.updatedMeta -isnot [System.Collections.IDictionary]) {
        $conv = [ordered]@{}
        foreach ($p in $Record.updatedMeta.PSObject.Properties) { $conv[$p.Name] = $p.Value }
        $Record | Add-Member -NotePropertyName 'updatedMeta' -NotePropertyValue $conv -Force
    }

    if ($Record.PSObject.Properties.Name -contains 'pendingMeta' -and
        $null -ne $Record.pendingMeta) {
        $meta = $Record.pendingMeta
        $entries = if ($meta -is [System.Collections.IDictionary]) { $meta.GetEnumerator() } else { $meta.PSObject.Properties }
        foreach ($kv in $entries) {
            $k = if ($kv -is [System.Collections.DictionaryEntry]) { $kv.Key } else { $kv.Name }
            $Record.updatedMeta[$k] = $kv.Value
        }
    }

    if ($Record.PSObject.Properties.Name -contains 'pendingKeywords' -and
        $null -ne $Record.pendingKeywords -and $Record.pendingKeywords.Count -gt 0) {
        $existing = [System.Collections.Generic.List[string]]::new()
        if ($Record.updatedMeta -is [System.Collections.IDictionary] -and
            $Record.updatedMeta.Contains('_keywords') -and $Record.updatedMeta['_keywords']) {
            foreach ($k in @($Record.updatedMeta['_keywords'])) {
                if ($k -and -not $existing.Contains([string]$k)) { $existing.Add([string]$k) }
            }
        }
        foreach ($kw in $Record.pendingKeywords) {
            if ($kw -and -not $existing.Contains($kw)) { $existing.Add($kw) }
        }
        $Record.updatedMeta['_keywords'] = $existing.ToArray()
    }

    if ($Record.PSObject.Properties.Name -contains 'pendingPeopleInImage' -and
        $null -ne $Record.pendingPeopleInImage -and $Record.pendingPeopleInImage.Count -gt 0) {
        $existing = [System.Collections.Generic.List[string]]::new()
        if ($Record.updatedMeta -is [System.Collections.IDictionary] -and
            $Record.updatedMeta.Contains('_people') -and $Record.updatedMeta['_people']) {
            foreach ($p in @($Record.updatedMeta['_people'])) {
                if ($p -and -not $existing.Contains([string]$p)) { $existing.Add([string]$p) }
            }
        }
        foreach ($person in $Record.pendingPeopleInImage) {
            if ($person -and -not $existing.Contains($person)) { $existing.Add($person) }
        }
        $Record.updatedMeta['_people'] = $existing.ToArray()
    }

    if ($Record.PSObject.Properties.Name -contains 'pendingHierarchicalSubjects' -and
        $null -ne $Record.pendingHierarchicalSubjects -and $Record.pendingHierarchicalSubjects.Count -gt 0) {
        $existing = [System.Collections.Generic.List[string]]::new()
        if ($Record.updatedMeta -is [System.Collections.IDictionary] -and
            $Record.updatedMeta.Contains('_hierarchicalSubjects') -and $Record.updatedMeta['_hierarchicalSubjects']) {
            foreach ($hs in @($Record.updatedMeta['_hierarchicalSubjects'])) {
                if ($hs -and -not $existing.Contains([string]$hs)) { $existing.Add([string]$hs) }
            }
        }
        foreach ($hs in $Record.pendingHierarchicalSubjects) {
            if ($hs -and -not $existing.Contains($hs)) { $existing.Add($hs) }
        }
        $Record.updatedMeta['_hierarchicalSubjects'] = $existing.ToArray()
    }

    # Zero the queue
    $Record | Add-Member -NotePropertyName 'pendingMeta'                 -NotePropertyValue $null -Force
    $Record | Add-Member -NotePropertyName 'pendingKeywords'             -NotePropertyValue $null -Force
    $Record | Add-Member -NotePropertyName 'pendingPeopleInImage'        -NotePropertyValue $null -Force
    $Record | Add-Member -NotePropertyName 'pendingHierarchicalSubjects' -NotePropertyValue $null -Force

    # Transition step tokens: remove 'metascheduled', add 'metawritten'
    $existingSteps = if ($Record.PSObject.Properties.Name -contains 'steps' -and $Record.steps) {
        @($Record.steps -split ',' | Where-Object { $_ -and $_ -ne 'metascheduled' })
    }
    else { @() }
    if ($existingSteps -notcontains 'metawritten') {
        $existingSteps = $existingSteps + 'metawritten'
    }
    $Record | Add-Member -NotePropertyName 'steps' -NotePropertyValue ($existingSteps -join ',') -Force
}

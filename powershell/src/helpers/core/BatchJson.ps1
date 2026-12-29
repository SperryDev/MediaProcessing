# Updates all file records' resolvedPath fields in a batch object after recombination.
function Update-BatchResolvedPaths {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][object]$BatchObject
    )
    if (-not $BatchObject -or -not $BatchObject.folders) { return }
    if (-not $PSCmdlet.ShouldProcess('BatchObject', 'Update resolved paths')) { return }
    foreach ($folder in $BatchObject.folders) {
        if (-not $folder -or -not $folder.files) { continue }
        $folderPath = $folder.PSObject.Properties['path']?.Value
        foreach ($f in $folder.files) {
            if (-not $f) { continue }
            $fileName = $f.PSObject.Properties['originalFileName']?.Value
            if (-not $folderPath -or -not $fileName) { continue }
            $resolved = Join-Path $folderPath $fileName
            $f | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $resolved -Force
        }
    }
}
# Computes the batch output path given a base folder, optional DestDir, and optional pipeline name.
function Get-BatchOutputPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourceFolder,
        [Parameter(Mandatory = $false)][string]$DestDir = $null,
        [Parameter(Mandatory = $false)][string]$Pipeline = $null,
        [Parameter(Mandatory = $false)][string]$OutputPath = $null
    )
    if ($DestDir) {
        if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
            $outputDir = Split-Path -Path $OutputPath -Parent
            if ($outputDir -and -not (Test-Path -LiteralPath $outputDir)) { New-Item -ItemType Directory -Path $outputDir -Force | Out-Null }
            return $OutputPath
        }
        if (-not [string]::IsNullOrWhiteSpace($Pipeline)) {
            $destBatchPath = script:Get-NextPipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline
            $destBatchDir = Split-Path -Path $destBatchPath -Parent
            if (-not (Test-Path -LiteralPath $destBatchDir)) { New-Item -ItemType Directory -Path $destBatchDir -Force | Out-Null }
            return $destBatchPath
        }
        # No pipeline name: fall back to flat batches/<foldername>-batch.json
        $folderName = [System.IO.Path]::GetFileName((Resolve-Path -LiteralPath $SourceFolder).Path)
        $batchesDir = Join-Path $DestDir 'batches'
        if (-not (Test-Path -LiteralPath $batchesDir)) { New-Item -ItemType Directory -Path $batchesDir -Force | Out-Null }
        return Join-Path $batchesDir ("${folderName}-batch.json")
    }
    # Default (no DestDir): MediaProcessing-Batch.json in source folder
    return Join-Path $SourceFolder 'MediaProcessing-Batch.json'
}

# ---------------------------------------------------------------------------
# Returns the canonical pipeline batch path under DestDir and optionally creates
# the file from an existing source batch or a fresh scan when requested.
function Get-OrCreate-PipelineBatchFilePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourceFolder,
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $true)][string]$Pipeline,
        [Parameter(Mandatory = $false)][switch]$CreateIfMissing
    )
    if ([string]::IsNullOrWhiteSpace($DestDir)) { throw 'Get-OrCreate-PipelineBatchFilePath: DestDir is required.' }
    if ([string]::IsNullOrWhiteSpace($Pipeline)) { throw 'Get-OrCreate-PipelineBatchFilePath: Pipeline is required.' }

    $destBatchPath = script:Get-PipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline
    $destBatchDir = Split-Path -Path $destBatchPath -Parent
    if (-not (Test-Path -LiteralPath $destBatchDir)) { New-Item -Path $destBatchDir -ItemType Directory -Force | Out-Null }
    $resolvedBase = [System.IO.Path]::GetFullPath($SourceFolder).TrimEnd([System.IO.Path]::DirectorySeparatorChar)

    if (Test-Path -LiteralPath $destBatchPath) {
        if (-not $CreateIfMissing) {
            return (Resolve-Path -LiteralPath $destBatchPath).Path
        }

        # Always regenerate — never return the existing batch. Runs accumulate numbered batch files
        # (e.g. Repair-GalleryMedia-71.json, -72.json); an existing file may be stale/empty from a
        # prior failed run. Get-NextPipelineBatchFilePath picks the next unused number.
        $destBatchPath = script:Get-NextPipelineBatchFilePath -DestDir $DestDir -Pipeline $Pipeline
        return Get-FileListBatch -Path $SourceFolder -DestDir $DestDir -Pipeline $Pipeline -OutputPath $destBatchPath
    }

    if (-not $CreateIfMissing) {
        return $destBatchPath
    }

    return Get-FileListBatch -Path $SourceFolder -DestDir $DestDir -Pipeline $Pipeline
}

<#
.SYNOPSIS
  JSON batch helpers and producer for MediaProcessing.
.DESCRIPTION
  - Read/Write/Validate a `MediaProcessing-Batch-<n>.json` batch file.
  - Produce a batch by invoking ExifTool with JSON output (replaces CSV-first workflow).
  - Helpers use atomic writes and produce beautified JSON (ConvertTo-Json).
#>

# ---------------------------------------------------------------------------
# Module-level batch cache state
# ---------------------------------------------------------------------------
# Key: resolved, lowercased batch path.  Value: PSCustomObject { Batch, Dirty }
$script:BatchCache = [ordered]@{}
# Key: same.  Value: Start-ThreadJob job object | $null
$script:BatchWriteJobs = [ordered]@{}
# Set to $true to enable in-memory caching and non-blocking async batch writes.
# Off by default so existing callers and tests observe synchronous I/O.
# Enable explicitly in production pipelines for maximum throughput.
$script:BatchCacheEnabled = $false

# JsonSerializerOptions used by Write-BatchJson to produce indented JSON via
# System.Text.Json (10-50x faster than ConvertTo-Json for large batches).
$script:BatchJsonWriteOpts = [System.Text.Json.JsonSerializerOptions]::new()
$script:BatchJsonWriteOpts.WriteIndented = $true

# MetadataExtractor lazy-load state. Set to $true once the DLLs are successfully loaded.
$script:MeDllsLoaded = $false

# BatchSerializer lazy-compile state. Set to $true once the C# type is compiled/found.
$script:BatchSerializerAvailable = $false

function Get-TempBatchPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Prefix,
        [Parameter(Mandatory = $false)][string]$TempPath = $null,
        [Parameter(Mandatory = $false)][switch]$EnsureParent
    )
    # Reuse existing Get-TempCsvPath implementation (supports custom extension)
    if (-not (Get-Command -Name Get-TempCsvPath -ErrorAction SilentlyContinue)) {
        throw 'Get-TempCsvPath helper is required but not available.'
    }
    $tmp = Get-TempCsvPath -Prefix $Prefix -TempPath $TempPath -Extension 'json' -EnsureParent:$EnsureParent
    return $tmp
}

# ---------------------------------------------------------------------------
# Private helpers for date normalization
# ---------------------------------------------------------------------------

function script:Get-BatchLocalTimestamp {
    $now = [DateTimeOffset]::Now
    return $now.ToString('yyyy-MM-ddTHH:mm:sszzz')
}

# Converts a [datetime] to a local ISO-8601 string with timezone offset.
# Non-datetime values are returned unchanged so callers can pass any value.
function script:Format-IsoDate {
    param([object]$Value)
    if ($Value -is [datetime]) {
        return ([DateTimeOffset]$Value).ToString('yyyy-MM-ddTHH:mm:sszzz')
    }
    return $Value
}

function script:Get-BatchTimezoneAbbreviation {
    param([datetime]$Value)
    return $Value.ToString('zzz')
}

# Normalizes all [datetime] property values in a PSCustomObject (one level deep)
# and recurses one additional level into any nested PSCustomObject properties
# (covers originalMeta / updatedMeta).  Uses explicit iteration rather than
# recursion to avoid PowerShell call-depth overflow on large batches.
function script:Normalize-PsObjectDates {
    param([object]$Obj)
    if ($null -eq $Obj -or -not ($Obj -is [PSCustomObject])) { return }
    foreach ($prop in @($Obj.PSObject.Properties.Name)) {
        $v = $Obj.$prop
        if ($v -is [datetime]) {
            $Obj.$prop = ([DateTimeOffset]$v).ToString('yyyy-MM-ddTHH:mm:sszzz')
        }
        elseif ($v -is [PSCustomObject]) {
            # one extra level (e.g. originalMeta, updatedMeta)
            foreach ($p2 in @($v.PSObject.Properties.Name)) {
                $v2 = $v.$p2
                if ($v2 -is [datetime]) {
                    $v.$p2 = ([DateTimeOffset]$v2).ToString('yyyy-MM-ddTHH:mm:sszzz')
                }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Expand-MetadataJsonStrings — walks a PSCustomObject one level deep and
# attempts to parse any string property whose value looks like a JSON object
# or array (starts with { or [) using ConvertFrom-Json.  On success the raw
# string is replaced with the parsed object so downstream code sees proper
# typed values rather than escaped strings.  Failures are silently ignored.
# ---------------------------------------------------------------------------
function script:Expand-MetadataJsonStrings {
    param([object]$Meta)
    if ($null -eq $Meta -or $Meta -isnot [PSCustomObject]) { return }
    foreach ($prop in @($Meta.PSObject.Properties.Name)) {
        if ([string]::IsNullOrWhiteSpace([string]$prop)) { continue }
        $val = $Meta.$prop
        if ($null -eq $val -or ($val -is [string] -and $val.Length -eq 0)) {
            # Prune null and empty-string metadata fields.
            $Meta.PSObject.Properties.Remove($prop) | Out-Null
            continue
        }
        # Remove ExifTool diagnostic fields — never real EXIF data.
        if ($prop -eq 'Warning') {
            $Meta.PSObject.Properties.Remove($prop) | Out-Null
            continue
        }
        # Only attempt JSON parsing on strings that look like JSON objects or arrays.
        # Objects must start with {" or {{ (quoted key, or double-brace CapCut wrapping).
        # Arrays must have a JSON-ish second character (", {, [, digit, t/f/n/-).
        $looksLikeJson = $val -is [string] -and $val.Length -gt 1 -and (
            ($val[0] -eq '{' -and ($val[1] -eq '"' -or $val[1] -eq '{')) -or
            ($val[0] -eq '[' -and ($val[1] -eq '"' -or $val[1] -eq '{' -or $val[1] -eq '[' -or
                $val[1] -eq 't' -or $val[1] -eq 'f' -or $val[1] -eq 'n' -or $val[1] -eq '-' -or
                [char]::IsDigit($val[1])))
        )
        if ($looksLikeJson) {
            $parsed = $null
            try { $parsed = $val | ConvertFrom-Json -ErrorAction Stop } catch { Write-Verbose "JSON parse failed for value: $($_.Exception.Message)" }
            # If direct parse failed and it starts with '{', the value may be concatenated
            # JSON objects (e.g. CapCut Software: {"a":"1"},{"b":"2"},{"c":"3"}).
            # Some ExifTool versions also wrap the concatenation in an extra outer brace:
            # {{"a":"1"},{"b":"2"}} — strip the outer layer before trying.
            if ($null -eq $parsed -and $val[0] -eq '{') {
                $inner = if ($val.Length -gt 3 -and $val[0] -eq '{' -and $val[1] -eq '{' -and $val[-1] -eq '}' -and $val[-2] -eq '}') {
                    $val.Substring(1, $val.Length - 2)
                }
                else { $val }
                try {
                    $arr = "[$inner]" | ConvertFrom-Json -ErrorAction Stop
                    if ($arr -is [System.Array]) {
                        $merged = [PSCustomObject]@{}
                        foreach ($item in $arr) {
                            if ($item -is [PSCustomObject]) {
                                foreach ($kv in $item.PSObject.Properties) {
                                    $merged | Add-Member -NotePropertyName $kv.Name -NotePropertyValue $kv.Value -Force
                                }
                            }
                        }
                        $parsed = $merged
                    }
                }
                catch { Write-Verbose "JSON merge parse failed: $($_.Exception.Message)" }
            }
            if ($null -ne $parsed) { $Meta.$prop = $parsed }
        }
    }
}

# ---------------------------------------------------------------------------
# Expand-MetadataJsonNodeStrings — JsonNode equivalent of Expand-MetadataJsonStrings.
# Operates on a JsonObject (originalMeta / updatedMeta) already parsed from JSON:
#   - removes null and empty-string properties
#   - removes ExifTool 'Warning' diagnostic field
#   - parses string properties that look like JSON objects/arrays in-place
# Used by Format-BatchJsonNode so the write path never round-trips through PSObjects.
# ---------------------------------------------------------------------------
function script:Expand-MetadataJsonNodeStrings {
    param([System.Text.Json.Nodes.JsonObject]$Meta)
    if ($null -eq $Meta) { return }

    $toRemove = [System.Collections.Generic.List[string]]::new()
    $toExpand = [System.Collections.Generic.List[string]]::new()

    foreach ($kv in $Meta) {
        $v = $kv.Value
        if ($null -eq $v) { $toRemove.Add($kv.Key); continue }
        if ($kv.Key -eq 'Warning') { $toRemove.Add($kv.Key); continue }
        if ($v.GetValueKind() -eq [System.Text.Json.JsonValueKind]::String) {
            $s = $v.GetValue[string]()
            if ($s.Length -eq 0) { $toRemove.Add($kv.Key); continue }
            # Only flag for expansion if the string looks like JSON (not e.g. {key=value}).
            if ($s.Length -gt 1 -and (
                    ($s[0] -eq '{' -and ($s[1] -eq '"' -or $s[1] -eq '{')) -or
                    ($s[0] -eq '[' -and ($s[1] -eq '"' -or $s[1] -eq '{' -or $s[1] -eq '[' -or
                        $s[1] -eq 't' -or $s[1] -eq 'f' -or $s[1] -eq 'n' -or $s[1] -eq '-' -or
                        [char]::IsDigit($s[1])))
                )) {
                $toExpand.Add($kv.Key)
            }
        }
    }

    foreach ($k in $toRemove) { [void]$Meta.Remove($k) }

    foreach ($k in $toExpand) {
        $s = $Meta[$k].GetValue[string]()
        $parsed = $null
        try { $parsed = [System.Text.Json.Nodes.JsonNode]::Parse($s) }
        catch { Write-Verbose "BatchJson: JsonNode parse failed for key '$k': $($_.Exception.Message)" }

        # Handle concatenated JSON objects (e.g. CapCut Software field):
        #   {"a":"1"},{"b":"2"} or {{"a":"1"},{"b":"2"}}
        if ($null -eq $parsed -and $s[0] -eq '{') {
            $inner = if ($s.Length -gt 3 -and $s[0] -eq '{' -and $s[1] -eq '{' -and $s[-1] -eq '}' -and $s[-2] -eq '}') {
                $s.Substring(1, $s.Length - 2)
            }
            else { $s }
            try {
                $arr = [System.Text.Json.Nodes.JsonNode]::Parse("[$inner]")
                if ($null -ne $arr -and $arr.GetValueKind() -eq [System.Text.Json.JsonValueKind]::Array) {
                    $merged = [System.Text.Json.Nodes.JsonObject]::new()
                    foreach ($item in ([System.Text.Json.Nodes.JsonArray]$arr)) {
                        if ($null -eq $item -or $item.GetValueKind() -ne [System.Text.Json.JsonValueKind]::Object) { continue }
                        foreach ($kv2 in ([System.Text.Json.Nodes.JsonObject]$item)) {
                            if ($null -ne $kv2.Value) {
                                # Deep-clone via JSON round-trip to avoid "already has a parent" error.
                                try {
                                    $rawJson = $kv2.Value.ToJsonString()
                                }
                                catch {
                                    $rawJson = $kv2.Value.ToString()
                                }
                                $merged[$kv2.Key] = [System.Text.Json.Nodes.JsonNode]::Parse($rawJson)
                            }
                        }
                    }
                    $parsed = $merged
                }
            }
            catch { Write-Verbose "JSON merge parse failed: $($_.Exception.Message)" }
        }
        if ($null -ne $parsed) { $Meta[$k] = $parsed }
    }
}

# ---------------------------------------------------------------------------
# Find-BatchJson — locates the canonical MediaProcessing-Batch.json in $Path.
# If the fixed-name file does not exist, promotes the newest GUID-named batch
# (MediaProcessing-Batch_<guid>.json) to the canonical name and removes extras.
# Returns the canonical path when found, $null otherwise.
# ---------------------------------------------------------------------------
function Find-BatchJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    # If $Path is a file, use its parent directory
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $Path = Split-Path -Parent $Path
    }
    $canonical = Join-Path $Path 'MediaProcessing-Batch.json'
    if (Test-Path -LiteralPath $canonical) { return $canonical }
    $guids = @(Get-ChildItem -LiteralPath $Path -Filter 'MediaProcessing-Batch_*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($guids.Count -eq 0) { return $null }
    # Debug output for diagnosis
    $srcResolved = (Resolve-Path -LiteralPath $guids[0].FullName).ProviderPath
    $dstResolved = $null
    try { $dstResolved = (Resolve-Path -LiteralPath $canonical -ErrorAction Stop).ProviderPath } catch { $dstResolved = $null }
    Write-Verbose ("Find-BatchJson: srcResolved='{0}', dstResolved='{1}'" -f $srcResolved, $dstResolved)
    $shouldMove = $true
    if ($dstResolved) {
        if ($srcResolved -eq $dstResolved) {
            Write-Verbose 'Find-BatchJson: Source and destination are the same after normalization. Skipping Move-Item.'
            $shouldMove = $false
        }
    }
    else {
        # Destination does not exist yet; check if file names are the same
        $srcName = [System.IO.Path]::GetFileName($srcResolved)
        $dstName = [System.IO.Path]::GetFileName($canonical)
        if ($srcName -eq $dstName) {
            Write-Verbose 'Find-BatchJson: Destination does not exist but source and dest names are the same. Skipping Move-Item.'
            $shouldMove = $false
        }
    }
    if ($shouldMove) {
        Write-Verbose ("Find-BatchJson: Moving '{0}' to '{1}'" -f $guids[0].FullName, $canonical)
        try {
            Move-Item -LiteralPath $guids[0].FullName -Destination $canonical -Force -ErrorAction Stop
        }
        catch {
            Write-Warning ('Find-BatchJson: Move-Item failed: {0}' -f $_.Exception.Message)
            # Fallback: try copy+delete if move fails (e.g., cross-device)
            try {
                Copy-Item -LiteralPath $guids[0].FullName -Destination $canonical -Force -ErrorAction Stop
                Remove-Item -LiteralPath $guids[0].FullName -Force -ErrorAction Stop
                Write-Verbose 'Find-BatchJson: Fallback copy+delete succeeded.'
            }
            catch {
                Write-Warning ('Find-BatchJson: Fallback copy+delete also failed: {0}' -f $_.Exception.Message)
            }
        }
    }
    for ($i = 1; $i -lt $guids.Count; $i++) { Remove-Item -LiteralPath $guids[$i].FullName -Force -ErrorAction SilentlyContinue }
    return $canonical
}

# Sanitizes, migrates, and normalizes a batch object in-place before it is
# serialized.  Separated from Write-BatchJson so each function has one reason
# to change: this one owns the schema contract; Write-BatchJson owns I/O.
function script:Format-BatchObject {
    param([Parameter(Mandatory = $true)][object]$BatchObject)

    # Remove null top-level properties — keep well-known schema fields even when empty.
    $rootExempt = @('lastModifiedAt', 'generatedAt', 'sourcePath', 'schemaVersion', 'folders', 'logs', 'duplicatesFolder', 'hashAlgorithm', 'corruptFolder', 'settings', 'description')
    foreach ($p in @($BatchObject.PSObject.Properties.Name)) {
        if ($p -in $rootExempt) { continue }
        if ($null -eq $BatchObject.$p) { $BatchObject.PSObject.Properties.Remove($p) | Out-Null }
    }

    # Pipeline batches carry a slim logs pointer block.
    # Global settings batches own logging config and are identified by the presence
    # of 'pipelines'. If both pipelines and folders exist due to compatibility
    # migration, treat the object as a global batch and leave it alone.
    $__isPipelineBatch = ($BatchObject.PSObject.Properties.Name -contains 'folders') -and
                         -not ($BatchObject.PSObject.Properties.Name -contains 'pipelines')
    if ($__isPipelineBatch) {
        # Normalize top-level logs section (pointers to log and error JSON files only).
        if (-not ($BatchObject.PSObject.Properties.Name -contains 'logs') -or $null -eq $BatchObject.logs) {
            $BatchObject | Add-Member -NotePropertyName 'logs' -NotePropertyValue ([PSCustomObject]@{
                    logFile       = ''
                    errorJsonFile = ''
                }) -Force
        }
        else {
            $blo = $BatchObject.logs
            if (-not ($blo.PSObject.Properties.Name -contains 'logFile')) {
                $blo | Add-Member -NotePropertyName 'logFile' -NotePropertyValue '' -Force
            }
            if (-not ($blo.PSObject.Properties.Name -contains 'errorJsonFile')) {
                $blo | Add-Member -NotePropertyName 'errorJsonFile' -NotePropertyValue '' -Force
            }
        }
    }

    # Normalize folders[] entries.
    if ($BatchObject.folders -and ($BatchObject.folders -is [System.Collections.IEnumerable])) {
        foreach ($folder in $BatchObject.folders) {
            if ($null -eq $folder) { continue }
            # tempPath is a runtime-only field; never persisted.
            if ($folder.PSObject.Properties.Name -contains 'tempPath') { $folder.PSObject.Properties.Remove('tempPath') | Out-Null }

            if ($folder.files -and ($folder.files -is [System.Collections.IEnumerable])) {
                foreach ($f in $folder.files) {
                    if ($null -eq $f) { continue }
                    # Make corruptFolder relative when it is currently an absolute path.
                    if (($f.PSObject.Properties.Name -contains 'corruptFolder') -and $f.corruptFolder -and [System.IO.Path]::IsPathRooted($f.corruptFolder) -and $BatchObject.sourcePath) {
                        try {
                            $rel = Get-RelativePath -BasePath $BatchObject.sourcePath -TargetPath $f.corruptFolder
                            $f.corruptFolder = if ($rel -and $rel -ne '.') { $rel } else { $null }
                        }
                        catch { Write-Verbose "corruptFolder relativize failed: $($_.Exception.Message)" }
                    }
                    # Strip runtime-computed path fields (reconstituted at read time).
                    foreach ($rtnField in @('resolvedPath', 'folder')) {
                        if ($f.PSObject.Properties.Name -contains $rtnField) { $f.PSObject.Properties.Remove($rtnField) | Out-Null }
                    }
                    # Expand any escaped JSON strings in meta objects (catches files created before
                    # the expansion step was added, or batch files updated externally).
                    foreach ($mp in @('originalMeta', 'updatedMeta')) {
                        if ($f.PSObject.Properties.Name -contains $mp -and $null -ne $f.$mp) {
                            script:Expand-MetadataJsonStrings -Meta $f.$mp
                        }
                    }
                    # Drop null/empty/default props; keep sentinel fields that callers write to later.
                    $fileExempt = @('updatedMeta', 'originalFileName', 'steps', 'source')
                    foreach ($p in @($f.PSObject.Properties.Name)) {
                        if ($p -in $fileExempt) { continue }
                        $v = $f.$p
                        if ($null -eq $v -or
                            ($v -is [string] -and $v.Length -eq 0) -or
                            ($v -is [bool] -and -not $v) -or
                            ($v -is [System.Array] -and $v.Length -eq 0)) { $f.PSObject.Properties.Remove($p) | Out-Null }
                    }
                }
            }
        }
    }

    # Normalize all DateTime values to UTC ISO-8601 strings before serialization.
    Normalize-PsObjectDates -Obj $BatchObject
    if ($BatchObject.folders) {
        foreach ($folder in $BatchObject.folders) {
            if ($folder) {
                Normalize-PsObjectDates -Obj $folder
                if ($folder.files) { foreach ($f in $folder.files) { if ($f) { Normalize-PsObjectDates -Obj $f } } }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Format-BatchJsonNode — JsonNode equivalent of Format-BatchObject.
# Operates directly on the JsonNode tree produced by JsonNode.Parse(), so the
# write path never creates a PSObject clone via ConvertFrom-Json.
# Mutates $Node in-place: strips runtime fields, drops deprecated keys, applies
# migrations, prunes null/empty/false properties, and normalises logging defaults.
# ---------------------------------------------------------------------------
function script:Format-BatchJsonNode {
    param([Parameter(Mandatory = $true)][object]$Node)

    $node = $Node -as [System.Text.Json.Nodes.JsonNode]
    if ($null -eq $node) {
        if ($script:BatchSerializerAvailable) {
            try { $node = [BatchSerializer]::ConvertToJsonNode($Node, 0, 12) } catch { $node = $null }
        }
        if ($null -eq $node -and $Node -is [string]) {
            try { $node = [System.Text.Json.Nodes.JsonNode]::Parse($Node) } catch { $node = $null }
        }
    }

    $root = $node -as [System.Text.Json.Nodes.JsonObject]
    if ($null -eq $root) { return }

    # Remove null top-level properties (exempt well-known schema fields).
    $rootExempt = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@('lastModifiedAt', 'generatedAt', 'sourcePath', 'schemaVersion',
            'folders', 'logs', 'duplicatesFolder', 'hashAlgorithm', 'corruptFolder', 'settings', 'description'),
        [System.StringComparer]::OrdinalIgnoreCase)
    $toRemove = [System.Collections.Generic.List[string]]::new()
    foreach ($kv in $root) {
        if ($rootExempt.Contains($kv.Key)) { continue }
        if ($null -eq $kv.Value) { $toRemove.Add($kv.Key) }
    }
    foreach ($k in $toRemove) { [void]$root.Remove($k) }

    # Pipeline batches carry a slim logs pointer block.
    # Global settings batches own logging config and are identified by the presence
    # of 'pipelines'. If both pipelines and folders exist due to compatibility
    # migration, treat the object as a global batch and leave it alone.
    $__foldersNode = $root['folders']
    $__isPipelineBatch = ($null -ne $__foldersNode) -and ($null -eq $root['pipelines'])
    if ($__isPipelineBatch) {
        # Normalize logs section (pointers to log and error JSON files only).
        $logsNode = $root['logs']
        if ($null -eq $logsNode) {
            $logsObj = [System.Text.Json.Nodes.JsonObject]::new()
            $logsObj['logFile'] = [System.Text.Json.Nodes.JsonValue]::Create('')
            $logsObj['errorJsonFile'] = [System.Text.Json.Nodes.JsonValue]::Create('')
            $root['logs'] = $logsObj
        }
        else {
            $logsObj = $logsNode -as [System.Text.Json.Nodes.JsonObject]
            if ($null -ne $logsObj) {
                if (-not $logsObj.ContainsKey('logFile')) {
                    $logsObj['logFile'] = [System.Text.Json.Nodes.JsonValue]::Create('')
                }
                if (-not $logsObj.ContainsKey('errorJsonFile')) {
                    $logsObj['errorJsonFile'] = [System.Text.Json.Nodes.JsonValue]::Create('')
                }
            }
        }
    }

    # Source path string, used for corruptFolder relativization.
    $spNode = $root['sourcePath']
    $srcPath = if ($null -ne $spNode -and $spNode.GetValueKind() -eq [System.Text.Json.JsonValueKind]::String) {
        $spNode.GetValue[string]()
    }
    else { $null }

    # Sentinel file fields that must never be dropped even when null/empty.
    $fileExempt = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@('updatedMeta', 'originalFileName', 'steps', 'source'),
        [System.StringComparer]::OrdinalIgnoreCase)

    $foldersNode = $root['folders']
    if ($null -eq $foldersNode) { return }
    $foldersArr = $foldersNode -as [System.Text.Json.Nodes.JsonArray]
    if ($null -eq $foldersArr) { return }

    foreach ($folderNode in $foldersArr) {
        if ($null -eq $folderNode) { continue }
        $folder = $folderNode -as [System.Text.Json.Nodes.JsonObject]
        if ($null -eq $folder) { continue }

        [void]$folder.Remove('tempPath')

        $filesNode = $folder['files']
        if ($null -eq $filesNode) { continue }
        $filesArr = $filesNode -as [System.Text.Json.Nodes.JsonArray]
        if ($null -eq $filesArr) { continue }

        foreach ($fileNode in $filesArr) {
            if ($null -eq $fileNode) { continue }
            $f = $fileNode -as [System.Text.Json.Nodes.JsonObject]
            if ($null -eq $f) { continue }

            # Make corruptFolder relative when it is currently an absolute path.
            $cfNode = $f['corruptFolder']
            if ($null -ne $cfNode -and $cfNode.GetValueKind() -eq [System.Text.Json.JsonValueKind]::String -and
                -not [string]::IsNullOrWhiteSpace($srcPath)) {
                $cf = $cfNode.GetValue[string]()
                if ([System.IO.Path]::IsPathRooted($cf)) {
                    try {
                        $rel = Get-RelativePath -BasePath $srcPath -TargetPath $cf
                        $f['corruptFolder'] = if ($rel -and $rel -ne '.') {
                            [System.Text.Json.Nodes.JsonValue]::Create($rel)
                        }
                        else { $null }
                    }
                    catch { Write-Verbose "corruptFolder relativize failed: $($_.Exception.Message)" }
                }
            }

            # Strip runtime-only fields (reconstituted at read time from folder + originalFileName).
            [void]$f.Remove('resolvedPath')
            [void]$f.Remove('folder')

            # Expand any escaped JSON strings in metadata objects.
            foreach ($mp in @('originalMeta', 'updatedMeta')) {
                $metaNode = $f[$mp]
                if ($null -ne $metaNode -and $metaNode.GetValueKind() -eq [System.Text.Json.JsonValueKind]::Object) {
                    script:Expand-MetadataJsonNodeStrings -Meta ($metaNode -as [System.Text.Json.Nodes.JsonObject])
                }
            }

            # Drop null/empty-string/false/empty-array props; keep sentinel fields.
            $toRemoveFile = [System.Collections.Generic.List[string]]::new()
            foreach ($kv in $f) {
                if ($fileExempt.Contains($kv.Key)) { continue }
                $v = $kv.Value
                if ($null -eq $v) { $toRemoveFile.Add($kv.Key); continue }
                $kind = $v.GetValueKind()
                if ($kind -eq [System.Text.Json.JsonValueKind]::False) {
                    $toRemoveFile.Add($kv.Key)
                }
                elseif ($kind -eq [System.Text.Json.JsonValueKind]::String -and $v.GetValue[string]().Length -eq 0) {
                    $toRemoveFile.Add($kv.Key)
                }
                elseif ($kind -eq [System.Text.Json.JsonValueKind]::Array -and ($v -as [System.Text.Json.Nodes.JsonArray]).Count -eq 0) {
                    $toRemoveFile.Add($kv.Key)
                }
            }
            foreach ($k in $toRemoveFile) { [void]$f.Remove($k) }
        }
    }
}

# ---------------------------------------------------------------------------
# BatchSerializer — on first call, compiles a C# helper that walks a
# PSCustomObject tree and builds a JsonNode tree directly, with no intermediate
# JSON string.  This replaces the ConvertTo-Json + JsonNode.Parse() roundtrip
# in Write-BatchJson with a single allocation-free .NET pass (~2-5x faster
# for large batches).
# ---------------------------------------------------------------------------
function script:Initialize-BatchSerializer {
    if ($script:BatchSerializerAvailable) { return $true }

    # Check whether BatchSerializer was already compiled in this AppDomain
    # (e.g. from a previous module load in the same session).
    $alreadyExists = [System.AppDomain]::CurrentDomain.GetAssemblies() | ForEach-Object {
        try { $_.GetType('BatchSerializer', $false, $false) } catch { $null }
    } | Where-Object { $null -ne $_ } | Select-Object -First 1
    if ($null -ne $alreadyExists) { $script:BatchSerializerAvailable = $true; return $true }

    $src = @'
using System;
using System.Collections;
using System.Management.Automation;
using System.Text.Json.Nodes;

public static class BatchSerializer {
    public static JsonNode ConvertToJsonNode(object value, int depth, int maxDepth) {
        if (value == null || depth > maxDepth) return null;

        PSObject ps  = value as PSObject;
        object   raw = ps != null ? ps.BaseObject : value;

        if (raw is string  s)   return JsonValue.Create(s);
        if (raw is bool    b)   return JsonValue.Create(b);
        if (raw is int     i)   return JsonValue.Create(i);
        if (raw is long    l)   return JsonValue.Create(l);
        if (raw is double  d)   return JsonValue.Create(d);
        if (raw is float   f)   return JsonValue.Create((double)f);
        if (raw is decimal dc)  return JsonValue.Create((double)dc);
        if (raw is DateTime dt) return JsonValue.Create(ConvertToLocalIso(dt));

        if (raw is IDictionary dict) {
            var obj = new JsonObject();
            foreach (DictionaryEntry kv in dict)
                obj[kv.Key.ToString()] = ConvertToJsonNode(kv.Value, depth + 1, maxDepth);
            return obj;
        }

        if (raw is IEnumerable && !(raw is string)) {
            var arr = new JsonArray();
            foreach (var item in (IEnumerable)raw) arr.Add(ConvertToJsonNode(item, depth + 1, maxDepth));
            return arr;
        }

        var psObj = (raw as PSObject) ?? ps;
        if (psObj != null) {
            var obj = new JsonObject();
            foreach (PSPropertyInfo prop in psObj.Properties) {
                if (!prop.IsGettable) continue;
                try { obj[prop.Name] = ConvertToJsonNode(prop.Value, depth + 1, maxDepth); }
                catch { Write-Verbose "BatchJson: ConvertToJsonNode failed for property '$($prop.Name)': $($_.Exception.Message)" }
            }
            return obj;
        }

        return raw != null ? JsonValue.Create(raw.ToString()) : null;
    }

    private static string ConvertToLocalIso(DateTime dt) {
        var local = dt.Kind == DateTimeKind.Utc ? dt.ToLocalTime() : dt;
        var offset = TimeZoneInfo.Local.GetUtcOffset(local);
        return local.ToString("yyyy-MM-ddTHH:mm:ss") + offset.ToString("zzz");
    }
}
'@

    try {
        Add-Type -TypeDefinition $src -ReferencedAssemblies @(
            [System.Management.Automation.PSObject].Assembly.Location,
            [System.Text.Json.Nodes.JsonNode].Assembly.Location
        ) -ErrorAction Stop
        $script:BatchSerializerAvailable = $true
        Write-Verbose 'BatchJson: BatchSerializer compiled'
        return $true
    }
    catch {
        Write-Verbose "BatchJson: BatchSerializer compile failed: $($_.Exception.Message)"
        return $false
    }
}

function script:ThrowIfMediaPipelineBatchTarget {
    param([Parameter(Mandatory = $true)][string]$Path)

    $fileName = [System.IO.Path]::GetFileName($Path)
    if (-not $fileName -or $fileName -ne 'MediaProcessing-Batch.json') { return }

    $parentDir = [System.IO.Path]::GetDirectoryName($Path)
    if (-not $parentDir) { return }

    $subdir = [System.IO.Path]::GetFileName($parentDir)
    $mediaDir = [System.IO.Path]::GetDirectoryName($parentDir)
    if (-not $subdir -or -not $mediaDir) { return }
    if ([System.IO.Path]::GetFileName($mediaDir) -ne 'media') { return }

    $isPipelineSubdir = $false
    if ($null -ne $script:PipelineSubdirMap) {
        $isPipelineSubdir = $script:PipelineSubdirMap.Values -contains $subdir
    }
    if (-not $isPipelineSubdir) { return }

    $candidateRoot = [System.IO.Path]::GetDirectoryName($mediaDir)
    if (-not $candidateRoot) { return }
    $batchSibling = Join-Path $candidateRoot 'batches'
    $sourceSibling = Join-Path $candidateRoot 'source'
    $logSibling = Join-Path $candidateRoot 'logs'
    if (-not (Test-Path -LiteralPath $batchSibling -PathType Container -ErrorAction SilentlyContinue) -and
        -not (Test-Path -LiteralPath $sourceSibling -PathType Container -ErrorAction SilentlyContinue) -and
        -not (Test-Path -LiteralPath $logSibling -PathType Container -ErrorAction SilentlyContinue)) {
        return
    }

    throw "Write-BatchJson: refusing to write '$Path' directly into a pipeline media output folder. Use the pipeline batch path under the DestDir root instead."
}

function Write-BatchJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$BatchObject,
        [Parameter(Mandatory = $true)][string]$Path
    )

    # Protect against writing the global batch file into a flat media output folder.
    try { script:ThrowIfMediaPipelineBatchTarget -Path $Path } catch { throw }

    # Ensure the target directory exists before writing the batch JSON.
    $batchDir = Split-Path -Path $Path -Parent
    if (-not [string]::IsNullOrWhiteSpace($batchDir) -and -not (Test-Path -LiteralPath $batchDir)) {
        New-Item -Path $batchDir -ItemType Directory -Force | Out-Null
    }

    # Stamp last-modified time.
    $BatchObject | Add-Member -NotePropertyName 'lastModifiedAt' -NotePropertyValue (script:Get-BatchLocalTimestamp) -Force

    # Use GetFullPath (not Resolve-Path) so the cache key is stable even before
    # the file exists on disk (e.g. during the first write from Get-FileListBatch).
    $resolvedKey = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant()

    # Cache the LIVE object BEFORE Format-BatchObject strips runtime fields
    # (resolvedPath, folder). Callers that hold a reference to $BatchObject
    # continue to see those fields; subsequent Read-BatchJson cache hits also
    # return the object with runtime fields intact.
    if ($script:BatchCacheEnabled) {
        if ($script:BatchCache.Contains($resolvedKey)) {
            $script:BatchCache[$resolvedKey].Batch = $BatchObject
            $script:BatchCache[$resolvedKey].Dirty = $true
        } else {
            $script:BatchCache[$resolvedKey] = [PSCustomObject]@{ Batch = $BatchObject; Dirty = $true }
        }
    }

    # Build a disk-ready JsonNode tree from the live PSCustomObject.
    # BatchSerializer.ConvertToJsonNode walks PS properties and creates JsonNode
    # objects directly — no intermediate JSON string, no JsonNode.Parse() pass.
    # Falls back to ConvertTo-Json -Compress + JsonNode.Parse() if C# compile fails.
    # NOTE: do NOT use $diskNode = if (...) { ... } — JsonObject implements IEnumerable
    # and would be unrolled by the PS pipeline into an Object[].
    if (script:Initialize-BatchSerializer) {
        $diskNode = [BatchSerializer]::ConvertToJsonNode($BatchObject, 0, 12)
        if ($diskNode -isnot [System.Text.Json.Nodes.JsonNode]) {
            try {
                $diskNode = [System.Text.Json.Nodes.JsonNode]::Parse(($BatchObject | ConvertTo-Json -Depth 12 -Compress))
            }
            catch {
                throw
            }
        }
    }
    else {
        $diskNode = [System.Text.Json.Nodes.JsonNode]::Parse(($BatchObject | ConvertTo-Json -Depth 12 -Compress))
    }
    script:Format-BatchJsonNode -Node $diskNode

    if (-not $script:BatchCacheEnabled) {
        # Synchronous path (test mode / cache disabled): write immediately.
        $tmp = "$Path.tmp"
        try {
            $json = $diskNode.ToJsonString($script:BatchJsonWriteOpts)
        }
        catch {
            Write-Verbose "Write-BatchJson: ToJsonString failed; falling back to ConvertTo-Json: $($_.Exception.Message)"
            $json = ($BatchObject | ConvertTo-Json -Depth 12 -Compress)
        }
        $json | Out-File -FilePath $tmp -Encoding UTF8 -Force
        Move-Item -LiteralPath $tmp -Destination $Path -Force
        Write-Verbose "Write-BatchJson wrote batch to '$Path' (sync)"
        return (Resolve-Path -LiteralPath $Path).Path
    }

    # Async path: if a job is already in flight, set Dirty and return immediately (coalescing).
    # The running job checks Dirty on completion and re-queues with the latest batch.
    if ($null -ne $script:BatchWriteJobs[$resolvedKey]) {
        Write-Verbose "Write-BatchJson: job in flight for '$Path' — coalescing write"
        return $Path
    }

    # No job in flight — serialize and launch.
    try {
        $batchJson = $diskNode.ToJsonString($script:BatchJsonWriteOpts)
    }
    catch {
        Write-Verbose "Write-BatchJson: async ToJsonString failed; falling back to ConvertTo-Json: $($_.Exception.Message)"
        $batchJson = ($BatchObject | ConvertTo-Json -Depth 12 -Compress)
    }
    $batchTarget = $Path
    $script:BatchWriteJobs[$resolvedKey] = Start-ThreadJob -ScriptBlock {
        $tmp = "$($using:batchTarget).tmp"
        [System.IO.File]::WriteAllText($tmp, $using:batchJson, [System.Text.Encoding]::UTF8)
        Move-Item -LiteralPath $tmp -Destination $using:batchTarget -Force
    }

    Write-Verbose "Write-BatchJson queued async write for '$Path'"
    return $Path
}

function Wait-PendingBatchWrite {
    <#
    .SYNOPSIS
      Blocks until any in-flight async batch write for the given path completes.
    .DESCRIPTION
      Called automatically by Read-BatchJson and Write-BatchJson.  Also safe to
      call explicitly before tearing down a temp directory.  When a write arrives
      while a job is running (Dirty = $true), drains the current job then
      re-serializes and re-queues the latest in-memory batch before returning.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $key = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant()

    # Loop: after draining a job, re-queue if Dirty was set during the write.
    while ($true) {
        $job = $script:BatchWriteJobs[$key]
        if ($null -eq $job) { break }

        try {
            Wait-Job -Job $job -ErrorAction SilentlyContinue | Out-Null
            if ($job.State -eq 'Failed') {
                $reason = try { $job.ChildJobs[0].JobStateInfo.Reason } catch { 'unknown' }
                Write-Verbose "Wait-PendingBatchWrite: async write failed for '$Path': $reason"
            }
        }
        finally {
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            $script:BatchWriteJobs[$key] = $null
        }

        # Check if a new write arrived while the job was running (Dirty flag).
        $cacheEntry = if ($script:BatchCache.Contains($key)) { $script:BatchCache[$key] } else { $null }
        if ($null -ne $cacheEntry -and $cacheEntry.Dirty -and $script:BatchCacheEnabled) {
            # Re-serialize the latest in-memory batch and launch a new job.
            $latestBatch = $cacheEntry.Batch
            $cacheEntry.Dirty = $false
            try {
                $latestJson = if (script:Initialize-BatchSerializer) {
                    $node = [BatchSerializer]::ConvertToJsonNode($latestBatch, 0, 12)
                    script:Format-BatchJsonNode -Node $node
                    $node.ToJsonString($script:BatchJsonWriteOpts)
                } else {
                    $latestBatch | ConvertTo-Json -Depth 12 -Compress
                }
            } catch {
                $latestJson = $latestBatch | ConvertTo-Json -Depth 12 -Compress
            }
            $batchTarget = $Path
            $script:BatchWriteJobs[$key] = Start-ThreadJob -ScriptBlock {
                $tmp = "$($using:batchTarget).tmp"
                [System.IO.File]::WriteAllText($tmp, $using:latestJson, [System.Text.Encoding]::UTF8)
                Move-Item -LiteralPath $tmp -Destination $using:batchTarget -Force
            }
            # Loop again to wait for the re-queued job.
        } else {
            # Nothing dirty — we're done.
            if ($null -ne $cacheEntry) { $cacheEntry.Dirty = $false }
            break
        }
    }
}

function Clear-BatchCache {
    <#
    .SYNOPSIS
      Drains any pending async writes and clears the in-memory batch cache.
    .DESCRIPTION
      Accepts an optional -Path to clear a single entry, or clears all entries
      when no path is given.  Tests call this in AfterEach to prevent state
      leakage across test cases.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $false)][string]$Path = '')

    if ($Path) {
        $key = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant()
        Wait-PendingBatchWrite -Path $Path
        $script:BatchCache.Remove($key)
        $script:BatchWriteJobs.Remove($key)
    }
    else {
        foreach ($k in @($script:BatchWriteJobs.Keys)) {
            if ($script:BatchWriteJobs[$k]) { Wait-PendingBatchWrite -Path $k }
        }
        $script:BatchCache.Clear()
        $script:BatchWriteJobs.Clear()
    }
}

function Read-BatchJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        # When set, corrupt records are included in the returned file lists.
        # By default corrupt records are silently excluded so that all
        # downstream consumers automatically skip damaged files.
        [Parameter(Mandatory = $false)][switch]$IncludeCorrupt,
        # When set, duplicate records are included in the returned file lists.
        # By default duplicate records are silently excluded so downstream consumers
        # automatically skip files that have already been moved to the Duplicates folder.
        [Parameter(Mandatory = $false)][switch]$IncludeDuplicates
    )

    # Cache hit: return the live in-memory batch object directly, draining any
    # in-flight async write first so the caller never sees a stale state.
    # Use GetFullPath (not Resolve-Path) so a cache-hit works even when the file
    # has been deleted from disk (the batch lives in memory only at that point).
    if ($script:BatchCacheEnabled) {
        $key = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant()
        if ($script:BatchCache.Contains($key)) {
            Wait-PendingBatchWrite -Path $key
            Write-Verbose "Read-BatchJson: cache hit for '$Path'"
            return $script:BatchCache[$key].Batch
        }
    }

    if (-not (Test-Path -LiteralPath $Path)) { throw "Batch JSON path '$Path' not found." }
    $txt = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    $batch = $txt | ConvertFrom-Json

    $sourcePath = $batch.sourcePath

    # Legacy v1 flat files[] batches are no longer supported.
    if ($batch.PSObject.Properties.Name -contains 'files' -and -not ($batch.PSObject.Properties.Name -contains 'folders')) {
        throw "Read-BatchJson: legacy v1 batch format (flat files[]) is no longer supported. Regenerate the batch using Get-FileListBatch."
    }

    # Ensure top-level virusScanResults section exists (migration guard for batches created before scan support).
    if (-not ($batch.PSObject.Properties.Name -contains 'virusScanResults') -or $null -eq $batch.virusScanResults) {
        $batch | Add-Member -NotePropertyName 'virusScanResults' -NotePropertyValue ([System.Collections.ArrayList]::new()) -Force
    }
    elseif ($batch.virusScanResults -isnot [System.Collections.ArrayList]) {
        # JSON deserialised as fixed array — wrap in ArrayList so callers can .Add()
        $vsr = [System.Collections.ArrayList]::new()
        foreach ($entry in @($batch.virusScanResults)) { if ($null -ne $entry) { [void]$vsr.Add($entry) } }
        $batch | Add-Member -NotePropertyName 'virusScanResults' -NotePropertyValue $vsr -Force
    }

    # Ensure top-level logs section exists on pipeline batches (have 'folders').
    # Global settings batches (have 'pipelines', no 'folders') are left untouched.
    if ($batch.PSObject.Properties.Name -contains 'folders') {
        if (-not ($batch.PSObject.Properties.Name -contains 'logs') -or $null -eq $batch.logs) {
            $batch | Add-Member -NotePropertyName 'logs' -NotePropertyValue ([PSCustomObject]@{
                    logFile       = ''
                    errorJsonFile = ''
                }) -Force
        }
        else {
            $batchLogs = $batch.logs
            if (-not ($batchLogs.PSObject.Properties.Name -contains 'logFile')) {
                $batchLogs | Add-Member -NotePropertyName 'logFile' -NotePropertyValue '' -Force
            }
            if (-not ($batchLogs.PSObject.Properties.Name -contains 'errorJsonFile')) {
                $batchLogs | Add-Member -NotePropertyName 'errorJsonFile' -NotePropertyValue '' -Force
            }
        }
    }

    foreach ($folder in $batch.folders) {
        if ($null -eq $folder) { continue }
        # Inject runtime-only tempPath; never persisted to disk.
        $folder | Add-Member -NotePropertyName 'tempPath' -NotePropertyValue $null -Force

        foreach ($f in $folder.files) {
            if ($null -eq $f) { continue }
            $props = $f.PSObject.Properties.Name

            # ---- status → steps migration -----------------------------------
            if ($props -contains 'status') {
                $existingSteps = if (($props -contains 'steps') -and $f.steps) {
                    if ($f.steps -is [array]) { @($f.steps | Where-Object { $_ }) } else { @($f.steps -split ',' | Where-Object { $_ }) }
                }
                else { @() }
                if ($f.status -eq 'fixed' -and $existingSteps -notcontains 'repaired') {
                    $existingSteps = $existingSteps + 'repaired'
                }
                $f | Add-Member -NotePropertyName 'steps' -NotePropertyValue ($existingSteps -join ',') -Force
                $f.PSObject.Properties.Remove('status') | Out-Null
                $props = $f.PSObject.Properties.Name
            }
            elseif ($props -notcontains 'steps') {
                $f | Add-Member -NotePropertyName 'steps' -NotePropertyValue '' -Force
                $props = $f.PSObject.Properties.Name
            }
            elseif ($f.steps -is [array]) {
                # migrate old array-format steps to CSV string
                $f | Add-Member -NotePropertyName 'steps' -NotePropertyValue ($f.steps -join ',') -Force
            }

            # ---- ensure originalFileName present ----------------------------
            if (-not ($props -contains 'originalFileName') -and ($props -contains 'resolvedPath') -and $f.resolvedPath) {
                $f | Add-Member -NotePropertyName 'originalFileName' -NotePropertyValue ([System.IO.Path]::GetFileName($f.resolvedPath)) -Force
                $props = $f.PSObject.Properties.Name
            }

            # ---- normalize batch record defaults -----------------------------
            if (-not ($props -contains 'corrupt')) {
                $f | Add-Member -NotePropertyName 'corrupt' -NotePropertyValue $false -Force
                $props = $f.PSObject.Properties.Name
            }
            if (-not ($props -contains 'duplicate')) {
                $f | Add-Member -NotePropertyName 'duplicate' -NotePropertyValue $false -Force
                $props = $f.PSObject.Properties.Name
            }
            if (-not ($props -contains 'pendingMeta')) {
                $f | Add-Member -NotePropertyName 'pendingMeta' -NotePropertyValue $null -Force
                $props = $f.PSObject.Properties.Name
            }

            # ---- expand escaped JSON strings in metadata objects ------------
            foreach ($metaProp in @('originalMeta', 'updatedMeta')) {
                if ($f.PSObject.Properties.Name -contains $metaProp -and $null -ne $f.$metaProp) {
                    script:Expand-MetadataJsonStrings -Meta $f.$metaProp
                }
            }

            # ---- reconstitute resolvedPath from portable fields -------------
            $currentName = if ($props -contains 'updatedFileName') { $f.updatedFileName } else { $f.originalFileName }
            $currentRelFolder = if ($props -contains 'updatedFolder' -and $f.updatedFolder) { $f.updatedFolder }
            elseif ($folder.relativePath -and $folder.relativePath -ne '.') { $folder.relativePath }
            else { $null }
            $reconstituted = $null
            if ($currentName -and $sourcePath) {
                # Use Path::Combine (pure string) instead of Join-Path so that a stale
                # sourcePath referencing a RAM-disk drive that no longer exists does not
                # throw "Cannot find drive". The path is a string token at this point —
                # it is only resolved to a real file when the caller explicitly accesses it.
                $reconstituted = if ($currentRelFolder) {
                    [System.IO.Path]::Combine($sourcePath, $currentRelFolder, $currentName)
                }
                else { [System.IO.Path]::Combine($sourcePath, $currentName) }
            }
            $f | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $reconstituted -Force
            $folderValue = if ($reconstituted) { [System.IO.Path]::GetDirectoryName($reconstituted) } else { $null }
            $f | Add-Member -NotePropertyName 'folder' -NotePropertyValue $folderValue -Force
        }

        # Filter corrupt records per folder unless caller opts in.
        if (-not $IncludeCorrupt.IsPresent) {
            $folder | Add-Member -NotePropertyName 'files' `
                -NotePropertyValue @($folder.files | Where-Object { $null -ne $_ -and -not (($_.PSObject.Properties.Name -contains 'corrupt') -and $_.corrupt) }) -Force
        }
        # Filter duplicate records per folder unless caller opts in.
        if (-not $IncludeDuplicates.IsPresent) {
            $folder | Add-Member -NotePropertyName 'files' `
                -NotePropertyValue @($folder.files | Where-Object { $null -ne $_ -and -not (($_.PSObject.Properties.Name -contains 'duplicate') -and $_.duplicate) }) -Force
        }
    }

            # Populate the in-memory cache so subsequent reads in this session skip disk.
    if ($script:BatchCacheEnabled) {
        $cacheKey = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant()
        $script:BatchCache[$cacheKey] = [PSCustomObject]@{ Batch = $batch; Dirty = $false }
    }

    return $batch
}

function Validate-BatchSchema {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$BatchObject
    )

    if (-not $BatchObject.schemaVersion) { throw 'Batch JSON missing required property "schemaVersion"' }
    if (-not $BatchObject.folders -or -not ($BatchObject.folders -is [System.Array])) { throw 'Batch JSON missing required "folders" array' }
    return $true
}

function Get-FileListBatch {
    <#
    .SYNOPSIS
    Produces a MediaProcessing JSON batch from filesystem information (Phase 1 — no EXIF).
    .DESCRIPTION
    Scans the target folder and produces a batch JSON containing only filesystem-level fields
    (name, size, fileDate, fileType). EXIF metadata is NOT populated here. Call
    Read-BatchChunkMetadata on a chunk of records before processing steps that need metadata.
    .PARAMETER Path
      Folder to scan.
    .PARAMETER Extensions
      File extensions to include.
    .OUTPUTS
      System.String - path to generated JSON batch (always MediaProcessing-Batch.json in source folder)
    #>

    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string[]]$Extensions = @('jpg', 'jpeg', 'png', 'heic', 'dng', 'webp', 'mp4', 'mov'),
        [Parameter(Mandatory = $false)][string]$DestDir = $null,
        [Parameter(Mandatory = $false)][string]$Pipeline = $null,
        [Parameter(Mandatory = $false)][string]$OutputPath = $null,
        [Parameter(Mandatory = $false)][string]$Description = $null
    )


    Write-Verbose "Get-FileListBatch invoked for Path='$Path' DestDir='$DestDir' Pipeline='$Pipeline'"
    try { $base = (Resolve-Path -LiteralPath $Path).Path } catch { throw "Get-FileListBatch: could not resolve path '$Path': $($_.Exception.Message)" }
    Write-Verbose "Resolved base path: '$base'"

    # Promote / clean up any existing GUID-named batch before writing a new one (only if not using DestDir).
    if (-not $DestDir) { [void](Find-BatchJson -Path $base) }

    $outPath = Get-BatchOutputPath -SourceFolder $base -DestDir $DestDir -Pipeline $Pipeline -OutputPath $OutputPath

    $extSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($e in $Extensions) { [void]$extSet.Add($e.TrimStart('.')) }

    # Build the set of special folders to skip during the scan.
    # Always skip 'Corrupt' and 'Duplicates' by default; also check any existing batch
    # for a custom duplicatesFolder name configured by a prior Find-MediaDuplicates run.
    $skipFolders = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$skipFolders.Add('Corrupt')
    [void]$skipFolders.Add('Duplicates')
    if (Test-Path -LiteralPath $outPath) {
        try {
            $eb = Get-Content -Raw -LiteralPath $outPath | ConvertFrom-Json
            if ($eb.PSObject.Properties['duplicatesFolder'] -and $eb.duplicatesFolder) {
                [void]$skipFolders.Add([string]$eb.duplicatesFolder)
            }
            if ($eb.PSObject.Properties['corruptFolder'] -and $eb.corruptFolder) {
                [void]$skipFolders.Add([string]$eb.corruptFolder)
            }
        }
        catch { Write-Verbose "Get-FileListBatch: failed reading existing batch for skip-folder list: $($_.Exception.Message)" }
    }

    $byDir = [ordered]@{}
    $allFiles = Get-ChildItem -LiteralPath $base -Recurse -File -ErrorAction SilentlyContinue

    foreach ($fi in $allFiles) {
        $extLower = $fi.Extension.TrimStart('.').ToLower()
        if (-not $extSet.Contains($extLower)) { continue }

        $relFolder = Get-RelativePath -BasePath $base -TargetPath $fi.DirectoryName
        $relFolderKey = if ($relFolder -and $relFolder -ne '.') { $relFolder } else { '.' }

        # Skip files inside special quarantine subfolders (Corrupt, Duplicates, or custom names).
        $shouldSkip = $false
        foreach ($sf in $skipFolders) {
            if ($relFolderKey -imatch "(^|[\/\\])$([regex]::Escape($sf))([\/\\]|$)") { $shouldSkip = $true; break }
        }
        if ($shouldSkip) { continue }

        if (-not $byDir.Contains($relFolderKey)) { $byDir[$relFolderKey] = [System.Collections.ArrayList]::new() }

        $fileType = if ($extLower -in @('mp4', 'mov')) { 'video' } elseif ($extLower -in @('jpg', 'jpeg', 'png', 'heic', 'dng', 'webp')) { 'image' } else { 'other' }

        $record = [ordered]@{
            id               = [guid]::NewGuid().ToString()
            originalFileName = $fi.Name
            originalFolder   = if ($relFolderKey -ne '.') { $relFolderKey } else { $null }
            fileType         = $fileType
            fileSizeInKb     = [math]::Round($fi.Length / 1KB)
            originalFileDate = script:Format-IsoDate $fi.LastWriteTime
            updatedMeta      = $null
            steps            = ''
        }
        # Prune null/empty/default fields; keep sentinel fields.
        $sentinels = @('updatedMeta', 'originalFolder')
        foreach ($p in @($record.Keys)) {
            if ($p -in $sentinels) { continue }
            $v = $record[$p]
            if ($null -eq $v -or
                ($v -is [string] -and $v.Length -eq 0) -or
                ($v -is [bool] -and -not $v) -or
                ($v -is [System.Array] -and $v.Length -eq 0)) { $record.Remove($p) }
        }
        [void]$byDir[$relFolderKey].Add([PSCustomObject]$record)
    }

    $folders = [System.Collections.ArrayList]::new()
    foreach ($dirKey in $byDir.Keys) {
        Write-Verbose "Get-FileListBatch: dir='$dirKey' count=$($byDir[$dirKey].Count)"
        [void]$folders.Add([PSCustomObject]@{
                relativePath   = $dirKey
                mediaFileCount = $byDir[$dirKey].Count
                files          = $byDir[$dirKey].ToArray()
            })
    }

    $batchSettings = [PSCustomObject]@{}
    if (-not [string]::IsNullOrWhiteSpace($DestDir) -and (Get-Command -Name Get-GlobalSettings -ErrorAction SilentlyContinue)) {
        try {
            $globalSettings = Get-GlobalSettings -DestDir $DestDir
            if ($null -ne $globalSettings) {
                $cloneObject = {
                    param([object]$InputObject)
                    if ($null -eq $InputObject) { return $null }
                    try {
                        return ($InputObject | ConvertTo-Json -Depth 20 -Compress | ConvertFrom-Json)
                    }
                    catch {
                        return $InputObject
                    }
                }

                $settingsHash = [ordered]@{}

                if ($globalSettings.PSObject.Properties.Name -contains 'settings' -and $null -ne $globalSettings.settings) {
                    if ($globalSettings.settings.PSObject.Properties.Name -contains 'outputLayout') {
                        $settingsHash['outputLayout'] = $globalSettings.settings.outputLayout
                    }
                    if ($globalSettings.settings.PSObject.Properties.Name -contains 'buildSidecar') {
                        $settingsHash['buildSidecar'] = [bool]$globalSettings.settings.buildSidecar
                    }
                }
                elseif ($globalSettings.PSObject.Properties.Name -contains 'processing' -and $null -ne $globalSettings.processing) {
                    if ($globalSettings.processing.PSObject.Properties.Name -contains 'outputLayout') {
                        $settingsHash['outputLayout'] = $globalSettings.processing.outputLayout
                    }
                    if ($globalSettings.processing.PSObject.Properties.Name -contains 'buildSidecar') {
                        $settingsHash['buildSidecar'] = [bool]$globalSettings.processing.buildSidecar
                    }
                }

                if ($globalSettings.PSObject.Properties.Name -contains 'processing' -and $null -ne $globalSettings.processing) {
                    $settingsHash['processing'] = & $cloneObject $globalSettings.processing
                }

                if ($globalSettings.PSObject.Properties.Name -contains 'ai' -and $null -ne $globalSettings.ai) {
                    $settingsHash['ai'] = & $cloneObject $globalSettings.ai
                }

                $batchSettings = [PSCustomObject]$settingsHash
            }
        }
        catch {
            Write-Verbose "Get-FileListBatch: failed to hydrate settings from DestDir '$DestDir': $($_.Exception.Message)"
        }
    }

    $batch = [PSCustomObject]@{
        schemaVersion = '2.0'
        generatedAt   = script:Get-BatchLocalTimestamp
        sourcePath    = $base
        description   = if (-not [string]::IsNullOrWhiteSpace($Description)) { $Description } else { $null }
        settings      = $batchSettings
        logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
        folders       = $folders.ToArray()
    }
    [void](Write-BatchJson -BatchObject $batch -Path $outPath)
    # Ensure the file is on disk before resolving its canonical path.
    Wait-PendingBatchWrite -Path $outPath
    return (Resolve-Path -LiteralPath $outPath).Path
}

# ---------------------------------------------------------------------------
# MetadataExtractor helpers — lazy-load the .NET DLLs and convert ME directory
# output to an exiftool-compatible PSCustomObject.
# ---------------------------------------------------------------------------

# Returns $true when the MetadataExtractor assembly is available (loaded or loadable).
# Searches for DLLs in <module dir>/lib/ then <repo root>/research/lib/ (dev fallback).
# Sets $script:MeDllsLoaded on first successful load.
function script:Test-MetadataExtractorAvailable {
    if ($script:MeDllsLoaded) { return $true }

    # Check whether the assembly was already loaded into this AppDomain by another
    # code path (e.g. the research scripts), avoiding a double-load error.
    $alreadyLoaded = [System.AppDomain]::CurrentDomain.GetAssemblies() |
    Where-Object { $_.GetName().Name -eq 'MetadataExtractor' } |
    Select-Object -First 1
    if ($alreadyLoaded) { $script:MeDllsLoaded = $true; return $true }

    $candidateDirs = @(
        (Join-Path (Split-Path $PSScriptRoot -Parent) 'lib'),
        (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'research\lib')
    )
    foreach ($dir in $candidateDirs) {
        $meDll = Join-Path $dir 'MetadataExtractor.dll'
        $xmpDll = Join-Path $dir 'XmpCore.dll'
        if (-not ((Test-Path -LiteralPath $meDll) -and (Test-Path -LiteralPath $xmpDll))) { continue }
        try {
            Add-Type -LiteralPath $xmpDll -ErrorAction Stop
            Add-Type -LiteralPath $meDll -ErrorAction Stop
            $script:MeDllsLoaded = $true
            Write-Verbose "BatchJson: MetadataExtractor loaded from '$dir'"
            return $true
        }
        catch {
            Write-Verbose "BatchJson: Failed to load MetadataExtractor from '$dir': $($_.Exception.Message)"
        }
    }
    return $false
}

# Converts a MetadataExtractor directory collection to an exiftool-compatible
# ordered hashtable. Only fields used by the pipeline are mapped.
# Parameter is [object] rather than the concrete ME type so the function definition
# does not fail when ME DLLs are not loaded.
function script:ConvertTo-MetaRecord {
    param([object]$Dirs)
    $r = [ordered]@{}
    foreach ($dir in $Dirs) {
        $dn = $dir.Name
        foreach ($tag in $dir.Tags) {
            $desc = $tag.Description
            if ([string]::IsNullOrWhiteSpace($desc)) { continue }
            switch -Wildcard ($dn) {
                'Exif IFD0' {
                    switch ($tag.Name) {
                        'Make' { $r['Make'] = $desc }
                        'Model' { $r['Model'] = $desc }
                        'Date/Time' { $r['ModifyDate'] = $desc -replace '^(\d{4}):(\d{2}):(\d{2})', '$1-$2-$3' }
                        'Software' { $r['Software'] = $desc }
                        'Image Description' { $r['ImageDescription'] = $desc }
                        'Artist' { $r['Artist'] = $desc }
                        'Copyright' { $r['Copyright'] = $desc }
                        'User Comment' { $r['UserComment'] = $desc }
                    }
                }
                'Exif SubIFD' {
                    switch ($tag.Name) {
                        'Date/Time Original' { $r['DateTimeOriginal'] = $desc -replace '^(\d{4}):(\d{2}):(\d{2})', '$1-$2-$3' }
                        'Date/Time Digitized' { $r['CreateDate'] = $desc -replace '^(\d{4}):(\d{2}):(\d{2})', '$1-$2-$3' }
                        'Sub-Sec Time Original' { $r['SubSecTimeOriginal'] = $desc }
                        'Time Zone' { $r['OffsetTime'] = $desc }
                        'Time Zone Original' { $r['OffsetTimeOriginal'] = $desc }
                        'Time Zone Digitized' { $r['OffsetTimeDigitized'] = $desc }
                        'Lens Model' { $r['LensModel'] = $desc }
                        'ISO Speed Ratings' { $r['ISO'] = $desc }
                        'Exposure Time' { $r['ExposureTime'] = $desc }
                        'F-Number' { $r['FNumber'] = $desc }
                        'Focal Length' { $r['FocalLength'] = $desc }
                        'Body Serial Number'  { $r['SerialNumber'] = $desc }
                        'Lens Serial Number'  { $r['LensSerialNumber'] = $desc }
                        'Light Source' { $r['LightSource'] = $desc }
                        'White Balance' { $r['WhiteBalance'] = $desc }
                    }
                }
                'GPS' {
                    switch ($tag.Name) {
                        'GPS Latitude' { $r['GPSLatitude'] = $desc }
                        'GPS Latitude Ref' { $r['GPSLatitudeRef'] = $desc }
                        'GPS Longitude' { $r['GPSLongitude'] = $desc }
                        'GPS Longitude Ref' { $r['GPSLongitudeRef'] = $desc }
                        'GPS Altitude' { $r['GPSAltitude'] = $desc }
                    }
                }
                'XMP' {
                    switch ($tag.Name) {
                        'Description' { if (-not $r.Contains('Description')) { $r['Description'] = $desc } }
                        'Creator Tool' { $r['CreatorTool'] = $desc }
                        'Create Date' { if (-not $r.Contains('CreateDate')) { $r['CreateDate'] = $desc } }
                        'Date Created' { $r['DateCreated'] = $desc }
                    }
                }
                'IPTC' {
                    switch ($tag.Name) {
                        'Caption/Abstract' { $r['Caption-Abstract'] = $desc }
                        'By-line' { $r['By-line'] = $desc }
                        'Copyright Notice' { if (-not $r.Contains('Copyright')) { $r['Copyright'] = $desc } }
                    }
                }
                'QuickTime Movie Header' {
                    switch ($tag.Name) {
                        'Created' { $r['CreateDate'] = $desc }
                        'Modified' { $r['ModifyDate'] = $desc }
                        'Duration' { $r['Duration'] = $desc }
                    }
                }
                'QuickTime Metadata Header' {
                    switch ($tag.Name) {
                        'Content Identifier' { $r['ContentIdentifier'] = $desc }
                        'Creation Date' { if (-not $r.Contains('MediaCreateDate')) { $r['MediaCreateDate'] = $desc } }
                        'Make' { if (-not $r.Contains('Make')) { $r['Make'] = $desc } }
                        'Model' { if (-not $r.Contains('Model')) { $r['Model'] = $desc } }
                        'Software' { if (-not $r.Contains('Software')) { $r['Software'] = $desc } }
                        'Description' { if (-not $r.Contains('Description')) { $r['Description'] = $desc } }
                    }
                }
                'Apple Makernote' {
                    switch ($tag.Name) {
                        'Content Identifier' { $r['ContentIdentifier'] = $desc }
                        'Camera Type' { $r['CameraType'] = $desc }
                    }
                }
                'MP4*' {
                    switch ($tag.Name) {
                        'Creation Time' { if (-not $r.Contains('CreateDate')) { $r['CreateDate'] = $desc } }
                        'Media Creation Time' { if (-not $r.Contains('MediaCreateDate')) { $r['MediaCreateDate'] = $desc } }
                    }
                }
            }
        }
    }
    return $r
}

# ---------------------------------------------------------------------------
# Read-BatchChunkMetadata — Phase 2 of the two-phase batch workflow.
# Uses MetadataExtractor (9x faster) when DLLs are available, with an
# exiftool fallback for HEIC files and any files ME cannot parse.
# ---------------------------------------------------------------------------
function Read-BatchChunkMetadata {
    <#
    .SYNOPSIS
    Populates EXIF metadata for a set of file records (Phase 2 of batch workflow).
    .DESCRIPTION
    Runs ExifTool once against the supplied file paths. For each file, populates
    originalMeta, metaDate, and source on the record in-place. Records that already
    have originalMeta are skipped (idempotent). After updating records, persists
    the parent batch JSON to disk.
    .PARAMETER BatchJsonPath
      Path to the JSON batch file. The batch is written back after metadata is loaded.
    .PARAMETER Files
      Array of file records (with resolvedPath set) to populate. Pass only the records
      for one chunk at a time to keep memory and ExifTool invocation size manageable.
    .PARAMETER Batch
      Optional: the in-memory batch object (from Read-BatchJson). When supplied,
      Write-BatchJson is called on this object directly. When omitted, the batch is
      re-read from disk, matching records updated by id, then written back.
    .OUTPUTS
      System.String — the BatchJsonPath
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][object[]]$Files,
        [Parameter(Mandatory = $false)][object]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $BatchJsonPath)) { throw "Batch JSON not found: '$BatchJsonPath'" }

    # Files whose path does not exist get an empty sentinel immediately so downstream
    # steps do not retry them.
    $noPath = @($Files | Where-Object {
            $_ -and
            (-not ($_.PSObject.Properties.Name -contains 'originalMeta') -or $null -eq $_.originalMeta) -and
            (-not $_.resolvedPath -or -not (Test-Path -LiteralPath $_.resolvedPath))
        })
    foreach ($rec in $noPath) {
        $rec | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue ([PSCustomObject]@{}) -Force
    }

    # Records still needing metadata: path is reachable and originalMeta not yet populated.
    $needsMeta = @($Files | Where-Object {
            $_ -and
            (-not ($_.PSObject.Properties.Name -contains 'originalMeta') -or $null -eq $_.originalMeta) -and
            $_.resolvedPath -and
            (Test-Path -LiteralPath $_.resolvedPath)
        })

    if ($noPath.Count -eq 0 -and $needsMeta.Count -eq 0) {
        Write-Verbose 'Read-BatchChunkMetadata: all records already have metadata; nothing to do.'
        return $BatchJsonPath
    }

    if ($noPath.Count -gt 0) {
        Write-Verbose "Read-BatchChunkMetadata: $($noPath.Count) file(s) not found on disk — marked with empty metadata sentinel."
    }

    $rawTemp = Join-Path $env:TEMP "exif_chunk_$PID.json"
    $argFile = Join-Path $env:TEMP "exif_args_$PID.txt"
    try {
        $dateFieldNames = [System.Collections.Generic.HashSet[string]]@(
            'DateTimeOriginal', 'CreateDate', 'MediaCreateDate', 'ModifyDate', 'DateCreated',
            'FileModifyDate', 'FileCreateDate', 'FileAccessDate',
            'TrackCreateDate', 'TrackModifyDate', 'MediaModifyDate',
            'GPSDateTime', 'CreationDate', 'ProfileDateTime',
            'CreationTime', 'ContentCreateDate', 'EncodedDate', 'TaggedDate',
            'DigitizedDate', 'DateAcquired', 'DigitalCreationDate',
            'XMP:CreateDate', 'XMP:DateCreated',
            'SubSecCreateDate', 'SubSecDateTimeOriginal', 'SubSecModifyDate',
            'SubSecTimeOriginal', 'SubSecTimeDigitized', 'SubSecTimeCreate'
        )

        # Partition: MetadataExtractor primary pass when DLLs are available;
        # HEIC files and ME exceptions always fall through to exiftool.
        $exifQueue = [System.Collections.ArrayList]::new()   # records needing exiftool
        $meDone = [System.Collections.ArrayList]::new()   # records populated by ME

        if ($needsMeta.Count -gt 0 -and (script:Test-MetadataExtractorAvailable)) {
            Write-Verbose "Read-BatchChunkMetadata: MetadataExtractor primary pass on $($needsMeta.Count) files"
            $heicExts = [System.Collections.Generic.HashSet[string]]::new(
                [string[]]@('heic', 'heif'), [System.StringComparer]::OrdinalIgnoreCase)

            foreach ($rec in $needsMeta) {
                $ext = [System.IO.Path]::GetExtension($rec.resolvedPath).TrimStart('.').ToLower()
                # HEIC always falls back — MetadataExtractor 2.9.x cannot read HEIC.
                if ($heicExts.Contains($ext)) { [void]$exifQueue.Add($rec); continue }
                try {
                    $dirs = [MetadataExtractor.ImageMetadataReader]::ReadMetadata($rec.resolvedPath)
                    $origMeta = [PSCustomObject](script:ConvertTo-MetaRecord -Dirs $dirs)
                    $rec | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue $origMeta -Force
                    [void]$meDone.Add($rec)
                }
                catch {
                    Write-Verbose "Read-BatchChunkMetadata: ME exception on '$($rec.resolvedPath)': $($_.Exception.Message)"
                    [void]$exifQueue.Add($rec)
                }
            }
            Write-Verbose "Read-BatchChunkMetadata: ME done — $($meDone.Count) ok, $($exifQueue.Count) → exiftool fallback"
        }
        else {
            # ME unavailable — use exiftool for all records (original behavior).
            [void]$exifQueue.AddRange($needsMeta)
        }

        # ExifTool pass: HEIC + ME exceptions, or all records when ME is unavailable.
        if ($exifQueue.Count -gt 0) {
            if (-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
                throw 'ExifTool is not available.'
            }
            Write-Verbose "Read-BatchChunkMetadata: exiftool on $($exifQueue.Count) files"

            $argLines = [System.Collections.ArrayList]::new()
            [void]$argLines.AddRange(@('-q', '-json', '-d', '%Y-%m-%d %H:%M:%S'))
            foreach ($rec in $exifQueue) { [void]$argLines.Add($rec.resolvedPath) }
            $argLines | Set-Content -LiteralPath $argFile -Encoding UTF8 -Force

            $exifOut = Invoke-ExifTool '-@' $argFile 2>&1 | Where-Object { $_ -is [string] }
            if ($null -eq $exifOut) { $exifOut = '[]' }
            $exifOut | Out-File -FilePath $rawTemp -Encoding UTF8 -Force

            $arr = @()
            if ((Test-Path -LiteralPath $rawTemp) -and (Get-Item -LiteralPath $rawTemp).Length -gt 0) {
                try { $arr = Get-Content -LiteralPath $rawTemp -Raw | ConvertFrom-Json }
                catch { Write-Verbose "exiftool raw JSON parse failed: $($_.Exception.Message)" }
            }

            $metaByPath = @{}
            foreach ($exifRec in $arr) {
                $src = if ($exifRec.SourceFile) { $exifRec.SourceFile -as [string] } else { $null }
                if (-not [string]::IsNullOrWhiteSpace($src) -and [System.IO.Path]::IsPathRooted($src)) {
                    $metaByPath[$src.Replace('/', [System.IO.Path]::DirectorySeparatorChar)] = $exifRec
                }
            }

            foreach ($rec in $exifQueue) {
                $exifRec = $metaByPath[$rec.resolvedPath]
                if (-not $exifRec) {
                    $rec | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue ([PSCustomObject]@{}) -Force
                    continue
                }
                $origMeta = $exifRec
                foreach ($rm in @('SourceFile', 'FileName', 'Directory')) {
                    if ($origMeta.PSObject.Properties[$rm]) {
                        try { $origMeta.PSObject.Properties.Remove($rm) | Out-Null }
                        catch { Write-Verbose "metadata property remove failed: $($_.Exception.Message)" }
                    }
                }
                $rec | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue $origMeta -Force
            }
        }

        # Post-processing: expand JSON strings, normalize date fields, derive metaDate and source.
        # Runs over all populated records (ME-populated and exiftool-populated alike).
        $allPopulated = [System.Collections.ArrayList]::new()
        [void]$allPopulated.AddRange(@($meDone))
        foreach ($rec in $exifQueue) {
            if ($rec.PSObject.Properties.Name -contains 'originalMeta' -and $null -ne $rec.originalMeta) {
                [void]$allPopulated.Add($rec)
            }
        }

        foreach ($rec in $allPopulated) {
            $origMeta = $rec.originalMeta
            if ($null -eq $origMeta) { continue }

            script:Expand-MetadataJsonStrings -Meta $origMeta

            foreach ($prop in @($origMeta.PSObject.Properties.Name)) {
                if (-not $dateFieldNames.Contains($prop)) { continue }
                $val = $origMeta.$prop
                $trim = if ($val -is [System.Array]) { $val[0].ToString() } else { $val -as [string] }
                if ($trim) {
                    $trim = $trim.Trim('"')
                    $parsedD = ConvertFrom-ExifDateString -DateString $trim -Fallback $null
                    if ($parsedD) { $origMeta.$prop = script:Format-IsoDate $parsedD }
                }
            }

            $extLower = [System.IO.Path]::GetExtension($rec.resolvedPath).TrimStart('.').ToLower()
            $metaDate = $null
            if (Get-Command Get-BestExifDate -ErrorAction SilentlyContinue) {
                $dt = Get-BestExifDate -Rec $origMeta -ExtLower $extLower
                if ($dt) { $metaDate = script:Format-IsoDate $dt }
            }

            $source = if (Get-Command Get-MediaSource -ErrorAction SilentlyContinue) {
                Get-MediaSource -OriginalMeta $origMeta -FileName $rec.originalFileName
            }
            else { 'unknown' }

            if ($metaDate) { $rec | Add-Member -NotePropertyName 'metaDate' -NotePropertyValue $metaDate -Force }
            # Only overwrite source when not yet set or currently unknown/null.
            # This preserves explicit source values written by earlier pipeline steps (e.g. 'Snapchat').
            $existingSource = if ($rec.PSObject.Properties.Name -contains 'source') { $rec.source } else { $null }
            if ($source -and ($null -eq $existingSource -or $existingSource -eq 'unknown' -or $existingSource -eq '')) {
                $rec | Add-Member -NotePropertyName 'source' -NotePropertyValue $source -Force
            }

            # captureMode — detect Apple capture mode from EXIF maker notes.
            # Only set when not already populated by an earlier pipeline step.
            $existingMode = if ($rec.PSObject.Properties.Name -contains 'captureMode') { $rec.captureMode } else { $null }
            if ($null -eq $existingMode -or $existingMode -eq '') {
                $fileType = if ($rec.PSObject.Properties.Name -contains 'fileType') { $rec.fileType } else { 'image' }
                if (Get-Command Get-CameraMode -ErrorAction SilentlyContinue) {
                    $detectedMode = Get-CameraMode -Meta $origMeta -FileType $fileType -ExtLower $extLower
                    $rec | Add-Member -NotePropertyName 'captureMode' -NotePropertyValue $detectedMode -Force
                }
            }

            $resolvedMode = if ($rec.PSObject.Properties.Name -contains 'captureMode') { [string]$rec.captureMode } else { '' }
            $resolvedFileType = if ($rec.PSObject.Properties.Name -contains 'fileType') { [string]$rec.fileType } else { $fileType }
            if ($resolvedFileType -eq 'image' -and $extLower -in @('heic', 'heif') -and $resolvedMode -in @('hdr', 'proraw')) {
                $rec | Add-Member -NotePropertyName 'imageProcessingMode' -NotePropertyValue 'metadata-only' -Force
                $rec | Add-Member -NotePropertyName 'imageProcessingReason' -NotePropertyValue ("protected {0} HEIC image data" -f $resolvedMode.ToUpperInvariant()) -Force
            }

            if (-not ($rec.PSObject.Properties.Name -contains 'filenameDate') -or [string]::IsNullOrWhiteSpace($rec.filenameDate)) {
                $derivedFilenameDate = if ($rec.PSObject.Properties.Name -contains 'originalFileName') {
                    Get-FilenameDateFromFileName -FileName $rec.originalFileName
                }
                else { $null }
                if ($derivedFilenameDate) {
                    $rec | Add-Member -NotePropertyName 'filenameDate' -NotePropertyValue $derivedFilenameDate -Force
                }
            }

            if (-not ($rec.PSObject.Properties.Name -contains 'isScannedPrint')) {
                $scannedPrint = Get-ScannedPrintHeuristic -OriginalMeta $origMeta -FileName $rec.originalFileName
                if ($scannedPrint) {
                    $rec | Add-Member -NotePropertyName 'isScannedPrint' -NotePropertyValue $true -Force
                }
            }
        }

        # Live Photo MOV date-inheritance: sync MOV metaDate from paired HEIC/JPG image.
        if ($needsMeta.Count -gt 0 -and (Get-Command Get-LivePhotoPairs -ErrorAction SilentlyContinue)) {
            $liveResult = Get-LivePhotoPairs -FileRecords @($Files)
            foreach ($pair in $liveResult.Pairs) {
                if ($pair.Image.metaDate -and -not $pair.Video.metaDate) {
                    $pair.Video | Add-Member -NotePropertyName 'metaDate' -NotePropertyValue $pair.Image.metaDate -Force
                }
            }
        }

        # Persist all updated records: sentinel-marked (no path) + populated.
        $allUpdated = @($noPath) + @($needsMeta)

        # If caller supplied the batch object, write a detached clone so the live in-memory
        # object retains resolvedPath for the remainder of the pipeline step.
        if ($Batch) {
            $batchClone = $Batch | ConvertTo-Json -Depth 100 | ConvertFrom-Json
            [void](Write-BatchJson -BatchObject $batchClone -Path $BatchJsonPath)
        }
        else {
            $batchObj = Read-BatchJson -Path $BatchJsonPath -IncludeCorrupt
            $updatedById = @{}
            foreach ($r in $allUpdated) {
                if ($r.PSObject.Properties.Name -contains 'id' -and $r.id) { $updatedById[$r.id] = $r }
            }
            foreach ($folder in $batchObj.folders) {
                if (-not $folder) { continue }
                foreach ($f in $folder.files) {
                    if (-not $f) { continue }
                    $upd = if ($f.id -and $updatedById.ContainsKey($f.id)) { $updatedById[$f.id] } else { $null }
                    if (-not $upd) { continue }
                    if ($upd.PSObject.Properties.Name -contains 'originalMeta' -and $null -ne $upd.originalMeta) {
                        $f | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue $upd.originalMeta -Force
                    }
                    if ($upd.PSObject.Properties.Name -contains 'metaDate' -and $upd.metaDate) {
                        $f | Add-Member -NotePropertyName 'metaDate' -NotePropertyValue $upd.metaDate -Force
                    }
                    if ($upd.PSObject.Properties.Name -contains 'source' -and $upd.source) {
                        $f | Add-Member -NotePropertyName 'source' -NotePropertyValue $upd.source -Force
                    }
                    if ($upd.PSObject.Properties.Name -contains 'captureMode' -and $upd.captureMode) {
                        $f | Add-Member -NotePropertyName 'captureMode' -NotePropertyValue $upd.captureMode -Force
                    }
                }
            }
            [void](Write-BatchJson -BatchObject $batchObj -Path $BatchJsonPath)
        }

        return $BatchJsonPath
    }
    finally {
        if (Test-Path -LiteralPath $rawTemp) { Remove-Item -LiteralPath $rawTemp -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $argFile) { Remove-Item -LiteralPath $argFile -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# Split-BatchFileRecords — partition file records into size-bounded chunks.
# ---------------------------------------------------------------------------
function Split-BatchFileRecords {
    <#
    .SYNOPSIS
    Partitions file records into size-bounded chunks for per-chunk processing.
    .DESCRIPTION
    Greedy-fill algorithm: assigns files to the current chunk until adding the next
    file would exceed chunkCapacityBytes = floor(AvailableWorkingBytes / SpaceMultiplier).
    Live Photo pairs (detected via Get-LivePhotoPairs) are always kept together; a chunk
    may exceed the capacity target to avoid splitting a pair.
    .PARAMETER FileRecords
      A flat array of file records (from Read-BatchJson with fileSizeInKb populated).
    .PARAMETER AvailableWorkingBytes
      Available working space in bytes. Defaults to 2 GB when 0 or not specified.
    .PARAMETER SpaceMultiplier
      Safety factor for temp copies (default 1.5). chunkCapacity = floor(available/multiplier).
    .OUTPUTS
      [System.Collections.ArrayList] of [System.Collections.ArrayList] — each inner list is one chunk.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$FileRecords,
        [Parameter(Mandatory = $false)][long]$AvailableWorkingBytes = 0,
        [Parameter(Mandatory = $false)][double]$SpaceMultiplier = 1.5
    )

    if ($AvailableWorkingBytes -le 0) { $AvailableWorkingBytes = 2GB }
    $chunkCapacityBytes = [long][math]::Floor($AvailableWorkingBytes / $SpaceMultiplier)
    Write-Verbose "Split-BatchFileRecords: capacity=$([math]::Round($chunkCapacityBytes/1MB,1)) MB, files=$($FileRecords.Count)"

    # Build Live Photo pair pins so paired files always land in the same chunk.
    $pairPin = @{}   # resolvedPath -> ArrayList reference of the chunk the pair's first file was added to
    if (Get-Command Get-LivePhotoPairs -ErrorAction SilentlyContinue) {
        $liveResult = Get-LivePhotoPairs -FileRecords $FileRecords
        $pairIdx = 0
        foreach ($pair in $liveResult.Pairs) {
            $groupKey = "pair_$pairIdx"
            if ($pair.Image.resolvedPath) { $pairPin[$pair.Image.resolvedPath] = $groupKey }
            if ($pair.Video.resolvedPath) { $pairPin[$pair.Video.resolvedPath] = $groupKey }
            $pairIdx++
        }
    }

    # pairGroupKey -> the ArrayList reference in which the first member was placed
    $pairChunkRef = @{}

    $chunks = [System.Collections.ArrayList]::new()
    $currentChunk = [System.Collections.ArrayList]::new()
    $currentBytes = 0L

    foreach ($rec in $FileRecords) {
        $fileBytes = if (($rec.PSObject.Properties.Name -contains 'fileSizeInKb') -and $rec.fileSizeInKb) {
            [long]$rec.fileSizeInKb * 1KB
        }
        else { 0L }
        $rPath = if ($rec.PSObject.Properties.Name -contains 'resolvedPath') { $rec.resolvedPath } else { $null }
        $pairKey = if ($rPath -and $pairPin.ContainsKey($rPath)) { $pairPin[$rPath] } else { $null }

        # If this file belongs to a pair whose first member is already placed, add to that chunk.
        if ($pairKey -and $pairChunkRef.ContainsKey($pairKey)) {
            [void]$pairChunkRef[$pairKey].Add($rec)
            continue
        }

        # Start a new chunk if current one is full (and not empty).
        if ($currentChunk.Count -gt 0 -and ($currentBytes + $fileBytes) -gt $chunkCapacityBytes) {
            [void]$chunks.Add($currentChunk)
            $currentChunk = [System.Collections.ArrayList]::new()
            $currentBytes = 0L
        }

        [void]$currentChunk.Add($rec)
        $currentBytes += $fileBytes

        # Register this chunk as the home for the pair group.
        if ($pairKey -and -not $pairChunkRef.ContainsKey($pairKey)) {
            $pairChunkRef[$pairKey] = $currentChunk
        }
    }
    if ($currentChunk.Count -gt 0) { [void]$chunks.Add($currentChunk) }

    Write-Verbose "Split-BatchFileRecords: produced $($chunks.Count) chunk(s)"
    Write-Output -InputObject $chunks -NoEnumerate
}

# ---------------------------------------------------------------------------
# Read-MediaPreScan — narrow exiftool pre-pass: ContentIdentifier + GPS.
# ---------------------------------------------------------------------------
function Read-MediaPreScan {
    <#
    .SYNOPSIS
    Reads ContentIdentifier and GPS coordinates for all Live Photo-capable files
    under SourcePath in a single exiftool pass, stamping lightweight fields on
    matching batch records.
    .DESCRIPTION
    Runs one exiftool CSV pass (-n for decimal GPS) requesting FileName,
    ContentIdentifier, and GPS fields.  Results are stored in two separate
    top-level properties on each matching record — NOT in originalMeta — so
    Read-BatchChunkMetadata still sees originalMeta as null and performs its
    full EXIF read for every file unaffected:

      contentId   — Live Photo UUID string.  Enables UUID-based pair pinning
                    inside Split-BatchFileRecords before per-chunk full metadata
                    reads have run.

      gpsPreScan  — PSCustomObject @{ Lat; Lon } in signed decimal degrees.
                    Enables the geocoding background job to start immediately
                    after splitting — before copy-to-temp and the full metadata
                    read — maximising the window of parallel geocoding time.

    Both fields are ignored by Read-BatchChunkMetadata and do not affect the
    full EXIF read.
    .PARAMETER SourcePath
      Root folder passed to exiftool -r.
    .PARAMETER FileRecords
      Flat array of batch file records (resolvedPath must be populated).
    .OUTPUTS
      PSCustomObject @{ ContentIdCount = <int>; GpsCount = <int> }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][object[]]$FileRecords
    )

    if (-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
        Write-Verbose 'Read-MediaPreScan: exiftool not available; skipping.'
        return [PSCustomObject]@{ ContentIdCount = 0; GpsCount = 0 }
    }

    $csv = Join-Path $env:TEMP ('exif_prescan_{0}.csv' -f $PID)
    try {
        exiftool -csv -r -n -FileName -ContentIdentifier `
            -GPSLatitude -GPSLongitude -GPSLatitudeRef -GPSLongitudeRef `
            -ext heic -ext jpg -ext jpeg -ext png -ext mov `
            -o "$csv" "$SourcePath" 2>$null

        if (-not (Test-Path -LiteralPath $csv) -or (Get-Item -LiteralPath $csv).Length -eq 0) {
            Write-Verbose 'Read-MediaPreScan: exiftool produced no output.'
            return [PSCustomObject]@{ ContentIdCount = 0; GpsCount = 0 }
        }

        $rows = Import-Csv -LiteralPath $csv

        # Build case-insensitive SourceFile -> row lookup.
        # Normalize forward slashes to backslashes so Windows resolvedPath keys match
        # the SourceFile values that exiftool emits with forward slashes on Windows.
        $lookup = @{}
        foreach ($row in $rows) {
            if ($row.SourceFile) {
                $normalizedSrc = $row.SourceFile.Replace('/', [System.IO.Path]::DirectorySeparatorChar)
                $lookup[$normalizedSrc.ToLower()] = $row
            }
        }

        $contentIdCount = 0
        $gpsCount = 0

        foreach ($rec in $FileRecords) {
            if (-not $rec.resolvedPath) { continue }
            $row = $lookup[$rec.resolvedPath.ToLower()]
            if (-not $row) { continue }

            # ContentIdentifier — Live Photo UUID
            if ($row.ContentIdentifier -and $row.ContentIdentifier.Trim() -ne '') {
                $rec | Add-Member -NotePropertyName 'contentId' -NotePropertyValue $row.ContentIdentifier.Trim() -Force
                $contentIdCount++
            }

            # GPS — decimal degrees via -n; apply hemisphere refs for sign
            $latRaw = $row.GPSLatitude
            $lonRaw = $row.GPSLongitude
            if (-not [string]::IsNullOrWhiteSpace($latRaw) -and -not [string]::IsNullOrWhiteSpace($lonRaw)) {
                $lat = $null; $lon = $null
                $inv = [System.Globalization.CultureInfo]::InvariantCulture
                $numStyle = [System.Globalization.NumberStyles]::Float
                if ([double]::TryParse($latRaw, $numStyle, $inv, [ref]$lat) -and
                    [double]::TryParse($lonRaw, $numStyle, $inv, [ref]$lon)) {
                    if ($row.GPSLatitudeRef -match '^S' -and $lat -gt 0) { $lat = - $lat }
                    if ($row.GPSLongitudeRef -match '^W' -and $lon -gt 0) { $lon = - $lon }
                    $rec | Add-Member -NotePropertyName 'gpsPreScan' `
                        -NotePropertyValue ([PSCustomObject]@{ Lat = $lat; Lon = $lon }) -Force
                    $gpsCount++
                }
            }
        }

        Write-Verbose "Read-MediaPreScan: contentId=$contentIdCount gps=$gpsCount of $($FileRecords.Count) file(s)."
        return [PSCustomObject]@{ ContentIdCount = $contentIdCount; GpsCount = $gpsCount }
    }
    finally {
        if (Test-Path -LiteralPath $csv) { Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# Private: New-ChunkBatch — creates a mini-batch JSON for one chunk.
# ---------------------------------------------------------------------------
function New-ChunkBatch {
    param(
        [Parameter(Mandatory = $true)][object]$SourceBatch,
        [Parameter(Mandatory = $true)][object[]]$ChunkFiles,
        [Parameter(Mandatory = $true)][string]$TempChunkPath,
        [Parameter(Mandatory = $false)][string]$ChunkBatchPath,
        [Parameter(Mandatory = $false)][string]$BatchStorePath
    )
    # Determine where to write the batch JSON.
    # ChunkBatchPath (explicit override) takes highest precedence.
    # BatchStorePath (stable drive) takes precedence over TempChunkPath.
    # Legacy fallback: write alongside media files in temp dir.
    if (-not [string]::IsNullOrWhiteSpace($ChunkBatchPath)) {
        $chunkBatchPath = $ChunkBatchPath
    } elseif (-not [string]::IsNullOrWhiteSpace($BatchStorePath)) {
        $chunkBatchPath = Join-Path $BatchStorePath ("ChunkBatch-{0}.json" -f [guid]::NewGuid().ToString('N'))
    } else {
        $chunkBatchPath = Join-Path $TempChunkPath 'ChunkBatch.json'
    }

    Write-Verbose "New-ChunkBatch: chunkBatchPath='$chunkBatchPath'"

    # Group files by their folder (relative to source) for the batch structure.
    $byDir = [ordered]@{}
    foreach ($f in $ChunkFiles) {
        $relFolder = if ($f.PSObject.Properties.Name -contains 'originalFolder' -and $f.originalFolder) { $f.originalFolder } else { '.' }
        if (-not $byDir.Contains($relFolder)) { $byDir[$relFolder] = [System.Collections.ArrayList]::new() }
        [void]$byDir[$relFolder].Add($f)
    }

    Write-Verbose "New-ChunkBatch: grouped into folders=($($byDir.Keys -join ', '))"

    $folders = [System.Collections.ArrayList]::new()
    foreach ($k in $byDir.Keys) {
        [void]$folders.Add([PSCustomObject]@{
                relativePath   = $k
                mediaFileCount = $byDir[$k].Count
                files          = $byDir[$k].ToArray()
            })
    }

    $chunkBatch = [PSCustomObject]@{
        schemaVersion = '2.0'
        generatedAt   = script:Get-BatchLocalTimestamp
        sourcePath    = $TempChunkPath
        folders       = $folders.ToArray()
    }
    Write-Verbose "New-ChunkBatch: chunkBatch has $($chunkBatch.folders.Count) folders and $($chunkBatch.folders | Measure-Object -Property mediaFileCount -Sum | Select-Object -ExpandProperty Sum) files"
    # Inherit global quarantine-folder settings from the parent batch so chunk steps
    # (e.g. Find-MediaDuplicates, Get-FileListBatch re-runs) use the same names.
    if ($SourceBatch.PSObject.Properties['duplicatesFolder'] -and $SourceBatch.duplicatesFolder) {
        $chunkBatch | Add-Member -NotePropertyName 'duplicatesFolder' -NotePropertyValue ([string]$SourceBatch.duplicatesFolder) -Force
    }
    if ($SourceBatch.PSObject.Properties['corruptFolder'] -and $SourceBatch.corruptFolder) {
        $chunkBatch | Add-Member -NotePropertyName 'corruptFolder' -NotePropertyValue ([string]$SourceBatch.corruptFolder) -Force
    }
    Write-Verbose "New-ChunkBatch: calling Write-BatchJson for chunk batch"
    [void](Write-BatchJson -BatchObject $chunkBatch -Path $chunkBatchPath)
    Write-Verbose "New-ChunkBatch: written chunk batch, now waiting for pending write"
    try {
        Wait-PendingBatchWrite -Path $chunkBatchPath
        Write-Verbose "New-ChunkBatch: pending write completed"
    }
    catch {
        Write-Verbose "New-ChunkBatch: Wait-PendingBatchWrite failed for '$chunkBatchPath' — $($_.Exception.Message)"
    }
    if (-not (Test-Path -LiteralPath $chunkBatchPath)) {
        Write-Verbose "New-ChunkBatch: fallback writing batch JSON directly to '$chunkBatchPath'"
        $diskNode = if (script:Initialize-BatchSerializer) {
            [BatchSerializer]::ConvertToJsonNode($chunkBatch, 0, 12)
        }
        else {
            [System.Text.Json.Nodes.JsonNode]::Parse(($chunkBatch | ConvertTo-Json -Depth 12 -Compress))
        }
        script:Format-BatchJsonNode -Node $diskNode
        $tmp = "$chunkBatchPath.tmp"
        try {
            $json = $diskNode.ToJsonString($script:BatchJsonWriteOpts)
        }
        catch {
            Write-Verbose "New-ChunkBatch: Write fallback ToJsonString failed; falling back to ConvertTo-Json: $($_.Exception.Message)"
            $json = ($chunkBatch | ConvertTo-Json -Depth 12 -Compress)
        }
        $json | Out-File -FilePath $tmp -Encoding UTF8 -Force
        Move-Item -LiteralPath $tmp -Destination $chunkBatchPath -Force
        if ($script:BatchCacheEnabled) {
            $resolvedKey = [System.IO.Path]::GetFullPath($chunkBatchPath).ToLowerInvariant()
            $script:BatchCache[$resolvedKey] = [PSCustomObject]@{ Batch = $chunkBatch; Dirty = $false }
        }
    }
    return $chunkBatchPath
}

# ---------------------------------------------------------------------------
# Private: Merge-ChunkBatch — merges processed chunk results back to main batch.
# ---------------------------------------------------------------------------
function script:Merge-ChunkBatch {
    param(
        [Parameter(Mandatory = $true)][string]$MainBatchPath,
        [Parameter(Mandatory = $true)][string]$MiniBatchPath
    )
    $main = Read-BatchJson -Path $MainBatchPath -IncludeCorrupt
    $mini = Read-BatchJson -Path $MiniBatchPath -IncludeCorrupt

    # Build id-keyed map from mini-batch.
    $miniById = @{}
    foreach ($folder in $mini.folders) {
        if (-not $folder) { continue }
        foreach ($f in $folder.files) {
            if ($f -and $f.id) { $miniById[$f.id] = $f }
        }
    }

    $mergeFields = @('originalMeta', 'metaDate', 'source', 'updatedMeta', 'steps',
        'corrupt', 'corruptReason', 'updatedFileName', 'updatedFolder', 'fileSizeInKb')

    foreach ($folder in $main.folders) {
        if (-not $folder) { continue }
        foreach ($f in $folder.files) {
            if (-not $f -or -not $f.id) { continue }
            $src = $miniById[$f.id]
            if (-not $src) { continue }
            foreach ($field in $mergeFields) {
                if ($src.PSObject.Properties.Name -contains $field) {
                    $f | Add-Member -NotePropertyName $field -NotePropertyValue $src.$field -Force
                }
            }
        }
    }

    # Propagate top-level quarantine-folder settings from chunk to main when newly set.
    foreach ($topField in @('corruptFolder', 'duplicatesFolder', 'hashAlgorithm')) {
        if (($mini.PSObject.Properties.Name -contains $topField) -and $mini.$topField -and
            -not (($main.PSObject.Properties.Name -contains $topField) -and $main.$topField)) {
            $main | Add-Member -NotePropertyName $topField -NotePropertyValue $mini.$topField -Force
        }
    }

    [void](Write-BatchJson -BatchObject $main -Path $MainBatchPath)

    # Delete the chunk batch from stable drive now that it is merged.
    if (Test-Path -LiteralPath $MiniBatchPath) {
        try {
            Clear-BatchCache -Path $MiniBatchPath
            Remove-Item -LiteralPath $MiniBatchPath -Force -ErrorAction Stop
            Write-Verbose "Merge-ChunkBatch: deleted chunk batch '$MiniBatchPath' after merge."
        } catch {
            Write-Verbose "Merge-ChunkBatch: could not delete chunk batch '$MiniBatchPath' — $($_.Exception.Message)"
        }
    }
}

# ---------------------------------------------------------------------------
# Get-AllDestDirBatches
#   Reads the combined global batch file (dest/batches/Global-Batch.json) and returns
#   all step batch objects across every pipeline that has run under DestDir.
#   Each pipeline entry references its own pipeline manifest via batchIndexPath.
#   Returns a flat array of batch objects.
# ---------------------------------------------------------------------------
function Get-AllDestDirBatches {
    [CmdletBinding()]
    [OutputType([PSCustomObject[]])]
    param(
        [Parameter(Mandatory = $true)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$IncludeCorrupt,
        [Parameter(Mandatory = $false)][switch]$IncludeDuplicates
    )

    $globalBatchPath = script:Get-GlobalSettingsPath -DestDir $DestDir
    if (-not (Test-Path -LiteralPath $globalBatchPath)) { return @() }

    $globalBatch = $null
    try { $globalBatch = Get-Content -Raw -LiteralPath $globalBatchPath | ConvertFrom-Json }
    catch {
        Write-Verbose "Get-AllDestDirBatches: failed to parse global batch: $($_.Exception.Message)"
        return @()
    }

    if (-not $globalBatch -or -not ($globalBatch.PSObject.Properties.Name -contains 'pipelines')) { return @() }

    $batchesRoot = Join-Path (Resolve-Path -LiteralPath $DestDir).Path 'batches'
    $all = [System.Collections.ArrayList]::new()

    foreach ($entry in @($globalBatch.pipelines)) {
        if (-not $entry) { continue }
        $indexRelPath = if ($entry.PSObject.Properties.Name -contains 'batchIndexPath') { [string]$entry.batchIndexPath } else { '' }
        if ([string]::IsNullOrWhiteSpace($indexRelPath)) { continue }
        $indexAbs = Join-Path $batchesRoot ($indexRelPath -replace '^batches[\\/]', '' -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $indexAbs)) { continue }
        try {
            $pipelineManifest = Get-Content -Raw -LiteralPath $indexAbs | ConvertFrom-Json
        }
        catch {
            Write-Verbose "Get-AllDestDirBatches: failed to parse pipeline manifest '$indexAbs': $($_.Exception.Message)"
            continue
        }

        if (-not $pipelineManifest -or -not ($pipelineManifest.PSObject.Properties.Name -contains 'batches')) { continue }
        foreach ($relPath in @($pipelineManifest.batches)) {
            if ([string]::IsNullOrWhiteSpace([string]$relPath)) { continue }
            $absBatchPath = Join-Path $batchesRoot ([string]$relPath -replace '/', [System.IO.Path]::DirectorySeparatorChar)
            if (-not (Test-Path -LiteralPath $absBatchPath)) { Write-Verbose "Get-AllDestDirBatches: batch '$absBatchPath' not found — skipping."; continue }
            try {
                $readArgs = @{ Path = $absBatchPath }
                if ($IncludeCorrupt)    { $readArgs['IncludeCorrupt']    = $true }
                if ($IncludeDuplicates) { $readArgs['IncludeDuplicates'] = $true }
                $b = Read-BatchJson @readArgs
                if ($b) { [void]$all.Add($b) }
            }
            catch { Write-Verbose "Get-AllDestDirBatches: failed to load '$absBatchPath': $($_.Exception.Message)" }
        }
    }

    return @($all)
}

function Sync-BatchFolders {
    <#
    .SYNOPSIS
    Validates per-folder file counts against disk and refreshes stale folders.
    .DESCRIPTION
    For each folder in the batch, counts media files on disk.  If the count matches the
    stored mediaFileCount the folder is skipped.  When a mismatch is detected ExifTool
    is re-run on that specific directory (non-recursive) and the folder entry is rebuilt.
    .PARAMETER Batch
      The batch object returned by Read-BatchJson.
    .PARAMETER SourcePath
      Absolute root path of the media tree (== batch.sourcePath).
    .PARAMETER Extensions
      File extensions recognised as media files (defaults match Get-FileListBatch).
    .OUTPUTS
      The updated batch object.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Batch,
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string[]]$Extensions = @('jpg', 'jpeg', 'png', 'heic', 'dng', 'webp', 'mp4', 'mov')
    )

    if (-not (Get-Command exiftool -ErrorAction SilentlyContinue)) { throw 'ExifTool is not available.' }

    $extSet = [System.Collections.Generic.HashSet[string]]($Extensions | ForEach-Object { $_.ToLower() })
    $rawTemp = Join-Path $env:TEMP "exif_sync_$PID.json"

    foreach ($folder in $Batch.folders) {
        if ($null -eq $folder) { continue }
        $absDir = if ($folder.relativePath -eq '.') { $SourcePath } else { Join-Path $SourcePath $folder.relativePath }
        if (-not (Test-Path -LiteralPath $absDir)) { continue }

        # Count media files in this directory (non-recursive).
        $onDisk = @(Get-ChildItem -LiteralPath $absDir -File -ErrorAction SilentlyContinue |
            Where-Object { $extSet.Contains($_.Extension.TrimStart('.').ToLower()) }).Count

        if ($onDisk -eq $folder.mediaFileCount) { continue }

        Write-Verbose "Sync-BatchFolders: '$($folder.relativePath)' has $onDisk files on disk vs $($folder.mediaFileCount) in batch — refreshing."

        # Re-run ExifTool on this single directory (no recursion).
        $exifArgs = @(
            '-q', '-json',
            '-d', '"%Y-%m-%d %H:%M:%S"'
        )
        foreach ($ext in $Extensions) { $exifArgs += '-ext'; $exifArgs += $ext }

        try {
            Invoke-ExifTool @exifArgs "$absDir" > $rawTemp 2>$null
            $arr = if ((Test-Path -LiteralPath $rawTemp) -and (Get-Item -LiteralPath $rawTemp).Length -gt 0) {
                Get-Content -LiteralPath $rawTemp -Raw | ConvertFrom-Json
            }
            else { @() }
        }
        catch { $arr = @() }
        finally {
            if (Test-Path -LiteralPath $rawTemp) { Remove-Item -LiteralPath $rawTemp -Force -ErrorAction SilentlyContinue }
        }

        $updatedFiles = [System.Collections.ArrayList]::new()
        foreach ($rec in $arr) {
            $src = $null
            if ($rec.SourceFile) { $src = $rec.SourceFile -as [string] }
            if ([string]::IsNullOrWhiteSpace($src) -and $rec.FileName) { $src = $rec.FileName -as [string] }
            if ([string]::IsNullOrWhiteSpace($src)) { continue }

            $resolved = if ([System.IO.Path]::IsPathRooted($src)) { $src } else { Join-Path $absDir $src }
            $resolvedFull = Resolve-Path -LiteralPath $resolved -ErrorAction SilentlyContinue
            $resolvedPath = if ($resolvedFull) { $resolvedFull.Path } else { $resolved }
            if ([string]::IsNullOrWhiteSpace($resolvedPath)) { continue }

            $fi = Get-Item -LiteralPath $resolvedPath -ErrorAction SilentlyContinue
            $extLower = [System.IO.Path]::GetExtension($resolvedPath).TrimStart('.').ToLower()
            $fileType = if ($extLower -in @('mp4', 'mov')) { 'video' } elseif ($extLower -in @('jpg', 'jpeg', 'png', 'heic', 'dng', 'webp')) { 'image' } else { 'other' }

            $relFolderKey = $folder.relativePath

            $origMeta = $rec
            foreach ($rm in @('SourceFile', 'FileName', 'Directory')) {
                if ($origMeta.PSObject.Properties[$rm]) {
                    try { $origMeta.PSObject.Properties.Remove($rm) | Out-Null } catch { Write-Verbose "metadata property remove failed: $($_.Exception.Message)" }
                }
            }
            script:Expand-MetadataJsonStrings -Meta $origMeta
            $syncDateFields = [System.Collections.Generic.HashSet[string]]@(
                'DateTimeOriginal', 'CreateDate', 'MediaCreateDate', 'ModifyDate', 'DateCreated',
                'FileModifyDate', 'FileCreateDate', 'FileAccessDate',
                'TrackCreateDate', 'TrackModifyDate', 'MediaModifyDate',
                'GPSDateTime', 'CreationDate', 'CreationTime', 'ContentCreateDate',
                'EncodedDate', 'TaggedDate', 'DigitizedDate', 'DateAcquired',
                'SubSecCreateDate', 'SubSecDateTimeOriginal', 'SubSecModifyDate'
            )
            foreach ($dprop in @($origMeta.PSObject.Properties.Name)) {
                if (-not $syncDateFields.Contains($dprop)) { continue }
                $dval = $origMeta.$dprop
                $dtrim = if ($dval -is [System.Array]) { $dval[0].ToString() } else { $dval -as [string] }
                if ($dtrim) {
                    $dtrim = $dtrim.Trim('"')
                    $parsedD = ConvertFrom-ExifDateString -DateString $dtrim -Fallback $null
                    if ($parsedD) { $origMeta.$dprop = script:Format-IsoDate $parsedD }
                }
            }

            # derive metaDate using shared helper
            $metaDate = $null
            $dt = Get-BestExifDate -Rec $rec -ExtLower $extLower
            if ($dt) { $metaDate = script:Format-IsoDate $dt }
            if ($rawMeta) {
                $md = if ($rawMeta -is [System.Array]) { $rawMeta[0].ToString() } else { $rawMeta.ToString() }
                $parsedMd = ConvertFrom-ExifDateString -DateString $md.Trim('"') -Fallback $null
                if ($parsedMd) { $metaDate = script:Format-IsoDate $parsedMd }
            }
        }

        # Preserve steps from an existing batch record for this file if present.
        $existingSteps = ''
        $existingRecord = $folder.files | Where-Object { $_.originalFileName -eq [System.IO.Path]::GetFileName($resolvedPath) } | Select-Object -First 1
        if ($existingRecord -and $existingRecord.PSObject.Properties.Name -contains 'steps') {
            $existingSteps = if ($existingRecord.steps -is [array]) { $existingRecord.steps -join ',' } else { [string]$existingRecord.steps }
        }

        $record = [PSCustomObject]@{
            id               = if ($existingRecord) { $existingRecord.id } else { [guid]::NewGuid().ToString() }
            originalFileName = [System.IO.Path]::GetFileName($resolvedPath)
            originalFolder   = if ($relFolderKey -ne '.') { $relFolderKey } else { $null }
            fileType         = $fileType
            fileSizeInKb     = if ($fi) { [math]::Round($fi.Length / 1KB) } else { $null }
            originalFileDate = if ($fi) { script:Format-IsoDate $fi.LastWriteTime } else { $null }
            metaDate         = $metaDate
            source           = if (Get-Command Get-MediaSource -ErrorAction SilentlyContinue) { Get-MediaSource -OriginalMeta $origMeta -FileName ([System.IO.Path]::GetFileName($resolvedPath)) } else { 'unknown' }
            originalMeta     = $origMeta
            updatedMeta      = if ($existingRecord) { $existingRecord.updatedMeta } else { $null }
            steps            = $existingSteps
            corrupt          = if ($existingRecord -and $existingRecord.PSObject.Properties.Name -contains 'corrupt') { $existingRecord.corrupt } else { $false }
            corruptReason    = if ($existingRecord -and $existingRecord.PSObject.Properties.Name -contains 'corruptReason') { $existingRecord.corruptReason } else { $null }
            corruptFolder    = if ($existingRecord -and $existingRecord.PSObject.Properties.Name -contains 'corruptFolder') { $existingRecord.corruptFolder } else { $null }
        }
        # Prune null/empty/default fields; retain sentinel fields even when null.
        $syncSentinels = @('updatedMeta', 'originalFolder')
        foreach ($sp in @($record.PSObject.Properties.Name)) {
            if ($sp -in $syncSentinels) { continue }
            $sv = $record.$sp
            if ($null -eq $sv -or
                ($sv -is [string] -and $sv.Length -eq 0) -or
                ($sv -is [bool] -and -not $sv) -or
                ($sv -is [System.Array] -and $sv.Length -eq 0)) { $record.PSObject.Properties.Remove($sp) | Out-Null }
        }
        [void]$updatedFiles.Add($record)
    }

    # Live Photo pairing: MOV components inherit the metaDate of their paired HEIC/JPG image.
    $liveImageMeta = @{}
    foreach ($f in $updatedFiles) {
        if ($f.fileType -eq 'image' -and $f.metaDate) {
            $canon = Get-BaseNameWithoutNumberSuffix -FileName ([System.IO.Path]::GetFileNameWithoutExtension($f.originalFileName))
            if (-not $liveImageMeta.ContainsKey($canon)) { $liveImageMeta[$canon] = $f.metaDate }
        }
    }
    foreach ($f in $updatedFiles) {
        $fExt = [System.IO.Path]::GetExtension($f.originalFileName).TrimStart('.').ToLower()
        if ($f.fileType -eq 'video' -and $fExt -eq 'mov') {
            $canon = Get-BaseNameWithoutNumberSuffix -FileName ([System.IO.Path]::GetFileNameWithoutExtension($f.originalFileName))
            if ($liveImageMeta.ContainsKey($canon)) {
                $f | Add-Member -NotePropertyName 'metaDate' -NotePropertyValue $liveImageMeta[$canon] -Force
            }
        }
    }

    $folder | Add-Member -NotePropertyName 'files' -NotePropertyValue $updatedFiles.ToArray() -Force
    $folder | Add-Member -NotePropertyName 'mediaFileCount' -NotePropertyValue $updatedFiles.Count -Force
}

# when dot-sourced for helper functions we must not exit early; the old return
# would stop execution before subsequent function definitions (e.g. Write-ProgressBatch).
# The batch object is returned by its producer functions, so a top-level return is unnecessary.
# return $Batch



function Write-ProgressBatch {
    <#
    .SYNOPSIS
    Writes progress messages in batches to avoid console I/O bottleneck.
    .PARAMETER Current
    Current item number being processed.
    .PARAMETER Total
    Total number of items to process.
    .PARAMETER Message
    The progress message to display.
    .PARAMETER BatchSize
    How often to update progress (default: 50).
    #>
    param(
        [Parameter(Mandatory = $true)]
        [int]$Current,
        [Parameter(Mandatory = $true)]
        [int]$Total,
        [Parameter(Mandatory = $true)]
        [string]$Message,
        [Parameter(Mandatory = $false)]
        [int]$BatchSize = 50
    )

    if ($Current % $BatchSize -ne 0 -and $Current -ne $Total) { return }

    # Use inline ANSI progress bar when the terminal supports it; fall back to Write-Progress.
    $canRender = $false
    try { $canRender = script:Test-ProgressRenderEnabled }
    catch { Write-Verbose "BatchJson: Test-ProgressRenderEnabled failed: $($_.Exception.Message)" }

    if ($canRender) {
        try {
            Set-StepProgress -Label $Message -Current $Current -Total $Total
        }
        catch {
            $percent = [math]::Round(($Current / $Total) * 100)
            Write-Progress -Activity $Message -Status "$Current / $Total ($percent%)" -PercentComplete $percent -Id 2 -ParentId 1
            if ($Current -eq $Total) { Write-Progress -Activity $Message -Completed -Id 2 }
        }
    }
    else {
        $percent = [math]::Round(($Current / $Total) * 100)
        Write-Progress -Activity $Message -Status "$Current / $Total ($percent%)" -PercentComplete $percent -Id 2 -ParentId 1
        if ($Current -eq $Total) { Write-Progress -Activity $Message -Completed -Id 2 }
    }
}

# -----------------------------------------------------------------------------
# Helpers moved here from `MediaProcessing.psm1` because they are reused by batch
# workflows and should live with other batch-related helpers.
# -----------------------------------------------------------------------------
function Copy-FilesToTemp {
    <#
    .SYNOPSIS
    Copies a set of files from a source folder into a temp folder and returns an object with Success and DestinationPath.
    .PARAMETER SourcePath
    The original folder path (used to compute relative paths).
    .PARAMETER TempPath
    The base temporary path where a new folder will be created.
    .PARAMETER FolderName
    The name for the temp folder under TempPath.
    .PARAMETER Files
    Array of FileInfo objects or paths to copy.
    .PARAMETER FolderObject
    Optional batch folder PSCustomObject.  When provided its runtime-only
    tempPath property is set to the destination path on success.
    .PARAMETER SpaceMultiplier
    Optional multiplier for available space checks (not implemented in simple helper).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$TempPath,
        [Parameter(Mandatory = $true)][string]$FolderName,
        [Parameter(Mandatory = $true)][array]$Files,
        [Parameter(Mandatory = $false)][object]$FolderObject = $null,
        [Parameter(Mandatory = $false)][double]$SpaceMultiplier = 1.0
    )

    # Resolve and validate file paths up-front, computing total bytes required
    $filePaths = @()
    foreach ($f in $Files) {
        $p = if ($f -is [string]) { $f } else { $f.FullName }
        if (-not (Test-Path -LiteralPath $p)) {
            return [PSCustomObject]@{
                Success = $false
                Error   = "File not found: $p"
            }
        }
        $filePaths += (Resolve-Path -LiteralPath $p).Path
    }

    $totalBytes = 0
    foreach ($p in $filePaths) {
        try { $totalBytes += (Get-Item -LiteralPath $p).Length } catch { return [PSCustomObject]@{ Success = $false; Error = "Failed to stat file: $p" } }
    }

    $requiredBytes = [int64]([math]::Ceiling($totalBytes * $SpaceMultiplier))

    # Determine drive root for TempPath (fallback to $env:TEMP when needed)
    try {
        $driveRoot = [System.IO.Path]::GetPathRoot($TempPath)
        if (-not $driveRoot -or -not (Test-Path -LiteralPath $driveRoot)) { $driveRoot = [System.IO.Path]::GetPathRoot($env:TEMP) }
    }
    catch { $driveRoot = [System.IO.Path]::GetPathRoot($env:TEMP) }

    try {
        $available = Get-AvailableSpace -Path $driveRoot
    }
    catch { $available = $null }

    if ($null -ne $available -and $available -lt $requiredBytes) {
        return [PSCustomObject]@{
            Success = $false
            Error   = "Insufficient space on drive '$driveRoot'. Required: $requiredBytes bytes, Available: $available bytes"
        }
    }

    try {
        $dest = Join-Path $TempPath $FolderName
        # Suppress PS native progress for Remove-Item; it reports "Removed N of M files"
        # using its own item count that can exceed our file total (folders count separately).
        $prevPref = $ProgressPreference
        $ProgressPreference = 'SilentlyContinue'
        try { if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue } }
        finally { $ProgressPreference = $prevPref }
        New-Item -Path $dest -ItemType Directory -Force | Out-Null

        $total = $Files.Count
        $totalMB = [math]::Round($totalBytes / 1MB, 1)

        # Clear ANSI bars so the copy announcement writes to a clean line, then redraw.
        try { script:Clear-ActiveProgressBars } catch { Write-Verbose 'Copy-FilesToTemp: Clear-ActiveProgressBars unavailable.' }
        Write-Information "Copying $total file(s) ($totalMB MB)`n  From: $SourcePath`n  To:   $dest" -InformationAction Continue
        try { script:Render-ActiveProgressBars } catch { Write-Verbose 'Copy-FilesToTemp: Render-ActiveProgressBars unavailable.' }

        $i = 0
        foreach ($f in $Files) {
            $filePath = if ($f -is [string]) { $f } else { $f.FullName }
            try {
                if ([string]::IsNullOrWhiteSpace($SourcePath) -or [string]::IsNullOrWhiteSpace($filePath)) { throw 'EmptyPath' }
                $relative = Get-RelativePath -BasePath $SourcePath -TargetPath $filePath
            }
            catch {
                # Fallback to basename when relative path computation fails
                $relative = [System.IO.Path]::GetFileName($filePath)
            }
            $target = Join-Path $dest $relative
            $td = Split-Path $target -Parent
            if (-not (Test-Path -LiteralPath $td)) { New-Item -Path $td -ItemType Directory -Force | Out-Null }
            Copy-Item -LiteralPath $filePath -Destination $target -Force -ErrorAction Stop
            $i++
            Write-ProgressBatch -Current $i -Total $total -Message 'Copying files to temp' -BatchSize 50
        }

        $resolvedDest = (Resolve-Path $dest).Path
        # Set the runtime tempPath on the folder object when the caller provides one.
        if ($null -ne $FolderObject) {
            $FolderObject | Add-Member -NotePropertyName 'tempPath' -NotePropertyValue $resolvedDest -Force
        }
        return [PSCustomObject]@{
            Success         = $true
            DestinationPath = $resolvedDest
        }
    }
    catch {
        return [PSCustomObject]@{
            Success = $false
            Error   = $_.Exception.Message
        }
    }
}

function Set-IndexingDisabled {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    try {
        $folder = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($PSCmdlet.ShouldProcess($Path, 'Disable indexing')) {
            $folder.Attributes = $folder.Attributes -bor [System.IO.FileAttributes]::NotContentIndexed
            return $true
        }
        else {
            Write-Verbose 'Set-IndexingDisabled: WhatIf - skipping'
            return $false
        }
    }
    catch {
        Write-Warning "Failed to disable indexing on '$Path': $_"
        return $false
    }
}

function Get-ChangedFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $false)][switch]$Recursive
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw ('The folder path "' + $Path + '" does not exist.') }

    $items = Get-ChildItem -LiteralPath $Path -File -Recurse:([bool]$Recursive.IsPresent) -ErrorAction SilentlyContinue
    $out = foreach ($f in $items) {
        [PSCustomObject]@{
            Name          = $f.Name
            FullName      = $f.FullName
            LastWriteTime = $f.LastWriteTime
            Length        = $f.Length
        }
    }
    return $out
}

function script:Invoke-BulkExifWrite {
    <#
    .SYNOPSIS
      Writes EXIF/XMP metadata to multiple files in a single exiftool invocation via CSV import.
    .DESCRIPTION
      Accepts an array of write-request objects, builds a temp CSV, calls exiftool once with
      -csv=<file>, and cleans up.  This is significantly more efficient than one exiftool call
      per file or per date group.
    .PARAMETER WriteRequests
      Array of [PSCustomObject]@{ SourceFile = '<absolute path>'; Fields = @{ TagName = 'value'; ... } }
    .PARAMETER OverwriteOriginal
      When set, passes -overwrite_original to exiftool (no sidecar backup file).
    .OUTPUTS
      [PSCustomObject]@{ Success = [bool]; Written = [int]; Errors = [System.Collections.ArrayList] }
    #>
    param(
        [Parameter(Mandatory = $true)][object[]]$WriteRequests,
        [Parameter(Mandatory = $false)][switch]$OverwriteOriginal
    )

    if ($WriteRequests.Count -eq 0) {
        return [PSCustomObject]@{ Success = $true; Written = 0; Errors = [System.Collections.ArrayList]::new() }
    }

    # Collect superset of tag names across all requests — these become CSV columns.
    $allTags = [System.Collections.Generic.LinkedList[string]]::new()
    $tagSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($req in $WriteRequests) {
        foreach ($tag in $req.Fields.Keys) {
            if ($tagSet.Add($tag)) { [void]$allTags.AddLast($tag) }
        }
    }

    # Build CSV rows (RFC 4180: quote fields containing comma, newline, or double-quote).
    $rows = [System.Collections.ArrayList]::new()
    $header = 'SourceFile,' + ($allTags -join ',')
    [void]$rows.Add($header)

    foreach ($req in $WriteRequests) {
        $cells = [System.Collections.ArrayList]::new()
        [void]$cells.Add((script:EscapeCsvCell $req.SourceFile))
        foreach ($tag in $allTags) {
            $val = if ($req.Fields.Contains($tag)) { $req.Fields[$tag] } else { '' }
            [void]$cells.Add((script:EscapeCsvCell ([string]$val)))
        }
        [void]$rows.Add(($cells -join ','))
    }

    $csv = [System.IO.Path]::Combine($env:TEMP, "exif_bulk_write_$PID.csv")
    $argFile = [System.IO.Path]::Combine($env:TEMP, "exif_bulk_write_args_$PID.txt")
    $errors = [System.Collections.ArrayList]::new()
    $written = 0
    $success = $false

    try {
        [System.IO.File]::WriteAllLines($csv, $rows, [System.Text.UTF8Encoding]::new($false))

        # Write all args (csv path, overwrite flag, file list) to an argfile.
        # This avoids the Windows 32767-char CreateProcess command-line limit and also
        # sidesteps a PS7 bug where $OutputEncoding causes StandardOutputEncoding to be
        # set without RedirectStandardOutput in non-interactive (background task) contexts.
        $argLines = [System.Collections.ArrayList]::new()
        [void]$argLines.Add("-csv=$csv")
        if ($OverwriteOriginal) { [void]$argLines.Add('-overwrite_original') }
        foreach ($req in $WriteRequests) { [void]$argLines.Add($req.SourceFile) }
        [System.IO.File]::WriteAllLines($argFile, $argLines, [System.Text.UTF8Encoding]::new($false))

        $output = Invoke-ExifTool '-@' $argFile 2>&1
        $exitCode = $LASTEXITCODE

        # Parse exiftool summary line, e.g. "1 image files updated"
        foreach ($line in $output) {
            $lineStr = [string]$line
            if ($lineStr -match '(\d+)\s+(?:image\s+)?files?\s+updated') {
                $written += [int]$Matches[1]
            }

            if ($lineStr -match 'error|fail' -and $exitCode -ne 0) {
                [void]$errors.Add($lineStr.Trim())
            }
        }
        $success = ($exitCode -eq 0)
        if (-not $success -and $errors.Count -eq 0) {
            [void]$errors.Add("exiftool exited with code $exitCode")
        }
    }
    finally {
        if (Test-Path -LiteralPath $csv) { Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $argFile) { Remove-Item -LiteralPath $argFile -Force -ErrorAction SilentlyContinue }
    }

    return [PSCustomObject]@{ Success = $success; Written = $written; Errors = $errors }
}

function script:EscapeCsvCell {
    param([string]$Value)
    if ($Value -match '[,"\r\n]') { return '"' + $Value.Replace('"', '""') + '"' }
    return $Value
}

function script:Add-RightsFields {
    <#
    .SYNOPSIS
      Injects IPTC/PLUS rights restriction fields into an existing fields dictionary.
      Call this before passing a write-request to Invoke-BulkExifWrite so the rights
      fields are written in the same exiftool invocation as the rest of the metadata.
    .PARAMETER Fields
      The Fields hashtable (or OrderedDictionary) belonging to a write request.
    #>
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Fields
    )
    $Fields['XMP-plus:DataMining#'] = 'DMI-PROHIBITED-GENAIMLTRAINING'
    $Fields['XMP-xmpRights:Marked'] = 'True'
    $Fields['XMP-plus:ImageFileConstraints'] = 'IF-MMD'
    $Fields['XMP-xmpRights:UsageTerms'] = 'Private - All rights reserved'
}


# Resolve-BatchInput
#   Resolves -BatchJsonPath or -Path into a loaded batch plus the lookup
#   structures shared by all rename functions.
#   Moved here from Rename-Files.ps1.
# ---------------------------------------------------------------------------
function Resolve-BatchInput {
    param(
        [string]$BatchJsonPath,
        [string]$Path,
        [string]$DefaultBasePath = '.'
    )
    $resolvedBase = $DefaultBasePath
    if ($BatchJsonPath) {
        # Drain any in-flight async Write-BatchJson before checking file existence.
        Wait-PendingBatchWrite -Path $BatchJsonPath
        if (-not (Test-Path -LiteralPath $BatchJsonPath)) { throw "Batch JSON path '$BatchJsonPath' does not exist." }
        $jsonToUse = $BatchJsonPath
    }
    elseif ($Path) {
        if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
        $existing = Find-BatchJson -Path (Resolve-Path -LiteralPath $Path).Path
        $jsonToUse = if ($existing) { $existing } else { Get-FileListBatch -Path $Path }
        $resolvedBase = $Path
    }
    else { throw 'Either -BatchJsonPath or -Path must be provided.' }

    $batch = Read-BatchJson -Path $jsonToUse
    $allBatchFiles = [System.Collections.ArrayList]::new()
    foreach ($folder in $batch.folders) {
        foreach ($f in $folder.files) { [void]$allBatchFiles.Add($f) }
    }

    $fileToRecord = @{}
    foreach ($f in $allBatchFiles) { if ($f.resolvedPath) { $fileToRecord[$f.resolvedPath] = $f } }

    return [PSCustomObject]@{
        JsonPath     = $jsonToUse
        BasePath     = $resolvedBase
        Batch        = $batch
        AllFiles     = $allBatchFiles
        FileToRecord = $fileToRecord
    }
}

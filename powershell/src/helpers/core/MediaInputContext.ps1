<#
.SYNOPSIS
    Shared helpers for resolving a media input path (folder, zip folder, or single zip)
    into a RAM-aware extraction plan that orchestrators can iterate over.

.DESCRIPTION
    Three private functions used by orchestrators (Repair-SnapchatMetadata, Repair-GalleryMedia, etc.):

      New-MediaInputContext   — analyse the path, peek inside zips, assign Ram/Disk targets.
      Expand-MediaInputBatch  — extract one batch to the RAM temp folder or the expanded/ folder.
      Remove-MediaInputBatch  — delete a completed RAM batch to free space for the next one.

    None of these are exported; callers access them via InModuleScope or by dot-sourcing this file.
#>

<#
.SYNOPSIS
    Analyses a media input path and returns a RAM-aware extraction plan.
.PARAMETER Path
    Path to a media folder, a folder that contains .zip files, or a single .zip file.
.PARAMETER PriorityFolders
    Sub-folder names (first path segment inside a zip) that should be extracted first and
    persisted to the expanded/ folder even when Target='Ram'.  E.g. @('json') for Snapchat.
.PARAMETER RamQueryProvider
    Test-injection scriptblock that returns [long] available RAM bytes.
    When omitted the function queries the 'Memory\Available MBytes' performance counter.
.OUTPUTS
    PSCustomObject {
        InputType            = 'Folder' | 'ZipFolder' | 'ZipFile'
        SourcePath           = [string]
        ExpandedFolderPath   = [string]    # null for Folder mode
        TotalExpandedBytes   = [long]
        RecommendedTempBytes = [long]      # max(largestRamBatch * 1.2, 512 MB)
        ExtractionPlan       = [PSCustomObject[]]   # ordered ExtractionBatch list
        PriorityFolders      = [string[]]
        BatchJsonFields      = [ordered]@{ inputType; totalExpandedBytes;
                                           expandedFolderPath; extractionBatches }
    }
#>
function New-MediaInputContext {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $false)][string[]]$PriorityFolders = @(),
        [Parameter(Mandatory = $false)][scriptblock]$RamQueryProvider,
        [Parameter(Mandatory = $false)][long]$RamReserveBytes,
        [Parameter(Mandatory = $false)][double]$RamReservePercent
    )

    # ------------------------------------------------------------------
    # Step 1: resolve and validate the path
    # ------------------------------------------------------------------
    $resolved = [System.IO.Path]::GetFullPath($Path.TrimEnd('/\'))
    $isFile = [System.IO.File]::Exists($resolved)
    $isDir  = [System.IO.Directory]::Exists($resolved)
    if (-not $isFile -and -not $isDir) {
        throw "New-MediaInputContext: Path does not exist: '$resolved'"
    }

    # ------------------------------------------------------------------
    # Step 2: detect InputType
    # ------------------------------------------------------------------
    $inputType = $null
    $zipPaths  = @()

    if ($isFile) {
        if ($resolved.ToLower().EndsWith('.zip')) {
            $inputType = 'ZipFile'
            $zipPaths  = @($resolved)
        } else {
            throw "New-MediaInputContext: Path is a file but not a .zip: '$resolved'"
        }
    } else {
        $zips = @(Get-ChildItem -LiteralPath $resolved -File -Filter '*.zip' -ErrorAction SilentlyContinue)
        if ($zips.Count -gt 0) {
            $inputType = 'ZipFolder'
            $zipPaths  = @($zips | ForEach-Object { $_.FullName })
        } else {
            $inputType = 'Folder'
        }
    }

    # ------------------------------------------------------------------
    # Step 3: expanded folder path (sibling to the zip source)
    # ------------------------------------------------------------------
    $expandedFolderPath = $null
    if ($inputType -eq 'ZipFile') {
        $expandedFolderPath = Join-Path ([System.IO.Path]::GetDirectoryName($resolved)) 'expanded'
    } elseif ($inputType -eq 'ZipFolder') {
        $expandedFolderPath = Join-Path $resolved 'expanded'
    }

    # ------------------------------------------------------------------
    # Step 4: build the raw batch list
    # ------------------------------------------------------------------
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

    $rawBatches = [System.Collections.ArrayList]::new()
    $batchIndex = 0

    if ($inputType -eq 'Folder') {
        $folderBytes = Get-FolderSize -Path $resolved -Recurse
        if ($null -eq $folderBytes) { $folderBytes = [long]0 }
        [void]$rawBatches.Add([PSCustomObject]@{
            BatchIndex        = 0
            ZipPath           = $null
            FolderPath        = $resolved
            UncompressedBytes = [long]$folderBytes
            IsPriority        = $false
            PriorityEntries   = @()
            MediaEntries      = @()
            Target            = 'Disk'
            ExtractedTo       = $null
            Processed         = $false
        })
    } else {
        foreach ($zipPath in $zipPaths) {
            $uncompressedBytes = [long]0
            $priorityEntries   = [System.Collections.ArrayList]::new()
            $mediaEntries      = [System.Collections.ArrayList]::new()
            $isPriority        = $false

            try {
                $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
                try {
                    foreach ($entry in $archive.Entries) {
                        if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                        $uncompressedBytes += [long]$entry.Length
                        $firstSegment = ($entry.FullName -split '[/\\]')[0]
                        if ($PriorityFolders.Count -gt 0 -and $PriorityFolders -contains $firstSegment) {
                            [void]$priorityEntries.Add($entry.FullName)
                            $isPriority = $true
                        } else {
                            [void]$mediaEntries.Add($entry.FullName)
                        }
                    }
                }
                finally { $archive.Dispose() }
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'Setup' -Function 'New-MediaInputContext' `
                    -Message ("Failed to inspect zip '{0}': {1}" -f $zipPath, $_.Exception.Message)
            }

            [void]$rawBatches.Add([PSCustomObject]@{
                BatchIndex        = $batchIndex
                ZipPath           = $zipPath
                FolderPath        = $null
                UncompressedBytes = $uncompressedBytes
                IsPriority        = $isPriority
                PriorityEntries   = $priorityEntries.ToArray()
                MediaEntries      = $mediaEntries.ToArray()
                Target            = $null
                ExtractedTo       = $null
                Processed         = $false
            })
            $batchIndex++
        }
    }

    # ------------------------------------------------------------------
    # Step 5: sort (priority first, then ascending by size) and re-index
    # ------------------------------------------------------------------
    $batches = @($rawBatches | Sort-Object -Property @(
        @{ Expression = { if ($_.IsPriority) { 0 } else { 1 } }; Ascending = $true },
        @{ Expression = 'UncompressedBytes'; Ascending = $true }
    ))
    for ($i = 0; $i -lt $batches.Count; $i++) { $batches[$i].BatchIndex = $i }

    # ------------------------------------------------------------------
    # Step 6: query available RAM
    # ------------------------------------------------------------------
    $availableRamBytes = [long]0
    try {
        if ($null -ne $RamQueryProvider) {
            $availableRamBytes = [long](& $RamQueryProvider)
        } else {
            try {
                $availMB = (Get-Counter '\Memory\Available MBytes' -ErrorAction Stop).CounterSamples[0].CookedValue
                $availableRamBytes = [long]($availMB * 1MB)
            }
            catch {
                try {
                    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
                    if ($os -and $os.FreePhysicalMemory) {
                        $availableRamBytes = [long]$os.FreePhysicalMemory * 1KB
                    }
                }
                catch {
                    throw $_
                }
            }
        }
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'Setup' -Function 'New-MediaInputContext' `
            -Message ("Failed to query available RAM: {0}. All batches will use disk." -f $_.Exception.Message)
    }

    if ($null -ne $RamReserveBytes -and $RamReserveBytes -gt 0) {
        $reserveBytes = [long]$RamReserveBytes
    }
    elseif ($PSBoundParameters.ContainsKey('RamReservePercent') -and $RamReservePercent -gt 0 -and $RamReservePercent -lt 1) {
        $reserveBytes = [long][math]::Max([long]512MB, [long][math]::Min([long]4GB, [long][math]::Floor($availableRamBytes * $RamReservePercent)))
    }
    else {
        $reserveBytes = [long]4GB
    }

    $ramHeadroom  = [math]::Max([long]0, $availableRamBytes - $reserveBytes)
    $ramUsed      = [long]0

    # ------------------------------------------------------------------
    # Step 7: assign Target to each batch
    # ------------------------------------------------------------------
    foreach ($batch in $batches) {
        if ($null -ne $batch.Target) { continue }   # Folder mode batches are pre-set to 'Disk'
        if ($ramUsed + $batch.UncompressedBytes -le $ramHeadroom) {
            $batch.Target = 'Ram'
            $ramUsed += $batch.UncompressedBytes
        } else {
            $batch.Target = 'Disk'
        }
    }

    # ------------------------------------------------------------------
    # Step 8: compute aggregate sizes
    # ------------------------------------------------------------------
    $totalSum = ($batches | Measure-Object -Property UncompressedBytes -Sum).Sum
    $totalExpandedBytes = if ($null -eq $totalSum) { [long]0 } else { [long]$totalSum }

    $maxBatchBytes = [long]0
    foreach ($b in $batches) {
        if ($b.UncompressedBytes -gt $maxBatchBytes) {
            $maxBatchBytes = $b.UncompressedBytes
        }
    }
    $recommendedTempBytes = [long][math]::Max([long]512MB, [long][math]::Ceiling($maxBatchBytes * 1.2))

    # ------------------------------------------------------------------
    # Step 9: log summary and return
    # ------------------------------------------------------------------
    $ramBatchCount  = @($batches | Where-Object { $_.Target -eq 'Ram' }).Count
    $diskBatchCount = @($batches | Where-Object { $_.Target -eq 'Disk' }).Count
    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'New-MediaInputContext' `
        -Message ("InputType={0}, Batches={1}, TotalBytes={2}, RamBatches={3}, DiskBatches={4}" -f `
            $inputType, $batches.Count, (Format-FileSize -Bytes $totalExpandedBytes),
            $ramBatchCount, $diskBatchCount)

    return [PSCustomObject]@{
        InputType            = $inputType
        SourcePath           = $resolved
        ExpandedFolderPath   = $expandedFolderPath
        TotalExpandedBytes   = $totalExpandedBytes
        LargestBatchBytes    = $maxBatchBytes
        RecommendedTempBytes = $recommendedTempBytes
        ExtractionPlan       = $batches
        PriorityFolders      = $PriorityFolders
        BatchJsonFields      = [ordered]@{
            inputType          = $inputType
            totalExpandedBytes = $totalExpandedBytes
            expandedFolderPath = $expandedFolderPath
            extractionBatches  = $batches.Count
        }
    }
}

<#
.SYNOPSIS
    Extracts one batch from the extraction plan, targeting RAM or the expanded/ folder on disk.
.PARAMETER Context
    Context object returned by New-MediaInputContext.
.PARAMETER Batch
    One ExtractionBatch entry from Context.ExtractionPlan.
.PARAMETER TempPath
    Root of the RAM temp folder (e.g. R:\MediaConverterTemp).  When null the batch is always
    extracted to the expanded/ folder on disk regardless of the Target assignment.
.OUTPUTS
    PSCustomObject { Success, ExtractedTo, FilesExtracted, Errors }
#>
function Expand-MediaInputBatch {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$Context,
        [Parameter(Mandatory = $true)][PSCustomObject]$Batch,
        [Parameter(Mandatory = $false)][string]$TempPath
    )

    # Folder mode — nothing to extract; files are already in place.
    if ($Context.InputType -eq 'Folder') {
        $Batch.ExtractedTo = $Batch.FolderPath
        return [PSCustomObject]@{ Success = $true; ExtractedTo = $Batch.FolderPath; FilesExtracted = 0; Errors = @() }
    }

    # Determine where to extract this batch.
    if ($Batch.Target -eq 'Ram' -and -not [string]::IsNullOrWhiteSpace($TempPath)) {
        $extractRoot = Join-Path $TempPath ("batch_{0}" -f $Batch.BatchIndex)
    } else {
        $extractRoot = Join-Path $Context.ExpandedFolderPath ("batch_{0}" -f $Batch.BatchIndex)
    }

    if ($PSCmdlet.ShouldProcess($extractRoot, 'Create extraction directory')) {
        if (-not (Test-Path -LiteralPath $extractRoot)) {
            New-Item -Path $extractRoot -ItemType Directory -Force | Out-Null
        }
    }

    $filesExtracted = 0
    $errors = [System.Collections.ArrayList]::new()

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

    if ($PSCmdlet.ShouldProcess($Batch.ZipPath, 'Extract zip entries')) {
        try {
            $archive = [System.IO.Compression.ZipFile]::OpenRead($Batch.ZipPath)
            try {
                foreach ($entry in $archive.Entries) {
                    if ([string]::IsNullOrEmpty($entry.Name)) { continue }

                    $destRelative = $entry.FullName -replace '/', [System.IO.Path]::DirectorySeparatorChar
                    $destPath     = Join-Path $extractRoot $destRelative
                    $destDir      = [System.IO.Path]::GetDirectoryName($destPath)

                    if (-not (Test-Path -LiteralPath $destDir)) {
                        New-Item -Path $destDir -ItemType Directory -Force | Out-Null
                    }

                    # Collision handling: append -1, -2, … before extension.
                    if (Test-Path -LiteralPath $destPath) {
                        $base    = [System.IO.Path]::GetFileNameWithoutExtension($destPath)
                        $ext     = [System.IO.Path]::GetExtension($destPath)
                        $counter = 1
                        do {
                            $destPath = Join-Path $destDir ("${base}-${counter}${ext}")
                            $counter++
                        } while (Test-Path -LiteralPath $destPath)
                    }

                    # ExtractToFile is a C# extension method — not callable directly in PowerShell.
                    # Use stream copy instead (same pattern as Expand-SnapchatExport).
                    try {
                        $entryStream = $entry.Open()
                        try {
                            $fileStream = [System.IO.File]::Create($destPath)
                            try { $entryStream.CopyTo($fileStream) }
                            finally { $fileStream.Dispose() }
                        }
                        finally { $entryStream.Dispose() }
                        $filesExtracted++
                    }
                    catch {
                        [void]$errors.Add("Entry '$($entry.FullName)': $($_.Exception.Message)")
                        Write-ProcessingLog -Level 'Warning' -EventType 'Extraction' -Function 'Expand-MediaInputBatch' `
                            -Message ("Failed to extract entry '{0}': {1}" -f $entry.FullName, $_.Exception.Message)
                    }
                }
            }
            finally { $archive.Dispose() }
        }
        catch {
            [void]$errors.Add($_.Exception.Message)
            Write-ProcessingLog -Level 'Warning' -EventType 'Extraction' -Function 'Expand-MediaInputBatch' `
                -Message ("Failed to open zip '{0}': {1}" -f $Batch.ZipPath, $_.Exception.Message)
            return [PSCustomObject]@{ Success = $false; ExtractedTo = $null; FilesExtracted = 0; Errors = $errors.ToArray() }
        }
    }

    # For RAM batches, persist priority entries to the expanded/ folder so they survive
    # after Remove-MediaInputBatch clears the RAM copy.
    if ($Batch.Target -eq 'Ram' -and $Batch.PriorityEntries.Count -gt 0) {
        foreach ($entryRelPath in $Batch.PriorityEntries) {
            $srcFile = Join-Path $extractRoot ($entryRelPath -replace '/', [System.IO.Path]::DirectorySeparatorChar)
            $dstFile = Join-Path $Context.ExpandedFolderPath ($entryRelPath -replace '/', [System.IO.Path]::DirectorySeparatorChar)
            $dstDir  = [System.IO.Path]::GetDirectoryName($dstFile)
            if (-not (Test-Path -LiteralPath $dstDir)) {
                New-Item -Path $dstDir -ItemType Directory -Force | Out-Null
            }
            if (Test-Path -LiteralPath $srcFile) {
                Copy-Item -LiteralPath $srcFile -Destination $dstFile -Force -ErrorAction SilentlyContinue
            }
        }
    }

    $Batch.ExtractedTo = $extractRoot
    return [PSCustomObject]@{
        Success        = ($errors.Count -eq 0)
        ExtractedTo    = $extractRoot
        FilesExtracted = $filesExtracted
        Errors         = $errors.ToArray()
    }
}

<#
.SYNOPSIS
    Removes a completed RAM batch from the temp folder to reclaim space for the next batch.
.DESCRIPTION
    Only acts on batches with Target='Ram'.  Disk batches are left in the expanded/ folder
    for the caller to clean up.  Silently no-ops when ExtractedTo is empty or lies outside
    TempPath (safety guard against deleting unrelated paths).
.PARAMETER Context
    Context object returned by New-MediaInputContext.
.PARAMETER Batch
    The completed ExtractionBatch whose temp files should be removed.
.PARAMETER TempPath
    Root of the RAM temp folder.  Used as a safety boundary: only paths that start with
    TempPath (case-insensitive) are deleted.
.OUTPUTS
    PSCustomObject { Success, BytesFreed, Errors }
#>
function Remove-MediaInputBatch {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$Context,
        [Parameter(Mandatory = $true)][PSCustomObject]$Batch,
        [Parameter(Mandatory = $false)][string]$TempPath
    )

    # $Context is part of the API contract for consistency with Expand-MediaInputBatch;
    # not needed for the removal logic itself.
    $null = $Context

    # No-op for Disk batches — they persist in the expanded/ folder for the caller.
    if ($Batch.Target -ne 'Ram') {
        $Batch.Processed = $true
        return [PSCustomObject]@{ Success = $true; BytesFreed = [long]0; Errors = @() }
    }

    # Guard: nothing to remove.
    if ([string]::IsNullOrWhiteSpace($Batch.ExtractedTo)) {
        $Batch.Processed = $true
        return [PSCustomObject]@{ Success = $true; BytesFreed = [long]0; Errors = @() }
    }

    # Guard: only remove paths confirmed to be inside TempPath.
    if ([string]::IsNullOrWhiteSpace($TempPath) -or
        -not $Batch.ExtractedTo.StartsWith($TempPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        $Batch.Processed = $true
        return [PSCustomObject]@{ Success = $true; BytesFreed = [long]0; Errors = @() }
    }

    # Measure bytes to free before deleting.
    $bytesFreed = [long]0
    try {
        $measured = Get-FolderSize -Path $Batch.ExtractedTo -Recurse
        if ($null -ne $measured) { $bytesFreed = [long]$measured }
    }
    catch {
        Write-Verbose ("Remove-MediaInputBatch: Could not measure folder size for '{0}': {1}" -f $Batch.ExtractedTo, $_.Exception.Message)
    }

    $errors = [System.Collections.ArrayList]::new()
    try {
        if ($PSCmdlet.ShouldProcess($Batch.ExtractedTo, 'Remove extracted batch from RAM')) {
            Remove-Item -LiteralPath $Batch.ExtractedTo -Recurse -Force -ErrorAction Stop
        }
    }
    catch {
        [void]$errors.Add($_.Exception.Message)
        Write-ProcessingLog -Level 'Warning' -EventType 'Cleanup' -Function 'Remove-MediaInputBatch' `
            -Message ("Failed to remove batch directory '{0}': {1}" -f $Batch.ExtractedTo, $_.Exception.Message)
    }

    $Batch.ExtractedTo = $null
    $Batch.Processed   = $true

    return [PSCustomObject]@{
        Success    = ($errors.Count -eq 0)
        BytesFreed = $bytesFreed
        Errors     = $errors.ToArray()
    }
}

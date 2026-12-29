<#
.SYNOPSIS
    Find and quarantine duplicate media files using content-based hashing.

.DESCRIPTION
    Reads metadata into the batch file for any files that are missing it, then
    computes a content hash for each media file (stripping metadata before hashing
    so files that differ only in EXIF data are correctly identified as duplicates).

    For each group of files with the same content hash, one canonical copy is kept
    and the rest are moved to the Duplicates subfolder. The selection strategy for
    the keeper prefers the file with the richest metadata date, then the earliest
    filename alphabetically.

    The hash algorithm is chosen at runtime: SHA256 when physical memory is
    adequate (>= 2 GB free), SHA1 otherwise.

    The batch file is updated so all other pipeline functions automatically skip
    the Duplicates folder on subsequent runs.

.PARAMETER Path
    Root folder to scan. Defaults to current directory.

.PARAMETER BatchJsonPath
    Optional path to an existing batch JSON. When provided the batch is used
    and updated in place; otherwise the existing batch in $Path is reused or a
    new one is generated.

.PARAMETER DuplicatesFolder
    Name of the subfolder (relative to $Path) where duplicate files are moved.
    Defaults to 'Duplicates'.

.OUTPUTS
    PSCustomObject with: TotalFiles, DuplicateGroups, DuplicatesFound,
    DuplicatesMoved, FilesKept, Errors, Details, BatchJsonPath
#>

# ---------------------------------------------------------------------------
# Helpers (Select-DuplicateWinner) live in src/helpers/ContentHash.ps1
# Get-PreferredHashAlgorithm and Get-ContentHash live in src/helpers/ContentHash.ps1
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Public function
# ---------------------------------------------------------------------------
function Find-MediaDuplicates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder = 'Duplicates',
        [Parameter(Mandatory = $false)][hashtable]$ExistingHashes,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    # Sanitize DuplicatesFolder: must be a relative name, not an absolute path.
    # Callers that accidentally pass a full absolute path get the leaf folder name only.
    if ([System.IO.Path]::IsPathRooted($DuplicatesFolder) -or $DuplicatesFolder -match ':') {
        Write-ProcessingLog -Level 'Warning' -EventType 'InvalidParameter' -Function 'Find-MediaDuplicates' `
            -Message "DuplicatesFolder '$DuplicatesFolder' is an absolute path — using leaf name only."
        $DuplicatesFolder = [System.IO.Path]::GetFileName($DuplicatesFolder.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
        if ([string]::IsNullOrWhiteSpace($DuplicatesFolder)) { $DuplicatesFolder = 'Duplicates' }
    }

    Write-Verbose "Find-MediaDuplicates called with Path='$Path' BatchJsonPath='$BatchJsonPath' DuplicatesFolder='$DuplicatesFolder'"

    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $basePath = (Resolve-Path -LiteralPath $Path).Path

    # ---- Batch setup (same pattern as Check-Integrity) ---------------------
    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path $basePath
        if ($existing) { $BatchJsonPath = $existing }
        else { $BatchJsonPath = Get-FileListBatch -Path $basePath }
    }
    elseif (-not (Test-Path -LiteralPath $BatchJsonPath)) {
        throw "Batch JSON path '$BatchJsonPath' does not exist."
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath -IncludeDuplicates }

    # Derive the corrupt folder name from the batch global setting.
    # Files in that directory are never candidates for deduplication.
    $corruptFolderName = if ($batch.PSObject.Properties['corruptFolder'] -and $batch.corruptFolder) {
        [string]$batch.corruptFolder
    }
    else { 'Corrupt' }

    # Use the batch's declared source root as the anchor for the Duplicates folder so that
    # recursive runs (where $basePath may be a chunk temp dir) always place duplicates under
    # the real source tree.
    $sourceRoot = if ($batch.sourcePath) { [string]$batch.sourcePath } else { $basePath }

    # Build a flat list of all eligible files — exclude corrupt-flagged records and any file
    # whose resolved path falls under the corrupt folder directory.
    $corruptEscaped = [regex]::Escape($corruptFolderName)
    $allFiles = [System.Collections.ArrayList]::new()
    foreach ($folder in $batch.folders) {
        if (-not $folder) { continue }
        foreach ($f in $folder.files) {
            if (-not $f -or $f.corrupt) { continue }
            # Belt-and-suspenders: also skip by path in case a corrupt-dir file was somehow
            # included without the corrupt flag set.
            if ($f.resolvedPath -and
                $f.resolvedPath -imatch "(^|[\\\\/])${corruptEscaped}([\\\\/]|$)") { continue }
            [void]$allFiles.Add($f)
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Find-MediaDuplicates' `
        -Message "Starting duplicate detection for $($allFiles.Count) file(s) in '$basePath'."

    # ---- Phase 1: Ensure metadata in batch ---------------------------------
    if (Test-ExifToolAvailable) {
        $needsMeta = @($allFiles | Where-Object { $null -eq $_.originalMeta })
        if ($needsMeta.Count -gt 0) {
            Write-Verbose "Find-MediaDuplicates: reading metadata for $($needsMeta.Count) file(s)..."
            Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Find-MediaDuplicates' `
                -Message "Reading metadata for $($needsMeta.Count) file(s)..."
            try {
                Read-BatchChunkMetadata -BatchJsonPath $BatchJsonPath -Files $needsMeta | Out-Null
            }
            catch {
                Write-Verbose "Find-MediaDuplicates: Read-BatchChunkMetadata failed — $_"
            }
            # Re-read from disk to restore resolvedPath after Read-BatchChunkMetadata write.
            $batch = Read-BatchJson -Path $BatchJsonPath -IncludeDuplicates
            $allFiles = [System.Collections.ArrayList]::new()
            foreach ($folder in $batch.folders) {
                if (-not $folder) { continue }
                foreach ($f in $folder.files) {
                    if (-not $f -or $f.corrupt) { continue }
                    if ($f.resolvedPath -and
                        $f.resolvedPath -imatch "(^|[\\\\/])${corruptEscaped}([\\\\/]|$)") { continue }
                    [void]$allFiles.Add($f)
                }
            }
        }
    }

    # ---- Phase 2: Choose hash algorithm based on available memory -----------
    $algorithm = Get-PreferredHashAlgorithm
    Write-Verbose "Find-MediaDuplicates: using hash algorithm '$algorithm'"

    # ---- Cross-chunk state --------------------------------------------------
    # $ExistingHashes is a hash -> keeper-record map built by prior chunk calls.
    # Pre-populate $hashMap so cross-chunk duplicates are detected.
    # Records from prior chunks are NEVER moved — only current-batch files are candidates.
    $priorKeeperIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $hashMap = [ordered]@{}  # hash -> ArrayList of file records

    if ($ExistingHashes) {
        foreach ($kv in $ExistingHashes.GetEnumerator()) {
            $rec = $kv.Value
            if (-not $rec) { continue }
            $list = [System.Collections.ArrayList]::new()
            [void]$list.Add($rec)
            $hashMap[$kv.Key] = $list
            if ($rec.id) { [void]$priorKeeperIds.Add([string]$rec.id) }
        }
    }

    $stats = @{
        TotalFiles      = $allFiles.Count
        DuplicateGroups = 0
        DuplicatesFound = 0
        DuplicatesMoved = 0
        FilesKept       = 0
        BytesSaved      = 0L
        Errors          = 0
        Details         = [System.Collections.ArrayList]::new()
    }
    $movedIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    # ---- Phase 3: Hash all eligible files ----------------------------------
    # All on-disk, non-duplicate files are hashed after metadata stripping so
    # that files differing only in EXIF data are correctly identified as duplicates.
    # A size pre-filter based on original file size would incorrectly exclude pairs
    # where metadata size differs, defeating the purpose of content-based dedup.
    $candidates = @($allFiles | Where-Object { $_.resolvedPath -and (Test-Path -LiteralPath $_.resolvedPath) -and -not $_.duplicate })
    Write-Verbose "Find-MediaDuplicates: hashing $($candidates.Count) candidate file(s)"
    Set-StepProgress -Label 'Find-MediaDuplicates' -Current 0 -Total $candidates.Count

    $pathsToBatch = [System.Collections.ArrayList]::new()
    foreach ($f in $candidates) {
        $hasStoredHash = ($null -ne $f.PSObject.Properties['contentHash']) -and $f.contentHash
        $algorithmMatches = $hasStoredHash -and
            ($null -ne $f.PSObject.Properties['hashAlgorithm']) -and ($f.hashAlgorithm -eq $algorithm)
        if (-not $algorithmMatches) {
            [void]$pathsToBatch.Add($f.resolvedPath)
        }
    }

    $batchHashes = @{}
    if ($pathsToBatch.Count -gt 0) {
        $batchHashes = Get-ContentHashBatch -FilePaths ([string[]]$pathsToBatch.ToArray()) -Algorithm $algorithm
    }

    $dedupIndex = 0
    foreach ($f in $candidates) {
        $dedupIndex++
        if ($dedupIndex % 50 -eq 0 -or $dedupIndex -eq $candidates.Count) { Set-StepProgress -Label 'Find-MediaDuplicates' -Current $dedupIndex -Total $candidates.Count }
        # Re-use stored hash if available and the algorithm matches.
        $hasStoredHash = ($null -ne $f.PSObject.Properties['contentHash']) -and $f.contentHash
        $algorithmMatches = $hasStoredHash -and
            ($null -ne $f.PSObject.Properties['hashAlgorithm']) -and ($f.hashAlgorithm -eq $algorithm)
        $existingHash = if ($algorithmMatches) { $f.contentHash } else { $null }

        $hash = if ($existingHash) {
            Write-Verbose "Find-MediaDuplicates: reusing stored hash for '$($f.originalFileName)'"
            $existingHash
        }
        else {
            if ($hasStoredHash -and -not $algorithmMatches) {
                # Hash exists but was computed with a different algorithm — worth noting.
                Write-ProcessingLog -Level 'Warning' -EventType 'HashRecompute' -Function 'Find-MediaDuplicates' `
                    -FileName $f.originalFileName `
                    -Message "Recomputing hash for '$($f.originalFileName)' (algorithm mismatch: stored=$($f.hashAlgorithm), current=$algorithm)"
            }
            else {
                # No hash yet — expected for newly imported files; use Verbose only.
                Write-Verbose "Find-MediaDuplicates: computing hash for '$($f.originalFileName)' (first time)"
            }
            $computed = if ($batchHashes.ContainsKey($f.resolvedPath)) { $batchHashes[$f.resolvedPath] } else { $null }
            if (-not $computed) {
                Write-ProcessingLog -Level 'Warning' -EventType 'HashFailed' -Function 'Find-MediaDuplicates' `
                    -FileName $f.originalFileName -Message "Failed to compute hash for '$($f.resolvedPath)'"
                $stats.Errors++
                continue
            }
            # Store hash on the record for future re-runs.
            $f | Add-Member -NotePropertyMembers @{ contentHash = $computed; hashAlgorithm = $algorithm } -Force
            $computed
        }

        if (-not $hashMap.Contains($hash)) { $hashMap[$hash] = [System.Collections.ArrayList]::new() }
        [void]$hashMap[$hash].Add($f)
    }

    # ---- Phase 5: Identify and move duplicates -----------------------------
    $duplicatesRoot = Join-Path -Path $sourceRoot -ChildPath $DuplicatesFolder

    foreach ($hash in @($hashMap.Keys)) {
        $group = @($hashMap[$hash])
        if ($group.Count -lt 2) { continue }

        # Separate prior-chunk keepers (never moved) from current-batch candidates.
        $priorInGroup = @($group | Where-Object { $priorKeeperIds.Contains([string]$_.id) })
        $currentInGroup = @($group | Where-Object { -not $priorKeeperIds.Contains([string]$_.id) })

        # Nothing to do if no current-batch files are in this group.
        if ($currentInGroup.Count -eq 0) { continue }

        $stats.DuplicateGroups++

        # Prior-chunk keeper always wins; within-chunk: pick via comparison of duplicate candidates.
        $keeper = if ($priorInGroup.Count -gt 0) { $priorInGroup[0] } else {
            $chosen = $currentInGroup[0]
            for ($i = 1; $i -lt $currentInGroup.Count; $i++) {
                $chosen = Select-DuplicateWinner -RecordA $chosen -RecordB $currentInGroup[$i]
            }
            $chosen
        }

        # Only current-batch non-keeper files are moved.
        $duplicates = @($currentInGroup | Where-Object { $_.id -ne $keeper.id })
        $stats.DuplicatesFound += $duplicates.Count
        # FilesKept counts keepers originating from this batch (prior keepers already counted).
        if ($priorInGroup.Count -eq 0) { $stats.FilesKept++ }

        $movedPaths = [System.Collections.ArrayList]::new()

        foreach ($f in $duplicates) {
            # Safety guard — never move the keeper.
            if ($f.id -eq $keeper.id) { continue }
            if (-not $f.resolvedPath -or -not (Test-Path -LiteralPath $f.resolvedPath)) {
                Write-Verbose "Find-MediaDuplicates: duplicate file not found on disk: '$($f.resolvedPath)'"
                continue
            }
            $rel = Get-RelativePath -BasePath $sourceRoot -TargetPath $f.resolvedPath
            if (-not $rel -or $rel -eq '.' -or $rel -eq '..' -or [System.IO.Path]::IsPathRooted($rel) -or $rel -match ':') {
                $rel = [System.IO.Path]::GetFileName($f.resolvedPath)
            }
            $dest = Join-Path -Path $duplicatesRoot -ChildPath $rel
            $destDir = Split-Path -Path $dest -Parent
            if (-not (Test-Path -LiteralPath $destDir)) {
                New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            }
            try {
                $fileSize = try { (Get-Item -LiteralPath $f.resolvedPath -ErrorAction Stop).Length } catch { 0L }
                Move-Item -LiteralPath $f.resolvedPath -Destination $dest -Force -ErrorAction Stop
                $stats.BytesSaved += $fileSize
                [void]$movedIds.Add([string]$f.id)
                $updatedFolder = Get-RelativePath -BasePath $basePath -TargetPath $destDir
                if (-not $updatedFolder -or $updatedFolder -eq '.' -or $updatedFolder -eq '..' -or [System.IO.Path]::IsPathRooted($updatedFolder) -or $updatedFolder -match ':') {
                    $updatedFolder = [System.IO.Path]::GetFileName($destDir)
                }
                $existingSteps = if ($null -ne $f.PSObject.Properties['steps'] -and $f.steps) { @($f.steps -split ',' | Where-Object { $_ }) } else { @() }
                $f | Add-Member -NotePropertyMembers @{
                    duplicate       = $true
                    duplicateOf     = $keeper.id
                    duplicateFolder = $DuplicatesFolder
                    updatedFolder   = $updatedFolder
                    resolvedPath    = $dest
                    steps           = if ($existingSteps -notcontains 'deduped') { ($existingSteps + 'deduped') -join ',' } else { $f.steps }
                } -Force
                [void]$movedPaths.Add($dest)
                $stats.DuplicatesMoved++
                Write-ProcessingLog -Level 'Debug' -EventType 'FileAction' -Function 'Find-MediaDuplicates' `
                    -FileName $f.resolvedPath -Action 'Move' -Outcome 'success' `
                    -Message "Moved duplicate to '$dest' (kept '$($keeper.originalFileName)', hash=$hash)"
            }
            catch {
                Write-Verbose "Find-MediaDuplicates: failed to move '$($f.resolvedPath)' — $_"
                $stats.Errors++
            }
        }

        # Append 'deduped' step to the keeper (only if it is from the current batch).
        if ($priorInGroup.Count -eq 0) {
            $existingSteps = if ($null -ne $keeper.PSObject.Properties['steps'] -and $keeper.steps) { @($keeper.steps -split ',' | Where-Object { $_ }) } else { @() }
            if ($existingSteps -notcontains 'deduped') {
                $keeper | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($existingSteps + 'deduped') -join ',') -Force
            }
        }

        if ($movedPaths.Count -gt 0) {
            [void]$stats.Details.Add([PSCustomObject]@{
                    KeptFile   = $keeper.resolvedPath
                    Duplicates = $movedPaths.ToArray()
                    Hash       = $hash
                    Algorithm  = $algorithm
                })
        }
    }

    # ---- Phase 6: Write updated batch --------------------------------------
    # Store top-level fields so downstream runs can skip the duplicates folder
    # and know which algorithm was used without inspecting individual file records.
    $batch | Add-Member -NotePropertyName 'duplicatesFolder' -NotePropertyValue $DuplicatesFolder -Force
    $batch | Add-Member -NotePropertyName 'hashAlgorithm' -NotePropertyValue $algorithm -Force
    [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)

    # Use GetFullPath rather than Resolve-Path: Write-BatchJson may use an async
    # thread job, so the file might not exist on disk yet at this exact moment.
    # GetFullPath returns the absolute path without requiring the file to exist.
    $resolvedBatchPath = [System.IO.Path]::GetFullPath($BatchJsonPath)

    # ---- Build output hash map for cross-chunk propagation -----------------
    # Starts from prior keepers, then adds keepers from this batch for new hashes.
    $outputHashMap = if ($ExistingHashes) { [hashtable]($ExistingHashes.Clone()) } else { @{} }
    foreach ($hash in @($hashMap.Keys)) {
        if ($outputHashMap.ContainsKey($hash)) { continue }
        $group = @($hashMap[$hash])
        # Current-batch files only (prior keepers already in outputHashMap).
        $nonMoved = @($group | Where-Object {
                -not $priorKeeperIds.Contains([string]$_.id) -and -not $movedIds.Contains([string]$_.id)
            })
        if ($nonMoved.Count -eq 0) { continue }
        # Pick the best keeper for this hash among non-moved current files.
        if ($nonMoved.Count -eq 1) {
            $outputHashMap[$hash] = $nonMoved[0]
        }
        else {
            $chosen = $nonMoved[0]
            for ($i = 1; $i -lt $nonMoved.Count; $i++) {
                $chosen = Select-DuplicateWinner -RecordA $chosen -RecordB $nonMoved[$i]
            }
            $outputHashMap[$hash] = $chosen
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Find-MediaDuplicates' -Outcome 'success' `
        -Message (("Dedup complete. total=$($stats.TotalFiles); groups=$($stats.DuplicateGroups); ") +
        ("duplicates=$($stats.DuplicatesFound); moved=$($stats.DuplicatesMoved); errors=$($stats.Errors)"))

    return [PSCustomObject]@{
        TotalFiles      = $stats.TotalFiles
        DuplicateGroups = $stats.DuplicateGroups
        DuplicatesFound = $stats.DuplicatesFound
        DuplicatesMoved = $stats.DuplicatesMoved
        FilesKept       = $stats.FilesKept
        BytesSaved      = $stats.BytesSaved
        Errors          = $stats.Errors
        Details         = $stats.Details.ToArray()
        BatchJsonPath   = $resolvedBatchPath
        HashMap         = $outputHashMap
    }
}

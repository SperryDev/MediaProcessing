<#
.SYNOPSIS
    Duplicate detection helpers: single-batch keeper selection and cross-batch
    gallery → library deduplication.

.DESCRIPTION
    Provides two functions for comparing media files across two separate batch
    JSON files (a gallery and a main library) and moving library copies that are
    duplicates of gallery files to the library's Duplicates folder.

      Get-LibraryDuplicatesOfGallery — read-only comparison; returns which
          library file records match gallery files by content hash.

      Move-GalleryDuplicatesFromLibrary — moves the matched library files to
          the Duplicates folder and updates the library batch JSON.

    Both functions reuse the same hashing primitives (Get-ContentHash,
    Get-PreferredHashAlgorithm) from ContentHash.ps1 and follow the same
    batch-update conventions as Find-MediaDuplicates.ps1.
#>

# ---------------------------------------------------------------------------
# Private helpers
# ---------------------------------------------------------------------------

function Get-MetaFieldCount {
    <#
    .SYNOPSIS
        Returns the count of meaningful, populated EXIF fields on a batch record.
        Merges originalMeta and updatedMeta (updatedMeta wins on key collision).
        Filesystem-only fields (FileName, FileSize, MIMEType, etc.) are excluded.
    #>
    param([Parameter(Mandatory = $false)][object]$Record)
    if (-not $Record) { return 0 }

    $exclude = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($f in @('SourceFile', 'ExifToolVersion', 'FileName', 'Directory', 'FileSize',
                     'FileModifyDate', 'FileAccessDate', 'FileCreateDate', 'FileInodeChangeDate',
                     'FilePermissions', 'FileType', 'FileTypeExtension', 'MIMEType')) {
        [void]$exclude.Add($f)
    }

    $merged = @{}
    foreach ($tier in @($Record.originalMeta, $Record.updatedMeta)) {
        if (-not $tier) { continue }
        if ($tier -is [System.Collections.IDictionary]) {
            foreach ($kv in $tier.GetEnumerator()) { $merged[$kv.Key] = $kv.Value }
        } else {
            foreach ($prop in $tier.PSObject.Properties) { $merged[$prop.Name] = $prop.Value }
        }
    }

    $count = 0
    foreach ($kv in $merged.GetEnumerator()) {
        if ($exclude.Contains($kv.Key)) { continue }
        $val = $kv.Value
        if ($null -eq $val) { continue }
        if ($val -is [string] -and [string]::IsNullOrWhiteSpace($val)) { continue }
        if ($kv.Key -imatch 'Date|Time' -and $val -is [string] -and $val -match '^0+[:\s]') { continue }
        $count++
    }
    return $count
}

function script:Get-BatchesFromPath {
    <#
    .SYNOPSIS
        Returns an array of [PSCustomObject]@{ Batch; Path } pairs loaded from a
        path that is either a single step-batch JSON or a pipeline index JSON (one
        that has a root-level 'batches' string array).

        Returns an empty array when the path does not exist or cannot be parsed.
        Annotates nothing on the batch objects themselves — Path is carried in the
        wrapper so callers can track provenance without polluting the batch.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return @() }
    try {
        $raw  = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
        $json = $raw | ConvertFrom-Json -ErrorAction Stop
        if (-not $json) { return @() }

        # Pipeline index: root object has a 'batches' string-array property.
        if ($json.PSObject.Properties.Name -contains 'batches' -and $null -ne $json.batches) {
            $indexDir = Split-Path -Path $Path -Parent
            $result   = [System.Collections.ArrayList]::new()
            foreach ($relPath in $json.batches) {
                if (-not $relPath) { continue }
                $stepPath = Join-Path $indexDir $relPath
                if (-not (Test-Path -LiteralPath $stepPath)) {
                    Write-Verbose "Get-BatchesFromPath: step batch not found: '$stepPath'"
                    continue
                }
                $b = Read-BatchJson -Path $stepPath
                if ($b) {
                    [void]$result.Add([PSCustomObject]@{ Batch = $b; Path = $stepPath })
                }
            }
            return $result.ToArray()
        }

        # Single step-batch JSON.
        $b = Read-BatchJson -Path $Path
        if ($b) { return @([PSCustomObject]@{ Batch = $b; Path = $Path }) }
        return @()
    }
    catch {
        Write-Verbose "Get-BatchesFromPath: failed to read '$Path' — $_"
        return @()
    }
}

# ---------------------------------------------------------------------------
# Get-LibraryDuplicatesOfGallery
# ---------------------------------------------------------------------------
function Get-LibraryDuplicatesOfGallery {
    <#
    .SYNOPSIS
        Identifies library files that are content-duplicates of gallery files.

    .DESCRIPTION
        Loads both batch JSON files, determines a common hash algorithm, hashes
        every active (non-corrupt, non-duplicate) file in each batch, and
        returns match descriptors for every library file whose content hash
        matches a gallery file.

        Either parameter may point to a pipeline index JSON (a root-level
        'batches' array listing step-batch paths) or to a single step-batch
        JSON directly. When an index path is supplied, every referenced step
        batch is loaded and combined; match descriptors carry a LibraryBatchPath
        field so callers know which step batch each matched file belongs to.

        Files already flagged as corrupt or duplicate in either batch are
        automatically excluded by Read-BatchJson's default filtering — no
        extra filtering is needed.

        This function is read-only: it makes no changes to either batch file
        or any file on disk.

    .PARAMETER GalleryBatchJsonPath
        Path to the gallery batch JSON file, or a pipeline index JSON whose
        'batches' array lists multiple step-batch paths.

    .PARAMETER LibraryBatchJsonPath
        Path to the main library batch JSON file, or a pipeline index JSON.
        Match descriptors include a LibraryBatchPath field pointing to the
        specific step batch that contains each matched file.

    .OUTPUTS
        [PSCustomObject[]] — one entry per matched library file:
            LibraryFilePath  (string)  — resolvedPath of the library file
            LibraryBatchPath (string)  — path to the step batch this file belongs to
            GalleryFileId    (string)  — id of the matching gallery file record
            Hash             (string)  — content hash that matched
            Algorithm        (string)  — hash algorithm used
        Returns an empty array when no matches are found.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject[]])]
    param(
        [Parameter(Mandatory = $true)][string]$GalleryBatchJsonPath,
        [Parameter(Mandatory = $true)][string]$LibraryBatchJsonPath
    )

    if (-not (Test-Path -LiteralPath $GalleryBatchJsonPath)) {
        throw "Gallery batch JSON path '$GalleryBatchJsonPath' does not exist."
    }
    if (-not (Test-Path -LiteralPath $LibraryBatchJsonPath)) {
        throw "Library batch JSON path '$LibraryBatchJsonPath' does not exist."
    }

    $galleryEntries = script:Get-BatchesFromPath -Path $GalleryBatchJsonPath
    $libraryEntries = script:Get-BatchesFromPath -Path $LibraryBatchJsonPath

    if ($galleryEntries.Count -eq 0) {
        Write-Verbose "Get-LibraryDuplicatesOfGallery: no gallery batch(es) loaded from '$GalleryBatchJsonPath'"
        return @()
    }
    if ($libraryEntries.Count -eq 0) {
        Write-Verbose "Get-LibraryDuplicatesOfGallery: no library batch(es) loaded from '$LibraryBatchJsonPath'"
        return @()
    }

    # ---- Determine hash algorithm ------------------------------------------
    # Collect algorithm values from all loaded batches; use the single common
    # value when they all agree, otherwise fall back to the runtime preference.
    $allAlgos = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in (@($galleryEntries) + @($libraryEntries))) {
        $b = $entry.Batch
        if ($b -and $b.PSObject.Properties['hashAlgorithm'] -and $b.hashAlgorithm) {
            [void]$allAlgos.Add([string]$b.hashAlgorithm)
        }
    }
    $algorithm = if ($allAlgos.Count -eq 1) { @($allAlgos)[0] } else { Get-PreferredHashAlgorithm }
    Write-Verbose "Get-LibraryDuplicatesOfGallery: using hash algorithm '$algorithm'"

    # ---- Build gallery hash map (hash -> first matching file record) --------
    $galleryHashMap = @{}
    foreach ($entry in $galleryEntries) {
        $galleryBatch = $entry.Batch
        if (-not $galleryBatch) { continue }
        foreach ($folder in $galleryBatch.folders) {
            if (-not $folder) { continue }
            foreach ($f in $folder.files) {
                if (-not $f -or -not $f.resolvedPath) { continue }
                if (-not (Test-Path -LiteralPath $f.resolvedPath)) {
                    Write-Verbose "Get-LibraryDuplicatesOfGallery: gallery file not on disk, skipping: '$($f.resolvedPath)'"
                    continue
                }
                # Reuse cached hash when the stored algorithm matches.
                $hash = if (($f.PSObject.Properties.Name -contains 'contentHash') -and $f.contentHash -and
                    ($f.PSObject.Properties.Name -contains 'hashAlgorithm') -and ($f.hashAlgorithm -eq $algorithm)) {
                    Write-Verbose "Get-LibraryDuplicatesOfGallery: reusing cached hash for gallery file '$($f.originalFileName)'"
                    $f.contentHash
                } else {
                    $computed = Get-ContentHash -FilePath $f.resolvedPath -Algorithm $algorithm
                    if (-not $computed) {
                        Write-Verbose "Get-LibraryDuplicatesOfGallery: failed to hash gallery file '$($f.resolvedPath)'"
                        continue
                    }
                    $computed
                }
                # First occurrence wins for gallery-internal duplicate groups.
                if (-not $galleryHashMap.ContainsKey($hash)) {
                    $galleryHashMap[$hash] = $f
                }
            }
        }
    }
    Write-Verbose "Get-LibraryDuplicatesOfGallery: gallery index has $($galleryHashMap.Count) unique content hash(es)"

    # ---- Compare library files against gallery hash map --------------------
    $results = [System.Collections.ArrayList]::new()
    foreach ($entry in $libraryEntries) {
        $libraryBatch  = $entry.Batch
        $stepBatchPath = $entry.Path
        if (-not $libraryBatch) { continue }
        foreach ($folder in $libraryBatch.folders) {
            if (-not $folder) { continue }
            foreach ($f in $folder.files) {
                if (-not $f -or -not $f.resolvedPath) { continue }
                if (-not (Test-Path -LiteralPath $f.resolvedPath)) {
                    Write-Verbose "Get-LibraryDuplicatesOfGallery: library file not on disk, skipping: '$($f.resolvedPath)'"
                    continue
                }
                $hash = if (($f.PSObject.Properties.Name -contains 'contentHash') -and $f.contentHash -and
                    ($f.PSObject.Properties.Name -contains 'hashAlgorithm') -and ($f.hashAlgorithm -eq $algorithm)) {
                    Write-Verbose "Get-LibraryDuplicatesOfGallery: reusing cached hash for library file '$($f.originalFileName)'"
                    $f.contentHash
                } else {
                    $computed = Get-ContentHash -FilePath $f.resolvedPath -Algorithm $algorithm
                    if (-not $computed) {
                        Write-Verbose "Get-LibraryDuplicatesOfGallery: failed to hash library file '$($f.resolvedPath)'"
                        continue
                    }
                    $computed
                }
                if ($galleryHashMap.ContainsKey($hash)) {
                    $galleryFile = $galleryHashMap[$hash]
                    [void]$results.Add([PSCustomObject]@{
                        LibraryFilePath  = [string]$f.resolvedPath
                        LibraryBatchPath = $stepBatchPath
                        GalleryFileId    = [string]$galleryFile.id
                        Hash             = $hash
                        Algorithm        = $algorithm
                    })
                    Write-Verbose "Get-LibraryDuplicatesOfGallery: match — library '$($f.resolvedPath)' matches gallery '$($galleryFile.originalFileName)' (hash=$hash)"
                }
            }
        }
    }

    Write-Verbose "Get-LibraryDuplicatesOfGallery: found $($results.Count) library file(s) matching gallery content"
    return $results.ToArray()
}

# ---------------------------------------------------------------------------
# Move-GalleryDuplicatesFromLibrary
# ---------------------------------------------------------------------------
function Move-GalleryDuplicatesFromLibrary {
    <#
    .SYNOPSIS
        Moves library files that duplicate gallery content to the Duplicates folder.

    .DESCRIPTION
        Accepts the match list produced by Get-LibraryDuplicatesOfGallery,
        physically moves each matched library file to the DuplicatesFolder
        (preserving the relative directory structure), and updates the library
        batch JSON so the files are flagged as duplicates on all subsequent
        pipeline runs.

        When GalleryBatchJsonPath is provided, the function also compares
        metadata richness (count of populated EXIF fields) between each
        library/gallery pair. If the library copy is richer, the fields that
        the gallery record is missing are queued via Set-PendingMeta and the
        gallery batch is written before the function returns. This prevents
        losing metadata that would otherwise be discarded with the richer copy.

        Each moved library record receives:
            duplicate       = $true
            duplicateOf     = <gallery file id>
            duplicateFolder = $DuplicatesFolder
            updatedFolder   = relative path within the duplicates tree
            resolvedPath    = new absolute path
            contentHash     = hash from the match descriptor
            hashAlgorithm   = algorithm from the match descriptor
            steps           += 'deduped'

    .PARAMETER LibraryBatchJsonPath
        Path to the main library batch JSON file.

    .PARAMETER DuplicateMatches
        Array of match descriptors returned by Get-LibraryDuplicatesOfGallery.
        Passing an empty array is safe — the function returns immediately.

    .PARAMETER DuplicatesFolder
        Name of the subfolder (relative to the library source root) where
        duplicate files are moved. Defaults to 'Duplicates'.

    .PARAMETER GalleryBatchJsonPath
        Optional. Path to the gallery batch JSON file. When provided, enables
        metadata-richness comparison: fields the gallery record is missing are
        transferred from the richer library record via Set-PendingMeta, and
        the gallery batch is written to disk before returning.

    .OUTPUTS
        PSCustomObject with: DuplicatesMoved, AlreadyMoved, Errors, MetadataTransferred.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$LibraryBatchJsonPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$DuplicateMatches,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder = 'Duplicates',
        [Parameter(Mandatory = $false)][string]$GalleryBatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$SubGalleryWins
    )

    [void]$SubGalleryWins
    $emptyResult = [PSCustomObject]@{ DuplicatesMoved = 0; AlreadyMoved = 0; Errors = 0; MetadataTransferred = 0 }

    if (-not (Test-Path -LiteralPath $LibraryBatchJsonPath)) {
        throw "Move-GalleryDuplicatesFromLibrary: library batch file not found: '$LibraryBatchJsonPath'"
    }

    if (-not $DuplicateMatches -or $DuplicateMatches.Count -eq 0) {
        Write-Verbose 'Move-GalleryDuplicatesFromLibrary: no matches supplied, nothing to do.'
        return $emptyResult
    }

    # ---- Gallery batch (optional) — loaded once for metadata-richness comparison
    $galIdToRecord     = $null
    $galleryBatch      = $null
    $galleryBatchDirty = $false
    if ($GalleryBatchJsonPath -and (Test-Path -LiteralPath $GalleryBatchJsonPath)) {
        $galleryBatch  = Read-BatchJson -Path $GalleryBatchJsonPath -IncludeDuplicates
        $galIdToRecord = @{}
        foreach ($folder in $galleryBatch.folders) {
            if (-not $folder) { continue }
            foreach ($f in $folder.files) {
                if ($f -and $f.PSObject.Properties.Name -contains 'id' -and $f.id) {
                    $galIdToRecord[[string]$f.id] = $f
                }
            }
        }
        Write-Verbose "Move-GalleryDuplicatesFromLibrary: gallery batch loaded — $($galIdToRecord.Count) record(s) available for metadata-richness check."
    }

    # ---- Group matches by their source step-batch path ----------------------
    # When a match has a LibraryBatchPath (produced by the index-aware
    # Get-LibraryDuplicatesOfGallery), write back to that specific step batch.
    # Legacy matches without LibraryBatchPath fall back to $LibraryBatchJsonPath.
    $matchGroups = [System.Collections.Generic.Dictionary[string, System.Collections.ArrayList]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($m in $DuplicateMatches) {
        $bPath = if ($m.PSObject.Properties.Name -contains 'LibraryBatchPath' -and $m.LibraryBatchPath) {
            [string]$m.LibraryBatchPath
        } else {
            $LibraryBatchJsonPath
        }
        if (-not $matchGroups.ContainsKey($bPath)) {
            $matchGroups[$bPath] = [System.Collections.ArrayList]::new()
        }
        [void]$matchGroups[$bPath].Add($m)
    }

    $stats     = @{ Moved = 0; AlreadyMoved = 0; Errors = 0; MetadataTransferred = 0 }
    $algorithm = $null

    foreach ($batchPath in $matchGroups.Keys) {
        $groupMatches = $matchGroups[$batchPath]

        if (-not (Test-Path -LiteralPath $batchPath)) {
            Write-Verbose "Move-GalleryDuplicatesFromLibrary: batch '$batchPath' not found — skipping $($groupMatches.Count) match(es)."
            $stats.Errors += $groupMatches.Count
            continue
        }

        # Load with -IncludeDuplicates so already-moved records are preserved on write.
        $batch = Read-BatchJson -Path $batchPath -IncludeDuplicates
        $sourceRoot = if ($batch.PSObject.Properties['sourcePath'] -and $batch.sourcePath) {
            [string]$batch.sourcePath
        } else {
            Split-Path -Path $batchPath -Parent
        }

        # Build resolvedPath → record lookup for this step batch.
        $pathToRecord = @{}
        foreach ($folder in $batch.folders) {
            if (-not $folder) { continue }
            foreach ($f in $folder.files) {
                if ($f -and $f.resolvedPath) { $pathToRecord[[string]$f.resolvedPath] = $f }
            }
        }

        $duplicatesRoot = Join-Path -Path $sourceRoot -ChildPath $DuplicatesFolder

        foreach ($match in $groupMatches) {
            if (-not $algorithm -and $match.Algorithm) { $algorithm = $match.Algorithm }

            $rec = $pathToRecord[$match.LibraryFilePath]
            if (-not $rec) {
                Write-Verbose "Move-GalleryDuplicatesFromLibrary: no batch record found for '$($match.LibraryFilePath)', skipping."
                $stats.Errors++
                continue
            }
            if ($rec.PSObject.Properties.Name -contains 'duplicate' -and $rec.duplicate) {
                Write-Verbose "Move-GalleryDuplicatesFromLibrary: '$($match.LibraryFilePath)' already marked as duplicate, skipping."
                $stats.AlreadyMoved++
                continue
            }

            # ---- Metadata-richness check ------------------------------------
            # When the library copy has more populated EXIF fields than the
            # gallery copy, transfer the missing fields to the gallery record
            # before moving the library file to Duplicates.
            if ($galIdToRecord -and $galIdToRecord.ContainsKey([string]$match.GalleryFileId)) {
                $galRec   = $galIdToRecord[[string]$match.GalleryFileId]
                $libCount = Get-MetaFieldCount -Record $rec
                $galCount = Get-MetaFieldCount -Record $galRec
                if ($libCount -gt $galCount) {
                    $libMerged = @{}
                    foreach ($tier in @($rec.originalMeta, $rec.updatedMeta)) {
                        if (-not $tier) { continue }
                        if ($tier -is [System.Collections.IDictionary]) {
                            foreach ($kv in $tier.GetEnumerator()) { $libMerged[$kv.Key] = $kv.Value }
                        } else {
                            foreach ($prop in $tier.PSObject.Properties) { $libMerged[$prop.Name] = $prop.Value }
                        }
                    }
                    $galMerged = @{}
                    foreach ($tier in @($galRec.originalMeta, $galRec.updatedMeta)) {
                        if (-not $tier) { continue }
                        if ($tier -is [System.Collections.IDictionary]) {
                            foreach ($kv in $tier.GetEnumerator()) { $galMerged[$kv.Key] = $kv.Value }
                        } else {
                            foreach ($prop in $tier.PSObject.Properties) { $galMerged[$prop.Name] = $prop.Value }
                        }
                    }
                    $fsExclude = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    foreach ($ff in @('SourceFile', 'ExifToolVersion', 'FileName', 'Directory', 'FileSize',
                                     'FileModifyDate', 'FileAccessDate', 'FileCreateDate', 'FileInodeChangeDate',
                                     'FilePermissions', 'FileType', 'FileTypeExtension', 'MIMEType')) {
                        [void]$fsExclude.Add($ff)
                    }
                    $transfer = [ordered]@{}
                    foreach ($kv in $libMerged.GetEnumerator()) {
                        if ($fsExclude.Contains($kv.Key)) { continue }
                        $libVal = $kv.Value
                        if ($null -eq $libVal) { continue }
                        if ($libVal -is [string] -and [string]::IsNullOrWhiteSpace($libVal)) { continue }
                        if ($kv.Key -imatch 'Date|Time' -and $libVal -is [string] -and $libVal -match '^0+[:\s]') { continue }
                        $galVal     = $galMerged[$kv.Key]
                        $galMissing = ($null -eq $galVal) -or
                                      ($galVal -is [string] -and [string]::IsNullOrWhiteSpace([string]$galVal)) -or
                                      ($kv.Key -imatch 'Date|Time' -and $galVal -is [string] -and ([string]$galVal) -match '^0+[:\s]')
                        if ($galMissing) { $transfer[$kv.Key] = $libVal }
                    }
                    if ($transfer.Count -gt 0) {
                        Set-PendingMeta -Record $galRec -Fields $transfer
                        $galleryBatchDirty = $true
                        $stats.MetadataTransferred++
                        Write-Verbose ("Move-GalleryDuplicatesFromLibrary: library '{0}' is metadata-richer ({1} vs {2} fields) — queued {3} field(s) for gallery '{4}'" -f
                            $match.LibraryFilePath, $libCount, $galCount, $transfer.Count, $galRec.originalFileName)
                    }
                }
            }

            $rel     = Get-RelativePath -BasePath $sourceRoot -TargetPath $match.LibraryFilePath
            $dest    = Join-Path -Path $duplicatesRoot -ChildPath $rel
            $destDir = Split-Path -Path $dest -Parent

            if (-not (Test-Path -LiteralPath $destDir)) {
                New-Item -Path $destDir -ItemType Directory -Force | Out-Null
            }

            try {
                if ($PSCmdlet.ShouldProcess($match.LibraryFilePath, "Move to '$dest'")) {
                    Move-Item -LiteralPath $match.LibraryFilePath -Destination $dest -Force -ErrorAction Stop
                }

                $rec | Add-Member -NotePropertyName 'duplicate'       -NotePropertyValue $true                                                                -Force
                $rec | Add-Member -NotePropertyName 'duplicateOf'     -NotePropertyValue ([string]$match.GalleryFileId)                                        -Force
                $rec | Add-Member -NotePropertyName 'duplicateFolder' -NotePropertyValue $DuplicatesFolder                                                     -Force
                $rec | Add-Member -NotePropertyName 'updatedFolder'   -NotePropertyValue (Get-RelativePath -BasePath $sourceRoot -TargetPath $destDir)         -Force
                $rec | Add-Member -NotePropertyName 'resolvedPath'    -NotePropertyValue $dest                                                                 -Force
                $rec | Add-Member -NotePropertyName 'contentHash'     -NotePropertyValue ([string]$match.Hash)                                                 -Force
                $rec | Add-Member -NotePropertyName 'hashAlgorithm'   -NotePropertyValue ([string]$match.Algorithm)                                            -Force

                $existingSteps = if ($rec.PSObject.Properties.Name -contains 'steps' -and $rec.steps) {
                    @($rec.steps -split ',' | Where-Object { $_ })
                } else { @() }
                if ($existingSteps -notcontains 'deduped') {
                    $rec | Add-Member -NotePropertyName 'steps' -NotePropertyValue (($existingSteps + 'deduped') -join ',') -Force
                }

                $stats.Moved++
                Write-Verbose "Move-GalleryDuplicatesFromLibrary: moved '$($match.LibraryFilePath)' → '$dest'"
            }
            catch {
                Write-Verbose "Move-GalleryDuplicatesFromLibrary: failed to move '$($match.LibraryFilePath)' — $_"
                $stats.Errors++
            }
        }

        # Update batch-level dedup fields and persist this step batch.
        $batch | Add-Member -NotePropertyName 'duplicatesFolder' -NotePropertyValue $DuplicatesFolder -Force
        if ($algorithm) {
            $batch | Add-Member -NotePropertyName 'hashAlgorithm' -NotePropertyValue $algorithm -Force
        }
        [void](Write-BatchJson -BatchObject $batch -Path $batchPath)
    }

    # Flush gallery batch if any records were enriched with library metadata.
    if ($galleryBatchDirty -and $null -ne $galleryBatch -and $GalleryBatchJsonPath) {
        [void](Write-BatchJson -BatchObject $galleryBatch -Path $GalleryBatchJsonPath)
        Write-Verbose "Move-GalleryDuplicatesFromLibrary: gallery batch updated — metadata transferred from $($stats.MetadataTransferred) library record(s)."
    }

    Write-Verbose ("Move-GalleryDuplicatesFromLibrary: done. moved=$($stats.Moved); alreadyMoved=$($stats.AlreadyMoved); errors=$($stats.Errors); metadataTransferred=$($stats.MetadataTransferred)")

    return [PSCustomObject]@{
        DuplicatesMoved     = $stats.Moved
        AlreadyMoved        = $stats.AlreadyMoved
        Errors              = $stats.Errors
        MetadataTransferred = $stats.MetadataTransferred
    }
}

# ---------------------------------------------------------------------------
# Select-DuplicateKeeper was retired in favor of Select-DuplicateWinner in
# src/helpers/ContentHash.ps1. That function applies the new priority chain
# used by both exact-duplicate and near-duplicate deduplication.
# ---------------------------------------------------------------------------

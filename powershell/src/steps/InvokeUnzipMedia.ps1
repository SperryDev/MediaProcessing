[CmdletBinding(SupportsShouldProcess)]
param()

function Invoke-UnzipMedia {
    <#
    .SYNOPSIS
        Extracts media files from ZIP archives, deduplicates by content hash, and produces a batch JSON.
    .DESCRIPTION
        Scans $Path recursively for *.zip files, extracts every entry to $DestinationPath
        (flat - no subdirectory structure from inside the zip). When the same filename is
        encountered in multiple zips the collision is resolved by appending a zero-padded
        3-digit suffix (_001, _002, ...) so no data is lost.

        After extraction, identical files (same SHA-256) are moved to a 'duplicates'
        sub-folder; the first-seen copy remains in place. Finally Get-FileListBatch is called
        on the destination folder to produce a batch JSON ready for the downstream pipeline.
    .PARAMETER Path
        Folder to scan for ZIP files.  Defaults to the current working directory.
    .PARAMETER DestinationPath
        Target folder for extracted files.  Relative paths are resolved relative to $Path.
        Defaults to './unzipped' inside $Path. Created if it does not exist.
    .OUTPUTS
        PSCustomObject { ZipsProcessed; FilesExtracted; DuplicatesMoved; BatchJsonPath; Errors; Details }
    .EXAMPLE
        Invoke-UnzipMedia -Path 'C:\Downloads' -DestinationPath 'C:\Photos\Unzipped'
    .EXAMPLE
        $result = Invoke-UnzipMedia -Path '.'
        Write-Output "Extracted $($result.FilesExtracted) files, moved $($result.DuplicatesMoved) duplicates"
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory = $false)][string]$Path = (Get-Location).ProviderPath,
        [Parameter(Mandatory = $false)][string]$DestinationPath = './unzipped'
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem

    # --- Resolve source path ---
    $resolvedPath = $null
    try { $resolvedPath = (Resolve-Path -LiteralPath $Path).Path }
    catch { throw "Invoke-UnzipMedia: could not resolve Path '$Path': $($_.Exception.Message)" }

    if (-not (Test-Path -LiteralPath $resolvedPath)) {
        throw "Invoke-UnzipMedia: Path '$resolvedPath' does not exist."
    }

    # --- Resolve / create destination folder ---
    $destFull = $DestinationPath
    if (-not [System.IO.Path]::IsPathRooted($DestinationPath)) {
        $destFull = Join-Path $resolvedPath $DestinationPath
    }
    if (-not (Test-Path -LiteralPath $destFull)) {
        if ($PSCmdlet.ShouldProcess($destFull, 'Create destination directory')) {
            New-Item -Path $destFull -ItemType Directory -Force | Out-Null
        }
    }
    $destFull = (Resolve-Path -LiteralPath $destFull).Path

    $stats = [PSCustomObject]@{
        ZipsProcessed   = 0
        FilesExtracted  = 0
        DuplicatesMoved = 0
        BatchJsonPath   = $null
        Errors          = 0
        Details         = [System.Collections.ArrayList]::new()
    }

    # --- Find zip files ---
    $zipFiles = @(Get-ChildItem -LiteralPath $resolvedPath -Recurse -Filter '*.zip' -File)
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Invoke-UnzipMedia' `
        -Message "Starting unzip for $($zipFiles.Count) zip file(s)."
    if ($zipFiles.Count -eq 0) {
        Write-Verbose "No zip files found in '$resolvedPath'."
        $batchResult = Get-FileListBatch -Path $destFull
        $stats.BatchJsonPath = $batchResult
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-UnzipMedia' -Outcome 'success' `
            -Message 'Unzip complete. zipsProcessed=0; filesExtracted=0; duplicatesMoved=0; errors=0.'
        return $stats
    }

    Write-Verbose "Found $($zipFiles.Count) zip file(s) to process"

    # --- Extract ---
    foreach ($zipFile in $zipFiles) {
        Write-Verbose "Extracting: $($zipFile.Name)"
        try {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($zipFile.FullName)
            try {
                foreach ($entry in $zip.Entries) {
                    # Skip directory entries (Name is empty for folder entries)
                    if ([string]::IsNullOrEmpty($entry.Name)) { continue }

                    $destFile = Join-Path $destFull $entry.Name

                    # Resolve collision: append _001, _002, ... until unused
                    $destFile = Resolve-FileCollision -DestDir $destFull -FileName $entry.Name -Format '_{0:D3}'

                    if ($PSCmdlet.ShouldProcess($destFile, 'Extract file')) {
                        $entryStream = $entry.Open()
                        try {
                            $fileStream = [System.IO.File]::Create($destFile)
                            try { $entryStream.CopyTo($fileStream) }
                            finally { $fileStream.Dispose() }
                        }
                        finally { $entryStream.Dispose() }

                        $stats.FilesExtracted++
                        [void]$stats.Details.Add([PSCustomObject]@{
                            File   = $destFile
                            Action = 'Extracted'
                            Source = $zipFile.Name
                        })
                        Write-Verbose "  Extracted: $(Split-Path $destFile -Leaf)"
                    }
                }
            }
            finally { $zip.Dispose() }
            $stats.ZipsProcessed++
        }
        catch {
            $stats.Errors++
            Write-ProcessingLog -Level 'Warning' -EventType 'ExtractionFailed' -Function 'Invoke-UnzipMedia' `
                -FileName $zipFile.FullName -Message "Failed to extract '$($zipFile.Name)': $($_.Exception.Message)"
            [void]$stats.Details.Add([PSCustomObject]@{
                File   = $zipFile.FullName
                Action = 'Error'
                Error  = $_.Exception.Message
            })
            Write-Warning "Invoke-UnzipMedia: failed to extract '$($zipFile.Name)': $($_.Exception.Message)"
        }
    }

    # --- SHA-256 deduplication ---
    $dupFolder = Join-Path $destFull 'duplicates'
    $extractedFiles = @(Get-ChildItem -LiteralPath $destFull -File)

    if ($extractedFiles.Count -gt 0) {
        $hashTable = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $hashAlgo = Get-PreferredHashAlgorithm
        $paths = [System.Collections.ArrayList]::new()
        foreach ($file in $extractedFiles) {
            [void]$paths.Add($file.FullName)
        }
        $hashesByPath = Get-ContentHashBatch -FilePaths ([string[]]$paths.ToArray()) -Algorithm $hashAlgo

        foreach ($file in $extractedFiles) {
            $hash = if ($hashesByPath.ContainsKey($file.FullName)) { $hashesByPath[$file.FullName] } else { $null }
            if ($null -eq $hash) { continue }

            if ($hashTable.ContainsKey($hash)) {
                # Duplicate - move to duplicates sub-folder
                if (-not (Test-Path -LiteralPath $dupFolder)) {
                    New-Item -Path $dupFolder -ItemType Directory -Force | Out-Null
                }
                $dupDest = Join-Path $dupFolder $file.Name
                if ($PSCmdlet.ShouldProcess($file.FullName, 'Move duplicate to duplicates folder')) {
                    Move-Item -LiteralPath $file.FullName -Destination $dupDest -Force
                    $stats.DuplicatesMoved++
                    [void]$stats.Details.Add([PSCustomObject]@{
                        File        = $file.FullName
                        Action      = 'Duplicate'
                        DuplicateOf = $hashTable[$hash]
                    })
                    Write-Verbose "  Duplicate: $($file.Name) (matches $($hashTable[$hash]))"
                }
            }
            else {
                $hashTable[$hash] = $file.FullName
            }
        }
    }

    # --- Produce batch JSON ---
    $batchResult = Get-FileListBatch -Path $destFull
    $stats.BatchJsonPath = $batchResult

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-UnzipMedia' -Outcome 'success' `
        -Message "Unzip complete. zipsProcessed=$($stats.ZipsProcessed); filesExtracted=$($stats.FilesExtracted); duplicatesMoved=$($stats.DuplicatesMoved); errors=$($stats.Errors)."
    Write-Verbose "Invoke-UnzipMedia complete: $($stats.ZipsProcessed) zips, $($stats.FilesExtracted) extracted, $($stats.DuplicatesMoved) duplicates"
    return $stats
}

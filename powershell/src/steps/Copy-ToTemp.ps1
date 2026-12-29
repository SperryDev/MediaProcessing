<#
.SYNOPSIS
    Gallery pipeline copy-to-temp step.
#>

function Copy-GalleryChunkToTemp {
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][System.Collections.ArrayList]$ChunkFiles = [System.Collections.ArrayList]::new(),
        [Parameter(Mandatory = $true)][pscustomobject]$TempAlloc,
        [Parameter(Mandatory = $true)][int]$ChunkIndex,
        # When provided, extract these ZIP archives into ChunkWorkDir instead of copying files.
        [Parameter(Mandatory = $false)][string[]]$SourceZipPaths = @()
    )

    $chunkWorkDir = $SourcePath
    $useTemp = $false

    # ZIP extraction path — extract directly into temp work dir
    if ($SourceZipPaths.Count -gt 0 -and $TempAlloc -and -not $TempAlloc.InPlace -and $TempAlloc.TempPath) {
        $chunkFolderName = "chunk-$ChunkIndex"
        $destDir = [System.IO.Path]::Combine($TempAlloc.TempPath, $chunkFolderName)
        try {
            $extracted = Extract-ZipOrZipFolderToTemp -Path $SourcePath -DestDir $destDir
            if ($extracted -and (Test-Path -LiteralPath $extracted)) {
                $chunkWorkDir = $extracted
                $useTemp = $true
                Write-Verbose "[Chunk $ChunkIndex] ZIP extracted to '$chunkWorkDir'."
            }
            else {
                Write-Warning "[Chunk $ChunkIndex] ZIP extraction returned no path. Processing in-place instead."
            }
        }
        catch {
            Write-Warning "[Chunk $ChunkIndex] ZIP extraction failed: $($_.Exception.Message). Processing in-place instead."
        }
        return [pscustomobject]@{ ChunkWorkDir = $chunkWorkDir; UseTemp = $useTemp }
    }

    # Normal file-copy path
    $useTemp = (-not $TempAlloc.InPlace) -and ($null -ne $TempAlloc.TempPath) -and ($ChunkFiles.Count -gt 0)

    if ($useTemp) {
        if (-not $TempAlloc.TempPath -or -not (Test-Path -LiteralPath $TempAlloc.TempPath)) {
            Write-Warning "[Chunk $ChunkIndex] Temp path '$($TempAlloc.TempPath)' is unavailable. Processing in-place instead."
            $useTemp = $false
            $chunkWorkDir = $SourcePath
        }
        else {
            $chunkFolderName = "chunk-$ChunkIndex"
            $chunkWorkDir = [System.IO.Path]::Combine($TempAlloc.TempPath, $chunkFolderName)
            Write-Verbose "[Chunk $ChunkIndex] Copying $($ChunkFiles.Count) file(s) to '$chunkWorkDir'..."
            $resolvedPaths = @($ChunkFiles | Where-Object { $_ -and $_.resolvedPath } | ForEach-Object { $_.resolvedPath })
            if ($resolvedPaths.Count -eq 0) {
                $useTemp = $false
                $chunkWorkDir = $SourcePath
            }
            else {
                $copyRes = Copy-FilesToTemp -SourcePath $SourcePath -TempPath $TempAlloc.TempPath -FolderName $chunkFolderName -Files $resolvedPaths
                if (-not $copyRes.Success) {
                    Write-Warning "[Chunk $ChunkIndex] Copy to temp failed: $($copyRes.Error). Processing in-place instead."
                    $useTemp = $false
                    $chunkWorkDir = $SourcePath
                }
                else {
                    $chunkWorkDir = $copyRes.DestinationPath
                }
            }
        }
    }

    if ($ChunkFiles.Count -gt 0) {
        $__movExts = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        @('mov','avi','wmv','mkv','webm','flv','m4v','3gp','mts','m2ts','ts') | ForEach-Object { [void]$__movExts.Add($_) }
        $__mp4Exts = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        @('mp4') | ForEach-Object { [void]$__mp4Exts.Add($_) }
        $__imgExts = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        @('jpg','jpeg','png','heic','heif','dng','webp','tif','tiff','bmp','gif','avif','cr2','cr3','nef','arw','raf','rw2','orf') | ForEach-Object { [void]$__imgExts.Add($_) }

        $__still = 0; $__mov = 0; $__mp4 = 0; $__other = 0
        foreach ($__f in $ChunkFiles) {
            $__ext = if ($__f.originalFileName) { [System.IO.Path]::GetExtension($__f.originalFileName).TrimStart('.').ToLower() } else { '' }
            if     ($__imgExts.Contains($__ext)) { $__still++ }
            elseif ($__movExts.Contains($__ext)) { $__mov++ }
            elseif ($__mp4Exts.Contains($__ext)) { $__mp4++ }
            else                                  { $__other++ }
        }

        $__rows = @(
            [string[]]@('Still Media', [string]$__still)
            [string[]]@('MOV (->MP4)', [string]$__mov)
            [string[]]@('MP4',         [string]$__mp4)
            [string[]]@('Other',       [string]$__other)
        )
        $__lw = ($__rows | ForEach-Object { $_[0].Length } | Measure-Object -Maximum).Maximum
        $__lw = [Math]::Max($__lw, 4)
        $__cw = ($__rows | ForEach-Object { $_[1].Length } | Measure-Object -Maximum).Maximum
        $__cw = [Math]::Max($__cw, 5)
        $__sep = '  +' + ('-' * ($__lw + 2)) + '+' + ('-' * ($__cw + 2)) + '+'
        Write-Information '' -InformationAction Continue
        Write-Information ('  Batch {0} contents:' -f $ChunkIndex) -InformationAction Continue
        Write-Information $__sep -InformationAction Continue
        Write-Information ('  | {0} | {1} |' -f 'Type'.PadRight($__lw), 'Count'.PadLeft($__cw)) -InformationAction Continue
        Write-Information $__sep -InformationAction Continue
        foreach ($__r in $__rows) {
            Write-Information ('  | {0} | {1} |' -f $__r[0].PadRight($__lw), $__r[1].PadLeft($__cw)) -InformationAction Continue
        }
        Write-Information $__sep -InformationAction Continue
        Write-Information '' -InformationAction Continue
    }

    return [pscustomobject]@{ ChunkWorkDir = $chunkWorkDir; UseTemp = $useTemp }
}

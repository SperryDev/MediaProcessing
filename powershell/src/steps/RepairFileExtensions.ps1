<#
.SYNOPSIS
    Detects and adds missing file extensions to extensionless media files.

.DESCRIPTION
    Scans a folder for files that have no extension, uses ExifTool to detect their
    MIME type from file content (magic bytes), and renames them with the appropriate
    extension (e.g. .jpg, .png, .heic, .mp4, .mov).

    ExifTool is invoked once for all candidate files via the -@ argument-file method.

.PARAMETER Path
    Root folder to scan recursively. Defaults to current directory.

.OUTPUTS
    PSCustomObject with: Fixed (int), Skipped (int), Errors (int), Details (array)
#>
function Repair-FileExtensions {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory = $false)][string]$Path = "."
    )

    $stats = [ordered]@{
        Fixed   = 0
        Skipped = 0
        Errors  = 0
        Details = [System.Collections.ArrayList]::new()
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Repair-FileExtensions' `
        -Message "Starting extension repair in '$Path'."

    if (-not (Test-ExifToolAvailable)) {
        Write-ProcessingLog -Level 'Warning' -EventType 'DependencyUnavailable' -Function 'Repair-FileExtensions' `
            -Message 'ExifTool not available; skipping extension repair.'
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Repair-FileExtensions' -Outcome 'success' `
            -Message 'Extension repair complete. fixed=0; skipped=0; errors=0.'
        Write-Warning 'Repair-FileExtensions: ExifTool not available; skipping extension repair.'
        return [PSCustomObject]$stats
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-ProcessingLog -Level 'Warning' -EventType 'PathMissing' -Function 'Repair-FileExtensions' `
            -Message "Path '$Path' does not exist; skipping extension repair."
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Repair-FileExtensions' -Outcome 'success' `
            -Message 'Extension repair complete. fixed=0; skipped=0; errors=0.'
        Write-Warning "Repair-FileExtensions: Path '$Path' does not exist."
        return [PSCustomObject]$stats
    }

    # Find files with no extension at all
    $candidates = @(Get-ChildItem -LiteralPath $Path -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { [System.IO.Path]::GetExtension($_.Name) -eq '' })

    if ($candidates.Count -eq 0) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Repair-FileExtensions' -Outcome 'success' `
            -Message 'Extension repair complete. fixed=0; skipped=0; errors=0.'
        Write-Verbose 'Repair-FileExtensions: No extensionless files found.'
        return [PSCustomObject]$stats
    }

    Write-Verbose "Repair-FileExtensions: Found $($candidates.Count) extensionless file(s)."

    # MIME type → extension mapping (covers all media types handled by the pipeline)
    $mimeToExt = @{
        'image/jpeg'        = '.jpg'
        'image/jpg'         = '.jpg'
        'image/png'         = '.png'
        'image/heic'        = '.heic'
        'image/heif'        = '.heic'
        'image/x-adobe-dng' = '.dng'
        'image/dng'         = '.dng'
        'image/webp'        = '.webp'
        'video/mp4'         = '.mp4'
        'video/quicktime'   = '.mov'
    }

    # Write candidate paths to a temp file and invoke ExifTool once for all files
    $tempList = Join-Path $env:TEMP "extrep_$PID.txt"
    try {
        $candidates | ForEach-Object { $_.FullName } | Out-File -FilePath $tempList -Encoding UTF8 -Force

        $exifOut = Invoke-ExifTool -json -FileName -MIMEType '-@' $tempList 2>$null
        if (-not $exifOut) {
            Write-Verbose 'Repair-FileExtensions: ExifTool returned no output.'
            return [PSCustomObject]$stats
        }

        # $exifOut may be a string array (one element per line); join before parsing.
        # When called via the module's exiftool wrapper (Invoke-ExifTool uses 2>&1),
        # exiftool's stderr summary lines (e.g. "    2 image files read") are merged
        # into stdout and can corrupt the JSON.  Strip any lines that don't begin with
        # a JSON structural character before joining.
        $jsonLines = if ($exifOut -is [array]) {
            $exifOut | Where-Object { $_ -match '^\s*[\[{}\]"]' }
        } else { @($exifOut) }
        $jsonText = $jsonLines -join ''
        $records = $jsonText | ConvertFrom-Json

        # Build lookup: normalize SourceFile to backslashes so it matches $f.FullName
        $mimeMap = @{}
        foreach ($r in $records) {
            if ($r.SourceFile) {
                $key = $r.SourceFile.Replace('/', '\')
                $mimeMap[$key] = $r.MIMEType
            }
        }

        foreach ($f in $candidates) {
            $mime = $mimeMap[$f.FullName]
            if (-not $mime) {
                Write-Verbose "Repair-FileExtensions: No MIME type detected for '$($f.FullName)'; skipping."
                $stats.Skipped++
                continue
            }

            $ext = $mimeToExt[$mime.ToLower()]
            if (-not $ext) {
                Write-Verbose "Repair-FileExtensions: Unrecognized MIME type '$mime' for '$($f.FullName)'; skipping."
                $stats.Skipped++
                continue
            }

            $newName = $f.Name + $ext
            $newPath = Join-Path $f.DirectoryName $newName

            # Avoid collision with an existing file
            $counter = 1
            while (Test-Path -LiteralPath $newPath) {
                $newName = $f.Name + " ($counter)" + $ext
                $newPath = Join-Path $f.DirectoryName $newName
                $counter++
            }

            try {
                if ($PSCmdlet.ShouldProcess($f.FullName, "Add extension '$ext'")) {
                    Rename-Item -LiteralPath $f.FullName -NewName $newName -ErrorAction Stop
                }
                $stats.Fixed++
                Write-Verbose "Repair-FileExtensions: Renamed '$($f.Name)' → '$newName'"
                [void]$stats.Details.Add([PSCustomObject]@{
                        OriginalPath = $f.FullName
                        NewName      = $newName
                        MimeType     = $mime
                    })
            }
            catch {
                $stats.Errors++
                Write-ProcessingLog -Level 'Warning' -EventType 'ExtensionRepairFailed' -Function 'Repair-FileExtensions' `
                    -FileName $f.FullName -Message "Failed to rename '$($f.FullName)': $($_.Exception.Message)"
                Write-Verbose "Repair-FileExtensions: Failed to rename '$($f.FullName)': $($_.Exception.Message)"
                [void]$stats.Details.Add([PSCustomObject]@{
                        OriginalPath = $f.FullName
                        Error        = $_.Exception.Message
                    })
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $tempList) {
            Remove-Item -LiteralPath $tempList -Force -ErrorAction SilentlyContinue
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Repair-FileExtensions' -Outcome 'success' `
        -Message "Extension repair complete. fixed=$($stats.Fixed); skipped=$($stats.Skipped); errors=$($stats.Errors)."
    return [PSCustomObject]$stats
}

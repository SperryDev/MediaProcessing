
<#
.SYNOPSIS
    Applies the configured output layout by generating the appropriate sidecar
    files after pipeline write-back.

.DESCRIPTION
    Invoke-OutputLayout runs after all pipeline steps and write-back have
    completed.  It reads the output layout setting from (in priority order):

      1. The -OutputLayout parameter (explicit override)
      2. The combined global settings/batch file at DestDir/batches/Global-Batch.json
         (processing.outputLayout).  Falls back to buildSidecar bool when
         outputLayout is absent: true -> PhotoPrism, false -> None.
      3. Default: 'PhotoPrism'

    Layout -> sidecar format mapping:
      PhotoPrism / Flat  -> XMP  (.xmp via exiftool -w!)
      Lightroom          -> XMP + Google Photos JSON  (.xmp and .<ext>.json)
      GooglePhotos       -> Google Photos JSON  (<basename>.<ext>.json from batch meta)
      MicrosoftPhotos / ByMode / None -> no sidecars generated

    Because sidecar generation only requires the metadata already stored in
    batch records plus the final file paths, this function runs AFTER write-back
    so sidecars are written directly at the final destination — no temp-dir
    moves required.

.PARAMETER BatchJsonPath
    Path to the batch JSON file.  Records are read from this file to determine
    which files to process and to supply metadata for Google Photos JSON sidecar
    content.

.PARAMETER DestDir
    Optional.  Root DestDir of the current run.  When set, the output layout is
    read from DestDir/batches/Global-Batch.json (processing.outputLayout).

.PARAMETER OutputLayout
    Optional override.  When set, takes priority over global settings and batch
    settings.  Valid values: PhotoPrism, Flat, Lightroom, GooglePhotos,
    MicrosoftPhotos, ByMode, None.

.PARAMETER Path
    Optional.  Directory where files physically reside after write-back.  When
    provided, file paths are constructed as Path + (updated/original) FileName
    rather than using resolvedPath from the batch.  Subfolder structure is only
    preserved for the ByMode layout; all flat layouts treat Path as the direct
    parent.  Use this whenever files were moved from a temp working dir to a
    final destination.

.OUTPUTS
    PSCustomObject with:
        SidecarsWritten  -- number of records for which sidecars were generated
        Skipped          -- corrupt, duplicate, or missing-file records skipped
        Errors           -- number of errors encountered
        OutputLayout     -- the resolved layout string
        SidecarFormat    -- the resolved sidecar format string
#>

function Invoke-OutputLayout {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true )][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$DestDir      = '',
        [Parameter(Mandatory = $false)]
        [ValidateSet('PhotoPrism', 'Flat', 'Lightroom', 'GooglePhotos',
                     'MicrosoftPhotos', 'ByMode', 'None', '')]
        [string]$OutputLayout = '',
        [Parameter(Mandatory = $false)][string]$Path         = '',
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Invoke-OutputLayout' `
        -Message "Starting output layout resolution. batch='$BatchJsonPath' layout='$OutputLayout'"

    # ---- Guard ----------------------------------------------------------------
    if (-not (Test-Path -LiteralPath $BatchJsonPath)) {
        Write-ProcessingLog -Level 'Warning' -EventType 'StepSkipped' -Function 'Invoke-OutputLayout' `
            -Message "Batch JSON not found at '$BatchJsonPath' — skipping sidecar generation."
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-OutputLayout' `
            -Outcome 'success' -Message 'Sidecar generation complete. written=0 skipped=0 errors=0 layout=None'
        return [PSCustomObject]@{
            SidecarsWritten = 0; Skipped = 0; Errors = 0
            OutputLayout = $OutputLayout; SidecarFormat = 'None'
        }
    }

    # ---- Resolve output layout (priority chain) --------------------------------
    $layout = $OutputLayout   # may be empty string

    # 2. Global settings (only when DestDir is set and layout still unresolved)
    if (-not $layout -and -not [string]::IsNullOrWhiteSpace($DestDir)) {
        $gs = Read-GlobalSettings -DestDir $DestDir
        if ($null -ne $gs -and
            $gs.PSObject.Properties.Name -contains 'processing' -and
            $null -ne $gs.processing) {
            if ($gs.processing.PSObject.Properties.Name -contains 'outputLayout' -and
                -not [string]::IsNullOrWhiteSpace([string]$gs.processing.outputLayout)) {
                $layout = [string]$gs.processing.outputLayout
            }
            elseif ($gs.processing.PSObject.Properties.Name -contains 'buildSidecar') {
                # Backward-compat: translate boolean buildSidecar to a layout name.
                $layout = if ([bool]$gs.processing.buildSidecar) { 'PhotoPrism' } else { 'None' }
            }
        }
    }

    # 3. Batch (read once; reused for records below)
    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }

    # 4. Default
    if (-not $layout) { $layout = 'PhotoPrism' }

    $sidecarFormat = switch ($layout) {
        'PhotoPrism'      { 'Xmp' }
        'Flat'            { 'Xmp' }
        'Lightroom'       { 'XmpAndGoogleJson' }
        'GooglePhotos'    { 'GooglePhotosJson' }
        default           { 'None' }
    }

    $result = [PSCustomObject]@{
        SidecarsWritten = 0
        Skipped         = 0
        Errors          = 0
        OutputLayout    = $layout
        SidecarFormat   = $sidecarFormat
    }

    if ($sidecarFormat -eq 'None') {
        Write-ProcessingLog -Level 'Info' -EventType 'StepSkipped' -Function 'Invoke-OutputLayout' `
            -Message "OutputLayout '$layout' requires no sidecars — skipping."
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-OutputLayout' `
            -Outcome 'success' -Message ("Sidecar generation complete. written=0 skipped=0 errors=0 layout={0}" -f $layout)
        return $result
    }

    # ---- Collect eligible records and resolve final paths ---------------------
    $hasPathOverride = -not [string]::IsNullOrWhiteSpace($Path)
    $records = [System.Collections.ArrayList]::new()

    foreach ($folder in $batch.folders) {
        if (-not $folder) { continue }
        foreach ($f in $folder.files) {
            if (-not $f -or $f.corrupt -or $f.duplicate) { $result.Skipped++; continue }

            if ($hasPathOverride) {
                # ByMode preserves subfolder structure; all flat layouts write files
                # directly under $Path so subfolders must not be re-introduced here.
                $relFolder = if ($layout -eq 'ByMode') {
                    if ($f.PSObject.Properties.Name -contains 'updatedFolder' -and $f.updatedFolder) { $f.updatedFolder }
                    elseif ($f.originalFolder) { $f.originalFolder }
                    else { '.' }
                } else { '.' }
                $fileName  = if ($f.updatedFileName) { $f.updatedFileName }
                             else { $f.originalFileName }
                $finalDir  = if ($relFolder -eq '.') { $Path }
                             else { [System.IO.Path]::Combine($Path, $relFolder) }
                $finalPath = [System.IO.Path]::Combine($finalDir, $fileName)
            }
            else {
                $finalPath = $f.resolvedPath
            }

            if ([string]::IsNullOrWhiteSpace($finalPath) -or
                -not [System.IO.File]::Exists($finalPath)) {
                $result.Skipped++
                continue
            }

            # Point resolvedPath at the actual final location so sidecar
            # functions write alongside the correct file.
            $f | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $finalPath -Force
            [void]$records.Add($f)
        }
    }

    if ($records.Count -eq 0) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-OutputLayout' `
            -Outcome 'success' -Message "No eligible records found — nothing to write."
        return $result
    }

    # ---- Generate sidecars ---------------------------------------------------
    try {
        switch ($sidecarFormat) {
            'Xmp' {
                Write-XmpSidecars -Records $records
            }
            'GooglePhotosJson' {
                Write-JsonSidecars -Records $records
            }
            'XmpAndGoogleJson' {
                Write-XmpSidecars  -Records $records
                Write-JsonSidecars -Records $records
            }
        }
        $result.SidecarsWritten = $records.Count
    }
    catch {
        $result.Errors++
        Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Invoke-OutputLayout' `
            -Message "Sidecar generation failed: $($_.Exception.Message)"
    }

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Invoke-OutputLayout' `
        -Outcome 'success' `
        -Message ("Sidecar generation complete. written={0} skipped={1} errors={2} layout={3}" -f
            $result.SidecarsWritten, $result.Skipped, $result.Errors, $layout)

    return $result
}

# ---------------------------------------------------------------------------
# Private: parse Location field "Latitude, Longitude: <lat>, <lon>"
# Returns PSCustomObject {Lat; Lon} or $null.
# ---------------------------------------------------------------------------
function Parse-SnapLocation {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    if ($Raw -match 'Latitude,\s*Longitude:\s*(-?\d+\.?\d*)\s*,\s*(-?\d+\.?\d*)') {
        $lat = [double]$Matches[1]
        $lon = [double]$Matches[2]
        # Reject zero-zero (null island) — Snapchat emits 0,0 when location unknown
        if ([Math]::Abs($lat) -lt 0.001 -and [Math]::Abs($lon) -lt 0.001) { return $null }
        return [PSCustomObject]@{ Lat = $lat; Lon = $lon }
    }
    return $null
}

# ---------------------------------------------------------------------------
# Private: resolve a SnapchatExportPath to a working root folder.
#   - If the path contains *.zip files, extract them to a subfolder named
#     'extracted', handling filename conflicts with -1/-2/… suffixes.
#   - If the path is already a folder with recognised subfolders, return it.
# Returns the resolved root path string.
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Private: merge split JSON exports produced when multiple zips contain the
# same file (renamed to basename-N.json on conflict during extraction).
# chat_history.json    — { "username": [messages…] }  → concat per key
# memories_history.json — { "Saved Media": […] }       → concat the array
# ---------------------------------------------------------------------------
function Merge-SnapchatJsonFiles {
    param([string]$JsonDir)

    foreach ($baseName in @('chat_history', 'memories_history')) {
        $copies = @(Get-ChildItem -LiteralPath $JsonDir -File |
            Where-Object { $_.BaseName -match "^${baseName}(-\d+)?$" -and $_.Extension -eq '.json' } |
            Sort-Object Name)
        if ($copies.Count -le 1) { continue }

        Write-Verbose ("Merge-SnapchatJsonFiles: merging {0} copies of {1}.json" -f $copies.Count, $baseName)

        if ($baseName -eq 'chat_history') {
            # Keyed by conversation username; value is an array of messages.
            $merged = [ordered]@{}
            foreach ($f in $copies) {
                try {
                    $data = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json
                    foreach ($prop in $data.PSObject.Properties) {
                        if (-not $merged.ContainsKey($prop.Name)) { $merged[$prop.Name] = [System.Collections.ArrayList]::new() }
                        foreach ($msg in $prop.Value) { [void]$merged[$prop.Name].Add($msg) }
                    }
                }
                catch { Write-Verbose "Merge-SnapchatJsonFiles: failed to read '$($f.Name)': $_" }
            }
            try {
                $merged | ConvertTo-Json -Depth 20 -Compress |
                Set-Content -LiteralPath (Join-Path $JsonDir 'chat_history.json') -Encoding UTF8
            }
            catch { Write-Verbose "Merge-SnapchatJsonFiles: failed to write merged chat_history.json: $_" }
        }
        elseif ($baseName -eq 'memories_history') {
            # Single key "Saved Media" containing a flat array.
            $mergedMedia = [System.Collections.ArrayList]::new()
            foreach ($f in $copies) {
                try {
                    $data = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json
                    foreach ($item in $data.'Saved Media') { [void]$mergedMedia.Add($item) }
                }
                catch { Write-Verbose "Merge-SnapchatJsonFiles: failed to read '$($f.Name)': $_" }
            }
            try {
                [PSCustomObject]@{ 'Saved Media' = $mergedMedia.ToArray() } |
                ConvertTo-Json -Depth 20 -Compress |
                Set-Content -LiteralPath (Join-Path $JsonDir 'memories_history.json') -Encoding UTF8
            }
            catch { Write-Verbose "Merge-SnapchatJsonFiles: failed to write merged memories_history.json: $_" }
        }

        # Remove the conflict copies now that canonical file is written.
        foreach ($f in $copies | Where-Object { $_.BaseName -ne $baseName }) {
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
        }
    }
}

function Measure-SnapchatInputs {
    # Probes ZIP central directories and folder sizes to determine uncompressed
    # byte counts and which sections are present — without extracting anything.
    # Returns a single object consumed by downstream setup steps.
    param(
        [Parameter(Mandatory = $false)][string]$SnapchatExportPath,
        [Parameter(Mandatory = $false)][string]$ICloudGalleryPath
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

    $inputRows          = [System.Collections.ArrayList]::new()
    $exportZipBytes     = [long]0
    $galleryZipBytes    = [long]0
    $galleryZipFile     = $null
    $exportZips         = @()
    $exportHasMemories  = $false
    $exportHasChatMedia = $false

    if (-not [string]::IsNullOrWhiteSpace($SnapchatExportPath) -and
        ([System.IO.Directory]::Exists($SnapchatExportPath) -or [System.IO.File]::Exists($SnapchatExportPath))) {

        $exportZips = @(Get-ChildItem -LiteralPath $SnapchatExportPath -File -Filter '*.zip' -ErrorAction SilentlyContinue)

        if ($exportZips.Count -gt 0) {
            foreach ($z in $exportZips) {
                $ub = [long]0
                try {
                    $ub = Measure-ZipUncompressedBytes -ZipPath $z.FullName
                    $zr = [System.IO.Compression.ZipFile]::OpenRead($z.FullName)
                    try {
                        foreach ($entry in $zr.Entries) {
                            $ef = $entry.FullName
                            if (-not $exportHasMemories -and
                                ($ef.StartsWith('memories/', [StringComparison]::OrdinalIgnoreCase) -or
                                 $ef.StartsWith('downloads/', [StringComparison]::OrdinalIgnoreCase))) {
                                $exportHasMemories = $true
                            }
                            if (-not $exportHasChatMedia -and
                                $ef.StartsWith('chat_media/', [StringComparison]::OrdinalIgnoreCase)) {
                                $exportHasChatMedia = $true
                            }
                        }
                    }
                    finally { $zr.Dispose() }
                }
                catch { Write-Verbose "Measure-SnapchatInputs: size probe failed for '$($z.Name)': $($_.Exception.Message)" }
                $exportZipBytes += $ub
                [void]$inputRows.Add([PSCustomObject]@{
                    Type              = 'export-zip'
                    Name              = $z.Name
                    CompressedBytes   = $z.Length
                    UncompressedBytes = $ub
                })
            }
        }
        else {
            $fs = Get-FolderSize -Path $SnapchatExportPath -Recurse
            if ($fs -gt 0) { $exportZipBytes = [long]$fs }
            [void]$inputRows.Add([PSCustomObject]@{
                Type              = 'export-folder'
                Name              = (Split-Path $SnapchatExportPath -Leaf)
                CompressedBytes   = 0
                UncompressedBytes = $exportZipBytes
            })
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ICloudGalleryPath) -and
        ([System.IO.Directory]::Exists($ICloudGalleryPath) -or (Test-Path -LiteralPath $ICloudGalleryPath -PathType Container))) {

        $galImgPat     = Get-ImageExtensionPattern
        $galVidPat     = Get-VideoExtensionPattern
        $galMediaCount = @(Get-ChildItem -LiteralPath $ICloudGalleryPath -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -imatch $galImgPat -or $_.Extension -imatch $galVidPat }).Count

        if ($galMediaCount -eq 0) {
            $galZips = @(Get-ChildItem -LiteralPath $ICloudGalleryPath -Filter '*.zip' -File -ErrorAction SilentlyContinue)
            if ($galZips.Count -gt 0) {
                $galleryZipFile = $galZips[0]
                try { $galleryZipBytes = Measure-ZipUncompressedBytes -ZipPath $galleryZipFile.FullName }
                catch { Write-Verbose "Measure-SnapchatInputs: gallery ZIP size probe failed: $($_.Exception.Message)" }
                [void]$inputRows.Add([PSCustomObject]@{
                    Type              = 'gallery-zip'
                    Name              = $galleryZipFile.Name
                    CompressedBytes   = $galleryZipFile.Length
                    UncompressedBytes = $galleryZipBytes
                })
            }
        }
        else {
            $fs = Get-FolderSize -Path $ICloudGalleryPath -Recurse
            if ($fs -gt 0) { $galleryZipBytes = [long]$fs }
            [void]$inputRows.Add([PSCustomObject]@{
                Type              = 'gallery-folder'
                Name              = (Split-Path $ICloudGalleryPath -Leaf)
                CompressedBytes   = 0
                UncompressedBytes = $galleryZipBytes
            })
        }
    }

    $jsonOverheadMB = 100
    $ramNeededMB    = [math]::Max(
        [math]::Round($exportZipBytes  / 1MB, 0),
        [math]::Round($galleryZipBytes / 1MB, 0)
    ) + $jsonOverheadMB

    Write-Output ''
    Write-Output '  Snapchat pipeline — input sizes:'
    foreach ($row in $inputRows) {
        if ($row.CompressedBytes -gt 0) {
            Write-Output ('    {0,-44}  compressed: {1,10}   uncompressed: {2,10}' -f
                $row.Name,
                (Format-FileSize -Bytes $row.CompressedBytes),
                (Format-FileSize -Bytes $row.UncompressedBytes))
        }
        else {
            Write-Output ('    {0,-44}  size: {1,10}' -f $row.Name, (Format-FileSize -Bytes $row.UncompressedBytes))
        }
    }
    Write-Output ('  RAM disk needed: {0} MB  (largest section + {1} MB json overhead)' -f $ramNeededMB, $jsonOverheadMB)
    Write-Output ''
    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMedia' `
        -Message ("Input scan: export $(Format-FileSize -Bytes $exportZipBytes)  gallery $(Format-FileSize -Bytes $galleryZipBytes)  RAM disk needed $ramNeededMB MB.")

    return [PSCustomObject]@{
        ExportZipBytes      = $exportZipBytes
        GalleryZipBytes     = $galleryZipBytes
        GalleryZipFile      = $galleryZipFile
        ExportHasMemories   = $exportHasMemories
        ExportHasChatMedia  = $exportHasChatMedia
        ExportZips          = $exportZips
        RamNeededMB         = $ramNeededMB
    }
}

function Get-GalleryMediaDir {
    # If the given directory has no direct media files but exactly one subdirectory
    # that does contain media, returns that subdirectory path. Otherwise returns
    # the original path unchanged.
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $imgPat    = Get-ImageExtensionPattern
    $vidPat    = Get-VideoExtensionPattern
    $rootMedia = @(Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -imatch $imgPat -or $_.Extension -imatch $vidPat }).Count
    if ($rootMedia -gt 0) { return $Path }

    $subs = @(Get-ChildItem -LiteralPath $Path -Directory -ErrorAction SilentlyContinue)
    if ($subs.Count -ne 1) { return $Path }

    $subMedia = @(Get-ChildItem -LiteralPath $subs[0].FullName -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -imatch $imgPat -or $_.Extension -imatch $vidPat }).Count
    if ($subMedia -gt 0) {
        Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
            -Message "Gallery root has no direct media; descending into subfolder '$($subs[0].Name)' ($subMedia files)."
        return $subs[0].FullName
    }
    return $Path
}

function Resolve-SnapchatExportRoot {
    # Decides whether to extract export ZIPs to RAM disk, a fast local drive, or
    # in-place. Runs section-wise synchronous extraction for json/ and memories/
    # when a fast destination is available; marks the flag for background chat_media/
    # extraction. Returns {ExportRoot, ExportDestPath, UsedSectionWiseExtraction}.
    param(
        [Parameter(Mandatory = $true)][string]$SnapchatExportPath,
        [Parameter(Mandatory = $true)][long]$ExportZipBytes,
        [Parameter(Mandatory = $false)][array]$ExportZips = @(),
        [Parameter(Mandatory = $true)][bool]$ExportHasMemories,
        [Parameter(Mandatory = $false)][object]$TempAlloc
    )

    if (-not ([System.IO.Directory]::Exists($SnapchatExportPath) -or [System.IO.File]::Exists($SnapchatExportPath))) {
        throw "Repair-SnapchatMedia: SnapchatExportPath '$SnapchatExportPath' does not exist."
    }

    $exportDestPath = ''

    if ($TempAlloc -and $TempAlloc.Success -and $TempAlloc.TempPath -and $ExportZipBytes -gt 0) {
        $tempFree = Get-AvailableSpace -Path $TempAlloc.TempPath
        if ($null -ne $tempFree -and $tempFree -ge $ExportZipBytes) {
            $exportDestPath = [System.IO.Path]::Combine([System.IO.Path]::GetPathRoot($TempAlloc.TempPath).TrimEnd('\', '/'), 'SnapExport')
            New-Item -Path $exportDestPath -ItemType Directory -Force | Out-Null
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message "Extracting export ZIPs to RAM disk at '$exportDestPath'."
        }
        else {
            $freeMB  = if ($null -ne $tempFree) { [math]::Round($tempFree / 1MB, 0) } else { 0 }
            $needMB  = [math]::Round($ExportZipBytes / 1MB, 0)
            $msg     = "RAM disk has $freeMB MB free but export ZIPs need $needMB MB — checking for fast local drive."
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' -Message $msg
            Write-Output "  [Export ZIP] $msg"
            $fastDrive = Find-FastLocalDrive -RequiredBytes $ExportZipBytes `
                -ExcludePaths @($SnapchatExportPath) -RamDiskPath $TempAlloc.TempPath
            if ($fastDrive) {
                $exportDestPath = Join-Path $fastDrive 'SnapExport'
                New-Item -Path $exportDestPath -ItemType Directory -Force | Out-Null
                Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                    -Message "Extracting export ZIPs to fast local drive at '$exportDestPath'."
                Write-Output "  [Export ZIP] Extracting to fast local drive at '$exportDestPath'."
            }
            else {
                Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                    -Message 'No fast local drive available — extracting export ZIPs in-place.'
                Write-Output '  [Export ZIP] No fast local drive available — extracting in-place.'
            }
        }
    }
    elseif ($ExportZipBytes -gt 0) {
        $fastDrive = Find-FastLocalDrive -RequiredBytes $ExportZipBytes `
            -ExcludePaths @($SnapchatExportPath) -RamDiskPath ''
        if ($fastDrive) {
            $exportDestPath = Join-Path $fastDrive 'SnapExport'
            New-Item -Path $exportDestPath -ItemType Directory -Force | Out-Null
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message "Extracting export ZIPs to fast local drive at '$exportDestPath'."
            Write-Output "  [Export ZIP] Extracting to fast local drive at '$exportDestPath'."
        }
    }

    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
        -Action 'ExpandExport' -Message "Resolving Snapchat export from '$SnapchatExportPath'..."

    $usedSectionwise = $false
    $exportRoot      = $null

    if ($ExportZips.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($exportDestPath)) {
        $srcHasContent = (Test-Path -LiteralPath (Join-Path $SnapchatExportPath 'memories')) -or
                         (Test-Path -LiteralPath (Join-Path $SnapchatExportPath 'downloads')) -or
                         (Test-Path -LiteralPath (Join-Path $SnapchatExportPath 'chat_media'))
        $destHasContent = (Test-Path -LiteralPath $exportDestPath) -and
                          ((Test-Path -LiteralPath (Join-Path $exportDestPath 'memories')) -or
                           (Test-Path -LiteralPath (Join-Path $exportDestPath 'downloads')) -or
                           (Test-Path -LiteralPath (Join-Path $exportDestPath 'chat_media')))

        if ($srcHasContent -or $destHasContent) {
            $exportRoot = Expand-SnapchatExport -ExportPath $SnapchatExportPath -DestPath $exportDestPath
        }
        else {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

            # Phase 1: json/ (synchronous — needed for map loading)
            Set-StepProgress -Label ('Extracting json ({0} ZIP(s))' -f $ExportZips.Count) -Current 0 -Total $ExportZips.Count
            $zipIdx = 0
            foreach ($zip in $ExportZips) {
                $zipIdx++
                Set-StepProgress -Label ('Extracting json ({0} ZIP(s))' -f $ExportZips.Count) -Current $zipIdx -Total $ExportZips.Count
                Expand-ZipEntriesToDest -ZipFiles @($zip) -DestPath $exportDestPath -PrefixFilter @('json/')
            }
            $jsonDir = Join-Path $exportDestPath 'json'
            if (Test-Path -LiteralPath $jsonDir) { Merge-SnapchatJsonFiles -JsonDir $jsonDir }

            # Phase 2: memories/ and downloads/ (synchronous — processFolder memories runs first)
            if ($ExportHasMemories) {
                Set-StepProgress -Label ('Extracting memories ({0} ZIP(s))' -f $ExportZips.Count) -Current 0 -Total $ExportZips.Count
                $zipIdx = 0
                foreach ($zip in $ExportZips) {
                    $zipIdx++
                    Set-StepProgress -Label ('Extracting memories ({0} ZIP(s))' -f $ExportZips.Count) -Current $zipIdx -Total $ExportZips.Count
                    Expand-ZipEntriesToDest -ZipFiles @($zip) -DestPath $exportDestPath -PrefixFilter @('memories/', 'downloads/')
                }
                Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                    -Message 'Section-wise extraction: json/ and memories/ ready; chat_media/ will extract in background.'
            }

            # Phase 3 (chat_media/) starts as a background runspace inside the outer try.
            $exportRoot      = $exportDestPath
            $usedSectionwise = $true
        }
    }
    else {
        $exportRoot = Expand-SnapchatExport -ExportPath $SnapchatExportPath -DestPath $exportDestPath
    }

    return [PSCustomObject]@{
        ExportRoot               = $exportRoot
        ExportDestPath           = $exportDestPath
        UsedSectionWiseExtraction = $usedSectionwise
    }
}

function Resolve-SnapchatGalleryDir {
    # Plans and (where safe to do now) begins gallery ZIP extraction.
    # Deferred and batched extractions are noted but not executed here — the
    # dispatchGallery scriptblock handles those at run time after the export
    # sections have cleared the RAM disk.
    # Returns {GalleryDir, GalleryBatched, GalleryZipBatches, GalExtDest}.
    param(
        [Parameter(Mandatory = $true)][string]$ICloudGalleryPath,
        [Parameter(Mandatory = $false)][object]$GalleryZipFile,
        [Parameter(Mandatory = $false)][long]$GalleryZipUncompressedBytes,
        [Parameter(Mandatory = $false)][object]$TempAlloc
    )

    if (-not ([System.IO.Directory]::Exists($ICloudGalleryPath) -or
              (Test-Path -LiteralPath $ICloudGalleryPath -PathType Container))) {
        Write-Warning "Repair-SnapchatMedia: ICloudGalleryPath '$ICloudGalleryPath' not found — gallery mode skipped. Verify the folder exists and is accessible."
        return $null
    }

    $galleryDir         = $ICloudGalleryPath
    $galleryBatched     = $false
    $galleryZipBatches  = $null
    $galExtDest         = $null

    if ($null -ne $GalleryZipFile) {
        $galNeededMB = [math]::Round($GalleryZipUncompressedBytes / 1MB, 0)
        $galExtDest  = $galleryDir   # fallback: in-place

        if ($TempAlloc -and $TempAlloc.Success -and $TempAlloc.TempPath) {
            $totalRamDiskBytes = [long]0
            try {
                $driveRoot  = [System.IO.Path]::GetPathRoot($TempAlloc.TempPath)
                $driveInfo  = [System.IO.DriveInfo]::new($driveRoot)
                $totalRamDiskBytes = $driveInfo.TotalSize
            }
            catch { Write-Verbose "Resolve-SnapchatGalleryDir: could not query RAM disk total size: $_" }
            $estimatedFree = [long]([math]::Max($totalRamDiskBytes - 50MB, 0))

            if ($GalleryZipUncompressedBytes -le 0 -or $estimatedFree -ge $GalleryZipUncompressedBytes) {
                $galExtDest = [System.IO.Path]::Combine([System.IO.Path]::GetPathRoot($TempAlloc.TempPath).TrimEnd('\\', '/'), 'GalleryExtract')
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -Message ("Gallery ZIP '$($GalleryZipFile.Name)' ($galNeededMB MB) will be extracted to RAM disk at '$galExtDest' after export sections complete (estimated free: $([math]::Round($estimatedFree/1MB,0)) MB).")
            }
            else {
                $galleryBatched    = $true
                $galExtDest        = [System.IO.Path]::Combine([System.IO.Path]::GetPathRoot($TempAlloc.TempPath).TrimEnd('\\', '/'), 'GalleryExtract')
                $galleryZipBatches = Split-ZipEntriesBySize -ZipFiles @($GalleryZipFile.FullName) -BudgetBytes $estimatedFree
                Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                    -Message ("Gallery ZIP needs $galNeededMB MB but RAM disk has ~$([math]::Round($estimatedFree/1MB,0)) MB — will batch-extract in {0} batch(es) through RAM disk." -f $galleryZipBatches.Count)
                Write-Output ('  [Gallery ZIP] Will batch-extract in {0} batch(es) through RAM disk.' -f $galleryZipBatches.Count)
            }
        }
        else {
            Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function 'Repair-SnapchatMetadata' `
                -Message "No RAM disk available — extracting gallery ZIP '$($GalleryZipFile.Name)' in-place."
        }

        if (-not $galleryBatched -and $galExtDest -ne $galleryDir) {
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
                -Message "Gallery extraction deferred to Part 3 (destination: '$galExtDest')."
        }
        elseif (-not $galleryBatched) {
            try {
                Expand-Archive -Path $GalleryZipFile.FullName -DestinationPath $galExtDest -Force -ErrorAction Stop
            }
            catch {
                Write-ProcessingLog -Level 'Warning' -EventType 'Exception' -Function 'Repair-SnapchatMetadata' `
                    -Message "Gallery ZIP extraction failed: $($_.Exception.Message)"
            }
        }

        if (-not $galleryBatched -and $null -ne $galExtDest) {
            $galleryDir = if ($galExtDest -ne $ICloudGalleryPath) { $galExtDest } else { $galleryDir }
            $galleryDir = Get-GalleryMediaDir -Path $galleryDir
        }
    }

    return [PSCustomObject]@{
        GalleryDir         = $galleryDir
        GalleryBatched     = $galleryBatched
        GalleryZipBatches  = $galleryZipBatches
        GalExtDest         = $galExtDest
    }
}

function Import-SnapchatMemoriesMap {
    # Loads memories_history.json and returns two lookup hashtables:
    # MapUUID (UUID string → record) and MapStem (datetime stem → record).
    param(
        [Parameter(Mandatory = $true)][string]$JsonDir,
        [Parameter(Mandatory = $true)][hashtable]$Stats
    )
    $mapUUID = @{}
    $mapStem = @{}
    $memoriesFile = Join-Path $JsonDir 'memories_history.json'
    if (-not (Test-Path -LiteralPath $memoriesFile)) { return [PSCustomObject]@{ MapUUID = $mapUUID; MapStem = $mapStem } }

    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
        -Action 'LoadJson' -Message 'Loading memories_history.json...'
    Write-Verbose 'Repair-SnapchatMetadata: Loading memories_history.json...'
    try {
        $memJson  = Get-Content -LiteralPath $memoriesFile -Raw | ConvertFrom-Json
        $memArray = $memJson.'Saved Media'
        if ($null -eq $memArray) { $memArray = @() }
        foreach ($rec in $memArray) {
            $dlLink = [string]$rec.'Download Link'
            if ($dlLink -match 'mid=([A-F0-9]{8}-[A-F0-9]{4}-[A-F0-9]{4}-[A-F0-9]{4}-[A-F0-9]{12})') {
                $uuid = $Matches[1]
                if (-not $mapUUID.ContainsKey($uuid)) { $mapUUID[$uuid] = $rec }
            }
            $dt = ConvertFrom-ExifDateString -DateString ([string]$rec.Date) -Fallback $null
            if ($null -ne $dt) {
                $stem = $dt.ToString('yyyy-MM-dd_HH-mm-ss')
                if (-not $mapStem.ContainsKey($stem)) { $mapStem[$stem] = $rec }
            }
        }
        Write-Verbose ('Repair-SnapchatMetadata: Indexed {0} memories by UUID, {1} by datetime stem.' -f $mapUUID.Count, $mapStem.Count)
    }
    catch {
        Write-Verbose "Repair-SnapchatMetadata: Failed to load memories_history.json: $($_.Exception.Message)"
        $Stats['Errors']++
    }
    return [PSCustomObject]@{ MapUUID = $mapUUID; MapStem = $mapStem }
}

function Import-SnapchatChatMap {
    # Loads chat_history.json and returns a lookup hashtable keyed by
    # pipe-separated Media ID tokens (token → metadata hashtable).
    param(
        [Parameter(Mandatory = $true)][string]$JsonDir,
        [Parameter(Mandatory = $true)][hashtable]$Stats
    )
    $chatMediaMap    = @{}
    $chatHistoryFile = Join-Path $JsonDir 'chat_history.json'
    if (-not (Test-Path -LiteralPath $chatHistoryFile)) { return $chatMediaMap }

    Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Repair-SnapchatMetadata' `
        -Action 'LoadJson' -Message 'Loading chat_history.json...'
    Write-Verbose 'Repair-SnapchatMetadata: Loading chat_history.json...'
    try {
        $chatJson = Get-Content -LiteralPath $chatHistoryFile -Raw | ConvertFrom-Json
        foreach ($prop in $chatJson.PSObject.Properties) {
            $username = $prop.Name
            $messages = $prop.Value
            if ($null -eq $messages) { continue }
            foreach ($msg in $messages) {
                $rawIds = [string]$msg.'Media IDs'
                if ([string]::IsNullOrWhiteSpace($rawIds)) { continue }
                $dt       = ConvertFrom-ExifDateString -DateString ([string]$msg.Created) -Fallback $null
                $isSender = ($msg.IsSender -eq $true -or [string]$msg.IsSender -eq 'true')
                $isSaved  = ($msg.IsSaved  -eq $true -or [string]$msg.IsSaved  -eq 'true')
                $content  = [string]$msg.Content
                foreach ($token in ($rawIds -split '\|')) {
                    $token = $token.Trim()
                    if ([string]::IsNullOrWhiteSpace($token)) { continue }
                    if (-not $chatMediaMap.ContainsKey($token)) {
                        $chatMediaMap[$token] = @{
                            ConversationUser = $username
                            IsSender         = $isSender
                            IsSaved          = $isSaved
                            Content          = $content
                            CreatedUtc       = $dt
                        }
                    }
                }
            }
        }
        Write-Verbose ('Repair-SnapchatMetadata: Indexed {0} chat Media ID entries across conversations.' -f $chatMediaMap.Count)
    }
    catch {
        Write-Verbose "Repair-SnapchatMetadata: Failed to load chat_history.json: $($_.Exception.Message)"
        $Stats['Errors']++
    }
    return $chatMediaMap
}

function Invoke-SnapchatMatchStep {
    # Annotates every batch record with matched JSON metadata (memories or chat_media)
    # and copies files to the temp working directory in the same loop pass.
    # Returns {OrphanCount, OverlayCount, GpsPoints}.
    param(
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$Records,
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)][hashtable]$MemoriesMapUUID,
        [Parameter(Mandatory = $true)][hashtable]$MemoriesMapStem,
        [Parameter(Mandatory = $true)][hashtable]$ChatMediaMap,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $true)][string]$SrcDir,
        [Parameter(Mandatory = $false)][string]$TempWorkDir,
        [Parameter(Mandatory = $false)][bool]$SrcOnRamDisk
    )

    $uuidPat       = [regex]::new('_([A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12})-(main|overlay)(?:-\d+)?\.', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $stemPat       = [regex]'^(\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2})'
    $datePrefixPat = [regex]'^\d{4}-\d{2}-\d{2}_(.+)$'
    $uuidValidPat  = [regex]'^[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}$'

    $gpsPoints        = [System.Collections.ArrayList]::new()
    $orphanCount      = 0
    $overlayCount     = 0
    $origPaths        = @{}
    $createdTempDirs  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($bFile in $Records) { $origPaths[[object]$bFile] = $bFile.resolvedPath }

    foreach ($bFile in $Records) {
        $fn = $bFile.originalFileName

        if ($Mode -eq 'memories' -or $Mode -eq 'gallery') {
            $uuidMatch = $uuidPat.Match($fn)
            $variant   = ''
            $mediaId   = $null
            $mem       = $null

            if ($uuidMatch.Success) {
                $rawUuid = $uuidMatch.Groups[1].Value
                if ($uuidValidPat.IsMatch($rawUuid)) { $mediaId = $rawUuid.ToUpper() }
                $variant = $uuidMatch.Groups[2].Value
                if ($mediaId -and $MemoriesMapUUID.ContainsKey($mediaId)) { $mem = $MemoriesMapUUID[$mediaId] }
            }

            $bFile | Add-Member -NotePropertyName 'FileMediaID' -NotePropertyValue $mediaId -Force

            if ($null -eq $mem) {
                $stemMatch = $stemPat.Match([System.IO.Path]::GetFileNameWithoutExtension($fn))
                if ($stemMatch.Success) {
                    $stem = $stemMatch.Groups[1].Value
                    if ($MemoriesMapStem.ContainsKey($stem)) {
                        $mem = $MemoriesMapStem[$stem]
                        if ($null -eq $mediaId) {
                            $dlLink = [string]$mem.'Download Link'
                            if ($dlLink -match 'mid=([A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12})') {
                                $mediaId = $Matches[1].ToUpper()
                                $bFile | Add-Member -NotePropertyName 'FileMediaID' -NotePropertyValue $mediaId -Force
                            }
                        }
                    }
                }
            }

            if ($null -eq $mem) {
                $logId = if ($mediaId) { $mediaId } else { $fn }
                Write-Verbose ("Repair-SnapchatMetadata: Orphan '$fn' (MediaID: $logId) not found in memories_history.json — will rename with standard prefix.")
                $orphanCount++
            }

            if ($variant -eq 'overlay') { $overlayCount++ }

            Set-MemoriesMetadata -MemRec $mem -BFile $bFile `
                -GpsPoints $gpsPoints -Stats $Stats -Variant $variant
        }
        elseif ($Mode -eq 'chat_media') {
            $nameNoExt  = [System.IO.Path]::GetFileNameWithoutExtension($fn)
            $chatMatch  = $datePrefixPat.Match($nameNoExt)
            $chatToken  = if ($chatMatch.Success) { $chatMatch.Groups[1].Value } else { $nameNoExt }

            $bFile | Add-Member -NotePropertyName 'FileMediaID' -NotePropertyValue $chatToken -Force

            $chatEntry = if ($ChatMediaMap.ContainsKey($chatToken)) { $ChatMediaMap[$chatToken] } else { $null }

            if ($null -eq $chatEntry) {
                Write-Verbose ("Repair-SnapchatMetadata: Orphan '$fn' (MediaID: $chatToken) not found in chat_history.json — will rename with standard prefix.")
                $orphanCount++
            }

            Set-ChatMediaMetadata -ChatEntry $chatEntry -BFile $bFile
        }

        if ($TempWorkDir -and -not $SrcOnRamDisk) {
            $mSrc = $origPaths[[object]$bFile]
            if ($mSrc -and [System.IO.File]::Exists($mSrc)) {
                $mRel     = Get-RelativePath -BasePath $SrcDir -TargetPath $mSrc
                $mDest    = [System.IO.Path]::Combine($TempWorkDir, $mRel)
                $mDestDir = [System.IO.Path]::GetDirectoryName($mDest)
                if ($createdTempDirs.Add($mDestDir) -and -not [System.IO.Directory]::Exists($mDestDir)) {
                    [System.IO.Directory]::CreateDirectory($mDestDir) | Out-Null
                }
                try {
                    [System.IO.File]::Copy($mSrc, $mDest, $true)
                    $bFile.resolvedPath = $mDest
                }
                catch {
                    Write-Verbose "Repair-SnapchatMetadata: copy to temp failed for '$mSrc' — $($_.Exception.Message)"
                }
            }
        }
    }

    return [PSCustomObject]@{
        OrphanCount  = $orphanCount
        OverlayCount = $overlayCount
        GpsPoints    = $gpsPoints
    }
}

function Invoke-SnapchatBulkHash {
    # Computes SHA256 content hashes for all batch records via exiftool strip + SHA256.
    # Updates each record's contentHash and hashAlgorithm properties in-place.
    param(
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$Records,
        [Parameter(Mandatory = $true)][string]$Mode
    )
    $hashTmpDir  = Join-Path $env:TEMP "snap_hash_${Mode}_${PID}"
    $hashArgFile = Join-Path $env:TEMP "snap_hash_args_${Mode}_${PID}.txt"
    try {
        New-Item -Path $hashTmpDir -ItemType Directory -Force | Out-Null
        $hashLines = [System.Collections.ArrayList]::new()
        [void]$hashLines.Add('-all=')
        [void]$hashLines.Add('-o')
        [void]$hashLines.Add("$hashTmpDir/")
        foreach ($bFile in $Records) {
            if ($bFile.resolvedPath) { [void]$hashLines.Add($bFile.resolvedPath) }
        }
        [System.IO.File]::WriteAllLines($hashArgFile, $hashLines, [System.Text.UTF8Encoding]::new($false))
        $null = Invoke-ExifTool '-@' $hashArgFile

        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try {
            foreach ($bFile in $Records) {
                $stripped = Join-Path $hashTmpDir $bFile.originalFileName
                $hashSrc  = if ([System.IO.File]::Exists($stripped)) { $stripped } else { $bFile.resolvedPath }
                if (-not ($hashSrc -and [System.IO.File]::Exists($hashSrc))) { continue }
                try {
                    $fs = [System.IO.File]::OpenRead($hashSrc)
                    try {
                        $hashBytes = $sha256.ComputeHash($fs)
                        $hashVal   = [System.BitConverter]::ToString($hashBytes).Replace('-', '')
                    }
                    finally { $fs.Dispose() }
                    if ($bFile.PSObject.Properties['contentHash'])  { $bFile.contentHash  = $hashVal   } else { $bFile | Add-Member -NotePropertyName 'contentHash'  -NotePropertyValue $hashVal   }
                    if ($bFile.PSObject.Properties['hashAlgorithm']) { $bFile.hashAlgorithm = 'SHA256' } else { $bFile | Add-Member -NotePropertyName 'hashAlgorithm' -NotePropertyValue 'SHA256' }
                }
                catch { Write-Verbose "Invoke-SnapchatBulkHash: hash failed for '$hashSrc': $_" }
            }
        }
        finally { $sha256.Dispose() }
    }
    finally {
        if (Test-Path -LiteralPath $hashArgFile) { Remove-Item -LiteralPath $hashArgFile -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $hashTmpDir)  { Remove-Item -LiteralPath $hashTmpDir  -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# Private: read ZIP central directories and partition entries into batches whose total
# uncompressed size fits within $BudgetBytes.  Only entries matching $PrefixFilter (if
# any) are included.  Returns an ArrayList of HashSet[string] — each set contains entry
# FullNames for one batch.  Designed for gallery/export ZIP batching when the full
# extraction exceeds available RAM disk space.
function Split-ZipEntriesBySize {
    param(
        $ZipFiles,                          # [System.IO.FileInfo[]] or [string[]]
        [long]$BudgetBytes,
        [string[]]$PrefixFilter = @()
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $allEntries = [System.Collections.ArrayList]::new()
    foreach ($zipItem in $ZipFiles) {
        $zipPath = if ($zipItem -is [System.IO.FileInfo]) { $zipItem.FullName } else { [string]$zipItem }
        try {
            $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                foreach ($entry in $archive.Entries) {
                    if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                    $entryFwd = $entry.FullName
                    if ($PrefixFilter.Count -gt 0) {
                        $pfMatch = $false
                        foreach ($pf in $PrefixFilter) {
                            if ($entryFwd.StartsWith($pf, [StringComparison]::OrdinalIgnoreCase)) { $pfMatch = $true; break }
                        }
                        if (-not $pfMatch) { continue }
                    }
                    [void]$allEntries.Add([PSCustomObject]@{ FullName = $entryFwd; Size = [long]$entry.Length })
                }
            }
            finally { $archive.Dispose() }
        }
        catch { Write-Verbose "Split-ZipEntriesBySize: error reading '$zipPath': $($_.Exception.Message)" }
    }
    if ($allEntries.Count -eq 0) { return [System.Collections.ArrayList]::new() }

    # Greedy-fill: accumulate entries into batches up to BudgetBytes.
    $batches = [System.Collections.ArrayList]::new()
    $currentSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $currentBytes = [long]0
    foreach ($e in $allEntries) {
        if ($currentSet.Count -gt 0 -and ($currentBytes + $e.Size) -gt $BudgetBytes) {
            [void]$batches.Add($currentSet)
            $currentSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            $currentBytes = [long]0
        }
        [void]$currentSet.Add($e.FullName)
        $currentBytes += $e.Size
    }
    if ($currentSet.Count -gt 0) { [void]$batches.Add($currentSet) }
    return $batches
}

# Private: launch a background runspace that extracts ZIP section entries.
# $ZipPaths: [string[]] of ZIP file paths (serialisable across runspace boundary).
# $DestPath : destination root folder.
# $PrefixFilter: [string[]] of forward-slash entry prefixes to include.
# Returns a task object { Ps, Runspace, AsyncResult }.
function Start-ZipSectionExtraction {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string[]]$ZipPaths,
        [string]$DestPath,
        [string[]]$PrefixFilter = @()
    )
    if (-not $PSCmdlet.ShouldProcess($DestPath, 'Create ZIP section extraction task')) { return $null }
    $extractBlock = {
        param([string[]]$ZipPaths, [string]$DestPath, [string[]]$PrefixFilter)
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        if (-not [System.IO.Directory]::Exists($DestPath)) {
            [System.IO.Directory]::CreateDirectory($DestPath) | Out-Null
        }
        $sep = [System.IO.Path]::DirectorySeparatorChar
        foreach ($zipPath in $ZipPaths) {
            try {
                $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
                try {
                    foreach ($entry in $archive.Entries) {
                        if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                        $entryFwd = $entry.FullName
                        if ($PrefixFilter.Count -gt 0) {
                            $matched = $false
                            foreach ($pf in $PrefixFilter) {
                                if ($entryFwd.StartsWith($pf, [System.StringComparison]::OrdinalIgnoreCase)) { $matched = $true; break }
                            }
                            if (-not $matched) { continue }
                        }
                        $destRelative = $entryFwd -replace '/', $sep
                        $destFile = [System.IO.Path]::Combine($DestPath, $destRelative)
                        $destDir3 = [System.IO.Path]::GetDirectoryName($destFile)
                        if (-not [System.IO.Directory]::Exists($destDir3)) {
                            [System.IO.Directory]::CreateDirectory($destDir3) | Out-Null
                        }
                        $destFile = Resolve-FileCollision -DestDir $destDir3 -FileName (Split-Path $destFile -Leaf)
                        $es = $entry.Open()
                        try {
                            $fs = [System.IO.FileStream]::new($destFile, [System.IO.FileMode]::Create)
                            try { $es.CopyTo($fs) }
                            finally { $fs.Dispose() }
                        }
                        finally { $es.Dispose() }
                    }
                }
                finally { $archive.Dispose() }
            }
            catch {
                Write-Verbose "Start-ZipSectionExtraction background: error with '$zipPath': $($_.Exception.Message)"
            }
        }
    }
    $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $rs.Open()
    $ps = [System.Management.Automation.PowerShell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($extractBlock)
    [void]$ps.AddParameter('ZipPaths', $ZipPaths)
    [void]$ps.AddParameter('DestPath', $DestPath)
    [void]$ps.AddParameter('PrefixFilter', $PrefixFilter)
    $asyncResult = $ps.BeginInvoke()
    return [PSCustomObject]@{ Ps = $ps; Runspace = $rs; AsyncResult = $asyncResult }
}

# Private: wait for a background ZIP extraction task and release all resources.
# Safe to call on $null (no-op).
function Complete-ZipSectionExtraction {
    param($Task)
    if ($null -eq $Task) { return }
    try {
        [void]$Task.Ps.EndInvoke($Task.AsyncResult)
    }
    catch {
        Write-Verbose "Complete-ZipSectionExtraction: background task error: $($_.Exception.Message)"
    }
    finally {
        try { $Task.Ps.Dispose() } catch { Write-Verbose "Complete-ZipSectionExtraction: Ps.Dispose failed: $($_.Exception.Message)" }
        try { $Task.Runspace.Close(); $Task.Runspace.Dispose() } catch { Write-Verbose "Complete-ZipSectionExtraction: Runspace.Dispose failed: $($_.Exception.Message)" }
    }
}

# Private: enumerate fixed local drives and return the qualifier (e.g. 'D:') of any
# SSD/NVMe drive that has at least $RequiredBytes free space, excluding the drives
# containing $ExcludePaths and the RAM disk path.  Returns $null if none found.
function Find-FastLocalDrive {
    param(
        [long]$RequiredBytes,
        [string[]]$ExcludePaths = @(),
        [string]$RamDiskPath = ''
    )
    $excludeDrives = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($ep in $ExcludePaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) {
        try { [void]$excludeDrives.Add((Split-Path $ep -Qualifier)) } catch { Write-Verbose "Find-FastLocalDrive: could not parse qualifier from '$ep'." }
    }
    if (-not [string]::IsNullOrWhiteSpace($RamDiskPath)) {
        try { [void]$excludeDrives.Add((Split-Path $RamDiskPath -Qualifier)) } catch { Write-Verbose "Find-FastLocalDrive: could not parse qualifier from '$RamDiskPath'." }
    }
    try {
        foreach ($drive in [System.IO.DriveInfo]::GetDrives() |
            Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady }) {
            $root = $drive.RootDirectory.FullName.TrimEnd('\', '/')
            $qualifier = Split-Path $root -Qualifier
            if ($excludeDrives.Contains($qualifier)) { continue }
            $isSsd = Test-IsSSD -Path $root
            if ($isSsd -eq $false) { continue }   # skip confirmed HDDs; $null (unknown) is allowed
            $free = try { Get-AvailableSpace -Path $root } catch { $null }
            if ($null -ne $free -and $free -ge $RequiredBytes) { return $qualifier }
        }
    }
    catch { Write-Verbose "Find-FastLocalDrive: drive enumeration failed: $_" }
    return $null
}

function Expand-SnapchatExport {
    param(
        [string]$ExportPath,
        # Optional destination root for extraction (e.g. a RAM disk path).
        # When empty, falls back to the default '$ExportPath/extracted' subfolder.
        [string]$DestPath = ''
    )

    $zips = @(Get-ChildItem -LiteralPath $ExportPath -File -Filter '*.zip' -ErrorAction SilentlyContinue)
    if ($zips.Count -gt 0) {
        # If the folder itself already has recognised content subdirs, use it directly.
        # This handles the case where a caller (or a prior BeforeAll) already extracted
        # the ZIP into the same folder, making the 'extracted/' subfolder stale/irrelevant.
        $rootHasContent = (Test-Path -LiteralPath (Join-Path $ExportPath 'memories')) -or
        (Test-Path -LiteralPath (Join-Path $ExportPath 'downloads')) -or
        (Test-Path -LiteralPath (Join-Path $ExportPath 'chat_media'))
        if ($rootHasContent) {
            Write-Verbose ("Repair-SnapchatMedia: '{0}' already contains recognised content subdirs — skipping ZIP extraction." -f $ExportPath)
            $jsonDir = Join-Path $ExportPath 'json'
            if (Test-Path -LiteralPath $jsonDir) { Merge-SnapchatJsonFiles -JsonDir $jsonDir }
            return $ExportPath
        }

        # Choose extraction destination: caller-supplied path (RAM disk) or default subfolder.
        $extractDir = if (-not [string]::IsNullOrWhiteSpace($DestPath)) { $DestPath } else { Join-Path $ExportPath 'extracted' }
        # Skip extraction if the extracted directory already has recognised content from a prior run.
        $extractedHasContent = (Test-Path -LiteralPath $extractDir) -and
        ((Test-Path -LiteralPath (Join-Path $extractDir 'memories')) -or
        (Test-Path -LiteralPath (Join-Path $extractDir 'downloads')) -or
        (Test-Path -LiteralPath (Join-Path $extractDir 'chat_media'))) -and
        (@(Get-ChildItem -LiteralPath $extractDir -File -Recurse -ErrorAction SilentlyContinue).Count -gt 0)
        if ($extractedHasContent) {
            Write-Verbose ("Repair-SnapchatMedia: '{0}' already exists with content — skipping extraction." -f $extractDir)
            $jsonDir = Join-Path $extractDir 'json'
            if (Test-Path -LiteralPath $jsonDir) { Merge-SnapchatJsonFiles -JsonDir $jsonDir }
            return $extractDir
        }
        if (-not (Test-Path -LiteralPath $extractDir)) {
            New-Item -Path $extractDir -ItemType Directory -Force | Out-Null
        }
        Write-Verbose ("Repair-SnapchatMedia: Extracting {0} zip file(s) to '{1}'..." -f $zips.Count, $extractDir)

        # Load the .NET zip assembly (no-op if already loaded)
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

        Set-StepProgress -Label ("Extracting {0} zip file(s)" -f $zips.Count) -Current 0 -Total $zips.Count
        $zipIdx = 0
        foreach ($zip in $zips) {
            $zipIdx++
            Set-StepProgress -Label ("Extracting {0} zip file(s)" -f $zips.Count) -Current $zipIdx -Total $zips.Count
            Write-Verbose "Repair-SnapchatMedia: Extracting '$($zip.Name)'..."
            try {
                $archive = [System.IO.Compression.ZipFile]::OpenRead($zip.FullName)
                try {
                    foreach ($entry in $archive.Entries) {
                        if ([string]::IsNullOrEmpty($entry.Name)) { continue }   # skip directory entries
                        $destRelative = $entry.FullName -replace '/', [System.IO.Path]::DirectorySeparatorChar
                        $destPath = Join-Path $extractDir $destRelative
                        $destDir = Split-Path $destPath -Parent
                        if (-not (Test-Path -LiteralPath $destDir)) {
                            New-Item -Path $destDir -ItemType Directory -Force | Out-Null
                        }
                        $entryFileName = Split-Path $entry.FullName -Leaf
                        # Conflict: append -1, -2, … before extension
                        $destPath = Resolve-FileCollision -DestDir $destDir -FileName $entryFileName
                        # ExtractToFile is a C# extension method not directly callable in
                        # PowerShell; use stream copy instead.
                        $entryStream = $entry.Open()
                        try {
                            $fileStream = [System.IO.File]::Create($destPath)
                            try { $entryStream.CopyTo($fileStream) }
                            finally { $fileStream.Dispose() }
                        }
                        finally { $entryStream.Dispose() }
                    }
                }
                finally { $archive.Dispose() }
            }
            catch {
                Write-Verbose "Repair-SnapchatMedia: Failed to extract '$($zip.Name)': $($_.Exception.Message)"
            }
        }
        Set-StepProgress -Label ("Extracting {0} zip file(s)" -f $zips.Count) -Current $zips.Count -Total $zips.Count

        # Merge any split JSON files (chat_history, memories_history) that were
        # renamed on conflict during extraction (e.g. chat_history-1.json).
        $jsonDir = Join-Path $extractDir 'json'
        if (Test-Path -LiteralPath $jsonDir) {
            Merge-SnapchatJsonFiles -JsonDir $jsonDir
        }

        return $extractDir
    }

    # Already a folder — validate expected structure
    $hasMem = (Test-Path -LiteralPath (Join-Path $ExportPath 'memories')) -or
    (Test-Path -LiteralPath (Join-Path $ExportPath 'downloads'))
    $hasChat = Test-Path -LiteralPath (Join-Path $ExportPath 'chat_media')
    $hasJson = Test-Path -LiteralPath (Join-Path $ExportPath 'json')
    if (-not ($hasMem -or $hasChat -or $hasJson)) {
        Write-Warning ("Repair-SnapchatMedia: SnapchatExportPath '{0}' does not contain " +
            "expected subfolders (memories/, downloads/, chat_media/, json/)." -f $ExportPath)
    }
    return $ExportPath
}

# ---------------------------------------------------------------------------
# Private: stage memories metadata onto a batch record.
# $MemRec: entry from memories_history.json (may be $null for orphans).
# $BFile: batch file record.
# $GpsPoints: ArrayList accumulator; GPS point added when coordinates found.
# $Stats: hashtable (GPSEmbedded incremented).
# $Variant: 'main' | 'overlay' | '' — stored on record for post-rename suffix.
# ---------------------------------------------------------------------------
function Set-MemoriesMetadata {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        $MemRec,
        $BFile,
        [System.Collections.ArrayList]$GpsPoints,
        [hashtable]$Stats,
        [string]$Variant = ''
    )
    if (-not $PSCmdlet.ShouldProcess($BFile.originalFileName, 'Set memories metadata')) { return }

    if ($BFile.PSObject.Properties['source'])      { $BFile.source      = 'Snapchat' } else { $BFile | Add-Member -NotePropertyName 'source'      -NotePropertyValue 'Snapchat' }
    if ($BFile.PSObject.Properties['snapVariant']) { $BFile.snapVariant = $Variant   } else { $BFile | Add-Member -NotePropertyName 'snapVariant' -NotePropertyValue $Variant   }

    $snapData = if ($null -ne $MemRec) {
        [PSCustomObject][ordered]@{
            matched          = $true
            rawMediaType     = [string]$MemRec.'Media Type'
            downloadLink     = [string]$MemRec.'Download Link'
            mediaDownloadUrl = [string]$MemRec.'Media Download Url'
        }
    }
    else {
        [PSCustomObject]@{ matched = $false }
    }
    if ($BFile.PSObject.Properties['snapchatData']) { $BFile.snapchatData = $snapData } else { $BFile | Add-Member -NotePropertyName 'snapchatData' -NotePropertyValue $snapData }

    if ($BFile.PSObject.Properties['steps'] -and $BFile.steps -match '\bmetawritten\b') { return }

    $fields = [ordered]@{}
    $keywords = [System.Collections.ArrayList]::new()
    $fields['XMP:Source'] = 'Snapchat'
    $fields['IPTC:Source'] = 'Snapchat'

    # Use the pre-extracted FileMediaID when available (set during Match step);
    # fall back to inline regex for resilience (e.g. called standalone).
    $fileMediaId = $null
    if ($BFile.PSObject.Properties['FileMediaID'] -and $BFile.FileMediaID) {
        $fileMediaId = $BFile.FileMediaID
    }
    else {
        $fnUuidMatch = [regex]::Match($BFile.originalFileName,
            '_([A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12})-(main|overlay)(?:-\d+)?\.', 'IgnoreCase')
        if ($fnUuidMatch.Success) { $fileMediaId = $fnUuidMatch.Groups[1].Value.ToUpper() }
    }
    if ($fileMediaId) {
        $fields['XMP-dc:Identifier'] = $fileMediaId
    }

    if ($null -ne $MemRec) {
        $dt = ConvertFrom-ExifDateString -DateString ([string]$MemRec.Date) -Fallback $null
        if ($null -ne $dt) {
            $dateStr = Format-ExifDateTime -Dt $dt
            $fields['AllDates'] = $dateStr
            $fields['DateTimeOriginal'] = $dateStr
        }

        $gps = Parse-SnapLocation -Raw $MemRec.Location
        if ($null -ne $gps) {
            foreach ($kv in (Build-GpsFields -Lat $gps.Lat -Lon $gps.Lon).GetEnumerator()) {
                $fields[$kv.Key] = $kv.Value
            }
            [void]$GpsPoints.Add([PSCustomObject]@{ Lat = $gps.Lat; Lon = $gps.Lon })
            $Stats['GPSEmbedded']++
        }

        $mediaType = [string]$MemRec.'Media Type'
        if (-not [string]::IsNullOrWhiteSpace($mediaType)) {
            $fields['XMP-dc:Description'] = "Snapchat Memory ($mediaType)"
        }

        # Prefer the UUID from the Download Link (authoritative); falls back to
        # the filename UUID already written above if the link doesn't match.
        $dlLink = [string]$MemRec.'Download Link'
        if ($dlLink -match 'mid=([A-F0-9-]{36})') {
            $fields['XMP-dc:Identifier'] = $Matches[1].ToUpper()
        }

        [void]$keywords.Add('Snapchat')
        [void]$keywords.Add('Memory')
    }
    # Orphan keywords (MemRec = null) are applied conditionally by the post-match
    # path-inference step, which requires ≥1 positive match in the same batch.

    script:Add-RightsFields -Fields $fields
    Set-PendingMeta -Record $BFile -Fields $fields -AppendKeywords $keywords.ToArray()
}

# ---------------------------------------------------------------------------
# Private: stage chat-media metadata onto a batch record.
# $ChatEntry: hashtable from the chatMediaMap (may be $null for orphans).
# ---------------------------------------------------------------------------
function Set-ChatMediaMetadata {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        $ChatEntry,
        $BFile
    )
    if (-not $PSCmdlet.ShouldProcess($BFile.originalFileName, 'Set chat media metadata')) { return }

    $source = if ($null -ne $ChatEntry) { 'SnapchatChat' } else { 'SnapchatChatUnknown' }
    if ($BFile.PSObject.Properties['source'])      { $BFile.source      = $source    } else { $BFile | Add-Member -NotePropertyName 'source'      -NotePropertyValue $source    }

    $snapData = if ($null -ne $ChatEntry) {
        [PSCustomObject]@{ matched = $true; conversationUser = $ChatEntry.ConversationUser }
    }
    else {
        [PSCustomObject]@{ matched = $false }
    }
    if ($BFile.PSObject.Properties['snapchatData']) { $BFile.snapchatData = $snapData } else { $BFile | Add-Member -NotePropertyName 'snapchatData' -NotePropertyValue $snapData }

    if ($BFile.PSObject.Properties['steps'] -and $BFile.steps -match '\bmetawritten\b') { return }

    $fields = [ordered]@{}
    $keywords = [System.Collections.ArrayList]::new()
    $fields['XMP:Source'] = 'Snapchat'
    $fields['IPTC:Source'] = 'Snapchat'

    if ($null -ne $ChatEntry) {
        if ($null -ne $ChatEntry.CreatedUtc) {
            $dateStr = Format-ExifDateTime -Dt $ChatEntry.CreatedUtc
            $fields['AllDates'] = $dateStr
            $fields['DateTimeOriginal'] = $dateStr
        }

        if (-not [string]::IsNullOrWhiteSpace($ChatEntry.Content)) {
            $fields['XMP-dc:Description'] = $ChatEntry.Content
        }

        if ($ChatEntry.IsSender) {
            [void]$keywords.Add('Sent')
            if ($ChatEntry.IsSaved) {
                [void]$keywords.Add('Was Saved')
            }
        }
        else {
            [void]$keywords.Add('Received')
        }

        if (-not [string]::IsNullOrWhiteSpace($ChatEntry.ConversationUser)) {
            [void]$keywords.Add($ChatEntry.ConversationUser)
        }

        [void]$keywords.Add('Snapchat')
    }
    else {
        # No JSON entry — parse the date from the filename prefix (YYYY-MM-DD_...).
        $fnStem = [System.IO.Path]::GetFileNameWithoutExtension($BFile.originalFileName)
        if ($fnStem -match '^(\d{4}-\d{2}-\d{2})') {
            $parsedDate = [datetime]::MinValue
            if ([datetime]::TryParseExact($Matches[1], 'yyyy-MM-dd',
                    [System.Globalization.CultureInfo]::InvariantCulture,
                    [System.Globalization.DateTimeStyles]::None, [ref]$parsedDate)) {
                $dateStr = $parsedDate.ToString('yyyy:MM:dd 00:00:00')
                $fields['AllDates'] = $dateStr
                $fields['DateTimeOriginal'] = $dateStr
            }
        }
        # Orphan keywords (Snapchat + Unknown Chat) are applied conditionally by
        # the post-match path-inference step, which requires ≥1 positive match.
    }

    script:Add-RightsFields -Fields $fields
    Set-PendingMeta -Record $BFile -Fields $fields -AppendKeywords $keywords.ToArray()
}

# ---------------------------------------------------------------------------
# Private: append folder-context keywords to an orphan batch record.
# Called after the match loop when the batch context supports source inference:
#   - memories/ and chat_media/ are named Snapchat folders — always infer.
#   - gallery/ requires ≥1 positive match as evidence of Snapchat content.
# ---------------------------------------------------------------------------
function Set-PathInferredKeywords {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [object]$BFile,
        [string]$Mode   # 'memories' | 'gallery' | 'chat_media'
    )
    if (-not $PSCmdlet.ShouldProcess($BFile.originalFileName, 'Set path-inferred keywords')) { return }
    if ($BFile.PSObject.Properties['steps'] -and $BFile.steps -match '\bmetawritten\b') { return }

    $kw = [System.Collections.ArrayList]::new()
    [void]$kw.Add('Snapchat')
    if ($Mode -eq 'chat_media') { [void]$kw.Add('Unknown Chat') }
    else { [void]$kw.Add('Memory') }
    Set-PendingMeta -Record $BFile -Fields ([ordered]@{}) -AppendKeywords $kw.ToArray()
}

# ---------------------------------------------------------------------------
# Private: run all post-staging pipeline steps on a batch (dedup → sync).
# Returns updated $batchJsonPath.
# ---------------------------------------------------------------------------
function Invoke-SnapPipeline {
    param(
        [string]$BatchJsonPath,
        [string]$WorkDir,
        [bool]$SkipDedup,
        [bool]$SkipIntegrity,
        [bool]$CanConvertMov,
        [bool]$CanConvertStill,
        [string]$DuplicatesFolder,
        [string]$CorruptFolder,
        [int]$ThrottleLimit,
        [bool]$SkipJpegReencode,
        [bool]$SkipWebPReencode,
        [bool]$SkipPngReencode,
        [bool]$SkipGeocoding,
        [bool]$CanEmbedThumbnails,
        [bool]$SkipNsfwDetection,
        [hashtable]$Stats,
        [ref]$StepIndex,
        [int]$StepTotal,
        [ref]$Cancelled,
        [long]$ModelReserveBytes = 0,
        [hashtable]$ModelReadyState,
        [object]$GpuSettings,
        [string]$WriteBackRoot,
        [string]$CallerName = 'Repair-SnapchatMedia',
        [PSCustomObject]$ErrorReportHandle = $null
    )

    $BatchJsonPath = Invoke-MediaPipeline @PSBoundParameters

    # Snapchat-specific: apply -main / -overlay suffix to memories overlay records.
    if ($BatchJsonPath -and -not $Cancelled.Value) {
        try {
            $pBatch = Read-BatchJson -Path $BatchJsonPath
            $variantRenamed = 0
            foreach ($pFolder in $pBatch.folders) {
                if (-not $pFolder) { continue }
                foreach ($pFile in $pFolder.files) {
                    if (-not $pFile -or -not $pFile.snapVariant) { continue }
                    $variant = [string]$pFile.snapVariant
                    if ($variant -ne 'main' -and $variant -ne 'overlay') { continue }
                    $curName = if ($pFile.updatedFileName) { $pFile.updatedFileName } else { $pFile.originalFileName }
                    $curPath = $pFile.resolvedPath
                    if (-not $curPath -or -not (Test-Path -LiteralPath $curPath)) { continue }
                    $base = [System.IO.Path]::GetFileNameWithoutExtension($curName)
                    $ext  = [System.IO.Path]::GetExtension($curName)
                    if ($base -notmatch '-(?:main|overlay)$') {
                        $newName = "${base}-${variant}${ext}"
                        $newPath = Join-Path (Split-Path $curPath -Parent) $newName
                        Move-Item -LiteralPath $curPath -Destination $newPath -Force -ErrorAction SilentlyContinue
                        if (Test-Path -LiteralPath $newPath) {
                            $pFile.resolvedPath    = $newPath
                            $pFile.updatedFileName = $newName
                            $variantRenamed++
                        }
                    }
                }
            }
            if ($variantRenamed -gt 0) {
                Write-BatchJson -BatchObject $pBatch -Path $BatchJsonPath | Out-Null
                Write-Verbose "${CallerName}: Applied -main/-overlay suffix to $variantRenamed file(s)."
            }
        }
        catch {
            Write-Verbose "${CallerName}: overlay suffix step failed — $($_.Exception.Message)"
            $Stats['Errors']++
        }
    }

    return $BatchJsonPath
}

function Invoke-SnapchatWriteBack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ChunkBatchPath,
        [Parameter(Mandatory = $true)][string]$SnapBatchPath,
        [Parameter(Mandatory = $true)][string]$SrcDir,
        [Parameter(Mandatory = $false)][string]$TempWorkDir,
        [Parameter(Mandatory = $true)][bool]$SrcOnRamDisk,
        [Parameter(Mandatory = $true)][string]$EffectiveSnapDest,
        [Parameter(Mandatory = $false)][ValidateSet('PhotoPrism', 'Flat', 'ByMode', 'Lightroom', 'MicrosoftPhotos', 'GooglePhotos', '')][string]$OutputLayout = '',
        [Parameter(Mandatory = $true)][bool]$DestDirEnabled,
        [Parameter(Mandatory = $true)][int]$ChunkCount,
        [Parameter(Mandatory = $true)][int]$ChunkIndex,
        [Parameter(Mandatory = $true)][int]$StepNumber,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle
    )

    $needsWriteBack = ($TempWorkDir -and -not $SrcOnRamDisk -and (Test-Path -LiteralPath $TempWorkDir)) -or
        $SrcOnRamDisk -or
        ($DestDirEnabled -and (-not $TempWorkDir))
    $wbImagePattern = Get-ImageExtensionPattern
    $wbVideoPattern = Get-VideoExtensionPattern
    if (-not $needsWriteBack -or -not $ChunkBatchPath) { return }

    $wbBatch = $null
    try {
        $wbBatch = Read-BatchJson -Path $ChunkBatchPath
        $wbCreatedDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($wbFolder in $wbBatch.folders) {
            if (-not $wbFolder) { continue }
            foreach ($wbFile in $wbFolder.files) {
                if (-not $wbFile -or $wbFile.corrupt) { continue }
                $destName = if ($wbFile.updatedFileName) { $wbFile.updatedFileName } else { $wbFile.originalFileName }
                $wbSrcPath = $wbFile.resolvedPath
                $effectiveWorkDir = if ($SrcOnRamDisk) { $SrcDir } elseif ($TempWorkDir) { $TempWorkDir } else { $null }
                $candidateSources = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                if ($wbSrcPath) { [void]$candidateSources.Add($wbSrcPath) }

                if ($wbFile.PSObject.Properties.Name -contains 'sourcePath' -and $wbFile.sourcePath) {
                    [void]$candidateSources.Add((Join-Path $wbFile.sourcePath $destName))
                }

                $batchFolderRoot = $null
                if ($wbBatch.PSObject.Properties.Name -contains 'sourcePath' -and $wbBatch.sourcePath) {
                    $batchFolderRoot = [string]$wbBatch.sourcePath
                    if ($wbFolder.PSObject.Properties.Name -contains 'relativePath' -and $wbFolder.relativePath -and $wbFolder.relativePath -ne '.') {
                        $batchFolderRoot = Join-Path $batchFolderRoot $wbFolder.relativePath
                    }
                    [void]$candidateSources.Add((Join-Path $batchFolderRoot $destName))
                    [void]$candidateSources.Add((Join-Path $batchFolderRoot $wbFile.originalFileName))
                }

                if ($effectiveWorkDir) {
                    $currentFolder = if ($wbFile.PSObject.Properties.Name -contains 'updatedFolder' -and $wbFile.updatedFolder) { $wbFile.updatedFolder }
                    elseif ($wbFile.originalFolder) { $wbFile.originalFolder }
                    else { '.' }
                    $currentDir = if ($currentFolder -eq '.') { $effectiveWorkDir } else { Join-Path $effectiveWorkDir $currentFolder }
                    [void]$candidateSources.Add((Join-Path $currentDir $destName))

                    if ($wbFile.PSObject.Properties.Name -contains 'sourcePath' -and $wbFile.sourcePath) {
                        $srcPathDir = [string]$wbFile.sourcePath
                        if (-not [System.IO.Path]::IsPathRooted($srcPathDir)) {
                            $srcPathDir = Join-Path $effectiveWorkDir $srcPathDir
                        }
                        [void]$candidateSources.Add((Join-Path $srcPathDir $destName))
                    }

                    if ($wbSrcPath) {
                        $resolvedDir = [System.IO.Path]::GetDirectoryName($wbSrcPath)
                        if (-not [string]::IsNullOrWhiteSpace($resolvedDir)) {
                            [void]$candidateSources.Add((Join-Path $resolvedDir $destName))
                        }
                    }
                }

                foreach ($candidate in $candidateSources) {
                    if ($candidate -and [System.IO.File]::Exists($candidate)) {
                        $wbSrcPath = $candidate
                        break
                    }
                }
                if (-not $wbSrcPath -or -not [System.IO.File]::Exists($wbSrcPath)) { continue }

                $relFolder = if ($OutputLayout -eq 'ByMode') {
                    if ($wbFile.PSObject.Properties.Name -contains 'updatedFolder' -and $wbFile.updatedFolder) { $wbFile.updatedFolder }
                    elseif ($wbFile.originalFolder) { $wbFile.originalFolder }
                    else { '.' }
                }
                else { '.' }
                $destFolder = if ($relFolder -eq '.') { $EffectiveSnapDest } else { Join-Path $EffectiveSnapDest $relFolder }
                $wbExtCheck = [System.IO.Path]::GetExtension($destName).ToLower()
                $isMediaFile = ($wbExtCheck -imatch $wbImagePattern) -or ($wbExtCheck -imatch $wbVideoPattern)
                if (-not $isMediaFile) {
                    $destFolder = Join-Path $EffectiveSnapDest 'other'
                }
                $dest = Join-Path $destFolder $destName
                if ($wbCreatedDirs.Add($destFolder) -and -not [System.IO.Directory]::Exists($destFolder)) {
                    [System.IO.Directory]::CreateDirectory($destFolder) | Out-Null
                }
                try {
                    if ([System.IO.File]::Exists($dest)) { [System.IO.File]::Delete($dest) }
                    [System.IO.File]::Move($wbSrcPath, $dest)
                }
                catch {
                    Write-Verbose "Repair-SnapchatMetadata: Write-Back move failed for '$wbSrcPath' — $($_.Exception.Message)"
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                        -StepNumber $StepNumber -StepDescription 'Write-Back' `
                        -SourcePath $wbSrcPath `
                        -ErrorDescription 'Write-back move failed' -ErrorObject $_
                    continue
                }
                if ([System.IO.File]::Exists($dest)) {
                    $wbExt = [System.IO.Path]::GetExtension($dest).TrimStart('.').ToLower()
                    $metaForDate = if ($wbFile.PSObject.Properties['updatedMeta']) { $wbFile.updatedMeta }
                    elseif ($wbFile.PSObject.Properties['originalMeta']) { $wbFile.originalMeta }
                    else { $null }
                    $wbDate = if ($metaForDate) { Get-BestExifDate -Rec $metaForDate -ExtLower $wbExt } else { $null }
                    if ($wbDate) {
                        $wbDate = script:Ensure-DateLocal $wbDate
                        [System.IO.File]::SetCreationTime($dest, $wbDate)
                        [System.IO.File]::SetLastWriteTime($dest, $wbDate)
                    }
                }
            }
        }
    }
    catch {
        Write-Verbose "Repair-SnapchatMetadata: Write-Back failed — $($_.Exception.Message)"
        $Stats['Errors']++
    }

    if ($ChunkBatchPath -and $ChunkBatchPath -ne $SnapBatchPath) {
        try { script:Merge-ChunkBatch -MainBatchPath $SnapBatchPath -MiniBatchPath $ChunkBatchPath }
        catch { Write-Verbose "Repair-SnapchatMetadata: Merge-ChunkBatch (chunk $($ChunkIndex + 1)) failed — $($_.Exception.Message)" }
    }

    if ($DestDirEnabled -and $null -ne $wbBatch) {
        try {
            $cleanupBatch = $wbBatch
            foreach ($cbFolder in $cleanupBatch.folders) {
                if (-not $cbFolder) { continue }
                foreach ($cbFile in $cbFolder.files) {
                    if (-not $cbFile -or $cbFile.corrupt) { continue }
                    $origRelDir = if ($cbFile.originalFolder) { $cbFile.originalFolder } else { '.' }
                    $origSrcDir = if ($origRelDir -eq '.') { $SrcDir } else { Join-Path $SrcDir $origRelDir }
                    $origPath = Join-Path $origSrcDir $cbFile.originalFileName
                    if (Test-Path -LiteralPath $origPath) {
                        Remove-Item -LiteralPath $origPath -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }
        catch {
            Write-Verbose "Repair-SnapchatMetadata: DestDir origin cleanup (chunk $($ChunkIndex + 1)) failed — $($_.Exception.Message)"
        }
    }

    if ($TempWorkDir -and $ChunkCount -gt 1) {
        Get-ChildItem -LiteralPath $TempWorkDir -Recurse -File -ErrorAction SilentlyContinue |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
    }
}

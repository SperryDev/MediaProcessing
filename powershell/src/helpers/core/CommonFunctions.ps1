# Extract-ZipOrZipFolderToTemp: Extracts a zip file or folder of zips to a temp directory and returns the extracted root.
function Extract-ZipOrZipFolderToTemp {
    <#
    .SYNOPSIS
        Extracts a .zip file or a folder of .zip files to a temp directory and returns the extracted root path.
    .PARAMETER Path
        Path to a .zip file or a folder containing .zip files.
    .PARAMETER DestDir
        Optional. Destination directory for extraction. If not provided, uses $env:TEMP/insta_zip_extract.
    .OUTPUTS
        System.String (path to extracted root)
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $false)][string]$DestDir
    )
    $Path = [System.IO.Path]::GetFullPath($Path.TrimEnd('/\\'))
    $extractBase = if ($DestDir) { $DestDir } else { Join-Path $env:TEMP 'zip_extract' }
    if (-not (Test-Path -LiteralPath $extractBase)) { New-Item -Path $extractBase -ItemType Directory -Force | Out-Null }
    $zipFiles = @()
    if ((Test-Path -LiteralPath $Path -PathType Leaf) -and $Path.ToLower().EndsWith('.zip')) {
        $zipFiles = @($Path)
    }
    elseif ((Test-Path -LiteralPath $Path -PathType Container)) {
        $zipFiles = @(Get-ChildItem -LiteralPath $Path -File -Filter '*.zip' -ErrorAction SilentlyContinue)
    }
    if ($zipFiles.Count -eq 0) { return $null }
    if ($zipFiles.Count -eq 1) {
        # Single ZIP: extract directly into $extractBase so the path stays flat.
        try {
            Expand-Archive -Path $zipFiles[0] -DestinationPath $extractBase -Force
        }
        catch {
            Write-Warning "Extract-ZipOrZipFolderToTemp: Failed to extract zip $($zipFiles[0]) � $($_.Exception.Message)"
        }
        return $extractBase
    }
    else {
        # Multiple ZIPs: use per-ZIP subdirs to avoid name collisions.
        foreach ($zf in $zipFiles) {
            $zipName = [System.IO.Path]::GetFileNameWithoutExtension($zf)
            $dest = Join-Path $extractBase $zipName
            if (-not (Test-Path -LiteralPath $dest)) { New-Item -Path $dest -ItemType Directory -Force | Out-Null }
            try {
                Expand-Archive -Path $zf -DestinationPath $dest -Force
            }
            catch {
                Write-Warning "Extract-ZipOrZipFolderToTemp: Failed to extract zip $zf � $($_.Exception.Message)"
            }
        }
        return $extractBase
    }
}
<#
.SYNOPSIS
    Returns the sentinel fallback date used when EXIF dates are missing or invalid.
.DESCRIPTION
    Provides a recognizable sentinel datetime (2003-07-04 12:00:00) used throughout the scripts
    as a fallback value for files that do not have valid EXIF or metadata dates.
.EXAMPLE
    Get-FallbackDate
    Returns a DateTime object representing 2003-07-04 12:00:00.
.OUTPUTS
    System.DateTime
.NOTES
    This value is intentionally obvious so that files using it can be located and fixed later.
#>
function Get-FallbackDate {
    return [datetime]::new(2003, 7, 4, 12, 0, 0)
}
# Module-level exported defaults
# DefaultFallbackDate mirrors the sentinel returned by Get-FallbackDate so callers
# can consume a stable variable instead of calling the function repeatedly.
$DefaultFallbackDate = Get-FallbackDate

# Default batch size used by Write-ProgressBatch and other helpers that emit
# progress in batches. Keep small and deterministic for tests.
$ProgressBatchSize = 50
<#
.SYNOPSIS
    Computes a relative path from a base folder to a target path.
.DESCRIPTION
    Uses the native .NET API when available and falls back to a URI-based method on older PowerShell versions.
.PARAMETER BasePath
    The base folder from which to compute the relative path.
.PARAMETER TargetPath
    The absolute target path to which the relative path should point.
.EXAMPLE
    Get-RelativePath -BasePath 'C:\Photos' -TargetPath 'C:\Photos\2025\IMG.jpg'
    Returns '2025\IMG.jpg'.
.OUTPUTS
    System.String
.NOTES
    Requires PowerShell 7.2+.
#>
function Get-RelativePath {
    param([Parameter(Mandatory = $true)][string]$BasePath, [Parameter(Mandatory = $true)][string]$TargetPath)

    $baseFull = [System.IO.Path]::GetFullPath($BasePath)
    $targetFull = [System.IO.Path]::GetFullPath($TargetPath)
    $baseRoot = [System.IO.Path]::GetPathRoot($baseFull)
    $targetRoot = [System.IO.Path]::GetPathRoot($targetFull)

    if ($baseRoot -and $targetRoot -and $baseRoot.TrimEnd('\', '/') -ieq $targetRoot.TrimEnd('\', '/')) {
        try { return [System.IO.Path]::GetRelativePath($baseFull, $targetFull) } catch {
            $from = $baseFull.TrimEnd([IO.Path]::DirectorySeparatorChar, '/', '\')
            $uriFrom = New-Object System.Uri($from + [IO.Path]::DirectorySeparatorChar)
            $uriTo = New-Object System.Uri($targetFull)
            return [System.Uri]::UnescapeDataString($uriFrom.MakeRelativeUri($uriTo).ToString().Replace('/', '\'))
        }
    }

    if (-not $targetRoot) { return [System.IO.Path]::GetFileName($targetFull) }

    $token = $targetRoot.TrimEnd('\', '/')
    if ($token -match '^[A-Za-z]:$') {
        $token = "$($token.Substring(0,1))$"
    }
    else {
        $token = $token.TrimStart('\').Replace('\', '_')
    }

    $relativeToRoot = $targetFull.Substring($targetRoot.Length).TrimStart('\', '/')
    if ([string]::IsNullOrWhiteSpace($relativeToRoot)) { return $token }
    return Join-Path $token $relativeToRoot
}

function Resolve-FlatDestinationPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$DestRoot,
        [Parameter(Mandatory = $true)][string]$FileName
    )

    $safeName = [System.IO.Path]::GetFileName($FileName)
    if (-not [System.String]::IsNullOrWhiteSpace($safeName)) {
        $candidate = Join-Path $DestRoot $safeName
        if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }

        $base = [System.IO.Path]::GetFileNameWithoutExtension($safeName)
        $ext = [System.IO.Path]::GetExtension($safeName)
        $counter = 1
        while ($true) {
            $altName = '{0} ({1}){2}' -f $base, $counter, $ext
            $candidate = Join-Path $DestRoot $altName
            if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
            $counter++
        }
    }

    return Join-Path $DestRoot $FileName
}

function Test-IsAdmin {
    <#
    .SYNOPSIS
    Returns $true when the current process is running elevated (Administrator).
    #>
    try {
        return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
    }
    catch {
        return $false
    }
}

<#
.SYNOPSIS
    Attempts to mark a folder as not content indexed to improve processing performance.
.DESCRIPTION
    Marks the specified folder's attributes to include NotContentIndexed. Respects -WhatIf and will not modify when ShouldProcess denies the action.
.PARAMETER Path
    The folder path to adjust.
.EXAMPLE
    Set-IndexingDisabled -Path 'C:\Temp\convert_12345'
.OUTPUTS
    System.Boolean
.NOTES
    Returns $true when successful, otherwise $false and emits a warning on failure.
#>
# Set-IndexingDisabled delegated to `src/BatchJson.ps1` � keep single canonical implementation there.
# See: src/BatchJson.ps1

function Get-ImageExtensionPattern { return [regex]'(?i)\.(jpg|jpeg|png|heic|dng|webp|bmp)$' }
function Get-StillMediaConvertiblePattern { return [regex]'(?i)\.(jpg|jpeg|png|webp|bmp|tiff|tif|heic|heif)$' }
function Get-RawImageExtensionPattern { return [regex]'(?i)\.(cr2|cr3|nef|arw|dng|raf|orf|rw2|pef|srw)$' }
function Get-VideoExtensionPattern { return [regex]'(?i)\.(mp4|mov)$' }

<#
.SYNOPSIS
    Formats a byte count as a human-readable string (KB, MB, GB, TB).
.PARAMETER Bytes
    The number of bytes to format.
.EXAMPLE
    Format-FileSize -Bytes 12345678  # '11.77 MB'
.OUTPUTS
    System.String
.NOTES
    Rounds to two decimal places for readability.
#>
function Format-FileSize {
    param([Parameter(Mandatory = $true)][long]$Bytes)
    if ($Bytes -ge 1TB) { return "$([math]::Round($Bytes / 1TB, 2)) TB" }
    elseif ($Bytes -ge 1GB) { return "$([math]::Round($Bytes / 1GB, 2)) GB" }
    elseif ($Bytes -ge 1MB) { return "$([math]::Round($Bytes / 1MB, 2)) MB" }
    elseif ($Bytes -ge 1KB) { return "$([math]::Round($Bytes / 1KB, 2)) KB" }
    else { return "$Bytes bytes" }
}

<#
.SYNOPSIS
    Ensure a DateTime is safe to use for file timestamp APIs by converting
    any UTC-kind value to local time.  Local/Unspecified kinds are returned
    unchanged.  This helper is intentionally script-scoped (private) since
    callers may want to make their own decisions about the resulting kind.
.PARAMETER Value
    A datetime value to normalise.
.OUTPUTS
    System.DateTime or $null.
#>
function script:Ensure-DateLocal {
    param([datetime]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value.Kind -eq [System.DateTimeKind]::Utc) { return $Value.ToLocalTime() }
    return $Value
}

<#
.SYNOPSIS
    Removes trailing numeric '(n)' suffixes from a basename (e.g., 'IMG_123 (1)' -> 'IMG_123').
.PARAMETER FileName
    The file basename to normalize.
.EXAMPLE
    Get-BaseNameWithoutNumberSuffix -FileName 'IMG_123 (2)'  # returns 'IMG_123'
.EXAMPLE
    Get-BaseNameWithoutNumberSuffix -FileName 'IMG_001_002'  # returns 'IMG_001'
.OUTPUTS
    System.String
#>
function Get-BaseNameWithoutNumberSuffix {
    param([Parameter(Mandatory = $true)][string]$FileName)
    # Strip trailing " (n)", dash-number suffixes like "-1", and underscore-padded collision suffixes
    # like "_001" (appended by Invoke-UnzipMedia when extracting same-name files from multiple zips)
    return $FileName -replace '(?: \(\d+\)$)|(?:-\d+$)|(?:_\d{3}$)', ''
}

<#
.SYNOPSIS
    Tests whether a date string appears to be a valid EXIF date.
.PARAMETER DateString
    The date string to validate.
.EXAMPLE
    Test-ValidExifDate -DateString '2020-10-07 01:48:19'  # returns $true
.OUTPUTS
    System.Boolean
#>
function Test-ValidExifDate {
    param([Parameter(Mandatory = $false)][string]$DateString)
    if (-not $DateString -or $DateString.Trim() -eq '') { return $false }
    # Reject all-zero EXIF placeholder (e.g. "0000:00:00 00:00:00")
    if ($DateString -match '^0000:') { return $false }
    # Reject Instagram date-only placeholder "2003:07:04" / "2003-07-04" (no time
    # component, or midnight time). Instagram writes this when no capture date is
    # available. The pipeline sentinel is 2003-07-04 12:00:00 (noon) and is kept.
    if ($DateString -match '^2003[-:]07[-:]04[\s T]?00:00:00') { return $false }
    if ($DateString -match '^2003[-:]07[-:]04\s*$') { return $false }
    return $true
}

<#
.SYNOPSIS
    Parses a variety of EXIF-style date strings into a DateTime object.
.DESCRIPTION
    Attempts to parse a date string using provided formats, fallback parsing, and common EXIF patterns (including 'YYYY:MM:DD').
.PARAMETER DateString
    The date string to parse. May be a quoted string or unquoted value.
.PARAMETER Formats
    An array of datetime formats to try (defaults to 'yyyy-MM-dd HH:mm:ss').
.PARAMETER Fallback
    Value to return when parsing fails (default: $null).
.EXAMPLE
    ConvertFrom-ExifDateString -DateString '2020-10-07 01:48:19'
.OUTPUTS
    System.DateTime or the provided fallback value.
.NOTES
    This helper is tolerant of common EXIF quirks and localized formats.
#>
# ConvertFrom-ExifDateString (old duplicate removed here)
# The canonical implementation is declared later in this file to ensure proper overload binding and EXIF normalization.
# See the ConvertFrom-ExifDateString function near the end of this file for the authoritative implementation.


<#
.SYNOPSIS
    Extracts the best EXIF date from a CSV row object and returns a parsed DateTime.
.PARAMETER Row
    The batch row (or CSV row) containing date fields (use `Read-BatchJson`/`Get-FileListBatch` for JSON batches).
.PARAMETER IsVideo
    When $true, prioritizes video-specific date fields (MediaCreateDate) over image fields.
.PARAMETER DateFormat
    The expected datetime format string to use during parsing.
.PARAMETER FallbackDate
    Value to return when no valid date is found.
.EXAMPLE
    Get-ExifDateFromRow -Row $batchRow -IsVideo:$false -FallbackDate (Get-FallbackDate)
.OUTPUTS
    System.DateTime or the provided fallback value.
#>
function Get-ExifDateFromRow {
    param([Parameter(Mandatory = $true)][object]$Row, [Parameter(Mandatory = $false)][bool]$IsVideo = $false, [Parameter(Mandatory = $false)][string]$DateFormat = 'yyyy-MM-dd HH:mm:ss', [Parameter(Mandatory = $false)][datetime]$FallbackDate)
    $dateTakenStr = $null
    if ($IsVideo) {
        if (Test-ValidExifDate $Row.MediaCreateDate) { $dateTakenStr = $Row.MediaCreateDate }
        elseif (Test-ValidExifDate $Row.AllDates) { $dateTakenStr = $Row.AllDates }
        elseif (Test-ValidExifDate $Row.DateTimeOriginal) { $dateTakenStr = $Row.DateTimeOriginal }
        elseif (Test-ValidExifDate $Row.CreateDate) { $dateTakenStr = $Row.CreateDate }
        elseif (Test-ValidExifDate $Row.'XMP:DateCreated') { $dateTakenStr = $Row.'XMP:DateCreated' }
        elseif (Test-ValidExifDate $Row.'XMP:CreateDate') { $dateTakenStr = $Row.'XMP:CreateDate' }
    }
    else {
        if (Test-ValidExifDate $Row.DateTimeOriginal) { $dateTakenStr = $Row.DateTimeOriginal }
        elseif (Test-ValidExifDate $Row.AllDates) { $dateTakenStr = $Row.AllDates }
        elseif (Test-ValidExifDate $Row.CreateDate) { $dateTakenStr = $Row.CreateDate }
        elseif (Test-ValidExifDate $Row.MediaCreateDate) { $dateTakenStr = $Row.MediaCreateDate }
        elseif (Test-ValidExifDate $Row.'XMP:DateCreated') { $dateTakenStr = $Row.'XMP:DateCreated' }
        elseif (Test-ValidExifDate $Row.'XMP:CreateDate') { $dateTakenStr = $Row.'XMP:CreateDate' }
    }
    if (-not $dateTakenStr -and $Row.PSObject.Properties.Name -contains 'metaDate' -and (Test-ValidExifDate $Row.metaDate)) { $dateTakenStr = $Row.metaDate }
    if (-not $dateTakenStr -and $Row.PSObject.Properties.Name -contains 'originalFileDate' -and (Test-ValidExifDate $Row.originalFileDate)) { $dateTakenStr = $Row.originalFileDate }
    if ($dateTakenStr) {
        $parsed = ConvertFrom-ExifDateString -DateString $dateTakenStr -Formats @($DateFormat) -Fallback $null
        if ($parsed) {
            return $parsed
        }
        else {
            try {
                Write-ProcessingWarning -Function 'Get-ExifDateFromRow' -Message ("Failed to parse date '{0}'" -f $dateTakenStr)
            }
            catch {
                Write-Warning "Failed to parse date '$dateTakenStr'"
            }
        }
    }
    return $FallbackDate
}

# ---------------------------------------------------------------------------
# Private helpers for Get-BestExifDate � defined at module scope so they are
# available to all callers and are not re-created on every call.
# ---------------------------------------------------------------------------

# Strips surrounding quotes from an EXIF field value.  Handles array-valued fields.
function script:ConvertFrom-ExifQuotedValue {
    param($Value)
    if ($Value -is [System.Array]) { $Value = $Value[0] }
    if ($Value) { return ($Value -as [string]).Trim().Trim('"') }
    return $null
}

# Derives a UTC datetime from SubSecDateTimeOriginal + optional OffsetTime metadata.
function script:Get-SubsecDateWithOffset {
    <#
    .SYNOPSIS
        Derive a datetime from SubSecDateTimeOriginal and OffsetTime metadata.
    .OUTPUTS
        System.DateTime or $null
    #>
    param([Parameter(Mandatory = $true)][object]$Rec)
    $subRaw = script:ConvertFrom-ExifQuotedValue $Rec.SubSecDateTimeOriginal
    if (-not $subRaw) { return $null }
    $parsedSub = ConvertFrom-ExifDateString -DateString $subRaw -Fallback $null
    if (-not $parsedSub) { return $null }
    $offsetRaw = script:ConvertFrom-ExifQuotedValue $Rec.OffsetTime
    if ($offsetRaw -and $offsetRaw -match '^([+-])(\d{2}):(\d{2})$') {
        $sign = if ($Matches[1] -eq '+') { 1 } else { -1 }
        $offsetSpan = [TimeSpan]::new(0, $sign * [int]$Matches[2], $sign * [int]$Matches[3], 0)
        $parsedSub = $parsedSub - $offsetSpan
    }
    return $parsedSub
}

# Returns parsed TrackCreateDate for MOV files, or $null.
function script:Get-MovTrackCreateDate {
    <#
    .SYNOPSIS
        Returns parsed TrackCreateDate for MOV files or $null.
    .OUTPUTS
        System.DateTime or $null
    #>
    param([Parameter(Mandatory = $true)][object]$Rec)
    $trackRaw = script:ConvertFrom-ExifQuotedValue $Rec.TrackCreateDate
    if (-not $trackRaw) { return $null }
    return ConvertFrom-ExifDateString -DateString $trackRaw -Fallback $null
}

<#
.SYNOPSIS
    Determine the "best" datetime for a media record, honouring HEIC/JPEG sub-second
    timestamps and OffsetTime, MOV TrackCreateDate, and the standard date priority
    chain (MediaCreateDate/TrackCreateDate/DateTimeOriginal/CreateDate).
.DESCRIPTION
    This helper centralizes the logic previously duplicated in BatchJson when
    deriving the `metaDate` property.  It returns a UTC [datetime] or $null when no
    valid date could be resolved.  HEIC and JPEG/JPG images will preferentially
    use `SubSecDateTimeOriginal`; if an `OffsetTime` value is present the offset is
    applied so that the resulting UTC value reflects the local time zone.  MOV files
    will try `TrackCreateDate` before falling back to the standard chain.
.PARAMETER Rec
    A PSCustomObject representing a single row from an ExifTool batch (JSON or
    CSV).  The object may contain quoted strings; this helper strips surrounding
    quotes automatically.
.PARAMETER ExtLower
    Lowercase file extension (without dot).  When omitted the function makes a best
    effort based on available fields.
.OUTPUTS
    System.DateTime or $null
#>
function Get-BestExifDate {
    param(
        [Parameter(Mandatory = $true)][object]$Rec,
        [Parameter(Mandatory = $false)][string]$ExtLower
    )
    $ext = if ($ExtLower) { $ExtLower } elseif ($Rec.FileType) { $Rec.FileType } else { '' }
    $ext = $ext.ToLower()

    # HEIC/JPEG path: SubSecDateTimeOriginal + optional OffsetTime
    if ($ext -in @('heic', 'jpg', 'jpeg')) {
        $sub = script:Get-SubsecDateWithOffset -Rec $Rec
        if ($sub) { return $sub }
    }

    # MOV-specific override before the standard chain
    if ($ext -eq 'mov') {
        $mov = script:Get-MovTrackCreateDate -Rec $Rec
        if ($mov) { return $mov }
    }

    # standard priority chain used for all other cases (and as fallback above)
    $rawMeta = if ($Rec.MediaCreateDate) { $Rec.MediaCreateDate }
    elseif ($Rec.TrackCreateDate) { $Rec.TrackCreateDate }
    elseif ($Rec.DateTimeOriginal) { $Rec.DateTimeOriginal }
    elseif ($Rec.CreateDate) { $Rec.CreateDate }
    else { $null }
    if ($rawMeta) {
        $md = script:ConvertFrom-ExifQuotedValue $rawMeta
        if ($md) {
            $parsedMd = ConvertFrom-ExifDateString -DateString $md -Fallback $null
            if ($parsedMd) { return $parsedMd }
        }
    }

    return $null
}

# Invoke-FFmpeg moved to helpers\FfmpegWrapper.ps1

# Invoke-FFmpegWithFallback moved to helpers\FfmpegWrapper.ps1

# Get-PreferredVideoEncoder moved to helpers\GpuDetection.ps1

<#
.SYNOPSIS
    Writes a throttled Write-Progress update only every N items or at completion.
.PARAMETER Current
    Current processed item index.
.PARAMETER Total
    Total number of items being processed.
.PARAMETER Message
    Activity message to display in the progress bar.
.PARAMETER BatchSize
    How often (in items) to update the progress display.
.EXAMPLE
    Write-ProgressBatch -Current 50 -Total 500 -Message 'Processing' -BatchSize 50
#>
# `Write-ProgressBatch` moved to `src/BatchJson.ps1` � single canonical implementation now lives there.

<#
.SYNOPSIS
Validates date fields in an EXIF/XMP CSV row and returns structured results.
.PARAMETER Row
A single CSV row object (e.g., from Import-Csv of exiftool output).
.EXAMPLE
Test-ExifDateFields -Row $batchRow
.OUTPUTS
Hashtable with keys: HasValidDate, ValidDates, InvalidDates
#>
function Test-ExifDateFields {
    param([Parameter(Mandatory = $true)][PSCustomObject]$Row)
    # Matches all-zero placeholder AND Instagram date-only midnight placeholder.
    # The pipeline sentinel (2003-07-04 12:00:00 / noon) is intentionally NOT rejected.
    $invalidDateRegex = [regex]'(?:^0000:|^2003[-:]07[-:]04[\s T]?00:00:00|^2003[-:]07[-:]04\s*$)'
    $validDates = [System.Collections.ArrayList]::new()
    $invalidDates = [System.Collections.ArrayList]::new()

    $dateFields = @(
        @{ Name = 'DateTimeOriginal'; Value = $Row.DateTimeOriginal },
        @{ Name = 'CreateDate'; Value = $Row.CreateDate },
        @{ Name = 'MediaCreateDate'; Value = $Row.MediaCreateDate },
        @{ Name = 'ModifyDate'; Value = $Row.ModifyDate }
    )

    foreach ($field in $dateFields) {
        if ($field.Value -and $field.Value -ne '') {
            if (-not $invalidDateRegex.IsMatch($field.Value)) {
                [void]$validDates.Add($field.Value)
            }
            else {
                [void]$invalidDates.Add("$($field.Name)='$($field.Value)'")
            }
        }
    }

    return @{ HasValidDate = $validDates.Count -gt 0 ; ValidDates = $validDates.ToArray() ; InvalidDates = $invalidDates.ToArray() }
}

<#
.SYNOPSIS
    Computes the total size (bytes) of files in a folder.
.PARAMETER Path
    Path to the folder to measure.
.PARAMETER Recurse
    Include subfolders when set.
.EXAMPLE
    Get-FolderSize -Path 'C:\Photos' -Recurse
.OUTPUTS
    System.Int64 (sum of bytes)
#>
function Get-FolderSize { param([Parameter(Mandatory = $true)][string]$Path, [switch]$Recurse) $files = if ($Recurse) { Get-ChildItem -LiteralPath $Path -Recurse -File } else { Get-ChildItem -LiteralPath $Path -File } ; return ($files | Measure-Object -Property Length -Sum).Sum }

function Get-TempCsvPath { [CmdletBinding()] param([Parameter(Mandatory = $true)][string]$Prefix, [Parameter(Mandatory = $false)][string]$TempPath = $null, [Parameter(Mandatory = $false)][string]$Extension = 'csv', [Parameter(Mandatory = $false)][switch]$EnsureParent) if (-not $TempPath) { $TempPath = $env:TEMP } if (-not (Test-Path -LiteralPath $TempPath)) { New-Item -Path $TempPath -ItemType Directory -Force | Out-Null } $fileName = "${Prefix}_$([guid]::NewGuid().ToString()).$Extension"; $fullPath = Join-Path $TempPath $fileName ; if ($EnsureParent) { $parent = Split-Path -Path $fullPath -Parent ; if (-not (Test-Path -LiteralPath $parent)) { New-Item -Path $parent -ItemType Directory -Force | Out-Null } } ; return $fullPath }

<#
.SYNOPSIS
    Attempts to detect whether the drive hosting a path is an SSD.
.PARAMETER Path
    A path on the drive to inspect; only the drive letter is used.
.EXAMPLE
    Test-IsSSD -Path 'C:\Photos'  # returns $true, $false, or $null if detection failed
.OUTPUTS
    System.Boolean or $null
#>
function Test-IsSSD { param([Parameter(Mandatory = $true)][string]$Path) try { $driveLetter = (Get-Item -LiteralPath $Path).PSDrive.Name ; $null = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($driveLetter):'" -ErrorAction Stop ; $diskNumber = (Get-Partition -DriveLetter $driveLetter -ErrorAction Stop).DiskNumber ; $physicalDisk = Get-PhysicalDisk -DeviceNumber $diskNumber -ErrorAction Stop ; if ($physicalDisk.MediaType -eq 4 -or $physicalDisk.MediaType -eq 5) { return $true } elseif ($physicalDisk.MediaType -eq 3) { return $false } if ($null -eq $physicalDisk.SpindleSpeed -or $physicalDisk.SpindleSpeed -eq 0) { return $true } else { return $false } } catch { return $null } }

<#
.SYNOPSIS
    Returns the storage type of the system drive: 'NVMe', 'SSD', 'HDD', or 'Unknown'.
.DESCRIPTION
    Used to decide whether the system disk is fast enough for temporary media processing.
    NVMe is identified by BusType 17; SSD by MediaType 4 or 5; SpindleSpeed 0 is treated
    as SSD when MediaType is ambiguous. Falls back to 'Unknown' when WMI/CIM queries fail.
.EXAMPLE
    Get-SystemDiskType   # returns 'NVMe', 'SSD', 'HDD', or 'Unknown'
.OUTPUTS
    System.String
#>
function Get-SystemDiskType {
    try {
        $sysDriveLetter = $env:SystemDrive.TrimEnd(':')
        $diskNumber = (Get-Partition -DriveLetter $sysDriveLetter -ErrorAction Stop).DiskNumber
        $physDisk = Get-PhysicalDisk -DeviceNumber $diskNumber -ErrorAction Stop
        # BusType 17 = NVMe on Windows (numeric); also accept string 'NVMe' for mocks/tests
        if ($physDisk.BusType -eq 17 -or $physDisk.BusType -ieq 'NVMe') { return 'NVMe' }
        # MediaType 4 = SSD, 5 = SCM (Storage Class Memory / Optane)
        if ($physDisk.MediaType -eq 4 -or $physDisk.MediaType -eq 5) { return 'SSD' }
        if ($physDisk.MediaType -eq 3) { return 'HDD' }
        # SpindleSpeed 0 indicates no spinning platter ? treat as SSD
        if ($null -eq $physDisk.SpindleSpeed -or $physDisk.SpindleSpeed -eq 0) { return 'SSD' }
        return 'HDD'
    }
    catch { return 'Unknown' }
}

<#
.SYNOPSIS
    Returns the free space in bytes for the drive containing a given path.
.PARAMETER Path
    A path on the drive to inspect.
.EXAMPLE
    Get-AvailableSpace -Path 'C:\'
.OUTPUTS
    System.Int64
#>
function Get-AvailableSpace {
    param([Parameter(Mandatory = $true)][string]$Path)
    $root = [System.IO.Path]::GetPathRoot($Path)
    if ([string]::IsNullOrEmpty($root)) { return $null }
    $di = [System.IO.DriveInfo]::new($root)
    if (-not $di.IsReady) { return $null }
    return $di.AvailableFreeSpace
}

# Test-FFmpegAvailable moved to helpers\FfmpegWrapper.ps1

function exiftool {
    [CmdletBinding(DefaultParameterSetName = 'Default')]
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [object[]]$Args
    )

    $tool = Get-Command -Name exiftool -CommandType Application, ExternalScript -ErrorAction Stop
    & $tool @Args
}

<#
.SYNOPSIS
    Checks whether ExifTool is available on PATH and reports an error if not.
.EXAMPLE
    Test-ExifToolAvailable
.OUTPUTS
    System.Boolean
#>
function Test-ExifToolAvailable {
    if (Get-Command exiftool -ErrorAction SilentlyContinue) { return $true }
    if (Get-Command exiftool.exe -ErrorAction SilentlyContinue) { return $true }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'UniGetUI\Chocolatey\bin\exiftool.exe'),
        'C:\ProgramData\chocolatey\bin\exiftool.exe',
        (Join-Path $env:USERPROFILE 'scoop\shims\exiftool.exe')
    )
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $true } }
    return $false
}

# Test-ImageMagickAvailable moved to helpers\ImageMagickWrapper.ps1

<#
.SYNOPSIS
    Checks whether Python 3.10+ is available on PATH.
.OUTPUTS
    System.Boolean
#>
function Test-PythonAvailable {
    [CmdletBinding()]
    param()

    try {
        $pythonCmd = Get-Command python -ErrorAction SilentlyContinue
        if ($null -eq $pythonCmd) { $pythonCmd = Get-Command python3 -ErrorAction SilentlyContinue }
        if ($null -eq $pythonCmd) { return $false }

        $pythonExecutable = $pythonCmd.Path
        if ([string]::IsNullOrWhiteSpace($pythonExecutable)) {
            $pythonExecutable = $pythonCmd.Source
        }
        if ([string]::IsNullOrWhiteSpace($pythonExecutable)) {
            $pythonExecutable = $pythonCmd.Name
        }

        $versionOutput = & $pythonExecutable --version 2>&1
        if ($LASTEXITCODE -ne 0 -or -not ($versionOutput -match 'Python\s+([0-9]+)\.([0-9]+)\.([0-9]+)')) {
            return $false
        }

        $major = [int]$Matches[1]
        $minor = [int]$Matches[2]
        return ($major -gt 3) -or ($major -eq 3 -and $minor -ge 10)
    }
    catch {
        return $false
    }
}

<#
.SYNOPSIS
    Checks whether the Microsoft.Data.Sqlite assembly can be loaded.
.OUTPUTS
    System.Boolean
#>
function Test-SqliteAvailable {
    [CmdletBinding()]
    param()

    if ($null -ne $script:SqliteAvailable) {
        return [bool]$script:SqliteAvailable
    }

    try {
        [void][System.Reflection.Assembly]::Load('Microsoft.Data.Sqlite')
        $script:SqliteAvailable = $true
    }
    catch {
        $script:SqliteAvailable = $false
        $dllPath = $null

        if ($null -ne $script:LibDir -and (Test-Path -LiteralPath $script:LibDir)) {
            $dllPath = Join-Path $script:LibDir 'Microsoft.Data.Sqlite.dll'
        }
        elseif ($null -ne $PSScriptRoot) {
            $candidate = Join-Path (Join-Path $PSScriptRoot '..\..\..\requirements\lib') 'Microsoft.Data.Sqlite.dll'
            if (Test-Path -LiteralPath $candidate) { $dllPath = $candidate }
        }

        if ($dllPath -and (Test-Path -LiteralPath $dllPath)) {
            try {
                [void][System.Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $dllPath).Path)
                $script:SqliteAvailable = $true
            }
            catch {
                $script:SqliteAvailable = $false
            }
        }
    }

    return [bool]$script:SqliteAvailable
}

# Test-RawTherapeeAvailable moved to helpers\RawTherapeeWrapper.ps1
# Invoke-RawTherapee moved to helpers\RawTherapeeWrapper.ps1

# Invoke-ImageMagick moved to helpers\ImageMagickWrapper.ps1

# Canonical ConvertFrom-ExifDateString (improved: typed formats array + early EXIF normalization)
function ConvertFrom-ExifDateString {
    param([Parameter(Mandatory = $false)][object]$DateString, [Parameter(Mandatory = $false)][string[]]$Formats = @('yyyy-MM-dd HH:mm:ss'), [Parameter(Mandatory = $false)][object]$Fallback = $null)

    if ($null -eq $DateString) { return $Fallback }
    $s = "$DateString".Trim()
    if ($s -eq '') { return $Fallback }

    if ($s -match '^\s*"(.*)"\s*$') { $s = $Matches[1] }
    if ($s -match "^\s*'(.*)'\s*$") { $s = $Matches[1] }

    $formatsArray = @()
    if ($Formats) { $formatsArray = @($Formats | ForEach-Object { [string]$_ }) }

    # Use .NET DateTime parsing for all actual date conversion.
    # Only perform minimal normalization for EXIF-specific formats that .NET does not
    # recognize directly, such as colon-separated dates and timezone abbreviations.
    # This keeps parsing behavior robust and leverages the underlying .NET implementation.
    # normalize EXIF colon-separated date components
    if ($s -match '^[0-9]{4}:[0-9]{2}:[0-9]{2}\b') {
        $s = $s -replace '^([0-9]{4}):([0-9]{2}):([0-9]{2})', '$1-$2-$3'
    }

    # Snapchat-style UTC suffix: 'YYYY-MM-DD HH:mm:ss UTC'
    if ($s -match '^(?<base>[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}) UTC$') {
        try {
            return [datetime]::ParseExact(
                $Matches['base'],
                'yyyy-MM-dd HH:mm:ss',
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
            )
        }
        catch {
            Write-Debug "ConvertFrom-ExifDateString: UTC-suffixed parse failed for '$s': $($_.Exception.Message)"
        }
    }

    # Unix ctime-style dates: 'Tue Oct 26 06:19:28 2021' or 'Fri Sep 28 12:12:35 -07:00 2018'
    if ($s -match '^[A-Za-z]{3} [A-Za-z]{3} \d{2} \d{2}:\d{2}:\d{2}') {
        if ($s -match '^[A-Za-z]{3} [A-Za-z]{3} \d{2} \d{2}:\d{2}:\d{2} [+-]\d{2}:\d{2} \d{4}$') {
            # has UTC offset before year � use DateTimeOffset
            try {
                $dto = [System.DateTimeOffset]::ParseExact($s, 'ddd MMM dd HH:mm:ss zzz yyyy', [System.Globalization.CultureInfo]::InvariantCulture)
                return $dto.LocalDateTime
            }
            catch { Write-Debug "ConvertFrom-ExifDateString: Unix ctime+offset parse failed for '$s': $($_.Exception.Message)" }
        }
        else {
            try {
                return [datetime]::ParseExact($s, 'ddd MMM dd HH:mm:ss yyyy', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None)
            }
            catch { Write-Debug "ConvertFrom-ExifDateString: Unix ctime parse failed for '$s': $($_.Exception.Message)" }
        }
    }

    # quick path for ISO-8601 style values; avoids noisy ParseExact loops
    if ($s -match '^[0-9]{4}-[0-9]{2}-[0-9]{2}T') {
        # Strip trailing timezone abbreviation (e.g. PDT, EST, UTC) — .NET's InvariantCulture
        # parser only understands Z and numeric offsets (+HH:mm/-HH:mm), not alphabetic abbrs.
        # This is the only manual transformation we perform here; the remainder of parsing
        # is still handled by the .NET DateTime parser.
        $sForParse = $s -replace '[A-Za-z]+$', ''
        try {
            return [datetime]::Parse(
                $sForParse,
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::AssumeLocal
            )
        }
        catch {
            Write-Debug "ConvertFrom-ExifDateString: ISO parse failed: $($_.Exception.Message)"
            # continue with normal format handling if parse failed
        }
    }

    if ($formatsArray -and $formatsArray.Length -gt 0) {
        # Attempt to parse using ParseExact which avoids the ambiguous TryParseExact overload issue seen on
        # older PowerShell/.NET versions. ParseExact will throw on failure so wrap in try/catch.
        try {
            return [datetime]::ParseExact(
                $s,
                [string[]]$formatsArray,
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None
            )
        }
        catch {
            Write-Debug "ConvertFrom-ExifDateString: ParseExact array attempt failed: $($_.Exception.Message)"
            # fall through to the individual-format loop below
        }
    }

    foreach ($fmt in $formatsArray) {
        if (-not $fmt) { continue }
        try {
            return [datetime]::ParseExact(
                $s,
                $fmt,
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None
            )
        }
        catch {
            Write-Debug "ConvertFrom-ExifDateString: ParseExact failed for format '$fmt': $($_.Exception.Message)"
        }
    }

    $dt = $null
    try {
        if ([datetime]::TryParse($s, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$dt)) { return $dt }
    }
    catch {
        try { $dt = $null; if ([datetime]::TryParse($s, [ref]$dt)) { return $dt } } catch { try { return [datetime]::Parse($s) } catch { Write-Verbose "ConvertFrom-ExifDateString: final parse failure for '$s': $($_.Exception.Message)" } }
    }

    return $Fallback
}

function ConvertTo-ExifDateString {
    <#
    .SYNOPSIS
        Converts an ISO date string to EXIF date format.
    .PARAMETER InputDate
        Date string in "YYYY-MM-DD HH:MM:SS" or "YYYY-MM-DD HH:MM:SS UTC" format.
    .OUTPUTS
        String in EXIF format, or $null on null/empty/unparseable input.
    .NOTES
        Strips trailing " UTC" suffix before converting. Does not convert timezone.
    #>
    [OutputType([string])]
    param(
        [Alias('TikTokDate')][Parameter(Mandatory = $false)][string]$InputDate
    )

    if ([string]::IsNullOrWhiteSpace($InputDate)) { return $null }
    $clean = $InputDate -replace '\s+UTC$', ''
    if ($clean -match '^(\d{4})-(\d{2})-(\d{2}) (\d{2}:\d{2}:\d{2})$') {
        return "$($Matches[1]):$($Matches[2]):$($Matches[3]) $($Matches[4])"
    }

    return $null
}

function Format-ExifDateTime {
    <#
    .SYNOPSIS
        Formats a datetime object as an EXIF date string.
    .PARAMETER Dt
        The datetime value to format. Converted to UTC before formatting.
    .OUTPUTS
        String in EXIF format "YYYY:MM:DD HH:MM:SS".
    .NOTES
        Uses UTC time to avoid local timezone pollution in EXIF output.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][datetime]$Dt)
    return $Dt.ToUniversalTime().ToString('yyyy:MM:dd HH:mm:ss')
}

function Build-GpsFields {
    <#
    .SYNOPSIS
        Builds an ordered hashtable of the four GPS EXIF fields for a lat/lon pair.
    .PARAMETER Lat
        Decimal latitude. Positive = North, negative = South.
    .PARAMETER Lon
        Decimal longitude. Positive = East, negative = West.
    .OUTPUTS
        Ordered hashtable: GPS:GPSLatitude, GPS:GPSLongitude, GPS:GPSLatitudeRef, GPS:GPSLongitudeRef.
    .NOTES
        Always write all four GPS fields together per project convention.
    #>
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)][double]$Lat,
        [Parameter(Mandatory = $true)][double]$Lon
    )

    return [ordered]@{
        'GPS:GPSLatitude'     = [Math]::Abs($Lat)
        'GPS:GPSLongitude'    = [Math]::Abs($Lon)
        'GPS:GPSLatitudeRef'  = if ($Lat -ge 0) { 'N' } else { 'S' }
        'GPS:GPSLongitudeRef' = if ($Lon -ge 0) { 'E' } else { 'W' }
    }
}

<#
.SYNOPSIS
    Validates a folder path and refuses to operate on legacy repository TestData/TestDataCore folders.
.PARAMETER Path
    The path to validate.
.OUTPUTS
    The result of Resolve-Path (PSPath) when available; throws on disallowed paths.
#>
function Validate-ProcessingPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $resolvedPath = Resolve-Path -Path $Path -ErrorAction SilentlyContinue

    # Allow repository-local test-data folders (eg. ./tests/test-data or ./test-data) used by the test harness
    $isRepoTestData = $false
    try {
        if ($resolvedPath) {
            $rp = $resolvedPath.Path
            if ($rp -match '\\tests\\test-data\\' -or $rp -match '\\test-data\\') { $isRepoTestData = $true }
        }
    }
    catch { Write-Verbose "Validate-ProcessingPath: ignored error while probing path: $($_.Exception.Message)" }

    if (-not $isRepoTestData -and $resolvedPath -and ($resolvedPath.Path -match 'TestDataCore' -or $resolvedPath.Path -match '\\TestData(\\|$)')) {
        Write-Error 'Refusing to run against legacy repository TestData/TestDataCore folders. Run against a working copy instead.'
        throw 'Refusing to run against legacy repository TestData/TestDataCore; use a working folder.'
    }
    return $resolvedPath
}

<#
.SYNOPSIS
    Invokes a function by name if it exists and returns its value; prefers module-scoped function when available.
.PARAMETER FunctionName
    The name of the function to invoke (e.g., 'Test-ExifToolAvailable').
.OUTPUTS
    The return value of the invoked function, or $null if the function isn't available.
#>
function Invoke-OptionalFunction {
    param([Parameter(Mandatory = $true)][string]$FunctionName)
    # Try to discover any matching function definitions (module-scoped, script-scoped, or global)
    $commands = Get-Command -Name $FunctionName -CommandType Function -All -ErrorAction SilentlyContinue
    foreach ($c in @($commands)) {
        try { return & $c.Name } catch { Write-Verbose "Invoke-OptionalFunction: failed invoking command by name '$($c.Name)': $($_.Exception.Message)" }
        try { if ($c.ScriptBlock) { return & $c.ScriptBlock } } catch { Write-Verbose "Invoke-OptionalFunction: failed invoking scriptblock for '$($c.Name)': $($_.Exception.Message)" }
    }

    # Fallback: try to find the function via the Function: drive in case it is defined in a different scope
    try {
        $fItem = Get-Item -LiteralPath ("Function:\$FunctionName") -ErrorAction SilentlyContinue
        if ($fItem -and $fItem.ScriptBlock) { try { return & $fItem.ScriptBlock } catch { Write-Verbose "Invoke-OptionalFunction: failed to invoke Function:\$FunctionName scriptblock: $($_.Exception.Message)" } }
    }
    catch { Write-Verbose "Invoke-OptionalFunction: Function: drive probe failed for '$FunctionName': $($_.Exception.Message)" }

    # Try using the execution context to get a function definition visible in the caller's scope (useful for Pester test scopes)
    try {
        $ecCmd = $ExecutionContext.InvokeCommand.GetCommand($FunctionName, [System.Management.Automation.CommandTypes]::Function)
        if ($ecCmd -and $ecCmd.ScriptBlock) { try { return & $ecCmd.ScriptBlock } catch { Write-Verbose "Invoke-OptionalFunction: failed invoking execution-context ScriptBlock for '$FunctionName': $($_.Exception.Message)" } }
    }
    catch { Write-Verbose "Invoke-OptionalFunction: execution-context probe failed for '$FunctionName': $($_.Exception.Message)" }

    # Try invoking via a dynamically-created ScriptBlock executed through the execution context.
    # This can evaluate in the immediate caller scope and pick up functions declared within test It blocks or nested scriptblocks.
    try {
        $dyn = [ScriptBlock]::Create("& $FunctionName")
        # Try invoking with useLocalScope = $true to prefer the caller's scope (useful for Pester / nested scriptblocks)
        try { $res = $ExecutionContext.InvokeCommand.InvokeScript($true, $dyn, $null, @()) ; if ($null -ne $res) { return $res } } catch { Write-Verbose "Invoke-OptionalFunction: dynamic InvokeScript (local) failed for '$FunctionName': $($_.Exception.Message)" }
        # Fallback: invoke with the simpler overload if above doesn't work
        try { $res = $ExecutionContext.InvokeCommand.InvokeScript($dyn) ; if ($null -ne $res) { return $res } } catch { Write-Verbose "Invoke-OptionalFunction: dynamic InvokeScript (global) failed for '$FunctionName': $($_.Exception.Message)" }
    }
    catch { Write-Verbose "Invoke-OptionalFunction: dynamic ScriptBlock creation failed for '$FunctionName': $($_.Exception.Message)" }

    # Try scanning the Function: drive for module-scoped function items (e.g., Function:\MediaProcessing\Name)
    try {
        $fnItem = Get-ChildItem -Path Function: -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "\\$FunctionName$" } | Select-Object -First 1
        if ($fnItem -and $fnItem.ScriptBlock) { try { return & $fnItem.ScriptBlock } catch { Write-Verbose "Invoke-OptionalFunction: failed invoking discovered Function:'$($fnItem.Name)' scriptblock: $($_.Exception.Message)" } }
    }
    catch { Write-Verbose "Invoke-OptionalFunction: Function: drive scan failed for '$FunctionName': $($_.Exception.Message)" }

    # Last resort: attempt invoking by name in case it is accessible in the calling scope
    try { return & $FunctionName } catch { Write-Verbose "Invoke-OptionalFunction: direct invocation by name failed for '$FunctionName': $($_.Exception.Message)" }

    return $null
}

# ---------------------------------------------------------------------------
# Get-MediaSource � detects the originating platform of a media file from its
# EXIF/container metadata and/or filename.  Returns one of: 'Ring',
# 'ScreenRecording', 'Screenshot', 'Snapchat', 'Instagram', 'Apple', 'CapCut',
# or 'unknown'.  Twitter is intentionally excluded � there is no positive
# identifier in Twitter-saved images; only absence-based signals that carry too
# high a false-positive risk.
# ---------------------------------------------------------------------------
function Get-MediaSource {
    param(
        [object]$OriginalMeta,
        [string]$FileName = $null
    )

    # 1. Ring camera � filename prefix "RingVideo" OR Comment = "-AMZN"
    if ($FileName -and $FileName -match '^RingVideo') { return 'Ring' }
    if ($null -ne $OriginalMeta -and $OriginalMeta.PSObject.Properties.Name -contains 'Comment' -and $OriginalMeta.Comment -eq '-AMZN') { return 'Ring' }

    # 1a. Amazon Chime � filename prefix "cm-chat-media-"
    if ($FileName -and $FileName -match '^cm-chat-media-') { return 'Chime' }

    # 2. Screen recording � filename prefix "ScreenRecording_" OR Author = "ReplayKitRecording"
    if ($FileName -and $FileName -match '^ScreenRecording_') { return 'ScreenRecording' }
    if ($null -ne $OriginalMeta -and $OriginalMeta.PSObject.Properties.Name -contains 'Author' -and $OriginalMeta.Author -eq 'ReplayKitRecording') { return 'ScreenRecording' }

    if ($null -eq $OriginalMeta) { return 'unknown' }

    # 3. Screenshot � UserComment = "Screenshot" (iOS screenshots via exiftool)
    #    or ImageDescription = "Screenshot" (same value, mapped by MetadataExtractor)
    if ($OriginalMeta.PSObject.Properties.Name -contains 'UserComment' -and $OriginalMeta.UserComment -eq 'Screenshot') { return 'Screenshot' }
    if ($OriginalMeta.PSObject.Properties.Name -contains 'ImageDescription' -and $OriginalMeta.ImageDescription -eq 'Screenshot') { return 'Screenshot' }

    # 4. Snapchat � filename prefix SNAP_ (original iPhone export name), OR
    #    Software = "Snapchat", OR UserComment/Description decodes to a Snapchat
    #    protobuf string containing "Snapchat/".
    if ($FileName -and $FileName -match '^SNAP_') { return 'Snapchat' }
    if ($OriginalMeta.PSObject.Properties.Name -contains 'Software' -and
        $OriginalMeta.Software -is [string] -and
        $OriginalMeta.Software -eq 'Snapchat') {
        return 'Snapchat'
    }
    foreach ($fieldName in @('UserComment', 'Description')) {
        $val = $OriginalMeta.$fieldName
        if ($val -is [string] -and $val.Length -gt 0) {
            try {
                $decoded = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($val))
                if ($decoded -match 'Snapchat/') { return 'Snapchat' }
            }
            catch { Write-Verbose "Get-MediaSource: base64 decode failed: $($_.Exception.Message)" }
        }
    }

    # 5. Instagram images � exiftool reports Software = "Instagram" (exact string)
    $sw = $OriginalMeta.Software
    if ($sw -is [string] -and $sw -eq 'Instagram') { return 'Instagram' }

    # 6. Instagram fallback � UserComment contains private-API JSON with "eId" key
    $uc = $OriginalMeta.UserComment
    if ($uc -is [string] -and $uc -match '"eId"\s*:') { return 'Instagram' }

    # 7. Instagram videos � Instagram re-encodes all uploads via FFmpeg; the
    #    container VendorID is set to "FFmpeg" (not present in native Apple videos)
    if ($OriginalMeta.VendorID -eq 'FFmpeg') { return 'Instagram' }

    # 8. Facebook � photos/videos downloaded from Facebook carry Software = "Facebook"
    if ($sw -is [string] -and $sw -eq 'Facebook') { return 'Facebook' }

    # 8b. Software-based app/editor detections � checked before Make='Apple' so that
    #     iOS apps (Lensa, Google Photos, iPhoto) win over generic Apple device detection.
    if ($sw -is [string]) {
        if ($sw -match 'iPhoto') { return 'iPhoto' }
        if ($sw -imatch 'Picsart') { return 'Picsart' }
        if ($sw -match 'Lensa') { return 'Lensa' }
        if ($sw -eq 'Google') { return 'Google' }
        if ($sw -match 'Picasa') { return 'Picasa' }
        if ($sw -eq 'Windows Phone') { return 'WindowsPhone' }
        if ($sw -match 'Photoshop') { return 'Photoshop' }
        if ($sw -match '^Capture NX' -or $sw -match '^NIKON') { return 'Nikon' }
    }

    # 8c. ImageDescription-based camera brand detections
    $imgDesc = $OriginalMeta.ImageDescription
    if ($imgDesc -is [string]) {
        if ($imgDesc -eq 'KONICA MINOLTA DIGITAL CAMERA') { return 'Konica' }
        if ($imgDesc -eq 'OLYMPUS DIGITAL CAMERA') { return 'Olympus' }
    }

    # 9. CapCut / TikTok � Software field is a JSON object or string containing
    #     CapCut/TikTok export keys (TEEditor, publicMode, or transType).
    #     "source":"1" (or any non-empty, non-"0" value) indicates TikTok-originated
    #     content; empty or absent means CapCut original.
    $softObj = $OriginalMeta.Software
    if ($null -ne $softObj -and $softObj -isnot [string] -and $softObj -isnot [double] -and $softObj -isnot [int]) {
        try {
            $props = $softObj.PSObject.Properties.Name
            if (($props -contains 'TEEditor') -or ($props -contains 'publicMode') -or ($props -contains 'transType')) {
                $src = if ($props -contains 'source') { [string]$softObj.source } else { '' }
                if ($src -ne '' -and $src -ne '0') { return 'TikTok' } else { return 'CapCut' }
            }
        }
        catch { Write-Verbose "Get-MediaSource: CapCut property check failed: $($_.Exception.Message)" }
    }
    if ($softObj -is [string] -and ($softObj -match 'TEEditor' -or $softObj -match 'publicMode' -or $softObj -match 'transType')) {
        # Parse "source" value from the raw JSON string to distinguish TikTok vs CapCut
        $srcMatch = [regex]::Match($softObj, '"source"\s*:\s*"([^"]*)"')
        $srcVal = if ($srcMatch.Success) { $srcMatch.Groups[1].Value } else { '' }
        if ($srcVal -ne '' -and $srcVal -ne '0') { return 'TikTok' } else { return 'CapCut' }
    }

    # 10. Apple device photo/video
    if ($OriginalMeta.Make -eq 'Apple') { return 'Apple' }

    # 11. Make-based camera brand fallbacks (not already matched above)
    $make = $OriginalMeta.Make
    if ($make -is [string]) {
        if ($make -match '^NIKON') { return 'Nikon' }
        if ($make -match '^Nokia') { return 'Nokia' }
        if ($make -match '^Canon') { return 'Canon' }
    }

    return 'unknown'
}

# ---------------------------------------------------------------------------
# Get-FilenameDateFromFileName � extracts a date from a filename when present.
# Supports YYYYMMDD or YYYY[-_]MM[-_]DD formats with optional HHMMSS suffix.
# Returns "YYYY:MM:DD HH:MM:SS" or $null when no date is found.
# ---------------------------------------------------------------------------
function Get-FilenameDateFromFileName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FileName
    )

    if ([string]::IsNullOrWhiteSpace($FileName)) { return $null }
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($FileName)
    $pattern = '(?<year>20\d{2})(?<sep>[-_]?)(?<month>0[1-9]|1[0-2])\k<sep>(?<day>0[1-9]|[12]\d|3[01])(?:[_-](?<hour>[01]\d|2[0-3])(?<min>[0-5]\d)(?<sec>[0-5]\d))?'
    $match = [regex]::Match($baseName, $pattern)
    if (-not $match.Success) { return $null }

    $hour = if ($match.Groups['hour'].Success) { $match.Groups['hour'].Value } else { '12' }
    $min = if ($match.Groups['min'].Success) { $match.Groups['min'].Value } else { '00' }
    $sec = if ($match.Groups['sec'].Success) { $match.Groups['sec'].Value } else { '00' }

    return ('{0}:{1}:{2} {3}:{4}:{5}' -f $match.Groups['year'].Value, $match.Groups['month'].Value, $match.Groups['day'].Value, $hour, $min, $sec)
}

# ---------------------------------------------------------------------------
# Get-ScannedPrintHeuristic � returns $true when metadata suggests a physical
# print scan rather than a camera-originated photo.
# Heuristic: no GPS, no orientation, no camera Make/Model, and source is unknown.
# ---------------------------------------------------------------------------
function Get-ScannedPrintHeuristic {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][object]$OriginalMeta,
        [Parameter(Mandatory = $false)][string]$FileName
    )

    if ($null -eq $OriginalMeta) { return $false }
    $source = Get-MediaSource -OriginalMeta $OriginalMeta -FileName $FileName
    if ($source -and $source -ne 'unknown') { return $false }

    $hasGps = $false
    foreach ($field in @('GPSLatitude','GPSLongitude','Latitude','Longitude')) {
        if ($OriginalMeta.PSObject.Properties.Name -contains $field -and -not [string]::IsNullOrWhiteSpace([string]$OriginalMeta.$field)) {
            $hasGps = $true; break
        }
    }
    if ($hasGps) { return $false }

    if ($OriginalMeta.PSObject.Properties.Name -contains 'Orientation' -and -not [string]::IsNullOrWhiteSpace([string]$OriginalMeta.Orientation)) {
        return $false
    }

    foreach ($field in @('Make','Model','LensModel','FNumber','ExposureTime','FocalLength')) {
        if ($OriginalMeta.PSObject.Properties.Name -contains $field -and -not [string]::IsNullOrWhiteSpace([string]$OriginalMeta.$field)) {
            return $false
        }
    }

    return $true
}

# ---------------------------------------------------------------------------
# Test-IsFrontCamera -- returns $true when the batch record indicates the
# shot was taken with a front/selfie lens.
# Detection: Apple MakerNote CameraType 1 (Front) or 2 (FrontMirrored).
# Accepts either a full batch file record (has .originalMeta) or a raw meta
# object directly.
# ---------------------------------------------------------------------------
function Test-IsFrontCamera {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][object]$Rec
    )
    if ($null -eq $Rec) { return $false }
    $meta = if ($Rec.PSObject.Properties.Name -contains 'originalMeta') { $Rec.originalMeta } else { $Rec }
    if ($null -eq $meta) { return $false }
    if ($meta.PSObject.Properties.Name -contains 'CameraType') {
        $ctNum = 0
        try { $ctNum = [int]$meta.CameraType } catch { return $false }
        if ($ctNum -eq 1 -or $ctNum -eq 2) { return $true }
    }
    return $false
}

<#
.SYNOPSIS
    Identifies Live Photo pairs from a collection of batch file records.
.DESCRIPTION
    Uses a two-phase strategy:
    Phase 1 � UUID matching: groups records by ContentIdentifier. A group with exactly
    one image and one video forms a UUID pair. Groups with ambiguous UUID membership
    (>1 image or >1 video) fall through to Phase 2 filename matching.
    Phase 2 � Filename fallback: matches unclaimed images and videos by canonical
    basename (stripping trailing (n)/-n suffixes) within the same directory.
.PARAMETER FileRecords
    Array of batch file records (returned by Read-BatchJson). Each record must have
    resolvedPath populated. originalMeta.ContentIdentifier is used when present.
.OUTPUTS
    PSCustomObject with:
      Pairs       � array of [PSCustomObject]@{ Image; Video; MatchedBy = 'UUID'|'Filename' }
      PairedPaths � hashtable mapping each paired file's resolvedPath to $true (fast skip-set)
.EXAMPLE
    $result = Get-LivePhotoPairs -FileRecords $batch.folders.files
    foreach ($p in $result.Pairs) { "Pair: $($p.Image.originalFileName) + $($p.Video.originalFileName)" }
#>
function Get-LivePhotoPairs {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$FileRecords
    )

    if ($null -eq $FileRecords -or $FileRecords.Count -eq 0) {
        return [PSCustomObject]@{ Pairs = @(); PairedPaths = @{} }
    }
    $liveImageExt = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($e in @('.heic', '.jpg', '.jpeg', '.png')) { [void]$liveImageExt.Add($e) }
    $liveVideoExt = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($e in @('.mov')) { [void]$liveVideoExt.Add($e) }

    $imageRecords = [System.Collections.ArrayList]::new()
    $videoRecords = [System.Collections.ArrayList]::new()

    foreach ($r in $FileRecords) {
        $path = if ($r.PSObject.Properties.Name -contains 'resolvedPath') { $r.resolvedPath } else { $null }
        if (-not $path) { continue }
        # Normalize path so hash-key lookups are consistent regardless of '..' or case.
        try {
            $norm = Resolve-Path -LiteralPath $path -ErrorAction SilentlyContinue
            if ($norm) {
                $path = $norm.Path
                # Update the record so callers receive normalized resolvedPath.
                $r | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $path -Force
            }
        }
        catch { Write-Verbose "Get-LivePhotoPairs: resolvedPath update failed: $($_.Exception.Message)" }
        $ext = [System.IO.Path]::GetExtension($path)
        if ($liveImageExt.Contains($ext)) { [void]$imageRecords.Add($r) }
        elseif ($liveVideoExt.Contains($ext)) { [void]$videoRecords.Add($r) }
    }

    $pairs = [System.Collections.ArrayList]::new()
    $pairedPaths = @{}

    # --- Phase 1: UUID (ContentIdentifier) matching ---
    $uuidToImages = [ordered]@{}
    $uuidToVideos = [ordered]@{}

    foreach ($r in $imageRecords) {
        # contentId is set by the pre-split narrow pass (Read-MediaPreScan) and
        # takes priority over originalMeta.ContentIdentifier so UUID pairing works before
        # full per-chunk metadata is loaded.
        $uuid = if ($r.PSObject.Properties.Name -contains 'contentId' -and -not [string]::IsNullOrWhiteSpace($r.contentId)) {
            $r.contentId
        }
        elseif ($r.originalMeta -and $r.originalMeta.PSObject.Properties.Name -contains 'ContentIdentifier') {
            $r.originalMeta.ContentIdentifier -as [string]
        }
        else { $null }
        if (-not [string]::IsNullOrWhiteSpace($uuid)) {
            if (-not $uuidToImages.Contains($uuid)) { $uuidToImages[$uuid] = [System.Collections.ArrayList]::new() }
            [void]$uuidToImages[$uuid].Add($r)
        }
    }
    foreach ($r in $videoRecords) {
        $uuid = if ($r.PSObject.Properties.Name -contains 'contentId' -and -not [string]::IsNullOrWhiteSpace($r.contentId)) {
            $r.contentId
        }
        elseif ($r.originalMeta -and $r.originalMeta.PSObject.Properties.Name -contains 'ContentIdentifier') {
            $r.originalMeta.ContentIdentifier -as [string]
        }
        else { $null }
        if (-not [string]::IsNullOrWhiteSpace($uuid)) {
            if (-not $uuidToVideos.Contains($uuid)) { $uuidToVideos[$uuid] = [System.Collections.ArrayList]::new() }
            [void]$uuidToVideos[$uuid].Add($r)
        }
    }

    $allUuids = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($u in $uuidToImages.Keys) { [void]$allUuids.Add($u) }
    foreach ($u in $uuidToVideos.Keys) { [void]$allUuids.Add($u) }

    # resolvedPath -> $true for files already claimed by a UUID pair
    $claimedByUuid = @{}

    foreach ($uuid in $allUuids) {
        $imgs = if ($uuidToImages.Contains($uuid)) { @($uuidToImages[$uuid]) } else { @() }
        $vids = if ($uuidToVideos.Contains($uuid)) { @($uuidToVideos[$uuid]) } else { @() }
        if ($imgs.Count -eq 1 -and $vids.Count -eq 1) {
            $img = $imgs[0]; $vid = $vids[0]
            [void]$pairs.Add([PSCustomObject]@{ Image = $img; Video = $vid; MatchedBy = 'UUID' })
            $pairedPaths[$img.resolvedPath] = $true
            $pairedPaths[$vid.resolvedPath] = $true
            $claimedByUuid[$img.resolvedPath] = $true
            $claimedByUuid[$vid.resolvedPath] = $true
        }
        # Duplicate UUID groups: fall through to filename fallback (don't mark as claimed)
    }

    # --- Phase 2: Filename fallback for unclaimed files ---
    $fnImageLookup = [ordered]@{}
    $fnVideoLookup = [ordered]@{}

    foreach ($r in $imageRecords) {
        if ($claimedByUuid.ContainsKey($r.resolvedPath)) { continue }
        $dir = [System.IO.Path]::GetDirectoryName($r.resolvedPath)
        $baseName = Get-BaseNameWithoutNumberSuffix -FileName ([System.IO.Path]::GetFileNameWithoutExtension($r.resolvedPath))
        $key = "$dir\$baseName".ToLower()
        if (-not $fnImageLookup.Contains($key)) { $fnImageLookup[$key] = $r }
    }
    foreach ($r in $videoRecords) {
        if ($claimedByUuid.ContainsKey($r.resolvedPath)) { continue }
        $dir = [System.IO.Path]::GetDirectoryName($r.resolvedPath)
        $baseName = Get-BaseNameWithoutNumberSuffix -FileName ([System.IO.Path]::GetFileNameWithoutExtension($r.resolvedPath))
        $key = "$dir\$baseName".ToLower()
        if (-not $fnVideoLookup.Contains($key)) { $fnVideoLookup[$key] = $r }
    }

    foreach ($key in $fnImageLookup.Keys) {
        if ($fnVideoLookup.Contains($key)) {
            $img = $fnImageLookup[$key]; $vid = $fnVideoLookup[$key]
            [void]$pairs.Add([PSCustomObject]@{ Image = $img; Video = $vid; MatchedBy = 'Filename' })
            $pairedPaths[$img.resolvedPath] = $true
            $pairedPaths[$vid.resolvedPath] = $true
        }
    }

    return [PSCustomObject]@{
        Pairs       = $pairs.ToArray()
        PairedPaths = $pairedPaths
    }
}

# ---------------------------------------------------------------------------
# Media file naming helpers � shared by all rename pipeline steps.
# ---------------------------------------------------------------------------

function Test-CapCutExport {
    <#
    .SYNOPSIS
        Returns $true when the Software EXIF value identifies a CapCut / TikTok export.
    #>
    param($Software)
    if ($null -eq $Software) { return $false }
    if ($Software -is [string]) { return ($Software -match 'TEEditor' -or $Software -match 'publicMode') }
    # PSCustomObject (parsed JSON object)
    $props = $Software.PSObject.Properties.Name
    return ($props -contains 'TEEditor') -or ($props -contains 'publicMode')
}

function Get-InstagramBatchPrefix {
    <#
    .SYNOPSIS
        Builds an Instagram batch-based filename prefix (e.g. INSTA_POSTS).
    .DESCRIPTION
        Normalizes a section/batch name to uppercase snake-case and prefixes with
        INSTA_. If the input is empty or normalizes to blank, falls back to INSTA.
    .PARAMETER BatchName
        Batch/section name (for example: posts, stories, archived_posts).
    .OUTPUTS
        System.String
    #>
    param(
        [Parameter(Mandatory = $false)][string]$BatchName
    )

    if ([string]::IsNullOrWhiteSpace($BatchName)) { return 'INSTA' }

    $normalized = $BatchName.Trim().ToUpper() -replace '[^A-Z0-9]+', '_'
    $normalized = $normalized.Trim('_')
    if ([string]::IsNullOrWhiteSpace($normalized)) { return 'INSTA' }

    return "INSTA_$normalized"
}

function Get-MediaFilePrefix {
    <#
    .SYNOPSIS
        Returns the canonical filename prefix for a media file based on type, source, and camera make.
        Used by Rename-Photos, Rename-Videos, Rename-LivePhotos, and Repair-SnapchatMetadata.
    .PARAMETER FileType
        'image' or 'video'.
    .PARAMETER Extension
        File extension including the leading dot, e.g. '.jpg'. Only relevant for images.
    .PARAMETER Source
        Originating platform as returned by Get-MediaSource (e.g. 'Snapchat', 'Apple').
    .PARAMETER Make
        Camera make from EXIF (used to distinguish CAM_IMG from plain IMG).
    .PARAMETER Software
        Software EXIF tag value; passed to Test-CapCutExport for the video default case.
    #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('image', 'video')][string]$FileType,
        [Parameter(Mandatory = $false)][string]$Extension = '',
        [Parameter(Mandatory = $false)][string]$Source = '',
        [Parameter(Mandatory = $false)][string]$Make = '',
        [Parameter(Mandatory = $false)]$Software = $null,
        [Parameter(Mandatory = $false)][string]$CaptureMode = '',
        [Parameter(Mandatory = $false)][string]$ArtStatus = '',
        [Parameter(Mandatory = $false)][string]$Pipeline = ''
    )
    if (-not [string]::IsNullOrWhiteSpace($ArtStatus) -and $ArtStatus -eq 'art') {
        $normalizedPipeline = if (-not [string]::IsNullOrWhiteSpace($Pipeline)) { $Pipeline.Trim().ToUpperInvariant() } else { '' }
        if ($normalizedPipeline -eq '' -or $normalizedPipeline -eq 'GALLERY') {
            return 'ART_'
        }
        return ('{0}-Art_' -f $normalizedPipeline)
    }
    # Capture-mode-based prefixes override source-based prefixes for specific modes
    if (-not [string]::IsNullOrWhiteSpace($CaptureMode)) {
        switch ($CaptureMode) {
            'cinematic' { return 'CINE_VID' }
            'slowmo' { return 'SLOMO_VID' }
            'timelapse' { return 'TLAPSE_VID' }
            'longexposure' { return 'LONGEXP_IMG' }
        }
    }
    if ($FileType -eq 'image') {
        switch ($Extension.ToLower()) {
            '.dng' { return 'RAW' }
            '.webp' {
                switch ($Source) {
                    'Snapchat'            { return 'SNAP_WEBP' }
                    'SnapchatChat'        { return 'SNAP_CHAT_WEBP' }
                    'SnapchatChatUnknown' { return 'SNAP_CHAT_WEBP_UNK' }
                }
                return 'WEBP'
            }
            default {
                switch ($Source) {
                    'Snapchat' { return 'SNAP_IMG' }
                    'SnapchatChat' { return 'SNAP_CHAT_IMG' }
                    'SnapchatChatUnknown' { return 'SNAP_CHAT_IMG_UNK' }
                    'Instagram' { return 'INSTA_IMG' }
                    'Ring' { return 'RING' }
                    'ScreenRecording' { return 'SCREENRECORDING' }
                    'TikTok' { return 'TIKTOK' }
                    'CapCut' { return 'TIKTOK' }
                    'Apple' { return 'CAM_IMG' }
                    'Photoshop' { return 'PS_IMG' }
                    'Picsart' { return 'PICSART_IMG' }
                    'Nikon' { return 'NIK_IMG' }
                    'Lensa' { return 'LENSA_IMG' }
                    'iPhoto' { return 'APPLE_IMG' }
                    'Google' { return 'GOOG_IMG' }
                    'Picasa' { return 'PICASA_IMG' }
                    'WindowsPhone' { return 'WIN_PH_IMG' }
                    'Konica' { return 'KONICA_IMG' }
                    'Olympus' { return 'OLYMPUS_IMG' }
                    'Nokia' { return 'NOKIA_IMG' }
                    'Canon' { return 'CANON_IMG' }
                    default { return $(if (-not [string]::IsNullOrWhiteSpace($Make)) { 'CAM_IMG' } else { 'IMG' }) }
                }
            }
        }
    }
    else {
        switch ($Source) {
            'Snapchat' { return 'SNAP_VID' }
            'SnapchatChat' { return 'SNAP_CHAT_VID' }
            'SnapchatChatUnknown' { return 'SNAP_CHAT_VID_UNK' }
            'Instagram' { return 'INSTA_VID' }
            'Ring' { return 'RING' }
            'ScreenRecording' { return 'SCREEN_REC' }
            'TikTok' { return 'TIKTOK' }
            'CapCut' { return 'TIKTOK' }
            'Apple' { return 'CAM_VID' }
            'Photoshop' { return 'PS_VID' }
            'Picsart' { return 'PICSART_VID' }
            'Nikon' { return 'NIK_VID' }
            'Lensa' { return 'LENSA_VID' }
            'iPhoto' { return 'APPLE_VID' }
            'Google' { return 'GOOG_VID' }
            'Picasa' { return 'PICASA_VID' }
            'WindowsPhone' { return 'WIN_PH_VID' }
            'Konica' { return 'KONICA_VID' }
            'Olympus' { return 'OLYMPUS_VID' }
            'Nokia' { return 'NOKIA_VID' }
            'Canon' { return 'CANON_VID' }
            default { return $(if (Test-CapCutExport -Software $Software) { 'TIKTOK' } else { 'VID' }) }
        }
    }
}

# ---------------------------------------------------------------------------
# Timezone offset helpers � GPS ? standard (non-DST) UTC offset
# ---------------------------------------------------------------------------

# Lazy-load state for GeoTimeZone + TimeZoneConverter DLLs.
$script:TzDllsLoaded = $false

# Returns $true when GeoTimeZone and TimeZoneConverter are available.
# Searches <module root>/lib/ then research/lib/ (dev fallback), same pattern as ME.
function script:Test-TzLibsAvailable {
    if ($script:TzDllsLoaded) { return $true }

    $already = [System.AppDomain]::CurrentDomain.GetAssemblies() |
    Where-Object { $_.GetName().Name -eq 'GeoTimeZone' } |
    Select-Object -First 1
    if ($already) { $script:TzDllsLoaded = $true; return $true }

    # Anchor from this file's own location (src/helpers/core/CommonFunctions.ps1):
    # parent of parent of parent = repo root (f:\PsScripts), independent of caller.
    $thisFile = $MyInvocation.MyCommand.ScriptBlock.File
    $repoRoot = if ($thisFile) { Split-Path (Split-Path (Split-Path (Split-Path $thisFile -Parent) -Parent) -Parent) -Parent } else { $null }
    $candidateDirs = [System.Collections.Generic.List[string]]::new()
    if ($repoRoot) {
        $candidateDirs.Add((Join-Path $repoRoot 'src\\requirements\\lib'))
        $candidateDirs.Add((Join-Path $repoRoot 'research\lib'))
    }
    foreach ($dir in $candidateDirs) {
        $geoDll = Join-Path $dir 'GeoTimeZone.dll'
        $tzDll = Join-Path $dir 'TimeZoneConverter.dll'
        if (-not ((Test-Path -LiteralPath $geoDll) -and (Test-Path -LiteralPath $tzDll))) { continue }
        try {
            Add-Type -LiteralPath $geoDll -ErrorAction Stop
            Add-Type -LiteralPath $tzDll -ErrorAction Stop
            $script:TzDllsLoaded = $true
            Write-Verbose "CommonFunctions: GeoTimeZone + TimeZoneConverter loaded from '$dir'"
            return $true
        }
        catch {
            Write-Verbose "CommonFunctions: Failed to load TZ libs from '$dir': $($_.Exception.Message)"
        }
    }
    return $false
}

<#
.SYNOPSIS
    Returns the standard (non-DST) UTC offset string for GPS coordinates.
.DESCRIPTION
    Uses GeoTimeZone for point-in-polygon timezone lookup, TimeZoneConverter for
    IANA ? Windows mapping, and TimeZoneInfo.BaseUtcOffset for the standard offset.
    Falls back to $null when the libraries are unavailable or the lookup fails.
.PARAMETER Lat
    Decimal latitude (-90 to +90).
.PARAMETER Lon
    Decimal longitude (-180 to +180).
.OUTPUTS
    String in �HH:MM format (e.g. "-08:00", "+05:30"), or $null.
#>
function Get-StandardOffsetFromGps {
    param(
        [Parameter(Mandatory = $true)][double]$Lat,
        [Parameter(Mandatory = $true)][double]$Lon,
        [Parameter(Mandatory = $false)][nullable[DateTime]]$CaptureDate = $null
    )
    if (-not (script:Test-TzLibsAvailable)) { return $null }
    try {
        $ianaId = [GeoTimeZone.TimeZoneLookup]::GetTimeZone($Lat, $Lon).Result
        if ([string]::IsNullOrWhiteSpace($ianaId)) { return $null }
        $winId = [TimeZoneConverter.TZConvert]::IanaToWindows($ianaId)
        $tz = [TimeZoneInfo]::FindSystemTimeZoneById($winId)
        $span = if ($null -ne $CaptureDate) {
            $tz.GetUtcOffset([DateTime]::SpecifyKind([DateTime]$CaptureDate, [DateTimeKind]::Unspecified))
        } else {
            $tz.BaseUtcOffset
        }
        $h = [int][Math]::Truncate($span.TotalHours)
        $m = [Math]::Abs($span.Minutes)
        return '{0}{1:D2}:{2:D2}' -f $(if ($span.TotalMinutes -ge 0) { '+' } else { '-' }), [Math]::Abs($h), $m
    }
    catch {
        Write-Verbose "Get-StandardOffsetFromGps: lookup failed for ($Lat,$Lon): $($_.Exception.Message)"
        return $null
    }
}

function Get-DstAwareOffset {
    <#
    .SYNOPSIS
        Resolves a Windows timezone ID plus a capture date to a DST-aware offset string.
    .DESCRIPTION
        Returns the UTC offset for the given timezone at the provided capture date,
        accounting for daylight saving transitions. Returns $null when the timezone
        ID is invalid or the capture date is missing.
    .PARAMETER TimezoneId
        Windows timezone identifier, e.g. 'Eastern Standard Time'.
    .PARAMETER CaptureDate
        DateTime representing the media capture instant.
    .OUTPUTS
        String in +HH:MM or -HH:MM format, or $null.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$TimezoneId,
        [Parameter(Mandatory = $true)][DateTime]$CaptureDate
    )

    if ([string]::IsNullOrWhiteSpace($TimezoneId)) { return $null }
    try {
        $tz = [TimeZoneInfo]::FindSystemTimeZoneById($TimezoneId)
        $span = $tz.GetUtcOffset([DateTime]::SpecifyKind($CaptureDate, [DateTimeKind]::Unspecified))
        $h = [int][Math]::Truncate($span.TotalHours)
        $m = [Math]::Abs($span.Minutes)
        return '{0}{1:D2}:{2:D2}' -f $(if ($span.TotalMinutes -ge 0) { '+' } else { '-' }), [Math]::Abs($h), $m
    }
    catch {
        Write-Verbose "Get-DstAwareOffset: lookup failed for '$TimezoneId': $($_.Exception.Message)"
        return $null
    }
}

function Get-SourceDefaultOffset {
    <#
    .SYNOPSIS
        Returns a DST-aware default offset for a media source when the source reliably
        strips timezone metadata.
    .DESCRIPTION
        Uses a home timezone ID and capture date to infer the offset for sources that
        typically do not embed timezone offset information. Returns $null for sources
        that are expected to already provide valid offsets.
    .PARAMETER Source
        The originating media source returned by Get-MediaSource.
    .PARAMETER HomeTimezoneId
        Windows timezone identifier used for default offset resolution.
    .PARAMETER CaptureDate
        The capture date used to resolve DST-aware offsets.
    .OUTPUTS
        String in +HH:MM or -HH:MM format, or $null.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $false)][string]$HomeTimezoneId = '',
        [Parameter(Mandatory = $true)][DateTime]$CaptureDate
    )

    if ([string]::IsNullOrWhiteSpace($HomeTimezoneId) -or [string]::IsNullOrWhiteSpace($Source)) {
        return $null
    }

    $sourceDefaults = @('Instagram', 'TikTok', 'Facebook', 'Snapchat', 'Ring', 'Chime', 'CapCut')
    if (-not ($sourceDefaults -contains $Source)) { return $null }

    return Get-DstAwareOffset -TimezoneId $HomeTimezoneId -CaptureDate $CaptureDate
}

<#
.SYNOPSIS
    Determines the canonical UTC offset string for a media record's OffsetTime fields.
.DESCRIPTION
    Applies three rules in priority order:
      1. GPS available  ? standard (non-DST) offset via Get-StandardOffsetFromGps.
      2. No GPS, consensus exists ? the offset shared by 2+ OffsetTime* fields.
      3. No GPS, no consensus ? "+00:00" (Zulu).
    Returns a hashtable: { Offset (string); Source ('GPS'|'Consensus'|'Zulu') }
.PARAMETER Meta
    A PSCustomObject from originalMeta containing GPS and OffsetTime* properties.
.OUTPUTS
    Hashtable { Offset; Source }
#>
function Get-CanonicalOffsetTime {
    <#
    .SYNOPSIS
        Determines the canonical UTC offset string for a media record's OffsetTime fields.
    .DESCRIPTION
        Applies five rules in priority order:
          1. GPS available → DST-aware offset via Get-StandardOffsetFromGps (uses CaptureDate).
          2. Consensus exists → offset shared by 2+ OffsetTime* fields.
          3. NeighborOffset provided → borrow from session-mate (already DST-correct, recorded from real photo).
          4. HomeTimezoneId + MediaSource → DST-aware source default via Get-SourceDefaultOffset.
          5. Zulu (+00:00) fallback.
        Returns a hashtable: { Offset; Source }
    .PARAMETER Meta
        A PSCustomObject from originalMeta containing GPS and OffsetTime* properties.
    .PARAMETER NeighborOffset
        An optional offset value borrowed from a nearby session file.
    .PARAMETER MediaSource
        The originating media source returned by Get-MediaSource.
    .PARAMETER HomeTimezoneId
        Windows timezone identifier used to resolve source-default offsets.
    .PARAMETER CaptureDate
        The capture date used to resolve DST-aware offsets.
    .OUTPUTS
        Hashtable { Offset; Source }
    #>
    param(
        [Parameter(Mandatory = $true)][object]$Meta,
        [Parameter(Mandatory = $false)][string]$NeighborOffset = '',
        [Parameter(Mandatory = $false)][string]$MediaSource = '',
        [Parameter(Mandatory = $false)][string]$HomeTimezoneId = '',
        [Parameter(Mandatory = $false)][nullable[DateTime]]$CaptureDate = $null
    )

    $offsetPattern = [regex]'^[+-]\d{2}:\d{2}$'

    # Rule 1 — GPS (DST-aware when CaptureDate is provided)
    $latRaw = $null; $lonRaw = $null
    foreach ($f in @('GPSLatitude', 'Latitude')) {
        if ($Meta.PSObject.Properties.Name -contains $f -and $null -ne $Meta.$f) { $latRaw = $Meta.$f; break }
    }
    foreach ($f in @('GPSLongitude', 'Longitude')) {
        if ($Meta.PSObject.Properties.Name -contains $f -and $null -ne $Meta.$f) { $lonRaw = $Meta.$f; break }
    }
    if ($latRaw -and $lonRaw) {
        $lat = $null; $lon = $null
        foreach ($pair in @(
            @{ Raw = $latRaw; Ref = 'GPSLatitudeRef';  Result = [ref]$lat },
            @{ Raw = $lonRaw; Ref = 'GPSLongitudeRef'; Result = [ref]$lon })) {
            $raw = [string]$pair.Raw
            $dec = 0.0
            if ([double]::TryParse($raw, [System.Globalization.NumberStyles]::Number,
                    [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dec)) {
                $pair.Result.Value = $dec
            }
            elseif ($raw -match '(\d+)\s+deg\s+(\d+)[''`]\s+(\d+(?:\.\d+)?)"?\s*([NSEW])') {
                $pair.Result.Value = [double]$Matches[1] + [double]$Matches[2] / 60.0 + [double]$Matches[3] / 3600.0
                if ($Matches[4] -eq 'S' -or $Matches[4] -eq 'W') { $pair.Result.Value = -$pair.Result.Value }
            }
            elseif ($raw -match '^(\d+(?:\.\d+)?)\s*([NSEW])$') {
                $pair.Result.Value = [double]$Matches[1]
                if ($Matches[2] -eq 'S' -or $Matches[2] -eq 'W') { $pair.Result.Value = -$pair.Result.Value }
            }
        }
        if ($null -ne $lat -and $null -ne $lon) {
            $latRef = if ($Meta.PSObject.Properties.Name -contains 'GPSLatitudeRef') { $Meta.GPSLatitudeRef } else { $null }
            $lonRef = if ($Meta.PSObject.Properties.Name -contains 'GPSLongitudeRef') { $Meta.GPSLongitudeRef } else { $null }
            if ($latRef -match '^S' -and $lat -gt 0) { $lat = -$lat }
            if ($lonRef -match '^W' -and $lon -gt 0) { $lon = -$lon }
            $gpsOffset = Get-StandardOffsetFromGps -Lat $lat -Lon $lon -CaptureDate $CaptureDate
            if ($gpsOffset) { return @{ Offset = $gpsOffset; Source = 'GPS' } }
        }
    }

    # Rule 2 — consensus among existing OffsetTime* fields
    $candidates = @()
    foreach ($field in @('OffsetTime', 'OffsetTimeOriginal', 'OffsetTimeDigitized')) {
        $val = if ($Meta.PSObject.Properties.Name -contains $field) { "$($Meta.$field)".Trim('"').Trim() } else { $null }
        if ($val -and $offsetPattern.IsMatch($val)) { $candidates += $val }
    }
    if ($candidates.Count -ge 2) {
        $groups = $candidates | Group-Object | Sort-Object Count -Descending
        if ($groups[0].Count -ge 2) { return @{ Offset = $groups[0].Name; Source = 'Consensus' } }
    }
    elseif ($candidates.Count -eq 1) {
        return @{ Offset = $candidates[0]; Source = 'Consensus' }
    }

    # Rule 3 — neighbor file in same session (offset is already DST-correct — taken at the same time)
    if (-not [string]::IsNullOrWhiteSpace($NeighborOffset) -and $offsetPattern.IsMatch($NeighborOffset)) {
        return @{ Offset = $NeighborOffset; Source = 'Neighbor' }
    }

    # Rule 4 — source-based default, resolved DST-aware against capture date
    if (-not [string]::IsNullOrWhiteSpace($MediaSource) -and -not [string]::IsNullOrWhiteSpace($HomeTimezoneId) -and $null -ne $CaptureDate) {
        $sourceOff = Get-SourceDefaultOffset -Source $MediaSource -HomeTimezoneId $HomeTimezoneId -CaptureDate $CaptureDate
        if ($sourceOff) { return @{ Offset = $sourceOff; Source = 'SourceDefault' } }
    }

    # Rule 5 — Zulu
    return @{ Offset = '+00:00'; Source = 'Zulu' }
}

function New-MediaFileName {
    [CmdletBinding(SupportsShouldProcess = $true)]
    <#
    .SYNOPSIS
        Produces the canonical base name (without extension) for a renamed media file.
        Format: PREFIX_YYYY-MM-DD_SEQ  (e.g. SNAP_IMG_2024-01-15_001)
    .PARAMETER Prefix
        Filename prefix, e.g. 'SNAP_IMG', 'VID', 'LIVE'.
    .PARAMETER DateString
        Date portion formatted as 'yyyy-MM-dd'.
    .PARAMETER Sequence
        Per-date sequence counter (starts at 1).
    .PARAMETER SeqDigits
        Minimum digit width for the sequence field. Default 3.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Prefix,
        [Parameter(Mandatory = $true)][string]$DateString,
        [Parameter(Mandatory = $true)][int]$Sequence,
        [Parameter(Mandatory = $false)][int]$SeqDigits = 3
    )
    $name = "${Prefix}_${DateString}_$($Sequence.ToString("D$SeqDigits"))"
    if ($PSCmdlet.ShouldProcess($name, 'Generate media file name')) {
        return $name
    }
    return $null
}

# ---------------------------------------------------------------------------
# Find-OrphanedLivePhotoPairsByMeta
#   Detects Live Photo image/video pairs from records not already matched by
#   Get-LivePhotoPairs (UUID fallback).  Matches by:
#     Pass A: ContentIdentifier (UUID)
#     Pass B: date proximity (=5 s, same directory)
#   Moved here from Rename-Files.ps1.
#
# Parameters:
#   AllFiles      � all batch file records
#   AlreadyPaired � hashtable of resolvedPath ? $true for already-claimed files
#
# Returns: array of [PSCustomObject]@{ Image; Video; MatchedBy = 'StillImageTime' }
# ---------------------------------------------------------------------------
function Find-OrphanedLivePhotoPairsByMeta {
    param(
        [object[]]$AllFiles,
        [hashtable]$AlreadyPaired
    )

    $imageExtSet = Get-ImageExtensionPattern

    $orphanedVideos = [System.Collections.ArrayList]::new()
    $unpairedImages = [System.Collections.ArrayList]::new()
    $unpairedImgByUUID = @{}

    foreach ($r in $AllFiles) {
        $path = $r.resolvedPath
        if (-not $path -or $AlreadyPaired.ContainsKey($path)) { continue }
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $ext = [System.IO.Path]::GetExtension($path)
        if ($imageExtSet.IsMatch($ext)) {
            [void]$unpairedImages.Add($r)
            if ($r.originalMeta -and $r.originalMeta.PSObject.Properties.Name -contains 'ContentIdentifier') {
                $uuid = $r.originalMeta.ContentIdentifier -as [string]
                if (-not [string]::IsNullOrWhiteSpace($uuid)) {
                    if (-not $unpairedImgByUUID.ContainsKey($uuid)) { $unpairedImgByUUID[$uuid] = [System.Collections.ArrayList]::new() }
                    [void]$unpairedImgByUUID[$uuid].Add($r)
                }
            }
        }
        elseif ($ext -ieq '.mov') {
            # StillImageTime is written exclusively by Apple to Live Photo video components.
            if ($r.originalMeta -and $r.originalMeta.PSObject.Properties.Name -contains 'StillImageTime') {
                [void]$orphanedVideos.Add($r)
            }
        }
    }

    if ($orphanedVideos.Count -eq 0) { return @() }

    $foundPairs = [System.Collections.ArrayList]::new()
    $claimedHere = @{}

    foreach ($vidRec in $orphanedVideos) {
        if ($claimedHere.ContainsKey($vidRec.resolvedPath)) { continue }
        $imgRec = $null

        # --- Pass A: ContentIdentifier (UUID) matching ---
        if ($vidRec.originalMeta -and $vidRec.originalMeta.PSObject.Properties.Name -contains 'ContentIdentifier') {
            $uuid = $vidRec.originalMeta.ContentIdentifier -as [string]
            if (-not [string]::IsNullOrWhiteSpace($uuid) -and $unpairedImgByUUID.ContainsKey($uuid)) {
                $candidates = @($unpairedImgByUUID[$uuid] | Where-Object { -not $claimedHere.ContainsKey($_.resolvedPath) })
                $vidDir = [System.IO.Path]::GetDirectoryName($vidRec.resolvedPath)
                # Prefer same-directory; accept cross-directory only when exactly one candidate remains.
                $sameDirCandidates = @($candidates | Where-Object { [System.IO.Path]::GetDirectoryName($_.resolvedPath) -eq $vidDir })
                if ($sameDirCandidates.Count -eq 1) {
                    $imgRec = $sameDirCandidates[0]
                }
                elseif ($sameDirCandidates.Count -eq 0 -and $candidates.Count -eq 1) {
                    $imgRec = $candidates[0]
                }
            }
        }

        # --- Pass B: date-proximity fallback (=5 s, same directory) ---
        if (-not $imgRec -and $vidRec.metaDate) {
            $vidDate = $null
            $vidDate = ConvertFrom-ExifDateString -DateString $vidRec.metaDate -Fallback $null
            if ($vidDate) {
                $vidDir = [System.IO.Path]::GetDirectoryName($vidRec.resolvedPath)
                $nearby = [System.Collections.ArrayList]::new()
                foreach ($candidate in $unpairedImages) {
                    if ($claimedHere.ContainsKey($candidate.resolvedPath)) { continue }
                    if (-not $candidate.metaDate) { continue }
                    if ([System.IO.Path]::GetDirectoryName($candidate.resolvedPath) -ne $vidDir) { continue }
                    $candDate = $null
                    $candDate = ConvertFrom-ExifDateString -DateString $candidate.metaDate -Fallback $null
                    if ($candDate -and [math]::Abs(($candDate - $vidDate).TotalSeconds) -le 5) {
                        [void]$nearby.Add($candidate)
                    }
                }
                if ($nearby.Count -eq 1) { $imgRec = $nearby[0] }
            }
        }

        if ($imgRec) {
            [void]$foundPairs.Add([PSCustomObject]@{ Image = $imgRec; Video = $vidRec; MatchedBy = 'StillImageTime' })
            $claimedHere[$imgRec.resolvedPath] = $true
            $claimedHere[$vidRec.resolvedPath] = $true
        }
    }

    return $foundPairs.ToArray()
}



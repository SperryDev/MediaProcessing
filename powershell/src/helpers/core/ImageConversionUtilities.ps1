<#
.SYNOPSIS
    Helpers for still-image conversion operations.
.DESCRIPTION
    Error-reason parsers and conversion-target selector used by Convert-StillMedia.
    Defined here so they can be unit-tested independently of the entry-point function.
#>

function Get-MagickFailureReason {
    param([string[]]$Output)
    if (-not $Output) { return 'unknown error (no output)' }
    $patterns = @(
        @{ Re = 'no decode delegate'; Msg = 'unsupported input format (no decode delegate)' },
        @{ Re = 'unable to open image'; Msg = 'could not open input file' },
        @{ Re = 'no images defined'; Msg = 'magick produced no output image' },
        @{ Re = 'insufficient image data'; Msg = 'truncated or corrupt input' },
        @{ Re = 'corrupt image'; Msg = 'corrupt image data' },
        @{ Re = 'unable to write to file'; Msg = 'could not write output file' },
        @{ Re = 'no such file'; Msg = 'input file not found' },
        @{ Re = 'permission denied'; Msg = 'permission denied' }
    )
    $text = $Output -join "`n"
    foreach ($p in $patterns) {
        if ($text -imatch $p.Re) { return $p.Msg }
    }
    $errorLine = ($Output | Where-Object { $_ -match '(?i)(error|fail|unable|corrupt|invalid)' } | Select-Object -Last 1)
    if ($errorLine) { return $errorLine.Trim() }
    return ($Output | Where-Object { $_ -ne '' } | Select-Object -Last 1)?.Trim() ?? 'unknown error'
}

function Get-RawTherapeeFailureReason {
    param([string[]]$Output)
    if (-not $Output) { return 'unknown error (no output)' }
    $patterns = @(
        @{ Re = 'No such file'; Msg = 'input file not found' },
        @{ Re = 'cannot open'; Msg = 'could not open input file' },
        @{ Re = 'unsupported'; Msg = 'unsupported RAW format' },
        @{ Re = 'error reading'; Msg = 'error reading RAW file' },
        @{ Re = 'Permission denied'; Msg = 'permission denied' },
        @{ Re = 'cannot write'; Msg = 'could not write output file' },
        @{ Re = 'out of memory'; Msg = 'out of memory' }
    )
    $text = $Output -join "`n"
    foreach ($p in $patterns) {
        if ($text -imatch $p.Re) { return $p.Msg }
    }
    $errorLine = ($Output | Where-Object { $_ -match '(?i)(error|fail|unable|corrupt|invalid|cannot)' } | Select-Object -Last 1)
    if ($errorLine) { return $errorLine.Trim() }
    return ($Output | Where-Object { $_ -ne '' } | Select-Object -Last 1)?.Trim() ?? 'unknown error'
}


function Get-StillMediaConversionTarget {
    <#
    .SYNOPSIS
        Returns conversion metadata for a given image extension, or $null if the file should be skipped.
    #>
    param(
        [string]$Extension,
        [bool]$SkipJpegReencode,
        [bool]$SkipWebPReencode,
        [bool]$SkipPngReencode,
        [bool]$SkipBmpReencode,
        [bool]$SkipTiffReencode,
        [bool]$SkipRawConvert,
        [bool]$SkipHeicConvert,
        [bool]$MagickAvailable,
        [bool]$FFmpegAvailable,
        [bool]$RawTherapeeAvailable,
        [bool]$CjxlAvailable,
        [int]$RawJpegQuality = 90,
        [string]$CaptureMode = 'standard'
    )
    # Reserved params for future codec branches (JPEG XL via cjxl)
    $null = $FFmpegAvailable, $CjxlAvailable
    $ext = $Extension.ToLowerInvariant().TrimStart('.')
    switch ($ext) {
        { $_ -in 'jpg', 'jpeg' } {
            if ($SkipJpegReencode) { return $null }
            if (-not $MagickAvailable) { return $null }
            return [PSCustomObject]@{
                OutputExtension  = 'jpg'
                Tool             = 'magick'
                FormatGroup      = 'jpeg'
                IsFormatChange   = $false
                OriginalEncoding = [PSCustomObject]@{ Format = 'JPEG'; Extension = ".$ext"; Lossless = $false }
                NewEncoding      = [PSCustomObject]@{ Format = 'JPEG'; Extension = '.jpg'; Quality = $null; Lossless = $false; Tool = 'ImageMagick' }
            }
        }
        'webp' {
            if ($SkipWebPReencode) { return $null }
            if (-not $MagickAvailable) { return $null }
            return [PSCustomObject]@{
                OutputExtension  = 'webp'
                Tool             = 'magick'
                FormatGroup      = 'webp'
                IsFormatChange   = $false
                OriginalEncoding = [PSCustomObject]@{ Format = 'WebP'; Extension = '.webp'; Lossless = $null }
                NewEncoding      = [PSCustomObject]@{ Format = 'WebP'; Extension = '.webp'; Quality = $null; Lossless = $null; Tool = 'ImageMagick' }
            }
        }
        'png' {
            if ($SkipPngReencode) { return $null }
            if (-not $MagickAvailable) { return $null }
            return [PSCustomObject]@{
                OutputExtension  = 'png'
                Tool             = 'magick'
                FormatGroup      = 'png'
                IsFormatChange   = $false
                OriginalEncoding = [PSCustomObject]@{ Format = 'PNG'; Extension = '.png'; Lossless = $true }
                NewEncoding      = [PSCustomObject]@{ Format = 'PNG'; Extension = '.png'; Quality = $null; Lossless = $true; Tool = 'ImageMagick' }
            }
        }
        { $_ -in 'heic', 'heif' } {
            # HEIC/HEIF still images are converted to JPEG by default.
            # Skip only ProRAW and HDR HEIC variants, which should remain unchanged.
            if ($CaptureMode -in @('proraw', 'hdr')) { return $null }
            if ($SkipHeicConvert) { return $null }
            if (-not $MagickAvailable) { return $null }
            return [PSCustomObject]@{
                OutputExtension  = 'jpg'
                Tool             = 'magick'
                FormatGroup      = 'jpeg'
                IsFormatChange   = $true
                OriginalEncoding = [PSCustomObject]@{ Format = $ext.ToUpper(); Extension = ".$ext"; Lossless = $false }
                NewEncoding      = [PSCustomObject]@{ Format = 'JPEG'; Extension = '.jpg'; Quality = $null; Lossless = $false; Tool = 'ImageMagick' }
            }
        }
        'bmp' {
            if ($SkipBmpReencode) { return $null }
            if (-not $MagickAvailable) { return $null }
            return [PSCustomObject]@{
                OutputExtension  = 'png'
                Tool             = 'magick'
                FormatGroup      = 'bmp'
                IsFormatChange   = $true
                OriginalEncoding = [PSCustomObject]@{ Format = 'BMP'; Extension = '.bmp'; Lossless = $true }
                NewEncoding      = [PSCustomObject]@{ Format = 'PNG'; Extension = '.png'; Quality = $null; Lossless = $true; Tool = 'ImageMagick' }
            }
        }
        { $_ -in 'tiff', 'tif' } {
            if ($SkipTiffReencode) { return $null }
            if (-not $MagickAvailable) { return $null }
            return [PSCustomObject]@{
                OutputExtension  = $ext
                Tool             = 'magick'
                FormatGroup      = 'tiff'
                IsFormatChange   = $false
                OriginalEncoding = [PSCustomObject]@{ Format = 'TIFF'; Extension = ".$ext"; Lossless = $true }
                NewEncoding      = [PSCustomObject]@{ Format = 'TIFF'; Extension = ".$ext"; Quality = $null; Lossless = $true; Tool = 'ImageMagick' }
            }
        }
        { $_ -in 'cr2', 'cr3', 'nef', 'arw', 'dng', 'raf', 'orf', 'rw2', 'pef', 'srw' } {
            if ($SkipRawConvert) { return $null }
            if (-not $RawTherapeeAvailable) { return $null }
            return [PSCustomObject]@{
                OutputExtension  = 'jpg'
                Tool             = 'rawtherapee-cli'
                FormatGroup      = 'raw'
                IsFormatChange   = $true
                RawJpegQuality   = $RawJpegQuality
                OriginalEncoding = [PSCustomObject]@{ Format = $ext.ToUpper(); Extension = ".$ext"; Lossless = $true }
                NewEncoding      = [PSCustomObject]@{ Format = 'JPEG'; Extension = '.jpg'; Quality = "j$RawJpegQuality"; Lossless = $false; Tool = 'RawTherapee' }
            }
        }
        default { return $null }  # anything else: skip
    }
}

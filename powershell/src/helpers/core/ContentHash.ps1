<#
.SYNOPSIS
    Shared content-hashing helpers for deduplication.

.DESCRIPTION
    Provides two functions used by any script that needs to compare media files
    by content rather than by raw bytes:

      Get-PreferredHashAlgorithm — picks SHA256 or SHA1 based on available RAM.
      Get-ContentHash            — strips EXIF metadata via exiftool before
                                   hashing so two copies of the same photo that
                                   differ only in metadata hash identically.

    Both functions are intentionally NOT script:-scoped so they are accessible
    to all scripts dot-sourced by MediaProcessing.psm1.
#>

# ---------------------------------------------------------------------------
# Get-PreferredHashAlgorithm
# ---------------------------------------------------------------------------
function Get-PreferredHashAlgorithm {
    <#
    Returns 'SHA256' when the machine has >= 2 GB of free physical memory,
    'SHA1' otherwise (faster and less memory-intensive).
    #>
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
        if ($os -and ($os.FreePhysicalMemory -lt 2097152)) { return 'SHA1' }
    }
    catch { Write-Verbose "Get-PreferredHashAlgorithm: CimInstance query failed, defaulting to SHA256: $($_.Exception.Message)" }
    return 'SHA256'
}

# ---------------------------------------------------------------------------
# Get-ContentHash
# ---------------------------------------------------------------------------
function Get-ContentHash {
    <#
    .SYNOPSIS
        Computes a metadata-stripped content hash for a media file.

    .DESCRIPTION
        Uses exiftool to write a copy of the file with all metadata removed to a
        temp path, then hashes that stripped copy.  If exiftool is unavailable or
        fails, falls back to hashing the original file (metadata included).
        Always cleans up the temp file in a finally block.

    .PARAMETER FilePath
        Full path to the file to hash.

    .PARAMETER Algorithm
        Hash algorithm to use — 'SHA256' or 'SHA1'. Use Get-PreferredHashAlgorithm
        to pick automatically based on available memory.

    .OUTPUTS
        Hash string (hex), or $null on error.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$Algorithm
    )
    $tmp = [System.IO.Path]::Combine(
        $env:TEMP,
        "dedup_${PID}_$([System.IO.Path]::GetRandomFileName())"
    )
    try {
        # Strip metadata to a temp copy for content-only hashing.
        # Falls back to the original file if exiftool is unavailable or fails.
        try { $null = Invoke-ExifTool -all= -o $tmp $FilePath 2>&1 } catch { Write-Verbose "Get-ContentHash: exiftool strip failed, hashing original: $($_.Exception.Message)" }
        $src = if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $tmp)) { $tmp } else { $FilePath }
        $result = Get-FileHash -LiteralPath $src -Algorithm $Algorithm -ErrorAction Stop
        return $result.Hash
    }
    catch { return $null }
    finally {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------------------------------------------------------------------------
# Get-ContentHashBatch
# ---------------------------------------------------------------------------
function Get-ContentHashBatch {
    <#
    .SYNOPSIS
        Computes metadata-stripped content hashes for multiple files.

    .DESCRIPTION
        Uses a single exiftool invocation to strip metadata from all provided
        files into temp copies, then hashes each stripped file in-process.
        If exiftool is unavailable or strip output is missing for a file,
        falls back to hashing the original file for that entry.

    .PARAMETER FilePaths
        File paths to hash.

    .PARAMETER Algorithm
        Hash algorithm to use — 'SHA256' or 'SHA1'.

    .OUTPUTS
        Hashtable mapping input path -> hash string (or $null on error).
    #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$FilePaths,
        [Parameter(Mandatory = $true)][string]$Algorithm
    )

    $hashByPath = @{}
    if (-not $FilePaths -or $FilePaths.Count -eq 0) { return $hashByPath }

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $pathsToProcess = [System.Collections.ArrayList]::new()
    foreach ($path in $FilePaths) {
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        if (-not (Test-Path -LiteralPath $path)) {
            $hashByPath[$path] = $null
            continue
        }
        $resolved = (Resolve-Path -LiteralPath $path).Path
        if ($seen.Add($resolved)) {
            [void]$pathsToProcess.Add($resolved)
        }
    }

    if ($pathsToProcess.Count -eq 0) { return $hashByPath }

    $tempRoot = Join-Path -Path $env:TEMP -ChildPath ("dedup_batch_{0}_{1}" -f $PID, [guid]::NewGuid().ToString('N'))
    $argFile = Join-Path -Path $tempRoot -ChildPath 'exiftool-strip-args.txt'
    $stripTargets = @{}
    $stripSucceeded = $false

    try {
        $null = New-Item -Path $tempRoot -ItemType Directory -Force

        $argLines = [System.Collections.ArrayList]::new()
        $idx = 0
        foreach ($resolvedPath in $pathsToProcess) {
            $ext = [System.IO.Path]::GetExtension($resolvedPath)
            $outPath = Join-Path -Path $tempRoot -ChildPath ("strip_{0:D8}{1}" -f $idx, $ext)
            $stripTargets[$resolvedPath] = $outPath

            [void]$argLines.Add('-all=')
            [void]$argLines.Add('-o')
            [void]$argLines.Add($outPath)
            [void]$argLines.Add($resolvedPath)
            $idx++
        }

        Set-Content -LiteralPath $argFile -Value $argLines -Encoding utf8

        try {
            $null = Invoke-ExifTool '-@', $argFile 2>&1
            $stripSucceeded = ($LASTEXITCODE -eq 0)
        }
        catch {
            Write-Verbose "Get-ContentHashBatch: exiftool strip failed, hashing originals: $($_.Exception.Message)"
            $stripSucceeded = $false
        }

        foreach ($resolvedPath in $pathsToProcess) {
            $stripPath = $stripTargets[$resolvedPath]
            $hashSource = if ($stripSucceeded -and (Test-Path -LiteralPath $stripPath)) { $stripPath } else { $resolvedPath }
            try {
                $hashByPath[$resolvedPath] = (Get-FileHash -LiteralPath $hashSource -Algorithm $Algorithm -ErrorAction Stop).Hash
            }
            catch {
                $hashByPath[$resolvedPath] = $null
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    return $hashByPath
}

function Initialize-PHashLibrary {
    [CmdletBinding()]
    param()

    if ($script:PHashInitialized) { return [bool]$script:PHashAvailable }
    $script:PHashInitialized = $true
    $script:PHashAvailable = $false

    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        $script:PHashAvailable = $true

        $size = 32
        $pi = [math]::PI
        $lut = [double[]]::new($size * $size)
        for ($u = 0; $u -lt $size; $u++) {
            for ($x = 0; $x -lt $size; $x++) {
                $lut[$u * $size + $x] = [math]::Cos(((2 * $x + 1) * $u * $pi) / (2.0 * $size))
            }
        }
        $script:DctCosLUT = $lut
        Initialize-PHashNativeAccelerator
    }
    catch {
        Write-Verbose "Initialize-PHashLibrary: System.Drawing unavailable; pHash disabled: $($_.Exception.Message)"
    }

    return $script:PHashAvailable
}

$script:PHashNativeCs = @'
using System;
using System.Runtime.CompilerServices;

public static class PHashAccelerator
{
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static unsafe ulong ComputeDctHash(
        byte[] pixels, int stride, int size, int smallSize, double[] lut)
    {
        double[] pFlat = new double[size * size];
        fixed (byte* p = pixels)
        fixed (double* pf = pFlat)
        {
            for (int y = 0; y < size; y++)
            {
                byte* row = p + y * stride;
                for (int x = 0; x < size; x++)
                {
                    byte* px = row + x * 4;
                    pf[x * size + y] = px[2] * 0.299 + px[1] * 0.587 + px[0] * 0.114;
                }
            }
        }

        double sqrt2inv = 1.0 / Math.Sqrt(2.0);

        double[] tFlat = new double[size * size];
        fixed (double* pf = pFlat)
        fixed (double* tf = tFlat)
        fixed (double* l = lut)
        {
            for (int u = 0; u < size; u++)
            {
                double cu = (u == 0) ? sqrt2inv : 1.0;
                double* lu = l + u * size;
                double* tu = tf + u * size;
                for (int y = 0; y < size; y++)
                {
                    double s = 0.0;
                    for (int x = 0; x < size; x++)
                        s += pf[x * size + y] * lu[x];
                    tu[y] = cu * s;
                }
            }
        }

        double[] dct = new double[size * size];
        fixed (double* tf = tFlat)
        fixed (double* df = dct)
        fixed (double* l = lut)
        {
            for (int u = 0; u < size; u++)
            {
                double* tu = tf + u * size;
                double* du = df + u * size;
                for (int v = 0; v < size; v++)
                {
                    double cv = (v == 0) ? sqrt2inv : 1.0;
                    double* lv = l + v * size;
                    double s = 0.0;
                    for (int y = 0; y < size; y++)
                        s += tu[y] * lv[y];
                    du[v] = 0.25 * cv * s;
                }
            }
        }

        int count = smallSize * smallSize - 1;
        double[] values = new double[count];
        int idx = 0;
        for (int u = 0; u < smallSize; u++)
            for (int v = 0; v < smallSize; v++)
                if (u != 0 || v != 0)
                    values[idx++] = dct[u * size + v];

        Array.Sort(values);
        double median = values[count / 2];

        ulong hash = 0;
        int bit = 0;
        for (int u = 0; u < smallSize; u++)
            for (int v = 0; v < smallSize; v++)
                if (u != 0 || v != 0)
                {
                    if (dct[u * size + v] > median)
                        hash |= (1UL << bit);
                    bit++;
                }

        return hash;
    }
}
'@

function Initialize-PHashNativeAccelerator {
    [CmdletBinding()]
    param()

    if ($script:PHashNativeInitialized) { return }
    $script:PHashNativeInitialized = $true
    $script:PHashNativeAvailable = $false

    try {
        Add-Type -Language CSharp -CompilerOptions '/unsafe' -TypeDefinition $script:PHashNativeCs -ErrorAction Stop

        $script:PHashNativeAvailable = $true
    }
    catch {
        Write-Verbose "Initialize-PHashNativeAccelerator: C# compile failed, using PowerShell fallback: $($_.Exception.Message)"
    }
}

function Get-HammingDistance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][ulong]$HashA,
        [Parameter(Mandatory=$true)][ulong]$HashB
    )

    $xor = [ulong]($HashA -bxor $HashB)
    $count = 0
    while ($xor -ne 0UL) {
        $xor = $xor -band ($xor - 1UL)
        $count++
    }
    return $count
}

function Get-PerceptualHashFallback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][byte[]]$PixelBytes,
        [Parameter(Mandatory = $true)][int]$Stride,
        [Parameter(Mandatory = $true)][int]$Size,
        [Parameter(Mandatory = $true)][int]$SmallSize,
        [Parameter(Mandatory = $true)][double[]]$Lut
    )

    $pFlat = [double[]]::new($Size * $Size)
    for ($y = 0; $y -lt $Size; $y++) {
        $row = $y * $Stride
        for ($x = 0; $x -lt $Size; $x++) {
            $px = $row + ($x * 4)
            $pFlat[$x * $Size + $y] = ($PixelBytes[$px + 2] * 0.299) + ($PixelBytes[$px + 1] * 0.587) + ($PixelBytes[$px] * 0.114)
        }
    }

    $sqrt2inv = 1.0 / [math]::Sqrt(2.0)

    $tFlat = [double[]]::new($Size * $Size)
    for ($u = 0; $u -lt $Size; $u++) {
        $cu = if ($u -eq 0) { $sqrt2inv } else { 1.0 }
        $luBase = $u * $Size
        $tuBase = $u * $Size
        for ($y = 0; $y -lt $Size; $y++) {
            $s = 0.0
            for ($x = 0; $x -lt $Size; $x++) {
                $s += $pFlat[$x * $Size + $y] * $Lut[$luBase + $x]
            }
            $tFlat[$tuBase + $y] = $cu * $s
        }
    }

    $dct = [double[]]::new($Size * $Size)
    for ($u = 0; $u -lt $Size; $u++) {
        $tuBase = $u * $Size
        for ($v = 0; $v -lt $Size; $v++) {
            $cv = if ($v -eq 0) { $sqrt2inv } else { 1.0 }
            $lvBase = $v * $Size
            $s = 0.0
            for ($y = 0; $y -lt $Size; $y++) {
                $s += $tFlat[$tuBase + $y] * $Lut[$lvBase + $y]
            }
            $dct[$u * $Size + $v] = 0.25 * $cv * $s
        }
    }

    $count = ($SmallSize * $SmallSize) - 1
    $values = [double[]]::new($count)
    $idx = 0
    for ($u = 0; $u -lt $SmallSize; $u++) {
        for ($v = 0; $v -lt $SmallSize; $v++) {
            if ($u -ne 0 -or $v -ne 0) {
                $values[$idx] = $dct[$u * $Size + $v]
                $idx++
            }
        }
    }

    [System.Array]::Sort($values)
    $median = $values[[int]($count / 2)]

    $hash = [ulong]0
    $bit = 0
    for ($u = 0; $u -lt $SmallSize; $u++) {
        for ($v = 0; $v -lt $SmallSize; $v++) {
            if ($u -ne 0 -or $v -ne 0) {
                if ($dct[$u * $Size + $v] -gt $median) {
                    $hash = $hash -bor ([ulong]1 -shl $bit)
                }
                $bit++
            }
        }
    }

    return $hash
}

function Get-PerceptualHash {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$FilePath,
        [Parameter(Mandatory=$false)][object]$Image,
        [Parameter(Mandatory=$false)][int]$Size = 32,
        [Parameter(Mandatory=$false)][int]$SmallSize = 8,
        [Parameter(Mandatory=$false)][int]$Rotate = 0
    )

    if (-not (Test-Path -LiteralPath $FilePath)) { throw "File not found: $FilePath" }
    if (-not $script:PHashInitialized) { Initialize-PHashLibrary | Out-Null }
    if (-not $script:PHashAvailable) { throw 'pHash library unavailable (System.Drawing load failed)' }

    $ownedImage = $null
    $bitmap = $null
    $graphics = $null
    try {
        $imageToUse = if ($null -ne $Image) { $Image } else {
            $ownedImage = [System.Drawing.Image]::FromFile($FilePath)
            $ownedImage
        }
        $image = $imageToUse
        if ($Rotate -ne 0) {
            switch ($Rotate) {
                90  { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone) }
                180 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate180FlipNone) }
                270 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate270FlipNone) }
                default { throw "Unsupported rotation angle: $Rotate" }
            }
        }

        $bitmap = New-Object System.Drawing.Bitmap $Size, $Size
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.DrawImage($image, 0, 0, $Size, $Size)

        $lut = $script:DctCosLUT
        $sqrt2inv = 1.0 / [math]::Sqrt(2.0)

        # Bulk-read all pixels via LockBits — avoids 1,024 GetPixel() GDI round-trips.
        $rect = [System.Drawing.Rectangle]::new(0, 0, $Size, $Size)
        $bmpData = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $byteCount = [math]::Abs($bmpData.Stride) * $Size
        $pixelBytes = [byte[]]::new($byteCount)
        [System.Runtime.InteropServices.Marshal]::Copy($bmpData.Scan0, $pixelBytes, 0, $byteCount)
        $bitmap.UnlockBits($bmpData)
        $stride = [math]::Abs($bmpData.Stride)

        $nativeType = 'PHashAccelerator' -as [type]
        if ($null -ne $nativeType) {
            try {
                return [ulong][PHashAccelerator]::ComputeDctHash($pixelBytes, $stride, $Size, $SmallSize, $script:DctCosLUT)
            }
            catch {
                Write-Verbose "Get-PerceptualHash native path failed; using PowerShell fallback: $($_.Exception.Message)"
            }
        }

        return Get-PerceptualHashFallback -PixelBytes $pixelBytes -Stride $stride -Size $Size -SmallSize $SmallSize -Lut $script:DctCosLUT
    }
    catch {
        Write-Verbose "Get-PerceptualHash failed for '$FilePath': $($_.Exception.Message)"
        return $null
    }
    finally {
        if ($null -ne $graphics) { $graphics.Dispose() }
        if ($null -ne $bitmap) { $bitmap.Dispose() }
        if ($null -ne $ownedImage) { $ownedImage.Dispose() }
    }
}

function Get-ColorHistogramCorrelation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][double[]]$VectorA,
        [Parameter(Mandatory = $false)][double[]]$VectorB,
        [Parameter(Mandatory = $false)][string]$FilePathA,
        [Parameter(Mandatory = $false)][string]$FilePathB,
        [Parameter(Mandatory = $false)][int]$Size = 32
    )

    if (-not $script:PHashInitialized) { Initialize-PHashLibrary | Out-Null }
    if (-not $script:PHashAvailable) { return 0.0 }

    try {
        if ($VectorA -and $VectorB) {
            $histA = $VectorA
            $histB = $VectorB
        }
        else {
            if (-not $FilePathA -or -not $FilePathB) { return 0.0 }
            $histA = Get-ColorHistogramVector -FilePath $FilePathA -Size $Size
            $histB = Get-ColorHistogramVector -FilePath $FilePathB -Size $Size
        }

        if (-not $histA -or -not $histB) { return 0.0 }

        $dot = 0.0
        $normA = 0.0
        $normB = 0.0
        for ($i = 0; $i -lt $histA.Length; $i++) {
            $dot += $histA[$i] * $histB[$i]
            $normA += $histA[$i] * $histA[$i]
            $normB += $histB[$i] * $histB[$i]
        }
        if ($normA -eq 0 -or $normB -eq 0) { return 0.0 }

        return $dot / ([math]::Sqrt($normA) * [math]::Sqrt($normB))
    }
    catch {
        Write-Verbose "Get-ColorHistogramCorrelation failed: $($_.Exception.Message)"
        return 0.0
    }
}

function Get-ColorHistogramVector {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $false)][int]$Size = 32
    )

    if (-not (Test-Path -LiteralPath $FilePath)) { return $null }
    $image = $null
    $bitmap = $null
    $graphics = $null
    try {
        $image = [System.Drawing.Image]::FromFile($FilePath)
        $bitmap = New-Object System.Drawing.Bitmap $Size, $Size
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.DrawImage($image, 0, 0, $Size, $Size)

        $rect = [System.Drawing.Rectangle]::new(0, 0, $Size, $Size)
        $bmpData = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $byteCount = [math]::Abs($bmpData.Stride) * $Size
        $pixelBytes = [byte[]]::new($byteCount)
        [System.Runtime.InteropServices.Marshal]::Copy($bmpData.Scan0, $pixelBytes, 0, $byteCount)
        $bitmap.UnlockBits($bmpData)

        $vector = New-Object double[](64)
        $stride = [math]::Abs($bmpData.Stride)
        for ($y = 0; $y -lt $Size; $y++) {
            $rowOff = $y * $stride
            for ($x = 0; $x -lt $Size; $x++) {
                $pixOff = $rowOff + $x * 4
                $rBin = [math]::Min(3, $pixelBytes[$pixOff + 2] -shr 6)
                $gBin = [math]::Min(3, $pixelBytes[$pixOff + 1] -shr 6)
                $bBin = [math]::Min(3, $pixelBytes[$pixOff]     -shr 6)
                $vector[($rBin * 16) + ($gBin * 4) + $bBin] += 1.0
            }
        }

        $total = 0.0
        foreach ($value in $vector) { $total += $value }
        if ($total -gt 0) {
            for ($i = 0; $i -lt $vector.Length; $i++) { $vector[$i] /= $total }
        }
        return $vector
    }
    catch {
        Write-Verbose "Get-ColorHistogramVector failed for '$FilePath': $($_.Exception.Message)"
        return $null
    }
    finally {
        if ($null -ne $graphics) { $graphics.Dispose() }
        if ($null -ne $bitmap) { $bitmap.Dispose() }
        if ($null -ne $image) { $image.Dispose() }
    }
}

function Get-RecordFormatRank {
    param([Parameter(Mandatory=$true)][object]$Record)

    $ext = $null
    if ($Record -and ($Record.PSObject.Properties.Match('originalFileName').Count -gt 0) -and $Record.originalFileName) {
        $ext = [System.IO.Path]::GetExtension([string]$Record.originalFileName)
    }
    elseif ($Record -and ($Record.PSObject.Properties.Match('FileTypeExtension').Count -gt 0) -and $Record.FileTypeExtension) {
        $ext = [string]$Record.FileTypeExtension
    }

    if (-not $ext) { return 5 }
    if ($ext.StartsWith('.')) { $ext = $ext.Substring(1) }
    switch ($ext.ToLowerInvariant()) {
        'raw'  { return 0 }
        'dng'  { return 0 }
        'tif'  { return 1 }
        'tiff' { return 1 }
        'png'  { return 2 }
        'jpg'  { return 3 }
        'jpeg' { return 3 }
        'webp' { return 4 }
        default { return 5 }
    }
}

function Get-RecordResolutionMetric {
    param(
        [Parameter(Mandatory=$true)][object]$Record,
        [Parameter(Mandatory=$false)][double]$DecodedWidth = 0.0,
        [Parameter(Mandatory=$false)][double]$DecodedHeight = 0.0
    )

    $exifWidth  = $null
    $exifHeight = $null
    $orientation = $null
    foreach ($tier in @('originalMeta', 'updatedMeta')) {
        if (-not $Record.PSObject.Properties[$tier]) { continue }
        $meta = $Record.$tier
        if (-not $meta) { continue }
        if ($meta -is [System.Collections.IDictionary]) {
            if (-not $exifWidth -and $meta.Contains('ImageWidth'))  { $exifWidth  = $meta['ImageWidth'] }
            if (-not $exifHeight -and $meta.Contains('ImageHeight')) { $exifHeight = $meta['ImageHeight'] }
            if (-not $orientation -and $meta.Contains('Orientation')) { $orientation = $meta['Orientation'] }
        }
        else {
            if (-not $exifWidth -and ($meta.PSObject.Properties.Match('ImageWidth').Count -gt 0))  { $exifWidth  = $meta.ImageWidth }
            if (-not $exifHeight -and ($meta.PSObject.Properties.Match('ImageHeight').Count -gt 0)) { $exifHeight = $meta.ImageHeight }
            if (-not $orientation -and ($meta.PSObject.Properties.Match('Orientation').Count -gt 0)) { $orientation = $meta.Orientation }
        }
        if ($exifWidth -and $exifHeight) { break }
    }

    $exifWidth  = if ($exifWidth -is [string])  { $exifWidth -replace '[^0-9.]','' } else { $exifWidth }
    $exifHeight = if ($exifHeight -is [string]) { $exifHeight -replace '[^0-9.]','' } else { $exifHeight }
    $orientation = if ($orientation -is [string]) { $orientation -replace '[^0-9]','' } else { $orientation }
    $exifWidth  = if ($exifWidth -and ([object]$null -ne ($exifWidth -as [double])))  { [double]$exifWidth }  else { 0.0 }
    $exifHeight = if ($exifHeight -and ([object]$null -ne ($exifHeight -as [double]))) { [double]$exifHeight } else { 0.0 }
    $orientation = if ($orientation -and ([object]$null -ne ($orientation -as [int]))) { [int]$orientation } else { $null }

    $decodedWidth  = $DecodedWidth
    $decodedHeight = $DecodedHeight

    if (($decodedWidth -le 0.0) -or ($decodedHeight -le 0.0)) {
        if (($Record.PSObject.Properties.Match('resolvedPath').Count -gt 0) -and $Record.resolvedPath -and (Test-Path -LiteralPath $Record.resolvedPath)) {
            try {
                Initialize-PHashLibrary | Out-Null
                if ($script:PHashAvailable) {
                    $img = [System.Drawing.Image]::FromFile($Record.resolvedPath)
                    $decodedWidth  = [double]$img.Width
                    $decodedHeight = [double]$img.Height
                    $img.Dispose()
                }
            }
            catch {
                Write-Verbose "Get-RecordResolutionMetric: failed to read image size for '$($Record.resolvedPath)': $($_.Exception.Message)"
            }
        }
    }

    $useWidth  = 0.0
    $useHeight = 0.0
    $dimensionMismatch = $false

    if ($exifWidth -gt 0 -and $exifHeight -gt 0) {
        if ($decodedWidth -gt 0 -and $decodedHeight -gt 0) {
            $transposedOrientation = $orientation -in 5,6,7,8
            $widthTransposeMatch = $transposedOrientation -and ([math]::Abs($decodedWidth - $exifHeight) / [math]::Max(1.0, $exifHeight) -le 0.02)
            $heightTransposeMatch = $transposedOrientation -and ([math]::Abs($decodedHeight - $exifWidth) / [math]::Max(1.0, $exifWidth) -le 0.02)
            if ($widthTransposeMatch -and $heightTransposeMatch) {
                $useWidth  = $exifWidth
                $useHeight = $exifHeight
            }
            else {
                $widthDiff  = [math]::Abs($decodedWidth - $exifWidth) / [math]::Max(1.0, $exifWidth)
                $heightDiff = [math]::Abs($decodedHeight - $exifHeight) / [math]::Max(1.0, $exifHeight)
                if ($widthDiff -gt 0.05 -or $heightDiff -gt 0.05) {
                    $dimensionMismatch = $true
                    $useWidth  = $decodedWidth
                    $useHeight = $decodedHeight
                }
                else {
                    $useWidth  = $exifWidth
                    $useHeight = $exifHeight
                }
            }
        }
        else {
            $useWidth  = $exifWidth
            $useHeight = $exifHeight
        }
    }
    elseif ($decodedWidth -gt 0 -and $decodedHeight -gt 0) {
        $useWidth  = $decodedWidth
        $useHeight = $decodedHeight
    }

    if ($useWidth -gt 0 -and $useHeight -gt 0) {
        return [PSCustomObject]@{
            HasResolution     = $true
            Value             = ($useWidth * $useHeight) / 1000000.0
            Width             = $useWidth
            Height            = $useHeight
            ExifWidth         = $exifWidth
            ExifHeight        = $exifHeight
            Orientation       = $orientation
            DimensionMismatch = $dimensionMismatch
        }
    }

    $fileSize = if (($Record.PSObject.Properties.Match('fileSizeInKb').Count -gt 0) -and $Record.fileSizeInKb) {
        if ($Record.fileSizeInKb -as [double]) { [double]$Record.fileSizeInKb }
        else { 0.0 }
    } else { 0.0 }

    return [PSCustomObject]@{ HasResolution = $false; Value = $fileSize; Width = 0.0; Height = 0.0; ExifWidth = $exifWidth; ExifHeight = $exifHeight; Orientation = $orientation; DimensionMismatch = $false }
}

function Get-RecordDateTimeOriginal {
    param([Parameter(Mandatory=$true)][object]$Record)

    foreach ($tier in @('updatedMeta', 'originalMeta')) {
        if (-not $Record.PSObject.Properties[$tier]) { continue }
        $meta = $Record.$tier
        if (-not $meta) { continue }
        $value = $null
        if ($meta -is [System.Collections.IDictionary]) {
            if ($meta.Contains('DateTimeOriginal')) { $value = $meta['DateTimeOriginal'] }
        }
        else {
            if ($meta.PSObject.Properties.Match('DateTimeOriginal').Count -gt 0) { $value = $meta.DateTimeOriginal }
        }
        if ($value -and (Test-ValidExifDate -DateString $value)) {
            return ConvertFrom-ExifDateString -DateString $value -Fallback $null
        }
    }
    return $null
}

function Get-RecordComparablePath {
    param([Parameter(Mandatory=$true)][object]$Record)

    if (($Record.PSObject.Properties.Match('resolvedPath').Count -gt 0) -and $Record.resolvedPath) {
        return [string]$Record.resolvedPath
    }
    if (($Record.PSObject.Properties.Match('originalFileName').Count -gt 0) -and $Record.originalFileName) {
        return [string]$Record.originalFileName
    }
    return ''
}

function Select-DuplicateWinner {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][object]$RecordA,
        [Parameter(Mandatory=$true)][object]$RecordB
    )

    $a = [PSCustomObject]@{
        Record          = $RecordA
        FormatRank      = Get-RecordFormatRank -Record $RecordA
        Resolution      = if (($RecordA.PSObject.Properties.Match('pHashMetric').Count -gt 0) -and $RecordA.pHashMetric) { $RecordA.pHashMetric } else { Get-RecordResolutionMetric -Record $RecordA }
        FileSizeInKb    = if (($RecordA.PSObject.Properties.Match('fileSizeInKb').Count -gt 0) -and $RecordA.fileSizeInKb) { [double]$RecordA.fileSizeInKb } else { 0.0 }
        DateTimeOriginal = Get-RecordDateTimeOriginal -Record $RecordA
    }
    $b = [PSCustomObject]@{
        Record          = $RecordB
        FormatRank      = Get-RecordFormatRank -Record $RecordB
        Resolution      = if (($RecordB.PSObject.Properties.Match('pHashMetric').Count -gt 0) -and $RecordB.pHashMetric) { $RecordB.pHashMetric } else { Get-RecordResolutionMetric -Record $RecordB }
        FileSizeInKb    = if (($RecordB.PSObject.Properties.Match('fileSizeInKb').Count -gt 0) -and $RecordB.fileSizeInKb) { [double]$RecordB.fileSizeInKb } else { 0.0 }
        DateTimeOriginal = Get-RecordDateTimeOriginal -Record $RecordB
    }

    $pairs = @($a, $b)

    # 1) Prefer records with true resolution metrics over size proxies.
    if ($a.Resolution.HasResolution -ne $b.Resolution.HasResolution) {
        if ($a.Resolution.HasResolution) { return $RecordA } else { return $RecordB }
    }

    # 2) Prefer more megapixels or a larger proxy value.
    if ($a.Resolution.Value -ne $b.Resolution.Value) {
        if ($a.Resolution.Value -gt $b.Resolution.Value) { return $RecordA } else { return $RecordB }
    }

    # 3) Prefer better format rank.
    if ($a.FormatRank -ne $b.FormatRank) {
        if ($a.FormatRank -lt $b.FormatRank) { return $RecordA } else { return $RecordB }
    }

    # 4) Prefer larger file size when format rank ties.
    if ($a.FileSizeInKb -ne $b.FileSizeInKb) {
        if ($a.FileSizeInKb -gt $b.FileSizeInKb) { return $RecordA } else { return $RecordB }
    }

    # 5) Prefer records with a valid DateTimeOriginal.
    $aHasDate = $null -ne $a.DateTimeOriginal
    $bHasDate = $null -ne $b.DateTimeOriginal
    if ($aHasDate -ne $bHasDate) {
        if ($aHasDate) { return $RecordA } else { return $RecordB }
    }

    # 6) Prefer more recent DateTimeOriginal.
    if ($aHasDate -and $bHasDate -and $a.DateTimeOriginal -ne $b.DateTimeOriginal) {
        if ($a.DateTimeOriginal -gt $b.DateTimeOriginal) { return $RecordA } else { return $RecordB }
    }

    # 7) Deterministic lexicographic fallback.
    $aPath = Get-RecordComparablePath -Record $RecordA
    $bPath = Get-RecordComparablePath -Record $RecordB
    if ($aPath -ne $bPath) {
        if ([string]::Compare($aPath, $bPath, [System.StringComparison]::OrdinalIgnoreCase) -le 0) { return $RecordA } else { return $RecordB }
    }

    return $RecordA
}

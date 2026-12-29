<#
.SYNOPSIS
    Helpers for validating media file integrity.
.DESCRIPTION
    Test-VideoIntegrity and Test-ImageIntegrity are module-private helpers used
    by Check-Integrity. They are defined here so tests can mock/override them
    via InModuleScope without coupling to the entry-point script.
#>

function Test-VideoIntegrity {
    param([Parameter(Mandatory = $true)][string]$File)
    # Delegate to the module-level Invoke-FFmpeg wrapper so this function is mockable in tests.
    try {
        $res = Invoke-FFmpeg -Args @('-v', 'error', '-i', $File, '-f', 'null', '-')
        return $res.ExitCode -eq 0
    }
    catch {
        return $false
    }
}

function Test-ImageIntegrity {
    param([Parameter(Mandatory = $true)][string]$File)

    # HEIC is an ISO Base Media File Format; System.Drawing cannot decode it without a
    # platform codec (not present by default). Validate via magic bytes instead:
    # bytes 4-7 of every ISOBMFF file are 'ftyp' (the FileType box type).
    if ($File -imatch '\.heic$') {
        try {
            $stream = [System.IO.File]::OpenRead($File)
            try {
                if ($stream.Length -lt 12) { return $false }
                $buf = [byte[]]::new(4)
                $stream.Position = 4
                $null = $stream.Read($buf, 0, 4)
                $boxType = [System.Text.Encoding]::ASCII.GetString($buf, 0, 4)
                return $boxType -eq 'ftyp'
            }
            finally { $stream.Dispose() }
        }
        catch { return $false }
    }

    # DNG is TIFF-based. System.Drawing cannot decode DNG on most Windows machines.
    # Validate via TIFF magic bytes: 'II' (0x49 0x49) or 'MM' (0x4D 0x4D) at offset 0,
    # followed by 42 (0x002A) at offset 2 as little- or big-endian uint16.
    if ($File -imatch '\.dng$') {
        try {
            $stream = [System.IO.File]::OpenRead($File)
            try {
                if ($stream.Length -lt 4) { return $false }
                $buf = [byte[]]::new(4)
                $null = $stream.Read($buf, 0, 4)
                $isLE = ($buf[0] -eq 0x49 -and $buf[1] -eq 0x49)
                $isBE = ($buf[0] -eq 0x4D -and $buf[1] -eq 0x4D)
                if (-not $isLE -and -not $isBE) { return $false }
                $magic = if ($isLE) { $buf[2] -bor ($buf[3] -shl 8) } else { ($buf[2] -shl 8) -bor $buf[3] }
                return $magic -eq 42
            }
            finally { $stream.Dispose() }
        }
        catch { return $false }
    }

    # WebP: starts with 'RIFF' at offset 0 and 'WEBP' at offset 8.
    # System.Drawing cannot decode WebP without a native codec.
    if ($File -imatch '\.webp$') {
        try {
            $stream = [System.IO.File]::OpenRead($File)
            try {
                if ($stream.Length -lt 12) { return $false }
                $buf = [byte[]]::new(12)
                $null = $stream.Read($buf, 0, 12)
                $riff = [System.Text.Encoding]::ASCII.GetString($buf, 0, 4)
                $webp = [System.Text.Encoding]::ASCII.GetString($buf, 8, 4)
                return ($riff -eq 'RIFF' -and $webp -eq 'WEBP')
            }
            finally { $stream.Dispose() }
        }
        catch { return $false }
    }

    # PNG: Snapchat overlay exports are sometimes mislabeled .png files that
    # actually contain a valid WebP RIFF payload. Treat either PNG or WebP
    # signature as valid to avoid false-positive corruption quarantine.
    if ($File -imatch '\.png$') {
        try {
            $stream = [System.IO.File]::OpenRead($File)
            try {
                if ($stream.Length -lt 12) { return $false }
                $buf = [byte[]]::new(12)
                $null = $stream.Read($buf, 0, 12)

                $isPngSignature =
                ($buf[0] -eq 0x89 -and $buf[1] -eq 0x50 -and $buf[2] -eq 0x4E -and $buf[3] -eq 0x47 -and
                $buf[4] -eq 0x0D -and $buf[5] -eq 0x0A -and $buf[6] -eq 0x1A -and $buf[7] -eq 0x0A)
                if ($isPngSignature) { return $true }

                $riff = [System.Text.Encoding]::ASCII.GetString($buf, 0, 4)
                $webp = [System.Text.Encoding]::ASCII.GetString($buf, 8, 4)
                return ($riff -eq 'RIFF' -and $webp -eq 'WEBP')
            }
            finally { $stream.Dispose() }
        }
        catch { return $false }
    }

    try {
        # use System.Drawing; will throw for unsupported/corrupt files
        Add-Type -AssemblyName System.Drawing
        $img = [System.Drawing.Image]::FromFile($File)
        $img.Dispose()
        return $true
    }
    catch {
        return $false
    }
}

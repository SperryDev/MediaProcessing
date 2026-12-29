<#
.SYNOPSIS
    Wrapper for the libvips (vipsthumbnail) command-line tool.
.DESCRIPTION
    Provides Test-LibVipsAvailable and Invoke-LibVipsThumbnail used by Add-EmbeddedThumbnail
    for fast, batched thumbnail generation. vipsthumbnail accepts multiple input paths and
    generates resized JPEG thumbnails in a single process invocation, which is significantly
    faster than per-file ImageMagick calls at 100k+ file scale.

    Callers should group input files by source directory before passing them to
    Invoke-LibVipsThumbnail, since vipsthumbnail names outputs using only the input
    basename (without extension) and cannot write files with per-path custom names.
    Within a directory, filenames are guaranteed unique, so no collision risk.
#>

function Get-WinGetLinkTargetDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    try {
        $item = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($item.LinkType -and $item.ResolvedTarget) {
            return Split-Path -Path $item.ResolvedTarget -Parent
        }
        if ($item.LinkType -and $item.Target) {
            return Split-Path -Path $item.Target -Parent
        }
    }
    catch {
        Write-Verbose "Get-WinGetLinkTargetDirectory failed for '$Path': $($_.Exception.Message)"
    }

    return $null
}

function Test-LibVipsAvailable {
    <#
    .SYNOPSIS
        Returns $true if vipsthumbnail (libvips) is available on PATH or a known install
        location; $false otherwise. When found outside PATH the directory is added to
        $env:Path for the current session (mirrors RawTherapee / exiftool detection pattern).
    .DESCRIPTION
        Silent check — does not write any error or warning. Callers decide how to
        handle unavailability (fall back to ImageMagick, warn, or skip).
    #>

    $command = Get-Command vipsthumbnail -ErrorAction SilentlyContinue
    if ($command) {
        $targetDir = Get-WinGetLinkTargetDirectory -Path $command.Source
        if ($targetDir -and (Test-Path -LiteralPath (Join-Path $targetDir 'vipsthumbnail.exe'))) {
            if ($env:Path -notlike "*$targetDir*") {
                $env:Path = "$targetDir;$env:Path"
            }
            $command = Get-Command vipsthumbnail -ErrorAction SilentlyContinue
        }

        if ($command) { return $true }
    }

    # Probe well-known install directories (winget / standalone / version-numbered subdirs).
    $knownRoots = @(
        "$env:ProgramFiles\vips"
        "$env:ProgramFiles\libvips"
        "${env:ProgramFiles(x86)}\vips"
        "${env:ProgramFiles(x86)}\libvips"
        "$env:LOCALAPPDATA\Programs\vips"
        "$env:LOCALAPPDATA\Programs\libvips"
    )
    $probeDirs = [System.Collections.Generic.List[string]]::new()
    foreach ($root in $knownRoots) {
        $probeDirs.Add($root)
        $probeDirs.Add("$root\bin")
        if (Test-Path -LiteralPath $root) {
            foreach ($sub in (Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
                $probeDirs.Add($sub.FullName)
                $probeDirs.Add("$($sub.FullName)\bin")
            }
        }
    }
    foreach ($d in $probeDirs) {
        $exe = Join-Path $d 'vipsthumbnail.exe'
        if (Test-Path -LiteralPath $exe) {
            $env:Path = "$d;$env:Path"
            Write-Verbose "[Test-LibVipsAvailable] Found vipsthumbnail at $exe — added $d to session PATH"
            return $true
        }
    }

    return $false
}

function Invoke-LibVipsThumbnail {
    <#
    .SYNOPSIS
        Generates JPEG thumbnails for one or more image files using vipsthumbnail.
    .DESCRIPTION
        Calls vipsthumbnail with InputPaths split into sub-batches whose combined
        command-line length stays under the Windows CreateProcess limit (32767 chars).
        Each output is written to OutputDir as "thumb_<basename>.jpg" where <basename>
        is the source filename without extension.

        Callers are responsible for grouping files by source directory before calling
        this function, to avoid basename collisions in the OutputDir.
    .PARAMETER InputPaths
        One or more absolute paths to source image files.
    .PARAMETER OutputDir
        Directory where generated thumbnail files are written.
    .PARAMETER MaxDimension
        Maximum width/height in pixels (fits-within, aspect preserved). Default: 512.
    .OUTPUTS
        PSCustomObject { ExitCode [int], Output [string[]] }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$InputPaths,
        [Parameter(Mandatory = $true)][string]$OutputDir,
        [Parameter(Mandatory = $false)][int]$MaxDimension = 512
    )

    # vipsthumbnail replaces %s with the input basename (no extension).
    # Example: /photos/IMG_001.jpg -> <OutputDir>/thumb_IMG_001.jpg
    $outputPattern = Join-Path $OutputDir 'thumb_%s.jpg'

    # vipsthumbnail writes progress/errors to stderr only; stdout is unused.
    # PowerShell's stream redirection operators (2>&1, 2>file) cause .NET to set
    # StandardOutputEncoding even when stdout is not redirected, which throws
    # "StandardOutputEncoding is only supported when standard output is redirected."
    # Bypass PowerShell's redirection machinery entirely by launching the process
    # via [System.Diagnostics.Process] and only redirecting stderr.
    $allOutput = [System.Collections.ArrayList]::new()
    $exit      = 0
    try {
        $vipsExe = (Get-Command 'vipsthumbnail' -ErrorAction SilentlyContinue).Source
        if (-not $vipsExe) { throw 'vipsthumbnail not found on PATH.' }

        # Windows CreateProcess limits lpCommandLine to 32767 characters.
        # Use a conservative cap of 8000 to account for exe path, fixed flags, quoting,
        # and any shim/wrapper overhead introduced by WinGet Links shims.
        $cmdLineCap = 8000
        # Fixed overhead: exe path + output pattern + size flag + srgb flag + separators/quotes.
        $fixedOverhead = $vipsExe.Length + $outputPattern.Length + "$MaxDimension".Length + 40
        $available = $cmdLineCap - $fixedOverhead

        # Chunk InputPaths so that no single invocation's file-argument segment exceeds $available.
        $chunks     = [System.Collections.Generic.List[System.Collections.Generic.List[string]]]::new()
        $curChunk   = [System.Collections.Generic.List[string]]::new()
        $curLen     = 0
        foreach ($p in $InputPaths) {
            $pLen = $p.Length + 3  # +3 for surrounding quotes and trailing space
            if ($curLen + $pLen -gt $available -and $curChunk.Count -gt 0) {
                $chunks.Add($curChunk)
                $curChunk = [System.Collections.Generic.List[string]]::new()
                $curLen   = 0
            }
            $curChunk.Add($p)
            $curLen += $pLen
        }
        if ($curChunk.Count -gt 0) { $chunks.Add($curChunk) }

        foreach ($chunk in $chunks) {
            $psi = [System.Diagnostics.ProcessStartInfo]::new($vipsExe)
            $psi.UseShellExecute        = $false
            $psi.RedirectStandardError  = $true
            $psi.RedirectStandardOutput = $false   # do NOT redirect stdout — avoids the encoding bug
            foreach ($arg in (@($chunk) + @('-o', $outputPattern, '-s', "$MaxDimension", '--export-profile', 'srgb'))) {
                $psi.ArgumentList.Add($arg)
            }

            $proc = [System.Diagnostics.Process]::new()
            $proc.StartInfo = $psi
            $proc.Start() | Out-Null
            $errContent = $proc.StandardError.ReadToEnd()
            $proc.WaitForExit()
            if ($proc.ExitCode -ne 0) { $exit = $proc.ExitCode }

            if ($errContent) {
                foreach ($line in ($errContent -split "`r?`n" | Where-Object { $_ })) {
                    [void]$allOutput.Add($line)
                }
            }
        }
    }
    catch {
        [void]$allOutput.Add($_.Exception.Message)
        $exit = 1
    }

    return [pscustomobject]@{ ExitCode = $exit; Output = @($allOutput) }
}

function Test-ThumbnailBackendAvailable {
    <#
    .SYNOPSIS
        Returns $true if either ImageMagick or libvips is available for image thumbnail generation.
    .DESCRIPTION
        Uses the production thumbnail backend availability helpers so tests and runtime share the same detector.
    #>
    if (Test-ImageMagickAvailable) { return $true }
    return Test-LibVipsAvailable
}

<#
.SYNOPSIS
    FFmpeg CLI wrapper functions: availability check, invocation, and fallback strategies.
.DESCRIPTION
    Extracted from CommonFunctions.ps1 to co-locate the FFmpeg tool wrapper with its
    availability check. No function renames — all signatures are identical.
#>

$script:FfmpegExe = $null

function script:Resolve-FfmpegExe {
    if ($script:FfmpegExe -and (Test-Path -LiteralPath $script:FfmpegExe)) { return $script:FfmpegExe }

    # 1. PATH lookup
    $cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if ($cmd) { $script:FfmpegExe = $cmd.Source; return $script:FfmpegExe }

    # 2. Known install locations (UniGetUI/Choco user-local, system Choco, Scoop, winget)
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'UniGetUI\Chocolatey\bin\ffmpeg.exe'),
        'C:\ProgramData\chocolatey\bin\ffmpeg.exe',
        (Join-Path $env:USERPROFILE 'scoop\shims\ffmpeg.exe'),
        'C:\Program Files\ffmpeg\bin\ffmpeg.exe',
        'C:\ffmpeg\bin\ffmpeg.exe'
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { $script:FfmpegExe = $c; return $script:FfmpegExe }
    }

    return $null
}

function Test-FFmpegAvailable { return [bool](script:Resolve-FfmpegExe) }

function Invoke-FFmpeg {
    <#
    .SYNOPSIS
        Wrapper around the ffmpeg CLI that returns a structured result (ExitCode + Output).
    .PARAMETER Args
        Argument array passed directly to the ffmpeg executable.
    .OUTPUTS
        PSCustomObject { ExitCode, Output }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Args
    )

    $exe = script:Resolve-FfmpegExe
    if (-not $exe) { return [pscustomobject]@{ ExitCode = 1; Output = @('ffmpeg not found') } }

    try {
        $output = & $exe @Args 2>&1
        $exit = $LASTEXITCODE
    }
    catch {
        $output = @($_.Exception.Message)
        $exit = 1
    }

    return [pscustomobject]@{ ExitCode = $exit; Output = $output }
}

function Invoke-FFmpegWithFallback {
    <#
    .SYNOPSIS
        Invokes ffmpeg with intelligent error handling and automatic fallback strategies to fix common issues.
    .DESCRIPTION
        Attempts to execute ffmpeg with the provided arguments. On failure, analyzes the error and tries
        progressive fallback strategies:
        1. Re-encode video instead of copying (if copy mode was attempted)
        2. Strip audio track and retry
        3. Add error correction flags for corrupted input
        4. Fall back to libx264 with lower quality settings for stability
    .PARAMETER Args
        Argument array for ffmpeg. Should include -i <input> and output path.
    .PARAMETER InputPath
        Path to the input media file (used to validate file exists).
    .PARAMETER OutputPath
        Path to the output file (used to check for successful creation).
    .PARAMETER MaxRetries
        Maximum number of fallback attempts (default: 4, one for each strategy).
    .OUTPUTS
        PSCustomObject { ExitCode, Output, Strategy, Recovered }
        - ExitCode: 0 = success, non-zero = failure
        - Output: ffmpeg output messages
        - Strategy: description of which strategy was used (Original, ReEncode, NoAudio, ErrorCorrection, LowerQuality, Failed)
        - Recovered: $true if succeeded via fallback, $false otherwise
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Args,
        [Parameter(Mandatory = $true)][string]$InputPath,
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [Parameter(Mandatory = $false)][int]$MaxRetries = 4
    )

    if (-not (Test-Path -LiteralPath $InputPath)) {
        return [PSCustomObject]@{ ExitCode = 1; Output = @("Input file not found: $InputPath"); Strategy = 'N/A'; Recovered = $false }
    }

    Write-Verbose "[Invoke-FFmpegWithFallback] Attempting ffmpeg conversion with fallback strategies"

    # Strategy 1: Try original command
    Write-Verbose "[Invoke-FFmpegWithFallback] Strategy 1: Original arguments"
    $res = Invoke-FFmpeg -Args $Args
    if ($res.ExitCode -eq 0 -and (Test-Path -LiteralPath $OutputPath)) {
        Write-Verbose "[Invoke-FFmpegWithFallback] Success with original arguments"
        return [PSCustomObject]@{ ExitCode = $res.ExitCode; Output = $res.Output; Strategy = 'Original'; Recovered = $false }
    }

    $originalOutput = $res.Output -join "`n"
    Write-Verbose "[Invoke-FFmpegWithFallback] Original failed. Error: $originalOutput"

    # Strategy 2: Check if we're using -c copy; if so, try re-encoding
    $usesCopyCodec = $originalOutput -match 'Unknown encoder|encoder.*not found|Encoder.*does not support this file format' `
        -or $Args -contains '-c' -and $Args -contains 'copy'

    if ($usesCopyCodec -and $MaxRetries -gt 1) {
        Write-Verbose "[Invoke-FFmpegWithFallback] Strategy 2: Re-encode (replace -c copy with libx264)"
        $reEncodeArgs = @()
        $i = 0
        $skipNext = $false
        foreach ($arg in $Args) {
            if ($skipNext) { $skipNext = $false; continue }
            if ($arg -eq '-c' -and $i + 1 -lt $Args.Count -and $Args[$i + 1] -eq 'copy') {
                $reEncodeArgs += @('-c:v', 'libx264', '-preset', 'superfast', '-crf', '23')
                $skipNext = $true
            }
            else {
                $reEncodeArgs += $arg
            }
            $i++
        }

        # Remove existing output if it failed
        if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force -ErrorAction SilentlyContinue }

        $res = Invoke-FFmpeg -Args $reEncodeArgs
        if ($res.ExitCode -eq 0 -and (Test-Path -LiteralPath $OutputPath)) {
            Write-Verbose "[Invoke-FFmpegWithFallback] Success with re-encoding"
            return [PSCustomObject]@{ ExitCode = $res.ExitCode; Output = $res.Output; Strategy = 'ReEncode'; Recovered = $true }
        }
        Write-Verbose "[Invoke-FFmpegWithFallback] Re-encoding failed: $($res.Output -join "`n")"
    }

    # Strategy 3: Strip audio track (audio codec issues are common)
    if ($MaxRetries -gt 2) {
        Write-Verbose "[Invoke-FFmpegWithFallback] Strategy 3: Remove audio track"
        $noAudioArgs = @()
        $hasAudio = $false
        foreach ($arg in $Args) {
            if ($arg -match '^-c:a|^-b:a|^-ac') {
                $hasAudio = $true
                continue
            }
            if ($noAudioArgs -and ($noAudioArgs[-1] -match '^-c:a|^-b:a|^-ac')) {
                continue
            }
            $noAudioArgs += $arg
        }

        if ($hasAudio -or $noAudioArgs -notcontains '-an') {
            $noAudioArgs += '-an'

            if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force -ErrorAction SilentlyContinue }

            $res = Invoke-FFmpeg -Args $noAudioArgs
            if ($res.ExitCode -eq 0 -and (Test-Path -LiteralPath $OutputPath)) {
                Write-Verbose "[Invoke-FFmpegWithFallback] Success with audio removed"
                return [PSCustomObject]@{ ExitCode = $res.ExitCode; Output = $res.Output; Strategy = 'NoAudio'; Recovered = $true }
            }
            Write-Verbose "[Invoke-FFmpegWithFallback] No-audio attempt failed: $($res.Output -join "`n")"
        }
    }

    # Strategy 4: Add error correction flags for corrupted/problematic input
    if ($MaxRetries -gt 3) {
        Write-Verbose "[Invoke-FFmpegWithFallback] Strategy 4: Error correction flags"
        $correctionArgs = @('-fflags', '+genpts', '-c:v', 'libx264', '-preset', 'superfast', '-crf', '24', '-c:a', 'aac', '-an')

        # Rebuild args using only input/output, add correction flags
        $inputIdx = $Args.IndexOf('-i')
        if ($inputIdx -ge 0 -and $inputIdx + 1 -lt $Args.Count) {
            $correctionArgs = @(
                '-fflags', '+genpts',
                '-i', $Args[$inputIdx + 1]
            ) + $correctionArgs + @($OutputPath, '-y')

            if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force -ErrorAction SilentlyContinue }

            $res = Invoke-FFmpeg -Args $correctionArgs
            if ($res.ExitCode -eq 0 -and (Test-Path -LiteralPath $OutputPath)) {
                Write-Verbose "[Invoke-FFmpegWithFallback] Success with error correction flags"
                return [PSCustomObject]@{ ExitCode = $res.ExitCode; Output = $res.Output; Strategy = 'ErrorCorrection'; Recovered = $true }
            }
            Write-Verbose "[Invoke-FFmpegWithFallback] Error correction attempt failed: $($res.Output -join "`n")"
        }
    }

    # All strategies failed
    Write-Verbose "[Invoke-FFmpegWithFallback] All fallback strategies exhausted"
    return [PSCustomObject]@{ ExitCode = 1; Output = $res.Output; Strategy = 'Failed'; Recovered = $false }
}

# ---------------------------------------------------------------------------
# Get-FFmpegFailureReason
#   Parses ffmpeg error output and returns a human-readable failure summary.
#   Moved here from ConvertMovToMp4.ps1.
# ---------------------------------------------------------------------------
function Get-FFmpegFailureReason {
    param([string[]]$Output)
    if (-not $Output) { return 'unknown error (no output)' }
    # Priority-ordered patterns — first match wins
    $patterns = @(
        @{ Re = 'moov atom not found'; Msg = 'moov atom not found (file may be truncated or still recording)' },
        @{ Re = 'Invalid data found when processing input'; Msg = 'invalid/corrupt input data' },
        @{ Re = 'Invalid NAL unit size'; Msg = 'corrupt H.264 NAL unit' },
        @{ Re = 'Could not find tag for codec'; Msg = 'unsupported codec in container' },
        @{ Re = 'Error opening output'; Msg = 'could not open output file' },
        @{ Re = 'No such file or directory'; Msg = 'input file not found' },
        @{ Re = 'Operation not permitted'; Msg = 'permission denied' },
        @{ Re = 'Encoder .+ not found'; Msg = 'required encoder not available' },
        @{ Re = 'Decoder .+ not found'; Msg = 'required decoder not available' },
        @{ Re = 'Unable to find a suitable output format'; Msg = 'unrecognised output format' },
        @{ Re = 'DTS .+, resampling'; Msg = 'audio DTS/PTS discontinuity' },
        @{ Re = 'Application provided invalid'; Msg = 'invalid frame parameters' }
    )
    $text = $Output -join "`n"
    foreach ($p in $patterns) {
        if ($text -imatch $p.Re) { return $p.Msg }
    }
    # Fall back to the last non-empty line that looks like an error
    $errorLine = ($Output | Where-Object { $_ -match '(?i)(error|fail|invalid|cannot|unable)' } | Select-Object -Last 1)
    if ($errorLine) { return $errorLine.Trim() }
    return ($Output | Where-Object { $_ -ne '' } | Select-Object -Last 1)?.Trim() ?? 'unknown error'
}

<#
.SYNOPSIS
    Conversion helpers that inject pendingMeta at convert time, eliminating
    the need to write metadata to the source file before conversion.

.DESCRIPTION
    Invoke-MediaConvert (video) and Invoke-ImageConvert (still images) each:
      1. Split pendingMeta into tags ffmpeg/ImageMagick can carry natively vs
         tags that require a post-conversion exiftool write.
      2. Run the converter with native tags injected directly into its args.
      3. Write remaining (complex) tags to the OUTPUT file via one exiftool
         argfile call — never touching the source.
      4. Call Clear-PendingMeta on the record to promote updatedMeta.

    ffmpeg-native tags (carried via -metadata key=val):
        creation_time, title, comment, artist

    All other tags (GPS, IPTC, XMP namespaces, DateTimeOriginal, keywords)
    go via the post-conversion exiftool write.
#>

# Tags ffmpeg can carry natively without exiftool involvement.
$script:FfmpegNativeTags = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('creation_time', 'title', 'comment', 'artist'),
    [System.StringComparer]::OrdinalIgnoreCase
)

function Invoke-ExifTool {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [object[]]$Args
    )

    $command = Get-Command 'exiftool' -ErrorAction SilentlyContinue
    if ($null -ne $command -and $command.CommandType -eq 'Function' -and $command.Definition -match 'Invoke-ExifTool @Args') {
        # The only exiftool function available is the built-in wrapper itself,
        # so ignore it and resolve the actual executable instead.
        $command = $null
    }

    if ($null -eq $command) {
        $command = Get-Command 'exiftool.exe' -ErrorAction SilentlyContinue
    }
    if ($null -eq $command) {
        $command = Get-Command 'exiftool' -ErrorAction SilentlyContinue
    }
    if ($null -ne $command -and $command.CommandType -eq 'Function' -and $command.Definition -match 'Invoke-ExifTool @Args') {
        $command = $null
    }

    if ($null -eq $command) {
        $__candidates = @(
            (Join-Path $env:LOCALAPPDATA 'UniGetUI\Chocolatey\bin\exiftool.exe'),
            'C:\ProgramData\chocolatey\bin\exiftool.exe',
            (Join-Path $env:USERPROFILE 'scoop\shims\exiftool.exe')
        )
        foreach ($__c in $__candidates) {
            if (Test-Path -LiteralPath $__c) {
                & $__c @Args 2>&1
                return
            }
        }
        throw 'ExifTool executable not found on PATH or known install locations.'
    }

    if ($command.CommandType -eq 'Application') {
        & $command.Source @Args 2>&1
    }
    else {
        & $command.Name @Args 2>&1
    }
}

function exiftool {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [object[]]$Args
    )
    Invoke-ExifTool @Args
}

function Invoke-MediaConvert {
    <#
    .SYNOPSIS
        Converts a video file (e.g. MOV→MP4) via ffmpeg, injecting pendingMeta
        at conversion time.  Does not write to the source file.
    .PARAMETER Record
        Batch file record.  Clear-PendingMeta is called on this object after
        a successful conversion + metadata write.
    .PARAMETER InputPath
        Absolute path to the source file (may be a temp copy).
    .PARAMETER OutputPath
        Absolute path for the converted output file.
    .PARAMETER EncoderArgs
        Pre-built encoder argument array from Get-PreferredVideoEncoder (e.g.
        @('-c:v','hevc_nvenc','-preset','p4','-cq','28')).  Caller controls
        encoder selection; this function only handles metadata and I/O.
    .PARAMETER PendingMeta
        Ordered hashtable of pending metadata (from Get-PendingMeta).  When
        omitted the record's current pendingMeta is used.
    .OUTPUTS
        PSCustomObject { Success; ExitCode; Strategy; Recovered; Error }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $true)][string]$InputPath,
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [Parameter(Mandatory = $false)][string[]]$EncoderArgs = @(),
        [Parameter(Mandatory = $false)][System.Collections.IDictionary]$PendingMeta = $null
    )

    if ($null -eq $PendingMeta) {
        $PendingMeta = Get-PendingMeta -Record $Record
    }

    # Partition pending tags: native ffmpeg vs exiftool-only
    $ffmpegNative = [ordered]@{}
    $exiftoolOnly = [ordered]@{}
    foreach ($kv in $PendingMeta.GetEnumerator()) {
        if ($script:FfmpegNativeTags.Contains($kv.Key)) {
            $ffmpegNative[$kv.Key] = $kv.Value
        }
        else {
            $exiftoolOnly[$kv.Key] = $kv.Value
        }
    }

    # Build ffmpeg args: native metadata tags injected inline
    $metaArgs = [System.Collections.ArrayList]::new()
    foreach ($kv in $ffmpegNative.GetEnumerator()) {
        [void]$metaArgs.Add('-metadata')
        [void]$metaArgs.Add("$($kv.Key)=$($kv.Value)")
    }

    $ffmpegArgs = @('-hide_banner', '-loglevel', 'error', '-i', $InputPath) +
    $EncoderArgs +
    $metaArgs.ToArray() +
    @('-c:a', 'aac', '-map_metadata', '0', '-movflags', '+faststart', '-y', $OutputPath)

    # Run ffmpeg via the existing wrapper (handles hardware fallback)
    $convertResult = Invoke-FFmpegWithFallback -Args $ffmpegArgs -InputPath $InputPath -OutputPath $OutputPath

    if ($convertResult.ExitCode -ne 0) {
        return [PSCustomObject]@{
            Success   = $false
            ExitCode  = $convertResult.ExitCode
            Strategy  = $convertResult.Strategy
            Recovered = $convertResult.Recovered
            Error     = ($convertResult.Output -join '; ')
        }
    }

    # Post-conversion: write exiftool-only tags to the OUTPUT file
    if ($exiftoolOnly.Count -gt 0 -or
        ($Record.PSObject.Properties.Name -contains 'pendingKeywords' -and
        $null -ne $Record.pendingKeywords -and $Record.pendingKeywords.Count -gt 0)) {

        $argFile = [System.IO.Path]::Combine($env:TEMP, "meta_upgrade_${PID}_$([System.IO.Path]::GetRandomFileName()).txt")
        try {
            $lines = [System.Collections.ArrayList]::new()
            [void]$lines.Add('-overwrite_original')
            [void]$lines.Add('-IPTCDigest=new')
            foreach ($kv in $exiftoolOnly.GetEnumerator()) {
                [void]$lines.Add("-$($kv.Key)=$($kv.Value)")
            }
            if ($Record.PSObject.Properties.Name -contains 'pendingKeywords' -and $Record.pendingKeywords) {
                foreach ($kw in $Record.pendingKeywords) {
                    [void]$lines.Add("-IPTC:Keywords+=$kw")
                    [void]$lines.Add("-XMP:Subject+=$kw")
                }
            }
            [void]$lines.Add($OutputPath)
            [System.IO.File]::WriteAllLines($argFile, $lines, [System.Text.UTF8Encoding]::new($false))
            $null = Invoke-ExifTool '-@' $argFile
        }
        finally {
            if (Test-Path -LiteralPath $argFile) {
                Remove-Item -LiteralPath $argFile -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Clear-PendingMeta -Record $Record

    return [PSCustomObject]@{
        Success   = $true
        ExitCode  = $convertResult.ExitCode
        Strategy  = $convertResult.Strategy
        Recovered = $convertResult.Recovered
        Error     = $null
    }
}

function Invoke-ImageConvert {
    <#
    .SYNOPSIS
        Converts a still image (e.g. HEIC→JPEG) and injects pendingMeta into
        the output in one exiftool pass.  Does not write to the source file.
    .PARAMETER Record
        Batch file record.  Clear-PendingMeta is called after successful conversion.
    .PARAMETER InputPath
        Absolute path to the source image.
    .PARAMETER OutputPath
        Absolute path for the converted output image.
    .PARAMETER ConvertArgs
        Pre-built converter argument array (ImageMagick or ffmpeg).  Must NOT
        include the input or output path — those are appended by this function.
    .PARAMETER PendingMeta
        Ordered hashtable of pending metadata (from Get-PendingMeta).
    .OUTPUTS
        PSCustomObject { Success; ExitCode; Error }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $true)][string]$InputPath,
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [Parameter(Mandatory = $false)][string[]]$ConvertArgs = @(),
        [Parameter(Mandatory = $false)][System.Collections.IDictionary]$PendingMeta = $null
    )

    if ($null -eq $PendingMeta) {
        $PendingMeta = Get-PendingMeta -Record $Record
    }

    # Run the image converter (ImageMagick magick or ffmpeg)
    $fullArgs = $ConvertArgs + @($InputPath, $OutputPath)
    $converter = if (Get-Command magick -ErrorAction SilentlyContinue) { 'magick' } else { 'ffmpeg' }
    $out = & $converter @fullArgs 2>&1
    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0 -or -not (Test-Path -LiteralPath $OutputPath)) {
        return [PSCustomObject]@{ Success = $false; ExitCode = $exitCode; Error = ($out -join '; ') }
    }

    # All metadata goes via exiftool post-conversion (no native injection for images)
    $hasPending = ($PendingMeta.Count -gt 0) -or
    ($Record.PSObject.Properties.Name -contains 'pendingKeywords' -and
    $null -ne $Record.pendingKeywords -and $Record.pendingKeywords.Count -gt 0)

    if ($hasPending) {
        $argFile = [System.IO.Path]::Combine($env:TEMP, "meta_imgupgrade_${PID}_$([System.IO.Path]::GetRandomFileName()).txt")
        try {
            $lines = [System.Collections.ArrayList]::new()
            [void]$lines.Add('-overwrite_original')
            [void]$lines.Add('-IPTCDigest=new')
            foreach ($kv in $PendingMeta.GetEnumerator()) {
                [void]$lines.Add("-$($kv.Key)=$($kv.Value)")
            }
            if ($Record.PSObject.Properties.Name -contains 'pendingKeywords' -and $Record.pendingKeywords) {
                foreach ($kw in $Record.pendingKeywords) {
                    [void]$lines.Add("-IPTC:Keywords+=$kw")
                    [void]$lines.Add("-XMP:Subject+=$kw")
                }
            }
            [void]$lines.Add($OutputPath)
            [System.IO.File]::WriteAllLines($argFile, $lines, [System.Text.UTF8Encoding]::new($false))
            $null = Invoke-ExifTool '-@' $argFile
        }
        finally {
            if (Test-Path -LiteralPath $argFile) {
                Remove-Item -LiteralPath $argFile -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Clear-PendingMeta -Record $Record

    return [PSCustomObject]@{ Success = $true; ExitCode = 0; Error = $null }
}





<#
.SYNOPSIS
    ImageMagick CLI wrapper functions: availability check and invocation.
.DESCRIPTION
    Extracted from CommonFunctions.ps1 to co-locate the ImageMagick tool wrapper with its
    availability check. No function renames — all signatures are identical.
#>

<#
.SYNOPSIS
    Checks whether ImageMagick (magick) is available on PATH and reports an error if not.
.EXAMPLE
    Test-ImageMagickAvailable
.OUTPUTS
    System.Boolean
#>
$script:MagickExe = $null

function script:Resolve-MagickExe {
    if ($script:MagickExe -and (Test-Path -LiteralPath $script:MagickExe)) { return $script:MagickExe }

    $cmd = Get-Command magick -ErrorAction SilentlyContinue
    if ($cmd) { $script:MagickExe = $cmd.Source; return $script:MagickExe }

    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'UniGetUI\Chocolatey\bin\magick.exe'),
        'C:\ProgramData\chocolatey\bin\magick.exe',
        (Join-Path $env:USERPROFILE 'scoop\shims\magick.exe'),
        'C:\Program Files\ImageMagick-7\magick.exe',
        'C:\Program Files\ImageMagick\magick.exe'
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { $script:MagickExe = $c; return $script:MagickExe }
    }

    return $null
}

function Test-ImageMagickAvailable { return [bool](script:Resolve-MagickExe) }

function Invoke-ImageMagick {
    <#
    .SYNOPSIS
        Wrapper around the ImageMagick CLI that returns a structured result (ExitCode + Output).
    .PARAMETER Args
        Argument array passed directly to the magick executable.
    .OUTPUTS
        PSCustomObject { ExitCode, Output }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Args
    )
    $exe = script:Resolve-MagickExe
    if (-not $exe) { return [pscustomobject]@{ ExitCode = 1; Output = @('magick not found') } }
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

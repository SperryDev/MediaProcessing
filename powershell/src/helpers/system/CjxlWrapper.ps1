<#
.SYNOPSIS
    Wrapper for the cjxl (JPEG XL encoder) command-line tool.
.DESCRIPTION
    Provides Test-CjxlAvailable and Invoke-Cjxl used by Convert-StillMedia
    for lossless HDR HEIC conversion to JPEG XL format. cjxl ships with libjxl
    and can be installed via: winget install AOM.libjxl  or  scoop install libjxl.

    JPEG XL is the only widely supported format that preserves Apple HDR gain maps
    (HDRHeadroom) without data loss. When cjxl is unavailable, Convert-StillMedia
    falls back to TIFF with a data-loss warning.
#>

function Test-CjxlAvailable {
    <#
    .SYNOPSIS
        Returns $true if cjxl (JPEG XL encoder) is available on PATH; $false otherwise.
    .DESCRIPTION
        Silent check — does not write any error or warning. Callers decide how to
        handle unavailability (fall back to TIFF, warn, or skip).
    #>
    if (-not (Get-Command cjxl -ErrorAction SilentlyContinue)) {
        return $false
    }
    return $true
}

function Invoke-Cjxl {
    <#
    .SYNOPSIS
        Invokes cjxl (JPEG XL encoder) with the specified arguments.
    .PARAMETER Args
        Arguments to pass to cjxl.
    .OUTPUTS
        PSCustomObject { ExitCode [int], Output [string[]] }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Args
    )

    $output = & cjxl @Args 2>&1
    $exit = $LASTEXITCODE

    return [PSCustomObject]@{
        ExitCode = $exit
        Output   = $output
    }
}

<#
.SYNOPSIS
    Test helpers for mocking libvips (vipsthumbnail) in Pester tests.
.DESCRIPTION
    Provides Install-MockInvokeLibVips and Remove-MockInvokeLibVips for unit tests
    that exercise Add-EmbeddedThumbnail and any future caller of Invoke-LibVipsThumbnail
    or Test-LibVipsAvailable. Mirrors the MockInvokeFFmpeg / MockInvokeImageMagick pattern.
#>

function Install-MockInvokeLibVips {
    <#
    .SYNOPSIS
        Installs Pester Mock stubs for Test-LibVipsAvailable and Invoke-LibVipsThumbnail
        inside the specified module. Call from a BeforeEach or It block.
    .PARAMETER ModuleName
        Module to mock inside. Default: 'MediaProcessing'.
    .PARAMETER Available
        Whether Test-LibVipsAvailable returns $true.
    .PARAMETER ExitCode
        Exit code Invoke-LibVipsThumbnail returns. 0 = success (stub files created).
    .PARAMETER Output
        Optional output strings returned by Invoke-LibVipsThumbnail.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)] [string]$ModuleName = 'MediaProcessing',
        [Parameter(Mandatory = $false)] [bool]$Available = $true,
        [Parameter(Mandatory = $false)] [int]$ExitCode = 0,
        [Parameter(Mandatory = $false)] [string[]]$Output = @()
    )

    $null = $Output

    # Store parameters in $script: scope so Pester mock bodies (which run in a deferred scope)
    # can read them without relying on closure capture of function parameters.
    $script:_LibVips_MockAvail = $Available
    $script:_LibVips_MockEC = $ExitCode

    $script:LastLibVipsArgs = $null

    if (-not (Get-Command -Name Mock -ErrorAction SilentlyContinue)) {
        Write-Warning "Pester 'Mock' not available in this scope; ensure helper is dot-sourced from a Pester test block."
        return
    }

    # Mock Test-LibVipsAvailable — reads $script:_LibVips_MockAvail to avoid closure capture issues
    try {
        Mock -CommandName Test-LibVipsAvailable -ModuleName $ModuleName -MockWith { return $script:_LibVips_MockAvail } | Out-Null
    }
    catch { Write-Verbose "Install-MockInvokeLibVips: Mock Test-LibVipsAvailable failed: $($_.Exception.Message)" }

    # Mock Invoke-LibVipsThumbnail — reads $script:_LibVips_MockEC to avoid closure capture issues
    Mock -CommandName Invoke-LibVipsThumbnail -ModuleName $ModuleName -MockWith {
        param(
            [string[]]$InputPaths,
            [string]$OutputDir,
            [int]$MaxDimension = 512
        )
        $script:LastLibVipsArgs = [PSCustomObject]@{
            InputPaths   = $InputPaths
            OutputDir    = $OutputDir
            MaxDimension = $MaxDimension
        }
        if ($script:_LibVips_MockEC -eq 0) {
            foreach ($p in $InputPaths) {
                $base = [System.IO.Path]::GetFileNameWithoutExtension($p)
                $stub = Join-Path $OutputDir "thumb_${base}.jpg"
                try {
                    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
                    $bitmap = New-Object System.Drawing.Bitmap 1,1
                    $bitmap.SetPixel(0,0,[System.Drawing.Color]::White)
                    $bitmap.Save($stub, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                    $bitmap.Dispose()
                }
                catch {
                    [System.IO.File]::WriteAllBytes($stub, [byte[]]@(
                            0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
                            0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xFF, 0xD9
                        ))
                }
            }
        }
        return [pscustomobject]@{ ExitCode = $script:_LibVips_MockEC; Output = @() }
    } | Out-Null
}

function Remove-MockInvokeLibVips {
    <#
    .SYNOPSIS
        Removes the libvips mock stubs installed by Install-MockInvokeLibVips.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)] [string]$ModuleName = 'MediaProcessing'
    )
    if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
        if ($PSCmdlet.ShouldProcess('Pester Mock registrations', 'Remove libvips mocks')) {
            Remove-Mock -CommandName Invoke-LibVipsThumbnail -ModuleName $ModuleName -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Test-LibVipsAvailable -ModuleName $ModuleName -ErrorAction SilentlyContinue
        }
    }
    try { $p = "Function:\$ModuleName\Test-LibVipsAvailable"; if (Test-Path -Path $p) { Remove-Item -Path $p -ErrorAction SilentlyContinue } } catch { Write-Verbose "Remove-MockInvokeLibVips: failed to remove Test-LibVipsAvailable function: $($_.Exception.Message)" }
    try { $p = "Function:\$ModuleName\Invoke-LibVipsThumbnail"; if (Test-Path -Path $p) { Remove-Item -Path $p -ErrorAction SilentlyContinue } } catch { Write-Verbose "Remove-MockInvokeLibVips: failed to remove Invoke-LibVipsThumbnail function: $($_.Exception.Message)" }
    $script:LastLibVipsArgs = $null
}

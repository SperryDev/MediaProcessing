<#
.SYNOPSIS
Test helper to install/remove a consistent mock for ImageMagick/Invoke-ImageMagick in Pester tests.

.DESCRIPTION
Provides two helpers:
- Install-MockInvokeImageMagick - installs Pester `Mock` implementations for `Test-ImageMagickAvailable` and `Invoke-ImageMagick` (module-scoped by default).
- Remove-MockInvokeImageMagick - removes the mocks and cleans up instrumentation variables.

The mock records the last arguments in `$script:LastImageMagickArgs` and simulates creation of the
expected output file by deriving the output path from the last argument (which ImageMagick uses as
the output file).

.PARAMETER ModuleName
Module where `Invoke-ImageMagick` should be mocked (default: 'MediaProcessing').

.PARAMETER Available
Whether Test-ImageMagickAvailable should return $true (default: $true).

.PARAMETER ExitCode
Exit code the `Invoke-ImageMagick` mock should return (default: 0).

.PARAMETER Output
Text output to return from the mock (default: '').

.PARAMETER AdditionalMock
Optional scriptblock invoked inside the mock after the standard behavior; receives the same `$lastArgs` array.

.EXAMPLE
# In a test BeforeEach:
. "$PSScriptRoot/helpers/MockInvokeImageMagick.ps1"
Install-MockInvokeImageMagick -ModuleName 'MediaProcessing'

# In AfterEach:
Remove-MockInvokeImageMagick -ModuleName 'MediaProcessing'
#>

function Install-MockInvokeImageMagick {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)] [string]$ModuleName = 'MediaProcessing',
        [Parameter(Mandatory = $false)] [bool]$Available = $true,
        [Parameter(Mandatory = $false)] [int]$ExitCode = 0,
        [Parameter(Mandatory = $false)] [string]$Output = '',
        [Parameter(Mandatory = $false)] [scriptblock]$AdditionalMock = $null
    )

    $null = $ExitCode; $null = $Output; $null = $AdditionalMock

    # Store in $script: scope so Pester mock bodies read the correct values without closure capture
    $script:_Magick_MockAvail = $Available
    $script:_Magick_MockEC = $ExitCode

    Remove-Variable -Name script:LastImageMagickArgs -ErrorAction SilentlyContinue
    Remove-Variable -Name global:LastImageMagickArgs -ErrorAction SilentlyContinue

    if (Get-Command -Name Mock -ErrorAction SilentlyContinue) {
        try { Mock -CommandName Test-ImageMagickAvailable -ModuleName $ModuleName -MockWith { return $script:_Magick_MockAvail } | Out-Null } catch { Write-Verbose "Install-MockInvokeImageMagick: Mock Test-ImageMagickAvailable failed: $($_.Exception.Message)" }

        try {
            $funcPath = "Function:\\$ModuleName\\Test-ImageMagickAvailable"
            if ($Available) {
                try { if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue } } catch { Write-Verbose "MockInvokeImageMagick: cleanup ignored: $($_.Exception.Message)" }
                try { Set-Item -Path $funcPath -Value { return $Available } -Force | Out-Null } catch { Write-Verbose "Install-MockInvokeImageMagick: failed to set module-scoped Test-ImageMagickAvailable: $($_.Exception.Message)" }
            }
            else {
                if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue }
            }
            try {
                $invokeFuncPath = "Function:\$ModuleName\Invoke-ImageMagick"
                if (Test-Path -Path $invokeFuncPath) { Remove-Item -Path $invokeFuncPath -ErrorAction SilentlyContinue }
                Set-Item -Path $invokeFuncPath -Value {
                    param($ArgList)

                    $lastArgs = $null
                    if ($PSBoundParameters.ContainsKey('Args')) { $lastArgs = $PSBoundParameters['Args'] }
                    elseif ($PSBoundParameters.ContainsKey('ArgList')) { $lastArgs = $PSBoundParameters['ArgList'] }
                    elseif ($args) { $lastArgs = $args } else { $lastArgs = @() }

                    $script:LastImageMagickArgs = $lastArgs

                    # ImageMagick: output path is the last argument
                    $outPath = $null
                    if ($lastArgs -and $lastArgs.Count -gt 0) {
                        $candidate = $lastArgs[$lastArgs.Count - 1]
                        if ($candidate -and -not ($candidate -like '-*') -and ($candidate -match '(?i)\.(jpg|jpeg|png|webp|bmp|heic|tiff|tif)$' -or $candidate -match '^[A-Za-z]:' -or $candidate -match '[\\/]')) {
                            $outPath = $candidate
                        }
                    }

                    if ($outPath -and -not ($outPath -like '-*')) {
                        $dir = Split-Path -Path $outPath -Parent
                        if (-not [string]::IsNullOrEmpty($dir)) { try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "MockInvokeImageMagick: failed to create directory '$dir': $($_.Exception.Message)" } }
                        try { New-Item -Path $outPath -ItemType File -Force | Out-Null } catch { Write-Verbose "MockInvokeImageMagick: failed to create stub output file '$outPath': $($_.Exception.Message)" }
                    }

                    if ($AdditionalMock -is [scriptblock]) { try { & $AdditionalMock $lastArgs } catch { Write-Verbose "MockInvokeImageMagick: AdditionalMock threw: $($_.Exception.Message)" } }
                    return [pscustomobject]@{ ExitCode = $ExitCode; Output = $Output }

                } -Force | Out-Null
            }
            catch { Write-Verbose "Install-MockInvokeImageMagick: failed to ensure module-scoped invoke stub: $($_.Exception.Message)" }
        }
        catch { Write-Verbose "Install-MockInvokeImageMagick: failed to ensure module-scoped helper function: $($_.Exception.Message)" }

        Mock -CommandName Invoke-ImageMagick -ModuleName $ModuleName -MockWith {
            # Pester 5: $PesterBoundParameters holds the params bound to the real mocked
            # function's signature. Using it avoids conflicts with the $args automatic variable
            # when the real function declares param([string[]]$Args).
            $callArgs = if ($PesterBoundParameters.ContainsKey('Args')) {
                $PesterBoundParameters['Args']
            }
            else { @() }

            $script:LastImageMagickArgs = $callArgs

            # Create stub output file at the last argument (the destination path) on success.
            if ($script:_Magick_MockEC -eq 0 -and $callArgs.Count -gt 0) {
                $outPath = $callArgs[-1]
                if ($outPath -and $outPath -notlike '-*' -and $outPath -match '\.') {
                    $dir = Split-Path -Path $outPath -Parent
                    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
                        New-Item -Path $dir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
                    }
                    try {
                        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
                        $bitmap = New-Object System.Drawing.Bitmap 1,1
                        $bitmap.SetPixel(0,0,[System.Drawing.Color]::White)
                        $bitmap.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                        $bitmap.Dispose()
                    }
                    catch {
                        [System.IO.File]::WriteAllBytes($outPath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xD9))
                    }
                }
            }

            return [pscustomobject]@{ ExitCode = $script:_Magick_MockEC; Output = @() }
        } | Out-Null
    }
    else {
        Write-Warning "Pester 'Mock' not available in this scope; ensure helper is dot-sourced from a Pester test block."
    }
}

function Remove-MockInvokeImageMagick {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)] [string]$ModuleName = 'MediaProcessing'
    )

    if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
        if ($PSCmdlet.ShouldProcess('Pester Mock registrations', 'Remove Invoke-ImageMagick/Test-ImageMagickAvailable mocks')) {
            Remove-Mock -CommandName Invoke-ImageMagick -ModuleName $ModuleName -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Test-ImageMagickAvailable -ModuleName $ModuleName -ErrorAction SilentlyContinue
        }
    }

    try { $funcPath = "Function:\$ModuleName\Test-ImageMagickAvailable"; if (Test-Path -Path $funcPath -PathType Any) { if ($PSCmdlet.ShouldProcess($funcPath, 'Remove injected helper')) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue } } } catch { Write-Verbose "Remove-MockInvokeImageMagick: failed to remove '$funcPath': $($_.Exception.Message)" }
    try { $invokePath = "Function:\$ModuleName\Invoke-ImageMagick"; if (Test-Path -Path $invokePath -PathType Any) { if ($PSCmdlet.ShouldProcess($invokePath, 'Remove module-scoped invoke stub')) { Remove-Item -Path $invokePath -ErrorAction SilentlyContinue } } } catch { Write-Verbose "Remove-MockInvokeImageMagick: failed to remove '$invokePath': $($_.Exception.Message)" }

    Remove-Variable -Name script:LastImageMagickArgs -ErrorAction SilentlyContinue
    Remove-Variable -Name global:LastImageMagickArgs -ErrorAction SilentlyContinue
}

function Create-MockInvokeImageMagickScript {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModuleName = 'MediaProcessing',
        [Parameter(Mandatory = $false)][bool]$Available = $true,
        [Parameter(Mandatory = $false)][int]$ExitCode = 0,
        [Parameter(Mandatory = $false)][string]$Output = '',
        [Parameter(Mandatory = $false)][scriptblock]$AdditionalMock = $null
    )

    $m = $ModuleName; $a = $Available; $e = $ExitCode; $o = $Output; $am = $AdditionalMock

    $sb = {
        Remove-Variable -Name script:LastImageMagickArgs -ErrorAction SilentlyContinue
        Remove-Variable -Name global:LastImageMagickArgs -ErrorAction SilentlyContinue

        if (-not (Get-Command -Name Mock -ErrorAction SilentlyContinue)) {
            Write-Warning "Pester 'Mock' not available in this scope; ensure helper is invoked from a Pester test block."
        }

        try { Mock -CommandName Test-ImageMagickAvailable -ModuleName $m -MockWith { return $a } | Out-Null } catch { Write-Output "Create-MockInvokeImageMagickScript: Mock Test-ImageMagickAvailable failed: $($_.Exception.Message)" }

        try {
            if (-not (Get-Module -Name $m -ErrorAction SilentlyContinue)) {
                $candidate = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
                if (Test-Path -Path $candidate) {
                    try { Import-Module (Resolve-Path -LiteralPath $candidate).Path -Force -ErrorAction Stop } catch { Write-Output "Create-MockInvokeImageMagickScript: failed to import module: $($_.Exception.Message)" }
                }
            }
            $funcPath = "Function:\\$m\\Test-ImageMagickAvailable"
            if ($a) {
                if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue }
                New-Item -Path $funcPath -Value { return $a } -Force | Out-Null
            }
            else {
                if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue }
            }
            try {
                $invokeFuncPath = "Function:\$m\Invoke-ImageMagick"
                if (Test-Path -Path $invokeFuncPath) { Remove-Item -Path $invokeFuncPath -ErrorAction SilentlyContinue }
                Set-Item -Path $invokeFuncPath -Value {
                    param($ArgList)
                    $lastArgs = $null
                    if ($PSBoundParameters.ContainsKey('Args')) { $lastArgs = $PSBoundParameters['Args'] }
                    elseif ($PSBoundParameters.ContainsKey('ArgList')) { $lastArgs = $PSBoundParameters['ArgList'] }
                    elseif ($args) { $lastArgs = $args } else { $lastArgs = @() }
                    $script:LastImageMagickArgs = $lastArgs
                    $outPath = $null
                    if ($lastArgs -and $lastArgs.Count -gt 0) {
                        $candidate = $lastArgs[$lastArgs.Count - 1]
                        if ($candidate -and -not ($candidate -like '-*') -and ($candidate -match '(?i)\.(jpg|jpeg|png|webp|bmp|heic|tiff|tif)$' -or $candidate -match '^[A-Za-z]:' -or $candidate -match '[\\/]')) { $outPath = $candidate }
                    }
                    if ($outPath -and -not ($outPath -like '-*')) {
                        $dir = Split-Path -Path $outPath -Parent
                        if (-not [string]::IsNullOrEmpty($dir)) { try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "MockInvokeImageMagick: failed to create dir: $($_.Exception.Message)" } }
                        try { New-Item -Path $outPath -ItemType File -Force | Out-Null } catch { Write-Verbose "MockInvokeImageMagick: failed to create output stub: $($_.Exception.Message)" }
                    }
                    if ($am -is [scriptblock]) { try { & $am $lastArgs } catch { Write-Verbose "MockInvokeImageMagick: AdditionalMock threw: $($_.Exception.Message)" } }
                    return [pscustomobject]@{ ExitCode = $e; Output = $o }
                } -Force | Out-Null
            }
            catch { Write-Verbose "Create-MockInvokeImageMagickScript: failed to ensure module-scoped invoke stub: $($_.Exception.Message)" }
        }
        catch { Write-Verbose "Create-MockInvokeImageMagickScript: failed to ensure module-scoped helper: $($_.Exception.Message)" }

        # Store ExitCode/Output/AdditionalMock in $script: scope so the MockWith scriptblock
        # (which runs in Pester's test scope) can read them without relying on nested closures.
        $script:__MockMagickEC = $e
        $script:__MockMagickOut = $o
        $script:__MockMagickAM = $am

        try {
            # No GetNewClosure() here — $script: variables carry the configuration instead.
            Mock -CommandName Invoke-ImageMagick -ModuleName $m -MockWith {
                param([string[]]$ArgsArray)
                # 'Args' prefix-matches '$ArgsArray'; $PSBoundParameters is runtime-populated.
                $lastArgs = $null
                if ($PSBoundParameters.ContainsKey('ArgsArray')) { $lastArgs = $PSBoundParameters['ArgsArray'] }
                elseif ($args) { $lastArgs = $args } else { $lastArgs = @() }
                $script:LastImageMagickArgs = $lastArgs
                $outPath = $null
                if ($lastArgs -and $lastArgs.Count -gt 0) {
                    $candidate = $lastArgs[$lastArgs.Count - 1]
                    if ($candidate -and -not ($candidate -like '-*') -and ($candidate -match '(?i)\.(jpg|jpeg|png|webp|bmp|heic|tiff|tif)$' -or $candidate -match '^[A-Za-z]:' -or $candidate -match '[\\/]')) { $outPath = $candidate }
                }
                if ($outPath -and -not ($outPath -like '-*')) {
                    $dir = Split-Path -Path $outPath -Parent
                    if (-not [string]::IsNullOrEmpty($dir)) {
                        try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "MockInvokeImageMagick: failed to create dir: $($_.Exception.Message)" }
                    }
                    try { New-Item -Path $outPath -ItemType File -Force | Out-Null } catch { Write-Verbose "MockInvokeImageMagick: failed to create output stub: $($_.Exception.Message)" }
                }
                if ($script:__MockMagickAM -is [scriptblock]) { try { & $script:__MockMagickAM $lastArgs } catch { Write-Verbose "MockInvokeImageMagick: AdditionalMock threw: $($_.Exception.Message)" } }
                return [pscustomobject]@{ ExitCode = $script:__MockMagickEC; Output = $script:__MockMagickOut }
            } | Out-Null
        }
        catch { Write-Output "Create-MockInvokeImageMagickScript: Mock Invoke-ImageMagick failed: $($_.Exception.Message)" }
    }.GetNewClosure()

    return $sb
}

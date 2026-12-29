<#
.SYNOPSIS
Test helper providing Create-MockInvokeRawTherapeeScript for reliable RawTherapee mocking in Pester.

.DESCRIPTION
Mirrors Create-MockInvokeFFmpegScript. Returns a scriptblock that, when executed in a Pester test
scope (e.g. `& (Create-MockInvokeRawTherapeeScript ...)`), installs:

- A module-scoped stub for Test-RawTherapeeAvailable (via Set-Item into the module's function drive)
- A module-scoped stub for Invoke-RawTherapee       (via Set-Item into the module's function drive)
- Pester-level Mock registrations as a reliable secondary layer

The Invoke-RawTherapee stub:
- Captures arguments in $script:LastRawTherapeeArgs
- Derives the output path from the argument after the -o flag
- Creates the stub output file ONLY when ExitCode = 0
- Accepts an optional AdditionalMock scriptblock (called with the captured args array)

.PARAMETER ModuleName
Module where stubs/mocks should target (default: 'MediaProcessing').

.PARAMETER Available
Whether Test-RawTherapeeAvailable returns $true (default: $true).

.PARAMETER ExitCode
Exit code returned by the Invoke-RawTherapee stub/mock (default: 0).

.PARAMETER Output
Text output returned by the stub/mock (default: '').

.PARAMETER AdditionalMock
Optional scriptblock called with the captured args array after stub execution.

.EXAMPLE
& (Create-MockInvokeRawTherapeeScript -Available $true)

.EXAMPLE
& (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 1 -Output 'fatal error')
#>

function Create-MockInvokeRawTherapeeScript {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModuleName = 'MediaProcessing',
        [Parameter(Mandatory = $false)][bool]$Available = $true,
        [Parameter(Mandatory = $false)][int]$ExitCode = 0,
        [Parameter(Mandatory = $false)][string]$Output = '',
        [Parameter(Mandatory = $false)][scriptblock]$AdditionalMock = $null
    )

    # Capture params as short locals so the returned scriptblock closure is simple and reliable.
    $m = $ModuleName; $a = $Available; $e = $ExitCode; $o = $Output; $am = $AdditionalMock

    $sb = {
        Remove-Variable -Name script:LastRawTherapeeArgs -ErrorAction SilentlyContinue
        Remove-Variable -Name global:LastRawTherapeeArgs -ErrorAction SilentlyContinue

        # ---- Pester-level Mock for Test-RawTherapeeAvailable ----
        try { Mock -CommandName Test-RawTherapeeAvailable -ModuleName $m -MockWith { return $a } | Out-Null }
        catch { Write-Output "Create-MockInvokeRawTherapeeScript: Mock Test-RawTherapeeAvailable failed: $($_.Exception.Message)" }

        # ---- Ensure module is loaded before injecting into its function drive ----
        if (-not (Get-Module -Name $m -ErrorAction SilentlyContinue)) {
            try { Import-Module -Name $m -Force -ErrorAction Stop }
            catch {
                $candidate = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
                if (Test-Path -Path $candidate) {
                    try { Import-Module (Resolve-Path -LiteralPath $candidate).Path -Force -ErrorAction Stop } catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: Import-Module fallback failed: $($_.Exception.Message)" }
                }
            }
        }

        # ---- Module-scoped Invoke-RawTherapee stub ----
        $invokeFuncPath = "Function:\$m\Invoke-RawTherapee"
        try {
            if (Test-Path -Path $invokeFuncPath) { Remove-Item -Path $invokeFuncPath -ErrorAction SilentlyContinue }
            Set-Item -Path $invokeFuncPath -Value {
                param([Alias('Args')][string[]]$ArgList)
                $lastArgs = if ($PSBoundParameters.ContainsKey('ArgList')) { $PSBoundParameters['ArgList'] } else { @() }
                $script:LastRawTherapeeArgs = $lastArgs
                Set-Variable -Name LastRawTherapeeArgs -Value $lastArgs -Scope Global -Force
                $outPath = $null
                for ($idx = 0; $idx -lt $lastArgs.Count - 1; $idx++) {
                    if ($lastArgs[$idx] -eq '-o') { $outPath = $lastArgs[$idx + 1]; break }
                }
                if ($e -eq 0 -and $outPath -and -not ($outPath -like '-*')) {
                    $dir = Split-Path -Path $outPath -Parent
                    if (-not [string]::IsNullOrEmpty($dir)) { try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: failed to create output dir: $($_.Exception.Message)" } }
                    try { New-Item -Path $outPath -ItemType File -Force | Out-Null } catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: failed to create stub output file: $($_.Exception.Message)" }
                }
                if ($am -is [scriptblock]) { try { & $am $lastArgs } catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: AdditionalMock threw: $($_.Exception.Message)" } }
                return [pscustomobject]@{ ExitCode = $e; Output = $o }
            } -Force | Out-Null
        }
        catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: failed to set module-scoped Invoke-RawTherapee: $($_.Exception.Message)" }

        # ---- Pester-level Mock for Invoke-RawTherapee (secondary layer) ----
        # Store ExitCode/Output/AdditionalMock in $script: scope so the MockWith scriptblock
        # (which runs in Pester's test scope) can read them without relying on nested closures.
        $script:__MockRtEC = $e
        $script:__MockRtOut = $o
        $script:__MockRtAm = $am
        try {
            # param([string[]]$ArgsArray) avoids collision with the $args automatic variable
            # and mirrors the Create-MockInvokeFFmpegScript convention.
            Mock -CommandName Invoke-RawTherapee -ModuleName $m -MockWith {
                param([Alias('Args')][string[]]$ArgsArray)

                $lastArgs = if ($PSBoundParameters.ContainsKey('ArgsArray')) { $PSBoundParameters['ArgsArray'] } else { @() }

                $script:LastRawTherapeeArgs = $lastArgs
                Set-Variable -Name LastRawTherapeeArgs -Value $lastArgs -Scope Global -Force

                # Derive output path from the argument following the -o flag.
                $outPath = $null
                for ($idx = 0; $idx -lt $lastArgs.Count - 1; $idx++) {
                    if ($lastArgs[$idx] -eq '-o') { $outPath = $lastArgs[$idx + 1]; break }
                }

                # Always create the stub output file when a valid path is found.
                # The ExitCode alone drives converted-vs-failed accounting in Convert-StillMedia / Convert-RawToDng.
                if ($outPath -and $outPath -match '(?i)\.(jpg|dng)$' -and -not ($outPath -like '-*')) {
                    $dir = Split-Path -Path $outPath -Parent
                    if (-not [string]::IsNullOrEmpty($dir)) {
                        try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: failed to create dir '$dir': $($_.Exception.Message)" }
                    }
                    try { New-Item -Path $outPath -ItemType File -Force | Out-Null } catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: failed to create stub output '$outPath': $($_.Exception.Message)" }
                }

                if ($script:__MockRtAm -is [scriptblock]) {
                    try { & $script:__MockRtAm $lastArgs } catch { Write-Verbose "Create-MockInvokeRawTherapeeScript: AdditionalMock threw: $($_.Exception.Message)" }
                }

                return [pscustomobject]@{ ExitCode = $script:__MockRtEC; Output = $script:__MockRtOut }
            } | Out-Null
        }
        catch { Write-Output "Create-MockInvokeRawTherapeeScript: Mock Invoke-RawTherapee failed: $($_.Exception.Message)" }
    }

    return $sb.GetNewClosure()
}

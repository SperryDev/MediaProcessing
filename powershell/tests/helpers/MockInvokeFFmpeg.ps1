<#
.SYNOPSIS
Test helper to install/remove a consistent mock for ffmpeg/Invoke-FFmpeg in Pester tests.

.DESCRIPTION
Provides two helpers:
- Install-MockInvokeFFmpeg - installs Pester `Mock` implementations for `Test-FFmpegAvailable` and `Invoke-FFmpeg` (module-scoped by default).
- Remove-MockInvokeFFmpeg - removes the mocks and cleans up instrumentation variables.

The mock records the last arguments in `$script:LastFFmpegArgs` and simulates creation of the expected MP4 output file by ensuring the parent directory exists and creating an empty file.
# PSScriptAnalyzer disable=PSAvoidUsingAutomaticVariable

.PARAMETER ModuleName
Module where `Invoke-FFmpeg` should be mocked (default: 'MediaProcessing').

.PARAMETER ExitCode
Exit code the `Invoke-FFmpeg` mock should return (default: 0).

.PARAMETER Output
Text output to return from the mock (default: '').

.PARAMETER AdditionalMock
Optional scriptblock that will be invoked inside the mock after the standard behavior; receives the same `$lastArgs` array.

.EXAMPLE
# In a test BeforeEach:
. "$PSScriptRoot/helpers/MockInvokeFFmpeg.ps1"
Install-MockInvokeFFmpeg -ModuleName 'MediaProcessing'

# In AfterEach:
Remove-MockInvokeFFmpeg -ModuleName 'MediaProcessing'
#>

function Install-MockInvokeFFmpeg {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)] [string]$ModuleName = 'MediaProcessing',
        [Parameter(Mandatory = $false)] [bool]$Available = $true,
        [Parameter(Mandatory = $false)] [int]$ExitCode = 0,
        [Parameter(Mandatory = $false)] [string]$Output = '',
        [Parameter(Mandatory = $false)] [scriptblock]$AdditionalMock = $null
    )

    # Use parameters explicitly to avoid PSReviewUnusedParameter warnings when referenced from nested scriptblocks
    $null = $ExitCode; $null = $Output; $null = $AdditionalMock

    # Store in $script: scope so Pester mock bodies read the correct values without closure capture
    $script:_FFmpeg_MockAvail = $Available
    $script:_FFmpeg_MockEC = $ExitCode

    # Ensure previous instrumentation cleaned
    Remove-Variable -Name script:LastFFmpegArgs -ErrorAction SilentlyContinue
    Remove-Variable -Name global:LastFFmpegArgs -ErrorAction SilentlyContinue

    # Mock Test-FFmpegAvailable so tests don't depend on real ffmpeg
    if (Get-Command -Name Mock -ErrorAction SilentlyContinue) {
        try { Mock -CommandName Test-FFmpegAvailable -ModuleName $ModuleName -MockWith { return $script:_FFmpeg_MockAvail } | Out-Null } catch { Write-Verbose "Install-MockInvokeFFmpeg: Mock Test-FFmpegAvailable failed: $($_.Exception.Message)" }

        # Fallback: create a global Test-FFmpegAvailable helper when Mock isn't available in this scope
        if (-not (Get-Command -Name Test-FFmpegAvailable -ErrorAction SilentlyContinue)) {
            try { Set-Item -Path 'Function:\Test-FFmpegAvailable' -Value { return $Available } -Force | Out-Null; Write-Verbose 'Install-MockInvokeFFmpeg: created global Test-FFmpegAvailable fallback' } catch { Write-Verbose "Install-MockInvokeFFmpeg: failed to create global Test-FFmpegAvailable fallback: $($_.Exception.Message)" }
        }

        # Ensure a module-scoped Test-FFmpegAvailable function exists with the desired availability so the module's own calls resolve reliably
        try {
            $funcPath = "Function:\\$ModuleName\\Test-FFmpegAvailable"
            if ($Available) {
                try { if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue } } catch { Write-Verbose "MockInvokeFFmpeg: cleanup ignored: $($_.Exception.Message)" }
                try { Set-Item -Path $funcPath -Value { return $Available } -Force | Out-Null } catch { Write-Verbose "Install-MockInvokeFFmpeg: failed to set module-scoped Test-FFmpegAvailable: $($_.Exception.Message)" }
            }
            else {
                if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue }
            }
            # Also inject a module-scoped Invoke-FFmpeg stub so module internals use an overrideable function
            try {
                $invokeFuncPath = "Function:\$ModuleName\Invoke-FFmpeg"
                if (Test-Path -Path $invokeFuncPath) { Remove-Item -Path $invokeFuncPath -ErrorAction SilentlyContinue }
                Set-Item -Path $invokeFuncPath -Value {
                    param([Alias('Args')] $ArgList)

                    $lastArgs = $null
                    if ($PSBoundParameters.ContainsKey('ArgList')) { $lastArgs = $PSBoundParameters['ArgList'] }
                    else { $lastArgs = @() }

                    $script:LastFFmpegArgs = $lastArgs
                    Set-Variable -Name 'LastFFmpegArgs' -Value $lastArgs -Scope Global -Force

                    $outPath = $null
                    $inpIndex = [array]::IndexOf($lastArgs, '-i')
                    $inpPath = if ($inpIndex -ge 0 -and ($inpIndex + 1 -lt $lastArgs.Count)) { $lastArgs[$inpIndex + 1] } else { $null }
                    $lastCandidate = $lastArgs | Select-Object -Last 1
                    if ($lastCandidate -and -not ($lastCandidate -like '-*') -and $lastCandidate -match '(?i)\.(jpg|jpeg|png|webp|bmp)$') { $outPath = $lastCandidate }
                    if (-not $outPath -and $inpPath -and -not ($inpPath -like '-*') -and $inpPath -match '(?i)\.(mov|avi|mkv)$') {
                        $outPath = [System.IO.Path]::ChangeExtension($inpPath, '.mp4')
                    }
                    if (-not $outPath) { $outPath = ($lastArgs | Where-Object { $_ -match '(?i)\.mp4$' -and $_ -ne $inpPath } | Select-Object -Last 1) }

                    if ($ExitCode -eq 0 -and $outPath -and ($outPath -match '(?i)\.(mp4|jpg|jpeg|png|webp|bmp)$') -and -not ($outPath -like '-*')) {
                        $dir = Split-Path -Path $outPath -Parent
                        if (-not [string]::IsNullOrEmpty($dir)) { try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "MockInvokeFFmpeg: failed to create directory '$dir': $($_.Exception.Message)" } }
                        try { Set-Content -LiteralPath $outPath -Value 'ffmpeg-stub' -Force | Out-Null } catch { Write-Verbose "MockInvokeFFmpeg: failed to create stub output file '$outPath': $($_.Exception.Message)" }
                    }

                    if ($AdditionalMock -is [scriptblock]) { try { & $AdditionalMock $lastArgs } catch { Write-Verbose "MockInvokeFFmpeg: AdditionalMock threw: $($_.Exception.Message)" } }
                    return [pscustomobject]@{ ExitCode = $ExitCode; Output = $Output }

                } -Force | Out-Null
            }
            catch { Write-Verbose "Install-MockInvokeFFmpeg: failed to ensure module-scoped invoke stub: $($_.Exception.Message)" }
        }
        catch { Write-Verbose "Install-MockInvokeFFmpeg: failed to ensure module-scoped helper function '$funcPath': $($_.Exception.Message)" }

        Mock -CommandName Invoke-FFmpeg -ModuleName $ModuleName -MockWith {
            param($ArgList)

            # Capture args robustly whether passed named or positionally
            $lastArgs = $null
            if ($PSBoundParameters.ContainsKey('Args')) { $lastArgs = $PSBoundParameters['Args'] }
            elseif ($PSBoundParameters.ContainsKey('ArgList')) { $lastArgs = $PSBoundParameters['ArgList'] }
            else { $lastArgs = @() }

            # Record the last args in script and global scope for tests to inspect
            $script:LastFFmpegArgs = $lastArgs
            Set-Variable -Name 'LastFFmpegArgs' -Value $lastArgs -Scope Global -Force

            # Determine output: still-image last arg first (thumbnail), then .mov→.mp4 from -i, then any non-input .mp4 token
            $outPath = $null
            $inpIndex = [array]::IndexOf($lastArgs, '-i')
            $inpPath = if ($inpIndex -ge 0 -and ($inpIndex + 1 -lt $lastArgs.Count)) { $lastArgs[$inpIndex + 1] } else { $null }
            $lastCandidate = $lastArgs | Select-Object -Last 1
            if ($lastCandidate -and -not ($lastCandidate -like '-*') -and $lastCandidate -match '(?i)\.(jpg|jpeg|png|webp|bmp)$') { $outPath = $lastCandidate }
            if (-not $outPath -and $inpPath -and -not ($inpPath -like '-*') -and $inpPath -match '(?i)\.(mov|avi|mkv)$') {
                $outPath = [System.IO.Path]::ChangeExtension($inpPath, '.mp4')
            }
            if (-not $outPath) { $outPath = ($lastArgs | Where-Object { $_ -match '(?i)\.mp4$' -and $_ -ne $inpPath } | Select-Object -Last 1) }

            if ($script:_FFmpeg_MockEC -eq 0 -and $outPath -and ($outPath -match '(?i)\.(mp4|jpg|jpeg|png|webp|bmp)$') -and -not ($outPath -like '-*')) {
                $dir = Split-Path -Path $outPath -Parent
                if (-not [string]::IsNullOrEmpty($dir)) {
                    try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "MockInvokeFFmpeg: failed to create directory '$dir': $($_.Exception.Message)" }
                }
                        try { Set-Content -LiteralPath $outPath -Value 'ffmpeg-stub' -Force | Out-Null } catch { Write-Verbose "MockInvokeFFmpeg: failed to create stub output file '$outPath': $($_.Exception.Message)" }
            }

            return [pscustomobject]@{ ExitCode = $script:_FFmpeg_MockEC; Output = $Output }
        } | Out-Null
    }
    else {
        Write-Warning "Pester 'Mock' not available in this scope; ensure helper is dot-sourced from a Pester test block."
    }
}

function Remove-MockInvokeFFmpeg {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)] [string]$ModuleName = 'MediaProcessing'
    )

    if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
        if ($PSCmdlet.ShouldProcess('Pester Mock registrations', 'Remove Invoke-FFmpeg/Test-FFmpegAvailable mocks')) {
            Remove-Mock -CommandName Invoke-FFmpeg -ModuleName $ModuleName -ErrorAction SilentlyContinue
            Remove-Mock -CommandName Test-FFmpegAvailable -ModuleName $ModuleName -ErrorAction SilentlyContinue
        }
    }

    # Remove any module-scoped injected helper functions
    try { $funcPath = "Function:\$ModuleName\Test-FFmpegAvailable"; if (Test-Path -Path $funcPath -PathType Any) { if ($PSCmdlet.ShouldProcess($funcPath, 'Remove injected helper')) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue } } } catch { Write-Verbose "Remove-MockInvokeFFmpeg: failed to remove injected helper '$funcPath': $($_.Exception.Message)" }
    try { $invokePath = "Function:\$ModuleName\Invoke-FFmpeg"; if (Test-Path -Path $invokePath -PathType Any) { if ($PSCmdlet.ShouldProcess($invokePath, 'Remove module-scoped invoke stub')) { Remove-Item -Path $invokePath -ErrorAction SilentlyContinue } } } catch { Write-Verbose "Remove-MockInvokeFFmpeg: failed to remove injected invoke stub '$invokePath': $($_.Exception.Message)" }
    try { $globalInvokePath = 'Function:\Invoke-FFmpeg'; if (Test-Path -Path $globalInvokePath -PathType Any) { if ($PSCmdlet.ShouldProcess($globalInvokePath, 'Remove global invoke stub')) { Remove-Item -Path $globalInvokePath -ErrorAction SilentlyContinue } } } catch { Write-Verbose "Remove-MockInvokeFFmpeg: failed to remove global invoke stub '$globalInvokePath': $($_.Exception.Message)" }

    Remove-Variable -Name script:LastFFmpegArgs -ErrorAction SilentlyContinue
    Remove-Variable -Name global:LastFFmpegArgs -ErrorAction SilentlyContinue
}
# Create a scriptblock that will install the mocks when executed in the caller's scope.
# Prefer executing the returned scriptblock from your test (e.g. `& (Create-MockInvokeFFmpegScript ...)`).
# This ensures the Pester Mock registrations happen in the test scope and that a module-scoped
# `Test-FFmpegAvailable` helper is injected so module code resolves the mocked availability reliably.
function Create-MockInvokeFFmpegScript {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModuleName = 'MediaProcessing',
        [Parameter(Mandatory = $false)][bool]$Available = $true,
        [Parameter(Mandatory = $false)][int]$ExitCode = 0,
        [Parameter(Mandatory = $false)][string]$Output = '',
        [Parameter(Mandatory = $false)][scriptblock]$AdditionalMock = $null,
        [Parameter(Mandatory = $false)][switch]$Throws,
        [Parameter(Mandatory = $false)][string]$ThrowMessage = 'ffmpeg not found'
    )

    $m = $ModuleName; $a = $Available; $e = $ExitCode; $o = $Output; $am = $AdditionalMock; $t = $Throws; $tm = $ThrowMessage

    $sb = {
        # Use captured variables $m, $a, $e, $o, $am from the enclosing scope
        # Ensure previous instrumentation cleaned
        Remove-Variable -Name script:LastFFmpegArgs -ErrorAction SilentlyContinue
        Remove-Variable -Name global:LastFFmpegArgs -ErrorAction SilentlyContinue

        if (-not (Get-Command -Name Mock -ErrorAction SilentlyContinue)) {
            Write-Warning "Pester 'Mock' not available in this scope; ensure helper is invoked from a Pester test block. Proceeding to inject module-scoped stubs where possible."
        }

        try { Mock -CommandName Test-FFmpegAvailable -ModuleName $m -MockWith { return $a } | Out-Null } catch { Write-Output "Create-MockInvokeFFmpegScript: Mock Test-FFmpegAvailable failed: $($_.Exception.Message)" }

        # Fallback: if Mock couldn't register a Test-FFmpegAvailable mock in this scope, ensure a global helper exists so tests can still validate availability
        if (-not (Get-Command -Name Test-FFmpegAvailable -ErrorAction SilentlyContinue)) {
            try { Set-Item -Path 'Function:\Test-FFmpegAvailable' -Value { return $a } -Force | Out-Null; Write-Output 'Create-MockInvokeFFmpegScript: created global Test-FFmpegAvailable fallback' } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create global Test-FFmpegAvailable fallback: $($_.Exception.Message)" }
        }

        # Ensure a module-scoped Test-FFmpegAvailable function exists with the desired availability so the module's own calls resolve reliably
        try {
            # Ensure module is loaded in this session so we can inject functions into its function drive
            if (-not (Get-Module -Name $m -ErrorAction SilentlyContinue)) {
                try { Import-Module -Name $m -Force -ErrorAction Stop; Write-Output "Create-MockInvokeFFmpegScript: Imported module '$m' by name" } catch {
                    # Try loading from repository relative path if name import fails
                    $candidate = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
                    if (Test-Path -Path $candidate) {
                        try { Import-Module (Resolve-Path -LiteralPath $candidate).Path -Force -ErrorAction Stop; Write-Output "Create-MockInvokeFFmpegScript: Imported module from path: $candidate" } catch { Write-Output "Create-MockInvokeFFmpegScript: failed to import module by name or path: $($_.Exception.Message)" }
                    }
                    else { Write-Output "Create-MockInvokeFFmpegScript: failed to import module '$m' by name and candidate path not found: $($_.Exception.Message)" }
                }
            }
            $funcPath = "Function:\\$m\\Test-FFmpegAvailable"
            if ($a) {
                if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue }
                New-Item -Path $funcPath -Value { return $a } -Force | Out-Null
            }
            else {
                if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue }
            }
            # Also inject a module-scoped Invoke-FFmpeg stub so module internals use an overrideable function
            try {
                $invokeFuncPath = "Function:\$m\Invoke-FFmpeg"
                if (Test-Path -Path $invokeFuncPath) { Remove-Item -Path $invokeFuncPath -ErrorAction SilentlyContinue }
                Write-Output "Create-MockInvokeFFmpegScript: creating module-scoped invoke stub at $invokeFuncPath"
                Set-Item -Path $invokeFuncPath -Value {
                    # PSScriptAnalyzer disable=PSAvoidUsingAutomaticVariable
                    param([Alias('Args','ArgList')] $InvocationArgs)
                    # PSScriptAnalyzer enable=PSAvoidUsingAutomaticVariable

                    if ($t) { throw $tm }

                    $lastArgs = $null
                    if ($PSBoundParameters.ContainsKey('InvocationArgs')) { $lastArgs = $PSBoundParameters['InvocationArgs'] }
                    else { $lastArgs = @() }

                    $script:LastFFmpegArgs = $lastArgs
                    Set-Variable -Name 'LastFFmpegArgs' -Value $lastArgs -Scope Global -Force

                    $outPath = $null
                    $inpIndex = [array]::IndexOf($lastArgs, '-i')
                    $inpPath = if ($inpIndex -ge 0 -and ($inpIndex + 1 -lt $lastArgs.Count)) { $lastArgs[$inpIndex + 1] } else { $null }
                    # Check last arg first: still-image output (thumbnail extraction) takes priority so .mp4 input isn't confused for output
                    $lastCandidate = $lastArgs | Select-Object -Last 1
                    if ($lastCandidate -and -not ($lastCandidate -like '-*') -and $lastCandidate -match '(?i)\.(jpg|jpeg|png|webp|bmp)$') {
                        $outPath = $lastCandidate
                    }
                    if (-not $outPath -and $inpPath -and -not ($inpPath -like '-*') -and ($inpPath -match '[\\/]' -or $inpPath -match '(?i)\.mov$' -or $inpPath -match '^[A-Za-z]:') -and $inpPath -match '(?i)\.(mov|avi|mkv)$') {
                        $outPath = [System.IO.Path]::ChangeExtension($inpPath, '.mp4')
                    }
                    if (-not $outPath) { $outPath = ($lastArgs | Where-Object { $_ -match '(?i)\.mp4$' -and $_ -ne $inpPath } | Select-Object -Last 1) }

                    if ($e -eq 0 -and $am -isnot [scriptblock] -and $outPath -and ($outPath -match '(?i)\.(mp4|jpg|jpeg|png|webp|bmp)$') -and -not ($outPath -like '-*')) {
                        $dir = Split-Path -Path $outPath -Parent
                        if (-not [string]::IsNullOrEmpty($dir)) { try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create directory '$dir': $($_.Exception.Message)" } }
                        try { Set-Content -LiteralPath $outPath -Value 'ffmpeg-stub' -Force | Out-Null } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create stub output file '$outPath': $($_.Exception.Message)" }
                    }

                    if ($am -is [scriptblock]) { try { & $am $lastArgs } catch { Write-Verbose "Create-MockInvokeFFmpegScript: AdditionalMock threw: $($_.Exception.Message)" } }
                    return [pscustomobject]@{ ExitCode = $e; Output = $o }

                } -Force | Out-Null
            }
            catch {
                Write-Verbose "Create-MockInvokeFFmpegScript: failed to ensure module-scoped invoke stub: $($_.Exception.Message)"
                # Fallback: create a global invoke stub to ensure tests running in Pester can override module behavior even when module-scoped injection isn't permitted
                try {
                    $globalInvokePath = 'Function:\Invoke-FFmpeg'
                    if (Test-Path -Path $globalInvokePath) { Remove-Item -Path $globalInvokePath -ErrorAction SilentlyContinue }
                    Write-Output "Create-MockInvokeFFmpegScript: creating global invoke stub at $globalInvokePath"
                    Set-Item -Path $globalInvokePath -Value {
                        param([Alias('Args','ArgList')] $InvocationArgs)

                        $lastArgs = $null
                        if ($PSBoundParameters.ContainsKey('InvocationArgs')) { $lastArgs = $PSBoundParameters['InvocationArgs'] }
                        else { $lastArgs = @() }

                        $script:LastFFmpegArgs = $lastArgs
                        Set-Variable -Name 'LastFFmpegArgs' -Value $lastArgs -Scope Global -Force

                        $outPath = $null
                        $inpIndex = [array]::IndexOf($lastArgs, '-i')
                        $inpPath = if ($inpIndex -ge 0 -and ($inpIndex + 1 -lt $lastArgs.Count)) { $lastArgs[$inpIndex + 1] } else { $null }
                        # Check last arg first: still-image output (thumbnail extraction) takes priority so .mp4 input isn't confused for output
                        $lastCandidate = $lastArgs | Select-Object -Last 1
                        if ($lastCandidate -and -not ($lastCandidate -like '-*') -and $lastCandidate -match '(?i)\.(jpg|jpeg|png|webp|bmp)$') { $outPath = $lastCandidate }
                        if (-not $outPath -and $inpPath -and -not ($inpPath -like '-*') -and $inpPath -match '(?i)\.(mov|avi|mkv)$') {
                            $outPath = [System.IO.Path]::ChangeExtension($inpPath, '.mp4')
                        }
                        if (-not $outPath) { $outPath = ($lastArgs | Where-Object { $_ -match '(?i)\.mp4$' -and $_ -ne $inpPath } | Select-Object -Last 1) }

                        if ($e -eq 0 -and $am -isnot [scriptblock] -and $outPath -and ($outPath -match '(?i)\.(mp4|jpg|jpeg|png|webp|bmp)$') -and -not ($outPath -like '-*')) {
                            $dir = Split-Path -Path $outPath -Parent
                            if (-not [string]::IsNullOrEmpty($dir)) { try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create directory '$dir': $($_.Exception.Message)" } }
                            try { Set-Content -LiteralPath $outPath -Value 'ffmpeg-stub' -Force | Out-Null } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create stub output file '$outPath': $($_.Exception.Message)" }
                        }

                        if ($am -is [scriptblock]) { try { & $am $lastArgs } catch { Write-Verbose "Create-MockInvokeFFmpegScript: AdditionalMock threw: $($_.Exception.Message)" } }
                        return [pscustomobject]@{ ExitCode = $e; Output = $o }

                    } -Force | Out-Null
                }
                catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to ensure global invoke stub: $($_.Exception.Message)" }
            }

            # Ensure global stubs exist as a reliable fallback for environments where module-scoped injection is restricted
            try {
                $globalInvokePath = 'Function:\Invoke-FFmpeg'
                if (-not (Test-Path -Path $globalInvokePath)) {
                    Set-Item -Path $globalInvokePath -Value {
                        param([Alias('Args')] $ArgList)
                        $lastArgs = $null
                        if ($PSBoundParameters.ContainsKey('ArgList')) { $lastArgs = $PSBoundParameters['ArgList'] }
                        else { $lastArgs = @() }
                        $script:LastFFmpegArgs = $lastArgs
                        Set-Variable -Name 'LastFFmpegArgs' -Value $lastArgs -Scope Global -Force
                        $outPath = $null
                        $inpIndex = [array]::IndexOf($lastArgs, '-i')
                        $inpPath = if ($inpIndex -ge 0 -and ($inpIndex + 1 -lt $lastArgs.Count)) { $lastArgs[$inpIndex + 1] } else { $null }
                        $lastCandidate = $lastArgs | Select-Object -Last 1
                        if ($lastCandidate -and -not ($lastCandidate -like '-*') -and $lastCandidate -match '(?i)\.(jpg|jpeg|png|webp|bmp)$') { $outPath = $lastCandidate }
                        if (-not $outPath -and $inpPath -and $inpPath -match '(?i)\.(mov|avi|mkv)$') { $outPath = [System.IO.Path]::ChangeExtension($inpPath, '.mp4') }
                        if (-not $outPath) { $outPath = ($lastArgs | Where-Object { $_ -match '(?i)\.mp4$' -and $_ -ne $inpPath } | Select-Object -Last 1) }
                        if ($e -eq 0 -and $am -isnot [scriptblock] -and $outPath -and ($outPath -match '(?i)\.(mp4|jpg|jpeg|png|webp|bmp)$') -and -not ($outPath -like '-*')) {
                            $dir = Split-Path -Path $outPath -Parent
                            if (-not [string]::IsNullOrEmpty($dir)) { try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create directory '$dir': $($_.Exception.Message)" } }
                            try { Set-Content -LiteralPath $outPath -Value 'ffmpeg-stub' -Force | Out-Null } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create stub output file '$outPath': $($_.Exception.Message)" }
                        }
                        if ($am -is [scriptblock]) { try { & $am $lastArgs } catch { Write-Verbose "Create-MockInvokeFFmpegScript: AdditionalMock threw: $($_.Exception.Message)" } }
                        return [pscustomobject]@{ ExitCode = $e; Output = $o }
                    } -Force | Out-Null
                }
                $globalTestPath = 'Function:\Test-FFmpegAvailable'
                if (-not (Test-Path -Path $globalTestPath)) { Set-Item -Path $globalTestPath -Value { return $a } -Force | Out-Null }
            }
            catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed ensuring global stubs: $($_.Exception.Message)" }
        }
        catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to ensure module-scoped helper function '$funcPath': $($_.Exception.Message)" }

        # Store ExitCode/Output/AdditionalMock in $script: scope so the MockWith scriptblock
        # (which runs in Pester's test scope) can read them without relying on nested closures.
        $script:__MockFFmpegEC = $e
        $script:__MockFFmpegOut = $o
        $script:__MockFFmpegAM = $am

        try {
            # No GetNewClosure() here — $script: variables carry the configuration instead.
            Mock -CommandName Invoke-FFmpeg -ModuleName $m -MockWith {
                    param([Alias('Args')] $ArgList)
                if ($t) { throw $tm }

                # Capture named or positional args through ArgList alias.
                $lastArgs = $null
                if ($PSBoundParameters.ContainsKey('ArgList')) { $lastArgs = $PSBoundParameters['ArgList'] }
                else { $lastArgs = @() }

                $script:LastFFmpegArgs = $lastArgs
                Set-Variable -Name 'LastFFmpegArgs' -Value $lastArgs -Scope Global -Force

                # Determine output path:
                # 1) last arg when it's a still-image extension (thumbnail extraction — takes priority so .mp4 input isn't confused for output)
                # 2) .mp4 from video input via -i (for ConvertMovToMp4 tests)
                # 3) explicit .mp4 token (excluding the -i input path)
                $outPath = $null
                $inpIndex = [array]::IndexOf($lastArgs, '-i')
                $inpPath = if ($inpIndex -ge 0 -and ($inpIndex + 1 -lt $lastArgs.Count)) { $lastArgs[$inpIndex + 1] } else { $null }
                $lastCandidate = $lastArgs | Select-Object -Last 1
                if ($lastCandidate -and -not ($lastCandidate -like '-*') -and $lastCandidate -match '(?i)\.(jpg|jpeg|png|webp|bmp)$') {
                    $outPath = $lastCandidate
                }
                if (-not $outPath -and $inpPath -and -not ($inpPath -like '-*') -and $inpPath -match '(?i)\.(mov|avi|mkv)$') {
                    $outPath = [System.IO.Path]::ChangeExtension($inpPath, '.mp4')
                }
                if (-not $outPath) { $outPath = ($lastArgs | Where-Object { $_ -match '(?i)\.mp4$' -and $_ -ne $inpPath } | Select-Object -Last 1) }

                if ($script:__MockFFmpegEC -eq 0 -and $script:__MockFFmpegAM -isnot [scriptblock] -and $outPath -and ($outPath -match '(?i)\.(mp4|jpg|jpeg|png|webp|bmp)$') -and -not ($outPath -like '-*')) {
                    $dir = Split-Path -Path $outPath -Parent
                    if (-not [string]::IsNullOrEmpty($dir)) {
                        try { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create directory '$dir': $($_.Exception.Message)" }
                    }
                    try { Set-Content -LiteralPath $outPath -Value 'ffmpeg-stub' -Force | Out-Null } catch { Write-Verbose "Create-MockInvokeFFmpegScript: failed to create stub output file '$outPath': $($_.Exception.Message)" }
                }

                if ($script:__MockFFmpegAM -is [scriptblock]) {
                    try { & $script:__MockFFmpegAM $lastArgs } catch { Write-Verbose "Create-MockInvokeFFmpegScript: AdditionalMock threw: $($_.Exception.Message)" }
                }

                return [pscustomobject]@{ ExitCode = $script:__MockFFmpegEC; Output = $script:__MockFFmpegOut }
            } | Out-Null
        }
        catch { Write-Output "Create-MockInvokeFFmpegScript: Mock Invoke-FFmpeg failed: $($_.Exception.Message)" }
    }.GetNewClosure()

    return $sb
}

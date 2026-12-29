# InstallMediaProcessing.ps1
<#!
.SYNOPSIS
    Installs the MediaProcessing PowerShell module from a source directory to a user-local modules folder.

.DESCRIPTION
    This script provides two functions:
    - Install-MediaProcessing: Installs the MediaProcessing module, optionally checking for dependencies (exiftool, ffmpeg), and supports force overwrite and WhatIf scenarios.
    - Repair-MediaProcessing: Removes and reinstalls the MediaProcessing module, preserving the same options as Install-MediaProcessing.

.PARAMETER SkipDependencies
    Skips checking for required dependencies (exiftool, ffmpeg).

.PARAMETER Force
    Forces overwrite of the destination if it already exists.

.PARAMETER SourcePath
    Path to the source files to install (default: src folder relative to script).

.PARAMETER DestinationPath
    Path to install the module (default: user's LOCALAPPDATA PowerShell Modules folder).

.EXAMPLE
    Install-MediaProcessing
    Installs the module with default options.

.EXAMPLE
    Install-MediaProcessing -Force
    Installs the module, overwriting any existing installation.

.EXAMPLE
    Repair-MediaProcessing
    Removes and reinstalls the module.

.NOTES
    Author: Your Name
    Date: $(Get-Date -Format yyyy-MM-dd)
    Requires: PowerShell 7.2+
#>

function Get-PreferredOnnxTier {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    try {
        $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
    }
    catch {
        Write-Verbose "Get-PreferredOnnxTier: Win32_VideoController query failed: $($_.Exception.Message)"
        return 'cpu'
    }

    foreach ($gpu in $gpus) {
        $name = [string]$gpu.Name
        if ($name -match 'NVIDIA') {
            return 'gpu'
        }
    }

    # Check for DirectX 12 capability via driver version (major >= 20 covers all DX12 AMD/Intel drivers).
    foreach ($gpu in $gpus) {
        $driverVersion = [string]$gpu.DriverVersion
        if ($driverVersion -match '^(\d+)\.') {
            $major = [int]$Matches[1]
            if ($major -ge 20) {
                return 'directml'
            }
        }
    }

    return 'cpu'
}

function Get-PreferredOnnxPackage {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    switch (Get-PreferredOnnxTier) {
        'gpu'      { return 'Microsoft.ML.OnnxRuntime.Gpu' }
        'directml' { return 'Microsoft.ML.OnnxRuntime.DirectML' }
        default    { return 'Microsoft.ML.OnnxRuntime' }
    }
}

<#
.PARAMETER DestinationPath
    Destination installation path.
.EXAMPLE
    Install-MediaProcessing -Force
.OUTPUTS
    PSCustomObject { Success, DestinationPath, Message, Details }
#>
function Install-MediaProcessing {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [switch]$SkipDependencies,
        [switch]$Force,
        [string]$SourcePath = (Join-Path $PSScriptRoot 'src'),
        [string]$DestinationPath = (Join-Path $env:LOCALAPPDATA 'PowerShell\Modules\MediaProcessing')
    )

    $details = @{}

    if (-not (Test-Path -LiteralPath $SourcePath)) {
        return [pscustomobject]@{ Success = $false; DestinationPath = $DestinationPath; Message = 'Source path not found'; Details = @{ SourcePath = $SourcePath } }
    }

    if (-not $SkipDependencies) {
        $missingRequired = [System.Collections.ArrayList]::new()
        $missingOptional = [System.Collections.ArrayList]::new()
        $missingRuntimePrerequisites = [System.Collections.ArrayList]::new()

        if (-not (Get-Command exiftool -ErrorAction SilentlyContinue)) { [void]$missingRequired.Add('exiftool') }
        if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { [void]$missingRequired.Add('ffmpeg') }

        if (-not (Get-Command magick -ErrorAction SilentlyContinue)) { [void]$missingOptional.Add('ImageMagick (magick)') }
        if (-not (Get-Command vipsthumbnail -ErrorAction SilentlyContinue)) { [void]$missingOptional.Add('libvips (vipsthumbnail)') }
        if (-not (Get-Command rawTherapee-cli -ErrorAction SilentlyContinue)) { [void]$missingOptional.Add('rawTherapee-cli') }

        if (-not (Test-PythonAvailable)) { [void]$missingRuntimePrerequisites.Add('Python 3.10+') }
        if (-not (Test-SqliteAvailable)) { [void]$missingRuntimePrerequisites.Add('Microsoft.Data.Sqlite') }
        if (-not (Test-LocalLlmAvailable)) { [void]$missingRuntimePrerequisites.Add('LLamaSharp') }
        if (-not (Test-OnnxRuntimeAvailable)) { [void]$missingRuntimePrerequisites.Add((Get-PreferredOnnxPackage)) }

        $details['MissingDependencies'] = $missingRequired
        $details['MissingOptionalDependencies'] = $missingOptional
        $details['MissingRuntimePrerequisites'] = $missingRuntimePrerequisites

        if ($missingRequired.Count -gt 0 -and -not $Force) {
            return [pscustomobject]@{ Success = $false; DestinationPath = $DestinationPath; Message = 'Missing dependencies'; Details = $details }
        }
    }

    # Download the correct OnnxRuntime DLL set for this machine's hardware tier.
    # ModelManager functions are available when this file is dot-sourced as part of the module;
    # skip silently if they are not present (e.g. standalone install without module loaded).
    if (Get-Command -Name 'Get-ModelManifest' -ErrorAction SilentlyContinue) {
        try {
            $onnxManifest = Get-ModelManifest
            if ($null -ne $onnxManifest -and $onnxManifest.ContainsKey('onnxPackages') -and
                -not (Test-OnnxLibCurrent -Manifest $onnxManifest)) {
                $tier      = Get-PreferredOnnxTier
                $tierEntry = $onnxManifest.onnxPackages.tiers[$tier]
                if ($null -ne $tierEntry) {
                    $libDir = Join-Path $SourcePath 'lib'
                    Write-Verbose "Install-MediaProcessing: downloading OnnxRuntime DLLs for tier '$tier'..."
                    $job    = Invoke-OnnxLibUpdateJob -Tier $tier -TierEntry $tierEntry -LibDir $libDir
                    $done   = Wait-Job -Job $job -Timeout 600
                    $result = if ($done) { Receive-Job -Job $job } else { $null }
                    Remove-Job -Job $job -ErrorAction SilentlyContinue
                    if (-not $done -or -not $result -or -not $result.Success) {
                        $err = if ($result -and $result.Error) { $result.Error } else { 'timed out' }
                        Write-Warning "Install-MediaProcessing: OnnxRuntime DLL download failed ($err). CPU fallback DLLs will be used."
                    }
                }
            }
        }
        catch {
            Write-Warning "Install-MediaProcessing: OnnxRuntime DLL update skipped: $($_.Exception.Message)"
        }
    }

    try {
        # If destination exists and -Force wasn't specified, bail early.
        if (Test-Path -LiteralPath $DestinationPath) {
            if (-not $Force) {
                return [pscustomobject]@{ Success = $false; DestinationPath = $DestinationPath; Message = 'Destination already exists'; Details = @{ DestinationPath = $DestinationPath } }
            }

            # Remove existing destination when requested
            if ($Force) {
                if ($PSCmdlet.ShouldProcess($DestinationPath, 'Remove existing destination')) {
                    Get-ChildItem -LiteralPath $DestinationPath -Recurse -Force | ForEach-Object { $_.Attributes = 'Normal' }
                    $oldPref = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
                    try { Remove-Item -LiteralPath $DestinationPath -Recurse -Force -ErrorAction Stop }
                    finally { $ProgressPreference = $oldPref }
                    Start-Sleep -Milliseconds 200
                }
                else {
                    return [pscustomobject]@{ Success = $false; DestinationPath = $DestinationPath; Message = 'WhatIf: Removal skipped'; Details = @{ DestinationPath = $DestinationPath } }
                }
            }
        }

        # Always perform the copy step (handles both fresh installs and post-removal installs)
        if ($PSCmdlet.ShouldProcess($DestinationPath, 'Copy module files')) {
            New-Item -Path $DestinationPath -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $SourcePath '*') -Destination $DestinationPath -Recurse -Force -ErrorAction Stop
        }
        else {
            return [pscustomobject]@{ Success = $false; DestinationPath = $DestinationPath; Message = 'WhatIf: Copy skipped'; Details = $details }
        }

        return [pscustomobject]@{ Success = $true; DestinationPath = $DestinationPath; Message = 'Installed'; Details = $details }
    }
    catch {
        return [pscustomobject]@{ Success = $false; DestinationPath = $DestinationPath; Message = $_.Exception.Message; Details = $details }
    }
}

<#
.SYNOPSIS
    Removes and reinstalls the MediaProcessing module (repair flow).
.PARAMETER DestinationPath
    Destination installation path to remove and reinstall.
.PARAMETER SourcePath
    Source files path to reinstall from.
.PARAMETER Force
    Force overwrite behavior passed to Install-MediaProcessing.
.PARAMETER SkipDependencies
    Skip dependency checks during re-install.
.EXAMPLE
    Repair-MediaProcessing -Force
.OUTPUTS
    PSCustomObject result forwarded from Install-MediaProcessing.
#>
function Repair-MediaProcessing {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [string]$DestinationPath = (Join-Path $env:LOCALAPPDATA 'PowerShell\Modules\MediaProcessing'),
        [string]$SourcePath = (Join-Path $PSScriptRoot 'src'),
        [switch]$Force,
        [switch]$SkipDependencies
    )

    try {
        if (Test-Path -LiteralPath $DestinationPath) {
            if ($PSCmdlet.ShouldProcess($DestinationPath, 'Remove existing module installation')) {
                Get-ChildItem -LiteralPath $DestinationPath -Recurse -Force | ForEach-Object { $_.Attributes = 'Normal' }
                $oldPref = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
                try { Remove-Item -LiteralPath $DestinationPath -Recurse -Force -ErrorAction Stop }
                finally { $ProgressPreference = $oldPref }
                Start-Sleep -Milliseconds 200
            }
            else { return [pscustomobject]@{ Success = $false; Message = 'WhatIf: Removal skipped' } }
        }
    }
    catch { return [pscustomobject]@{ Success = $false; Message = "Failed to remove existing module: $($_.Exception.Message)" } }

    return Install-MediaProcessing -SourcePath $SourcePath -DestinationPath $DestinationPath -Force:$Force -SkipDependencies:$SkipDependencies
}

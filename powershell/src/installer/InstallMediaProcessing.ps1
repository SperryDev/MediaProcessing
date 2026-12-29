# InstallMediaProcessing.ps1
# Installs the MediaProcessing module to the user's PowerShell module path

[CmdletBinding()]
param(
    [switch]$SkipDependencies,
    [switch]$Force
)

function Get-PreferredOnnxTier {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $videoControllers = @()
    try {
        $videoControllers = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
    }
    catch {
        return 'cpu'
    }

    $hasNvidia = $false
    $hasDx12Candidate = $false
    foreach ($vc in $videoControllers) {
        $name = [string]$vc.Name
        $vendor = [string]$vc.AdapterCompatibility
        if ($vendor -match 'NVIDIA' -or $name -match 'GeForce|Quadro|Tesla') {
            $hasNvidia = $true
            break
        }

        if (-not [string]::IsNullOrWhiteSpace($name) -or -not [string]::IsNullOrWhiteSpace($vendor)) {
            $hasDx12Candidate = $true
        }
    }

    if ($hasNvidia) { return 'gpu' }
    if ($hasDx12Candidate) { return 'directml' }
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

# Define paths - Use local PowerShell module path to avoid OneDrive sync issues
# When this script lives in `src/installer/`, derive the repository root (two levels above this script)
$RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$SourcePath = Join-Path $RepoRoot 'src'
$DefaultModulePath = Join-Path $env:LOCALAPPDATA 'PowerShell\Modules'
$DestinationPath = Join-Path $DefaultModulePath 'MediaProcessing'

# Also remove from user documents path (may be synced by OneDrive)
$UserModulePath = Join-Path $env:USERPROFILE 'Documents\PowerShell\Modules'
$UserDestinationPath = Join-Path $UserModulePath 'MediaProcessing'

# CRITICAL: Remove corrupted module files IMMEDIATELY before PowerShell tries to parse them
if (Test-Path $DestinationPath) {
    # Forcefully delete without any module operations that could trigger parsing
    Remove-Item -Path $DestinationPath -Recurse -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
}
if (Test-Path $UserDestinationPath) {
    Remove-Item -Path $UserDestinationPath -Recurse -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300
}

$ErrorActionPreference = 'Stop'

# Install external dependencies via Chocolatey
if (-not $SkipDependencies -and -not $Force) {
    Write-Information 'Checking external dependencies...'
    $preferredOnnxPackage = Get-PreferredOnnxPackage
    Write-Information "Preferred ONNX Runtime package for this machine: $preferredOnnxPackage"

    # Check if Chocolatey is installed
    if (-not (Get-Command choco -ErrorAction SilentlyContinue)) {
        Write-Information 'Chocolatey is not installed. Installing Chocolatey...'
        Write-Information 'This requires administrator privileges.'

        # Install Chocolatey
        $chocoInstallScript = Invoke-WebRequest -Uri 'https://community.chocolatey.org/install.ps1' -UseBasicParsing
        $tmpChoco = [System.IO.Path]::GetTempFileName()
        try {
            $chocoInstallScript.Content | Set-Content -Path $tmpChoco -Force -Encoding UTF8
            & $tmpChoco
        }
        finally {
            Remove-Item -LiteralPath $tmpChoco -ErrorAction SilentlyContinue
        }

        # Refresh environment variables
        $env:Path = [System.Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [System.Environment]::GetEnvironmentVariable('Path', 'User')
    }

    # Check and install exiftool
    if (-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
        Write-Information 'Installing exiftool...'
        choco install exiftool -y
    }
    else {
        Write-Information 'exiftool: Already installed'
    }

    # Check and install ffmpeg
    if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
        Write-Information 'Installing ffmpeg...'
        choco install ffmpeg -y
    }
    else {
        Write-Information 'ffmpeg: Already installed'
    }

    # Check and install ImageMagick (optional — used for still image re-encoding and thumbnail generation)
    if (-not (Get-Command magick -ErrorAction SilentlyContinue)) {
        Write-Information 'Installing ImageMagick (optional — still image conversion and thumbnail fallback)...'
        if (Get-Command winget -ErrorAction SilentlyContinue) {
            winget install --id ImageMagick.ImageMagick.Q8 --silent --accept-package-agreements --accept-source-agreements
        }
        else {
            choco install imagemagick -y
        }
    }
    else {
        Write-Information 'ImageMagick (magick): Already installed'
    }

    # Check and install libvips (optional — fast batched thumbnail generation; falls back to ImageMagick)
    if (-not (Get-Command vipsthumbnail -ErrorAction SilentlyContinue)) {
        Write-Information 'Installing libvips (optional — fast batched thumbnail generation)...'
        if (Get-Command winget -ErrorAction SilentlyContinue) {
            winget install --id libvips.libvips --silent --accept-package-agreements --accept-source-agreements
        }
        else {
            choco install vips -y
        }
    }
    else {
        Write-Information 'libvips (vipsthumbnail): Already installed'
    }

    # Check and install rawtherapee (optional — used for RAW camera file conversion)
    # winget carries a newer version than Chocolatey; fall back to choco if winget is unavailable.
    if (-not (Get-Command rawTherapee-cli -ErrorAction SilentlyContinue)) {
        Write-Information 'Installing rawtherapee (optional — RAW camera file conversion)...'
        if (Get-Command winget -ErrorAction SilentlyContinue) {
            winget install --id RawTherapee.RawTherapee --silent --accept-package-agreements --accept-source-agreements
        }
        else {
            choco install rawtherapee -y
        }
    }
    else {
        Write-Information 'rawTherapee-cli: Already installed'
    }


    # Check and install cjxl (optional — JPEG XL encoding)
    if (-not (Get-Command cjxl -ErrorAction SilentlyContinue)) {
        Write-Information 'Installing cjxl (optional — JPEG XL encoding)...'
        choco install cjxl -y
    }
    else {
        Write-Information 'cjxl: Already installed'
    }

    # Check and install NVIDIA CUDA prerequisites for GPU ONNX inference (optional, NVIDIA only).
    # Required DLLs: cudnn64_9.dll (cuDNN 9.x) and nvinfer_10.dll (TensorRT 10.x).
    # These are not bundled with the module; they come from NVIDIA installers.
    if ((Get-PreferredOnnxTier) -eq 'gpu') {
        $cudnnDll    = 'cudnn64_9.dll'
        $tensorrtDll = 'nvinfer_10.dll'
        $cudnnFound    = [bool]([System.IO.Directory]::GetFiles("$env:SystemRoot\System32", $cudnnDll, 'TopDirectoryOnly').Count -gt 0 -or
                                [System.IO.Directory]::GetFiles("$env:SystemRoot\SysWOW64", $cudnnDll, 'TopDirectoryOnly').Count -gt 0)
        $tensorrtFound = [bool]([System.IO.Directory]::GetFiles("$env:SystemRoot\System32", $tensorrtDll, 'TopDirectoryOnly').Count -gt 0 -or
                                [System.IO.Directory]::GetFiles("$env:SystemRoot\SysWOW64", $tensorrtDll, 'TopDirectoryOnly').Count -gt 0)

        # Also probe PATH locations (NVIDIA installers sometimes place DLLs in their own bin folder)
        if (-not $cudnnFound -or -not $tensorrtFound) {
            foreach ($dir in ($env:Path -split ';' | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Container -ErrorAction SilentlyContinue) })) {
                if (-not $cudnnFound    -and (Test-Path -LiteralPath (Join-Path $dir $cudnnDll)))    { $cudnnFound    = $true }
                if (-not $tensorrtFound -and (Test-Path -LiteralPath (Join-Path $dir $tensorrtDll))) { $tensorrtFound = $true }
                if ($cudnnFound -and $tensorrtFound) { break }
            }
        }

        if ($cudnnFound -and $tensorrtFound) {
            Write-Information 'NVIDIA GPU ONNX prerequisites (cuDNN 9, TensorRT 10): OK'
        }
        else {
            if (-not $cudnnFound)    { Write-Warning "NVIDIA GPU detected but '$cudnnDll' not found. ONNX GPU inference will fall back to CPU." }
            if (-not $tensorrtFound) { Write-Warning "NVIDIA GPU detected but '$tensorrtDll' not found. ONNX GPU inference will fall back to CPU." }
            $libDir = Join-Path $RepoRoot 'src\\requirements\\lib'
            Write-Information 'To enable GPU inference, drop the following DLLs into:'
            Write-Information "  $libDir"
            Write-Information '  cudnn64_9.dll  — cuDNN 9.x for CUDA 12: https://developer.nvidia.com/cudnn-downloads'
            Write-Information '  nvinfer_10.dll — TensorRT 10.x for CUDA 12: https://developer.nvidia.com/tensorrt/download'
            Write-Information '  The module finds them automatically — no PATH change required.'
        }
    }

    # Check and install Python 3.10+ (required for AI/SQLite runtime helpers)
    $pythonVersion = $null
    foreach ($candidate in @('python','python3')) {
        try {
            $pythonCmd = Get-Command $candidate -ErrorAction SilentlyContinue
            if ($null -eq $pythonCmd) { continue }
            $versionOutput = & $pythonCmd.Source --version 2>&1
            if ($LASTEXITCODE -eq 0 -and $versionOutput -match 'Python\s+([0-9]+)\.([0-9]+)\.([0-9]+)') {
                $pythonVersion = [version]"$($Matches[1]).$($Matches[2]).$($Matches[3])"
                break
            }
        }
        catch {
            continue
        }
    }

    if ($null -eq $pythonVersion -or $pythonVersion -lt [version]'3.10.0') {
        Write-Information 'Installing Python 3.10+ (required for AI/SQLite runtime helpers)...'
        if (Get-Command winget -ErrorAction SilentlyContinue) {
            winget install --id Python.Python.3 --silent --accept-package-agreements --accept-source-agreements
        }
        else {
            choco install python -y
        }
    }
    else {
        Write-Information "Python ${pythonVersion}: Already installed"
    }

    # Refresh environment variables to pick up newly installed tools
    $env:Path = [System.Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [System.Environment]::GetEnvironmentVariable('Path', 'User')

    # RawTherapee and libvips installers don't always add themselves to PATH.
    # Probe known install locations (including version-numbered subdirs) and persist to user PATH.
    $postInstallProbes = @(
        @{
            Cmd   = 'rawtherapee-cli'
            Exe   = 'rawtherapee-cli.exe'
            Roots = @("$env:ProgramFiles\RawTherapee", "${env:ProgramFiles(x86)}\RawTherapee")
            Label = 'RawTherapee'
        }
        @{
            Cmd   = 'vipsthumbnail'
            Exe   = 'vipsthumbnail.exe'
            Roots = @("$env:ProgramFiles\vips", "$env:ProgramFiles\libvips",
                "${env:ProgramFiles(x86)}\vips", "${env:ProgramFiles(x86)}\libvips",
                "$env:LOCALAPPDATA\Programs\vips", "$env:LOCALAPPDATA\Programs\libvips")
            Label = 'libvips'
        }
    )
    foreach ($probe in $postInstallProbes) {
        if (Get-Command $probe.Cmd -ErrorAction SilentlyContinue) { continue }
        $found = $false
        foreach ($root in $probe.Roots) {
            $dirs = [System.Collections.Generic.List[string]]::new()
            $dirs.Add($root); $dirs.Add("$root\bin")
            if (Test-Path -LiteralPath $root) {
                foreach ($sub in (Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
                    $dirs.Add($sub.FullName); $dirs.Add("$($sub.FullName)\bin")
                }
            }
            foreach ($d in $dirs) {
                if (Test-Path -LiteralPath (Join-Path $d $probe.Exe)) {
                    $env:Path = "$d;$env:Path"
                    $userPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
                    if ($userPath -notlike "*$d*") {
                        [System.Environment]::SetEnvironmentVariable('Path', "$d;$userPath", 'User')
                        Write-Information "Added $($probe.Label) to user PATH: $d"
                    }
                    $found = $true; break
                }
            }
            if ($found) { break }
        }
    }

    # Final validation — report which tools are available
    $vipsthumbnailOk = $false
    if (Get-Command vipsthumbnail -ErrorAction SilentlyContinue) {
        $vipsthumbnailOutput = & vipsthumbnail --version 2>&1
        if ($LASTEXITCODE -eq 0 -and -not ($vipsthumbnailOutput -match '(?i)dll|not found|missing|failed')) {
            $vipsthumbnailOk = $true
        }
    }

    $toolResults = @(
        @{ Name = 'exiftool'; Ok = [bool](Get-Command exiftool -ErrorAction SilentlyContinue) }
        @{ Name = 'ffmpeg'; Ok = [bool](Get-Command ffmpeg -ErrorAction SilentlyContinue) }
        @{ Name = 'magick'; Ok = [bool](Get-Command magick -ErrorAction SilentlyContinue); Optional = $true }
        @{ Name = 'vipsthumbnail'; Ok = $vipsthumbnailOk; Optional = $true }
        @{ Name = 'rawtherapee-cli'; Ok = [bool](Get-Command rawTherapee-cli -ErrorAction SilentlyContinue); Optional = $true }
        @{ Name = 'python'; Ok = [bool]$pythonVersion; Optional = $true }
    )
    foreach ($t in $toolResults) {
        $label = if ($t.Optional) { "(optional) $($t.Name)" } else { $t.Name }
        if ($t.Ok) { Write-Information "${label}: OK" }
        elseif (-not $t.Optional) { Write-Warning "${label}: NOT FOUND on PATH after install — may need manual PATH configuration" }
        else { Write-Information "${label}: not found (install manually if needed)" }
    }

    Write-Information 'Dependency setup complete.'
    # Ensure libvips is fully working (DLLs, PATH, etc)
    $ensureLibVipsScript = Join-Path $RepoRoot 'src/tools/Ensure-LibVips.ps1'
    if (Test-Path $ensureLibVipsScript) {
        Write-Information 'Running Ensure-LibVips.ps1 to validate/fix libvips install...'
        . $ensureLibVipsScript
    }
    else {
        Write-Warning 'Ensure-LibVips.ps1 not found in tools/. Skipping libvips validation.'
    }
}


# Create default module directory if it doesn't exist
if (-not (Test-Path $DefaultModulePath)) {
    if (-not $Force) {
        Write-Information "Creating PowerShell Modules directory: $DefaultModulePath"
    }
    New-Item -Path $DefaultModulePath -ItemType Directory -Force | Out-Null
}

# Module directory should already be removed from the beginning of the script
# This is just a safety check with retry logic
if (Test-Path $DestinationPath) {
    if (-not $Force) {
        Write-Information 'Removing existing MediaProcessing module...'
    }

    # Wait for file handles to release
    Start-Sleep -Milliseconds 500

    # Force remove with retry
    $retries = 3
    $removed = $false
    for ($i = 0; $i -lt $retries; $i++) {
        try {
            Remove-Item -Path $DestinationPath -Recurse -Force -ErrorAction Stop
            $removed = $true
            break
        }
        catch {
            if ($i -lt ($retries - 1)) {
                Start-Sleep -Seconds 1
            }
        }
    }

    if (-not $removed) {
        Write-Error 'Failed to remove existing module directory. Close all PowerShell windows and try again.'
        throw 'Failed to remove existing module directory. Close all PowerShell windows and try again.'
    }
}

# Create destination directory
New-Item -Path $DestinationPath -ItemType Directory -Force | Out-Null

# Copy module files and scripts using robocopy for reliability
if (-not $Force) {
    Write-Information "Installing MediaProcessing module to: $DestinationPath"
}

# Copy module files and scripts using PowerShell native semantics.
try {
    Copy-Item -Path (Join-Path $SourcePath '*') -Destination $DestinationPath -Recurse -Force -ErrorAction Stop
}
catch {
    Write-Error "Module copy failed: $($_.Exception.Message)"
    throw
}

# Wait a moment for the filesystem to settle
Start-Sleep -Milliseconds 500

# Verify critical files were copied and match source
$criticalFiles = @('MediaProcessing.psm1', 'MediaProcessing.psd1', 'scripts\\ConvertMovToMp4.ps1')
foreach ($file in $criticalFiles) {
    $destFile = Join-Path $DestinationPath $file
    $sourceFile = Join-Path $SourcePath $file

    if (-not (Test-Path $destFile)) {
        Write-Error "Critical file not copied: $file"
        throw "Critical file not copied: $file"
    }

    # Verify file size matches
    $sourceSize = (Get-Item $sourceFile).Length
    $destSize = (Get-Item $destFile).Length
    if ($sourceSize -ne $destSize) {
        Write-Warning "File size mismatch for $file - OneDrive may still be syncing"
        Start-Sleep -Seconds 2
        $destSize = (Get-Item $destFile).Length
        if ($sourceSize -ne $destSize) {
            Write-Error "File copy verification failed for $file (size: $destSize vs $sourceSize)"
            throw "File copy verification failed for $file (size: $destSize vs $sourceSize)"
        }
    }
}

# Import the module
if (-not $Force) {
    Write-Information 'Importing MediaProcessing module...'
    Import-Module -Name $DestinationPath -Force -Global -ErrorAction Stop
}
else {
    # Skip import with -Force to avoid showing parse errors during sync
    Import-Module -Name $DestinationPath -Force -Global -ErrorAction SilentlyContinue
}

if (-not $Force) {
    Write-Information 'MediaProcessing module installed successfully!'
    Write-Information 'To use the module:'
    Write-Information '  Import-Module MediaProcessing'
    Write-Information 'Available commands:'
    Write-Information '  - Repair-GalleryMedia'
    Write-Information '  - Convert-MovToMp4'
    Write-Information '  - Rename-Photos (images)'
    Write-Information '  - Rename-Videos (videos)'
    Write-Information '  - Rename-LivePhotos'
    Write-Information '  - Repair-ExifMetadata'
    Write-Information 'Utility functions:'
    Write-Information '  - Test-ExifToolAvailable'
    Write-Information '  - Test-FFmpegAvailable'
    Write-Information '  - Test-RawTherapeeAvailable'
    Write-Information '  - Get-AvailableSpace'
    Write-Information '  - Get-FolderSize'
    Write-Information '  - Get-ImageExtensionPattern'
    Write-Information '  - Get-VideoExtensionPattern'
    Write-Information '  - Format-FileSize'

    Write-Information 'External Dependencies:'
    Write-Information '  Required:  exiftool, ffmpeg'
    Write-Information '  Recommended:  ImageMagick (still image conversion + thumbnail fallback)'
    Write-Information '                libvips/vipsthumbnail (fast batched thumbnail generation)'
    Write-Information '                rawtherapee-cli (RAW camera file conversion)'
    Write-Information '                Python 3.10+ (AI/SQLite runtime helpers)'
    Write-Information '  Advanced runtime libraries (validated by the module at runtime):'
    Write-Information '                LLamaSharp, Microsoft.ML.OnnxRuntime, Microsoft.Data.Sqlite'
    Write-Information '  NVIDIA GPU inference (optional, NVIDIA cards only):'
    Write-Information '                CUDA 12.x, cuDNN 9.x (cudnn64_9.dll), TensorRT 10.x (nvinfer_10.dll)'
    if ($SkipDependencies) {
        Write-Information '  Dependency installation was skipped. Install manually with:'
        Write-Information '    choco install exiftool ffmpeg -y'
        Write-Information '    winget install --id ImageMagick.ImageMagick.Q8   # optional'
        Write-Information '    winget install --id libvips.libvips               # optional'
        Write-Information '    winget install --id RawTherapee.RawTherapee       # optional'
    }
    else {
        Write-Information '  These were checked/installed during setup.'
    }
}
else {
    Write-Information 'MediaProcessing module installed.'
}


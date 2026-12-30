#Requires -Version 7.0
# dev-setup.ps1
# Installs the prerequisites for building and running MediaProcessing, using winget only.
# Based on the retired installer (Archive\powershell\src\installer\InstallMediaProcessing.ps1),
# which used Chocolatey; the same packages are installed here from winget.

[CmdletBinding()]
param(
    [switch]$SkipOptional
)

$ErrorActionPreference = 'Stop'

# Needed to build and run.
$Required = @(
    @{ Id = 'Microsoft.DotNet.SDK.10'; Name = '.NET 10 SDK' }
    @{ Id = 'Git.Git';                 Name = 'Git' }
    @{ Id = 'OliverBetz.ExifTool';     Name = 'ExifTool' }
    @{ Id = 'Gyan.FFmpeg';             Name = 'FFmpeg (ffmpeg, ffprobe)' }
    @{ Id = 'ImageMagick.ImageMagick'; Name = 'ImageMagick (magick)' }
)

# Needed only for RAW camera file conversion.
$Optional = @(
    @{ Id = 'RawTherapee.RawTherapee'; Name = 'RawTherapee (RAW conversion)' }
)

function Test-WingetPackage {
    param([string]$Id)

    $output = winget list --id $Id --exact --accept-source-agreements 2>&1
    return ($LASTEXITCODE -eq 0) -and [bool]($output -match [regex]::Escape($Id))
}

function Install-WingetPackage {
    param([string]$Id, [string]$Name)

    if (Test-WingetPackage -Id $Id) {
        Write-Host "[ok] $Name ($Id) is already installed"
        return
    }

    Write-Host "[..] Installing $Name ($Id)"
    winget install --id $Id --exact --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) {
        throw "winget could not install $Name ($Id), exit code $LASTEXITCODE."
    }

    Write-Host "[ok] $Name installed"
}

try {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'winget is not available. Install "App Installer" from the Microsoft Store, then run this script again.'
    }

    foreach ($package in $Required) {
        Install-WingetPackage -Id $package.Id -Name $package.Name
    }

    if (-not $SkipOptional) {
        foreach ($package in $Optional) {
            Install-WingetPackage -Id $package.Id -Name $package.Name
        }
    }

    Write-Host ''
    Write-Host 'Not installed by this script: cjxl (JPEG XL encoder, libjxl). No winget id has been verified for it.'
    Write-Host 'Install it yourself and put cjxl on PATH.'
    Write-Host ''
    Write-Host 'Open a new terminal, then run: MediaProcessing.Cli doctor'
}
catch {
    Write-Error $_
    Read-Host 'Setup failed. Press Enter to close'
    exit 1
}


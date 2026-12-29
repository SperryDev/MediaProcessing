#Requires -Version 7.2
<# Generates synthetic media for behaviour capture. No personal data and no GPS, so no network lookups. #>
param([Parameter(Mandatory)][string]$OutputRoot)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function New-Still([string]$Path, [string]$Colour, [string[]]$Tags) {
    magick -size 64x48 "xc:$Colour" $Path
    if ($Tags) { exiftool -q -overwrite_original @Tags $Path }
}

function New-Clip([string]$Path, [string[]]$Tags) {
    ffmpeg -loglevel error -y -f lavfi -i 'testsrc=size=64x48:rate=5:duration=1' -pix_fmt yuv420p $Path
    if ($Tags) { exiftool -q -overwrite_original @Tags $Path }
}

try {
    $gallery = New-Item -ItemType Directory -Force -Path (Join-Path $OutputRoot 'gallery')
    $date = '2021:06:15 10:20:30'
    New-Still (Join-Path $gallery 'IMG_0001.jpg') red @("-DateTimeOriginal=$date", '-Make=Apple', '-Model=iPhone 12')
    New-Still (Join-Path $gallery 'IMG_0002.jpg') green @("-DateTimeOriginal=$date", '-Make=Apple', '-Model=iPhone 12')
    New-Still (Join-Path $gallery 'no_date.jpg') blue @()
    New-Still (Join-Path $gallery 'wrong_extension.png') yellow @()
    magick (Join-Path $gallery 'wrong_extension.png') "jpg:$(Join-Path $gallery 'wrong_extension.png')"
    Copy-Item -LiteralPath (Join-Path $gallery 'IMG_0001.jpg') -Destination (Join-Path $gallery 'IMG_0001 (1).jpg')
    New-Clip (Join-Path $gallery 'IMG_0001.mov') @("-QuickTime:CreateDate=$date")
    New-Clip (Join-Path $gallery 'clip.mp4') @("-QuickTime:CreateDate=$date")
    Write-Host "Fixtures written to $OutputRoot"
}
catch {
    Write-Error $_ -ErrorAction Continue
    $null = Read-Host 'Press Enter to close'
    exit 1
}

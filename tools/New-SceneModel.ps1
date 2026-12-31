#Requires -Version 7.2
<# Builds the scene classifier from Places365 into OutputRoot. Downloads Python packages and the weights
   (about 400 MB in all) on the first run. Needs Python 3.13 and its py launcher. #>
param([Parameter(Mandatory)][string]$OutputRoot)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

try {
    $root = (New-Item -ItemType Directory -Force -Path $OutputRoot).FullName
    $env:TEMP = $env:TMP = (New-Item -ItemType Directory -Force -Path (Join-Path $root 'tmp')).FullName
    $venv = Join-Path $root 'venv'
    py -3.13 -m venv $venv
    $python = Join-Path $venv 'Scripts\python.exe'
    & $python -m pip install --quiet --no-cache-dir torch==2.16.0 onnx==1.24.0
    & $python -I (Join-Path $PSScriptRoot 'build-scene-model.py') $root (Join-Path $root 'places')
    Write-Host "Set modelPaths.scene to $(Join-Path $root 'places365-resnet50.onnx')"
}
catch {
    Write-Host $_ -ForegroundColor Red
    if ([Environment]::GetCommandLineArgs() -notcontains '-NonInteractive') { Read-Host 'Press Enter to close' }
    exit 1
}

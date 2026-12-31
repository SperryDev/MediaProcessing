#Requires -Version 7.2
<# Builds the art classifier from CLIP into OutputRoot. Downloads Python packages and the CLIP weights
   (about 1 GB in all) on the first run. Needs Python 3.13 and its py launcher. #>
param([Parameter(Mandatory)][string]$OutputRoot)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

try {
    $root = (New-Item -ItemType Directory -Force -Path $OutputRoot).FullName
    $env:TEMP = $env:TMP = (New-Item -ItemType Directory -Force -Path (Join-Path $root 'tmp')).FullName
    $venv = Join-Path $root 'venv'
    py -3.13 -m venv $venv
    $python = Join-Path $venv 'Scripts\python.exe'
    & $python -m pip install --quiet --no-cache-dir torch==2.16.0 transformers==5.27.1 onnx==1.24.0
    & $python -I (Join-Path $PSScriptRoot 'build-art-model.py') $root (Join-Path $root 'hf')
    Write-Host "Set modelPaths.art to $(Join-Path $root 'art-classifier.onnx')"
}
catch {
    Write-Host $_ -ForegroundColor Red
    if ([Environment]::GetCommandLineArgs() -notcontains '-NonInteractive') { Read-Host 'Press Enter to close' }
    exit 1
}

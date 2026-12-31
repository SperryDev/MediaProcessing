#Requires -Version 7.2
<# Publishes the CLI, runs it over generated fixtures and records what it wrote, to compare before and after a change. #>
param(
    [string]$OutputRoot = 'D:\MediaProcessing\scratch\layout-baseline',
    # A folder holding 320n.onnx and art-classifier.onnx; when given, a second run uses the real models.
    [string]$ModelFolder
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

try {
    if (Test-Path -LiteralPath $OutputRoot) { throw "'$OutputRoot' already exists." }
    $root = (New-Item -ItemType Directory -Path $OutputRoot).FullName
    $publish = Join-Path $root 'publish'
    dotnet publish (Join-Path $PSScriptRoot '..' 'src' 'MediaProcessing.Cli') -c Release -r win-x64 --self-contained false -o $publish -v quiet -nologo
    if ($LASTEXITCODE -ne 0) { throw 'Publish failed.' }
    Get-ChildItem -LiteralPath $publish -Recurse -File |
        ForEach-Object { [IO.Path]::GetRelativePath($publish, $_.FullName).Replace('\', '/') } |
        Sort-Object | Set-Content -LiteralPath (Join-Path $root 'publish-files.txt')

    $runs = [ordered]@{ plain = @{ ai = @('blur') } }
    if ($ModelFolder) {
        $runs.models = @{
            ai         = @('nsfw', 'art', 'blur')
            modelPaths = @{ nsfw = (Join-Path $ModelFolder '320n.onnx'); art = (Join-Path $ModelFolder 'art-classifier.onnx') }
        }
    }

    foreach ($name in $runs.Keys) {
        $run = (New-Item -ItemType Directory -Path (Join-Path $root $name)).FullName
        & (Join-Path $PSScriptRoot 'New-Fixtures.ps1') -OutputRoot (Join-Path $run 'input')
        $settings = $runs[$name] + @{ originals = 'keep'; networkLookups = $false; homeTimeZone = 'America/Los_Angeles' }
        $settingsPath = Join-Path $run 'settings.json'
        $settings | ConvertTo-Json | Set-Content -LiteralPath $settingsPath
        $env:MEDIAPROCESSING_SETTINGS = $settingsPath
        & (Join-Path $publish 'MediaProcessing.Cli.exe') (Join-Path $run 'input' 'gallery') --dest (Join-Path $run 'output') *>&1 |
            Tee-Object -FilePath (Join-Path $run 'console.txt')
        Write-Host "Exit code: $LASTEXITCODE"
        & (Join-Path $PSScriptRoot 'Export-Snapshot.ps1') -Path (Join-Path $run 'output') -SnapshotPath (Join-Path $run 'snapshot.json') `
            -Exclude '^\.mediaprocessing/'
    }
}
catch {
    Write-Error $_ -ErrorAction Continue
    $null = Read-Host 'Press Enter to close'
    exit 1
}

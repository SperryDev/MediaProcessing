# Publishes the MediaProcessing CLI, assembles artifacts/package and compiles the Inno Setup installer into artifacts/installer.
# Usage: scripts/build-installer.ps1 [-Version 1.0.<commits>] [-Configuration Release]
# Without -Version the installer uses version.json's major.minor with the commit count as the patch number.
param(
    [string]$Version,
    [ValidateSet('Release', 'Debug')][string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'
try {
    $repo = Split-Path -Parent $PSScriptRoot
    if (-not $Version) {
        $template = (Get-Content -LiteralPath (Join-Path $repo 'version.json') -Raw | ConvertFrom-Json).version
        $commits = (& git -C $repo rev-list --count HEAD).Trim()
        $Version = [regex]::Replace($template, '^(\d+\.\d+)(\.\d+)?', "`${1}.$commits")
    }

    # Every component the installer ships: the CLI (MediaProcessing.Core is referenced by it). Stops on the first failure.
    $pkg = Join-Path $repo 'artifacts\package'
    $app = Join-Path $pkg 'app'
    if (Test-Path -LiteralPath $pkg) { Remove-Item -LiteralPath $pkg -Recurse -Force }
    & dotnet publish (Join-Path $repo 'src\Cli\src') -c $Configuration -r win-x64 --self-contained -o $app
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed (exit code $LASTEXITCODE)" }

    # The install builds the art and scene models with these scripts (the CLI's install command runs them from models-tools).
    $modelTools = Join-Path $app 'models-tools'
    New-Item -ItemType Directory -Path $modelTools -Force | Out-Null
    foreach ($name in 'New-ArtModel.ps1', 'New-SceneModel.ps1', 'build-art-model.py', 'build-scene-model.py') {
        Copy-Item -LiteralPath (Join-Path $repo "tools\$name") -Destination $modelTools -Force
    }

    # Package folder: binaries, documentation and a manifest. No elevated scripts, runtime downloads or runtime-verified helpers ship in this build.
    Copy-Item -LiteralPath (Join-Path $repo 'README.md') -Destination $pkg -Force
    if (Test-Path -LiteralPath (Join-Path $repo 'LICENSE')) {
        Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination $pkg -Force
    }
    $files = Get-ChildItem -LiteralPath $pkg -Recurse -File | ForEach-Object { $_.FullName.Substring($pkg.Length + 1) }
    [ordered]@{ name = 'MediaProcessing'; version = $Version; configuration = $Configuration; files = @($files) } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $pkg 'manifest.json') -Encoding ascii

    $iscc = 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
    if (-not (Test-Path -LiteralPath $iscc)) { throw "Inno Setup not found at $iscc" }
    $script = Join-Path $repo 'installer\MediaProcessing.iss'
    $out = & $iscc "/DAppVersion=$Version" $script 2>&1
    $out | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -ne 0) { throw "installer build failed (exit code $LASTEXITCODE)" }
    $warnings = @($out | Where-Object { $_ -match 'Warning' })
    if ($warnings.Count -gt 0) { Write-Host "Compiler warnings: $($warnings.Count)" }

    $exe = Join-Path $repo "artifacts\installer\MediaProcessing-Setup-$Version.exe"
    if (-not (Test-Path -LiteralPath $exe)) { throw "expected installer not found: $exe" }
    $size = [math]::Round((Get-Item -LiteralPath $exe).Length / 1MB, 2)
    Write-Output "$exe ($size MB)"
}
catch {
    Write-Error $_
    if ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) { Read-Host 'Build failed. Press Enter to close' | Out-Null }
    exit 1
}

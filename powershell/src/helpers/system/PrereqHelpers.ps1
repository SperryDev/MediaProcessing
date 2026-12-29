<#
.SYNOPSIS
    Helpers for creating and ensuring prerequisite dependency manifests.
.DESCRIPTION
    Generates or copies Python and NuGet prerequisite manifests alongside a DestDir
    so that global batch outputs carry the environment requirements needed to run
    the pipeline.
#>

function script:Get-RepoRoot {
    return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
}

function script:Get-RepoPrerequisiteManifestPaths {
    param(
        [Parameter(Mandatory = $false)][string]$RepoRoot
    )

    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $RepoRoot = script:Get-RepoRoot
    }

    $requirementsDir = Join-Path $RepoRoot 'src\requirements'
    if (-not (Test-Path -LiteralPath $requirementsDir)) {
        New-Item -Path $requirementsDir -ItemType Directory -Force | Out-Null
    }

    return [PSCustomObject]@{
        RequirementsTxt = Join-Path $requirementsDir 'requirements.txt'
        NuGetPackagesJson = Join-Path $requirementsDir 'nuget-packages.json'
        ChocoPackagesJson = Join-Path $requirementsDir 'choco-packages.json'
    }
}

function script:Get-PreferredOnnxRequirementsPackage {
    [CmdletBinding()]
    param()

    if (-not ([System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows))) {
        return 'onnxruntime'
    }

    try {
        $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
    }
    catch {
        return 'onnxruntime'
    }

    foreach ($gpu in $gpus) {
        $name = [string]$gpu.Name
        if ($name -match 'NVIDIA') {
            return 'onnxruntime-gpu'
        }
    }

    return 'onnxruntime'
}

function script:Write-PythonRequirementsFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    $onnxPackage = script:Get-PreferredOnnxRequirementsPackage
    $content = @(
        '# Python prerequisite packages for MediaProcessing content moderation and ONNX inference.'
        '# Install with: python -m pip install -r requirements.txt'
        'numpy'
        'Pillow'
        'nudenet'
        $onnxPackage
        '# Optional GPU package: replace onnxruntime with onnxruntime-gpu on supported systems.'
    )
    $text = ($content -join "`r`n") + "`r`n"

    if (-not (Test-Path -LiteralPath $Path)) {
        Set-Content -LiteralPath $Path -Value $text -Encoding UTF8
        return $true
    }

    $existing = Get-Content -LiteralPath $Path -Raw
    if ($existing -ne $text) {
        Set-Content -LiteralPath $Path -Value $text -Encoding UTF8
        return $true
    }

    return $false
}

function script:Get-RequiredNuGetPackagesFromManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ManifestPath
    )

    if ([string]::IsNullOrWhiteSpace($ManifestPath)) {
        $manifestPath = Join-Path (script:Get-RepoRoot) 'src\requirements\models\model-manifest.json'
    }
    else {
        $manifestPath = $ManifestPath
    }

    if (-not (Test-Path -LiteralPath $manifestPath)) {
        return @()
    }

    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $packages = [System.Collections.ArrayList]::new()
    if ($manifest.onnxPackages -and $manifest.onnxPackages.tiers) {
        foreach ($tierProperty in $manifest.onnxPackages.tiers.PSObject.Properties) {
            $provider = $tierProperty.Name
            $tier = $tierProperty.Value
            if ($tier.packages) {
                foreach ($package in @($tier.packages)) {
                    if (-not $package.id -or -not $package.version) { continue }
                    $entry = [PSCustomObject]@{
                        id       = [string]$package.id
                        version  = [string]$package.version
                        provider = [string]$provider
                    }
                    $existing = $packages | Where-Object { $_.id -eq $entry.id -and $_.version -eq $entry.version }
                    if (-not $existing) { [void]$packages.Add($entry) }
                }
            }
        }
    }

    return $packages
}

function script:Write-ChocoPackagesJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    $payload = [PSCustomObject]@{
        packages = @(
            [PSCustomObject]@{ id = 'exiftool'; version = 'latest'; provider = 'choco' }
            [PSCustomObject]@{ id = 'ffmpeg'; version = 'latest'; provider = 'choco' }
            [PSCustomObject]@{ id = 'imagemagick'; version = 'latest'; provider = 'choco' }
            [PSCustomObject]@{ id = 'vips'; version = 'latest'; provider = 'choco' }
            [PSCustomObject]@{ id = 'rawtherapee'; version = 'latest'; provider = 'choco' }
            [PSCustomObject]@{ id = 'cjxl'; version = 'latest'; provider = 'choco' }
            [PSCustomObject]@{ id = 'python'; version = 'latest'; provider = 'choco' }
        )
    }
    $text = $payload | ConvertTo-Json -Depth 5

    if (-not (Test-Path -LiteralPath $Path)) {
        Set-Content -LiteralPath $Path -Value $text -Encoding UTF8
        return $true
    }

    $existing = Get-Content -LiteralPath $Path -Raw
    if ($existing -ne $text) {
        Set-Content -LiteralPath $Path -Value $text -Encoding UTF8
        return $true
    }

    return $false
}

function script:Write-NuGetPackagesJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $false)][string]$ManifestPath
    )

    $packages = script:Get-RequiredNuGetPackagesFromManifest -ManifestPath $ManifestPath
    $payload = [PSCustomObject]@{
        packages = $packages
    }
    $text = $payload | ConvertTo-Json -Depth 5

    if (-not (Test-Path -LiteralPath $Path)) {
        Set-Content -LiteralPath $Path -Value $text -Encoding UTF8
        return $true
    }

    $existing = Get-Content -LiteralPath $Path -Raw
    if ($existing -ne $text) {
        Set-Content -LiteralPath $Path -Value $text -Encoding UTF8
        return $true
    }

    return $false
}

function script:Ensure-RepoPrerequisiteManifests {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$RepoRoot
    )

    $paths = script:Get-RepoPrerequisiteManifestPaths -RepoRoot $RepoRoot
    $requirementsTxt = $paths.RequirementsTxt
    $nugetPackagesJson = $paths.NuGetPackagesJson

    $updated = $false
    if (-not (Test-Path -LiteralPath $requirementsTxt)) {
        $updated = script:Write-PythonRequirementsFile -Path $requirementsTxt
    }

    if (-not (Test-Path -LiteralPath $nugetPackagesJson)) {
        $updated = script:Write-NuGetPackagesJsonFile -Path $nugetPackagesJson
    }

    if (-not (Test-Path -LiteralPath $paths.ChocoPackagesJson)) {
        $updated = script:Write-ChocoPackagesJsonFile -Path $paths.ChocoPackagesJson
    }

    if (-not (Test-Path -LiteralPath $requirementsTxt) -or -not (Test-Path -LiteralPath $nugetPackagesJson) -or -not (Test-Path -LiteralPath $paths.ChocoPackagesJson)) {
        throw "Failed to ensure repository prerequisite manifests: '$requirementsTxt', '$nugetPackagesJson', or '$($paths.ChocoPackagesJson)' is missing."
    }

    return $updated
}

function script:Ensure-PrerequisiteFilesForDestDir {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$DestDir
    )

    if ([string]::IsNullOrWhiteSpace($DestDir) -or -not (Test-Path -LiteralPath $DestDir)) {
        return $false
    }

    $repoRoot = script:Get-RepoRoot
    script:Ensure-RepoPrerequisiteManifests -RepoRoot $repoRoot | Out-Null

    $paths = script:Get-RepoPrerequisiteManifestPaths -RepoRoot $repoRoot
    $requirementsSource = $paths.RequirementsTxt
    $nugetSource = $paths.NuGetPackagesJson
    $chocoSource = $paths.ChocoPackagesJson

    $destRequirements = Join-Path $DestDir 'requirements.txt'
    $destNuGet = Join-Path $DestDir 'nuget-packages.json'
    $destChoco = Join-Path $DestDir 'choco-packages.json'

    Copy-Item -LiteralPath $requirementsSource -Destination $destRequirements -Force
    Copy-Item -LiteralPath $nugetSource -Destination $destNuGet -Force
    Copy-Item -LiteralPath $chocoSource -Destination $destChoco -Force

    return $true
}

function script:Test-PrerequisiteFilesExist {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$DestDir
    )

    if ([string]::IsNullOrWhiteSpace($DestDir) -or -not (Test-Path -LiteralPath $DestDir)) {
        return $false
    }

    $destRequirements = Join-Path $DestDir 'requirements.txt'
    $destNuGet = Join-Path $DestDir 'nuget-packages.json'
    $destChoco = Join-Path $DestDir 'choco-packages.json'
    return (Test-Path -LiteralPath $destRequirements) -and (Test-Path -LiteralPath $destNuGet) -and (Test-Path -LiteralPath $destChoco)
}


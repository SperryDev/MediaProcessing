<#
Generates system-level test fixtures under `tests/test-data/system` using `fixtures.json`.
If exiftool is available, writes metadata into generated files. Otherwise creates placeholder files and leaves metadata in the manifest.
#>
param(
    [Parameter(Mandatory = $false)]
    [string]$TargetFolder = (Join-Path -Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -ChildPath 'test-data\system'),
    [Parameter(Mandatory = $false)]
    [switch]$Quiet
)

# Normalize the target folder path to avoid double-root path concatenation
if ([System.IO.Path]::IsPathRooted($TargetFolder)) {
    $TargetFolder = [System.IO.Path]::GetFullPath($TargetFolder)
}
else {
    $TargetFolder = [System.IO.Path]::GetFullPath((Join-Path -Path (Split-Path -Parent $MyInvocation.MyCommand.Path) -ChildPath $TargetFolder))
}

$manifestPath = Join-Path $TargetFolder 'fixtures.json'
if (-not (Test-Path $TargetFolder)) { New-Item -Path $TargetFolder -ItemType Directory -Force | Out-Null }

# If manifest not present at provided folder, try `tests/test-data/system` (legacy repo-root `test-data` locations are supported for backward compatibility)
if (-not (Test-Path $manifestPath)) {
    $repoRootCandidate = Join-Path -Path (Join-Path $PSScriptRoot '..') -ChildPath 'test-data\system\fixtures.json'
    $testsCandidate = Join-Path -Path (Join-Path $PSScriptRoot '..') -ChildPath 'tests\test-data\system\fixtures.json'
    if (Test-Path $repoRootCandidate) { $manifestPath = $repoRootCandidate }
    elseif (Test-Path $testsCandidate) { $manifestPath = $testsCandidate }
}

# If a manifest was not found, we'll fall back to a small built-in fixture set to allow tests to run in minimal environments.

$fixtures = $null
if (Test-Path $manifestPath) {
    try { $fixtures = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json } catch { Write-Warning "Failed to read fixtures.json: $_"; $fixtures = $null }
}
else {
    Write-Verbose "No fixtures manifest found at $manifestPath; using built-in default fixtures for initial generation."
}

# Fallback to small default fixtures when manifest not present or could not be parsed
$usedManifestPath = $null
if (-not $fixtures -or ($fixtures -is [string] -and $fixtures -eq '')) {
    $fixtures = @(
        [pscustomobject]@{ FileName = 'default_img.jpg'; Type = 'image'; DateTimeOriginal = '2020-10-07 01:48:19' },
        [pscustomobject]@{ FileName = 'default_mov.mov'; Type = 'video'; MediaCreateDate = '2020-10-07T01:48:19Z' }
    )
}
else {
    # If we successfully read an external manifest, remember the path to copy it into target
    $usedManifestPath = $manifestPath
}

$hasExifTool = $null -ne (Get-Command exiftool -ErrorAction SilentlyContinue)

foreach ($f in $fixtures) {
    $dest = Join-Path $TargetFolder $($f.FileName)
    $ext = [System.IO.Path]::GetExtension($f.FileName).TrimStart('.')

    # Create placeholder binary for known types
    try {
        switch ($ext.ToLower()) {
            'jpg' { Set-Content -Path $dest -Value "JPEG placeholder: $($f.FileName)" -Force -Encoding ASCII }
            'jpeg' { Set-Content -Path $dest -Value "JPEG placeholder: $($f.FileName)" -Force -Encoding ASCII }
            'heic' { Set-Content -Path $dest -Value "HEIC placeholder: $($f.FileName)" -Force -Encoding ASCII }
            'mov' { New-Item -Path $dest -ItemType File -Force | Out-Null }
            'mp4' { New-Item -Path $dest -ItemType File -Force | Out-Null }
            default { New-Item -Path $dest -ItemType File -Force | Out-Null }
        }

        if ($hasExifTool) {
            $exifArgs = @()
            if ($f.DateTimeOriginal) { $exifArgs += "-DateTimeOriginal=$($f.DateTimeOriginal)" }
            if ($f.CreateDate) { $exifArgs += "-CreateDate=$($f.CreateDate)" }
            if ($f.MediaCreateDate) { $exifArgs += "-MediaCreateDate=$($f.MediaCreateDate)" }
            if ($f.'XMP:CreateDate') { $exifArgs += "-XMP:CreateDate=$($f.'XMP:CreateDate')" }

            if ($exifArgs.Count -gt 0) {
                $exifArgs += '-IPTCDigest=new'
                $exifArgs += '-overwrite_original'
                $exifArgs += $dest
                & exiftool @exifArgs 2>&1 | Out-Null
            }
        }
    }
    catch {
        Write-Warning "Failed to generate fixture $($f.FileName): $_"
    }
}

# Persist a canonical fixtures.json into the target folder (copy original manifest when available, otherwise emit the constructed list)
try {
    $targetManifestPath = Join-Path $TargetFolder 'fixtures.json'
    if ($usedManifestPath -and (Test-Path $usedManifestPath)) {
        if ([System.IO.Path]::GetFullPath($usedManifestPath).TrimEnd('\') -ne [System.IO.Path]::GetFullPath($targetManifestPath).TrimEnd('\')) {
            Copy-Item -Path $usedManifestPath -Destination $targetManifestPath -Force
        }
    }
    # Always write the parsed/constructed list so fixtures.json is present even when using built-in defaults
    $fixtures | ConvertTo-Json -Depth 6 | Set-Content -Path $targetManifestPath -Force -Encoding UTF8
}
catch { Write-Verbose "Warning: could not write canonical manifest to ${TargetFolder}: $($_.Exception.Message)" }

# Write an updated manifest to indicate generation timestamp
$meta = [pscustomobject]@{
    GeneratedAt = (Get-Date).ToString('o')
    HasExifTool = $hasExifTool
    Count       = ($fixtures | Measure-Object).Count
}
$metaPath = Join-Path $TargetFolder 'fixtures.generated.json'
$meta | ConvertTo-Json | Set-Content -Path $metaPath -Force

if (-not $Quiet) { Write-Verbose "Generated $($meta.Count) fixtures in $TargetFolder (exiftool: $hasExifTool)" }
return $true

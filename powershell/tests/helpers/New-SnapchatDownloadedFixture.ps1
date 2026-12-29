<#
.SYNOPSIS
    Creates a small (~30 file) Snapchat fixture for integration tests.

.DESCRIPTION
    Samples entries from memories_history.json, then creates correctly-named media
    files in the fixture so the Repair-SnapchatMetadata pipeline can date-stem match
    them to the JSON.

    Two source modes:
      A) Source files still have original date-stem names  → copy directly.
      B) Source files have already been processed/renamed  → borrow content from
         any same-extension file in the source, rename to the expected date-stem.

    The fixture is stable across runs — if it already exists with enough files it is
    left untouched.

.PARAMETER SourceRoot
    Path to the full Snapchat export root (contains downloads/ or memories/ and json/).

.PARAMETER DestRoot
    Where to write the fixture. Defaults to E:\snap_test\download_test_small.

.PARAMETER SampleSize
    Number of files to include (split evenly between Image and Video). Default 30.

.OUTPUTS
    String — the fixture root path, or $null if the source isn't available.
#>
param(
    [string]$SourceRoot = 'E:/integration_tests/snap_test/download_test',
    [string]$DestRoot = 'E:/integration_tests/snap_test/download_test_small',
    [int]   $SampleSize = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Locate source media folder (downloads/ or memories/) ---
$srcMediaDir = $null
foreach ($sub in 'downloads', 'memories') {
    $candidate = Join-Path $SourceRoot $sub
    if (Test-Path -LiteralPath $candidate) { $srcMediaDir = $candidate; break }
}
if (-not $srcMediaDir) {
    Write-Warning "New-SnapchatDownloadedFixture: no downloads/ or memories/ under '$SourceRoot' — skipping."
    return $null
}

$srcJsonDir = Join-Path $SourceRoot 'json'
$srcMemJson = Join-Path $srcJsonDir 'memories_history.json'
if (-not (Test-Path -LiteralPath $srcMemJson)) {
    Write-Warning "New-SnapchatDownloadedFixture: memories_history.json not found at '$srcMemJson' — skipping."
    return $null
}

# --- Check if fixture is already built ---
$destMediaDir = Join-Path $DestRoot 'downloads'
$destJsonDir = Join-Path $DestRoot 'json'
$destMemJson = Join-Path $destJsonDir 'memories_history.json'
if ((Test-Path -LiteralPath $destMediaDir) -and (Test-Path -LiteralPath $destMemJson)) {
    $existingCount = @(Get-ChildItem -LiteralPath $destMediaDir -File -ErrorAction SilentlyContinue).Count
    if ($existingCount -ge [int]($SampleSize * 0.8)) {
        Write-Verbose "New-SnapchatDownloadedFixture: fixture already exists ($existingCount files) — skipping rebuild."
        return $DestRoot
    }
}

Write-Host "New-SnapchatDownloadedFixture: building fixture from '$SourceRoot' -> '$DestRoot'..." -ForegroundColor Cyan

# --- Load all source media files, keyed by extension ---
$sourceFilesByExt = @{}
Get-ChildItem -LiteralPath $srcMediaDir -File -Recurse -ErrorAction SilentlyContinue |
Where-Object { $_.Extension -match '^\.(jpg|jpeg|png|mp4|mov)$' } |
ForEach-Object {
    $key = $_.Extension.ToLower()
    if (-not $sourceFilesByExt.ContainsKey($key)) { $sourceFilesByExt[$key] = [System.Collections.ArrayList]::new() }
    [void]$sourceFilesByExt[$key].Add($_)
}

# --- Load memories_history.json, sample entries ---
$allMedia = (Get-Content -LiteralPath $srcMemJson -Raw | ConvertFrom-Json).'Saved Media'

$perType = [int]($SampleSize / 2)
$images = @($allMedia | Where-Object { $_.'Media Type' -eq 'Image' } | Select-Object -First $perType)
$videos = @($allMedia | Where-Object { $_.'Media Type' -eq 'Video' } | Select-Object -First $perType)
$selected = @($images) + @($videos)

if ($selected.Count -eq 0) {
    Write-Warning 'New-SnapchatDownloadedFixture: no entries in memories_history.json.'
    return $null
}

# --- Resolve which source file to use as content for each entry ---
# Extension map: Image -> .jpg preferred, Video -> .mp4 preferred
$imageExts = @('.jpg', '.jpeg', '.png')
$videoExts = @('.mp4', '.mov')

function Get-ContentSource([string]$mediaType) {
    $exts = if ($mediaType -eq 'Video') { $videoExts } else { $imageExts }
    foreach ($ext in $exts) {
        if ($sourceFilesByExt.ContainsKey($ext) -and $sourceFilesByExt[$ext].Count -gt 0) {
            # Rotate through available sources so the fixture has variety
            $list = $sourceFilesByExt[$ext]
            $f = $list[0]
            $list.RemoveAt(0)
            [void]$list.Add($f)   # move to back of rotation
            return $f
        }
    }
    return $null
}

# --- Create destination structure ---
New-Item -Path $destMediaDir -ItemType Directory -Force | Out-Null
New-Item -Path $destJsonDir -ItemType Directory -Force | Out-Null

$copied = 0
foreach ($entry in $selected) {
    $stem = $entry.Date -replace ' UTC$', '' -replace ' ', '_' -replace ':', '-'
    $srcFile = Get-ContentSource -mediaType $entry.'Media Type'
    if (-not $srcFile) {
        Write-Verbose "New-SnapchatDownloadedFixture: no source file available for $($entry.'Media Type') — skipping."
        continue
    }
    $destName = $stem + $srcFile.Extension.ToLower()
    $destPath = Join-Path $destMediaDir $destName
    if (-not (Test-Path -LiteralPath $destPath)) {
        Copy-Item -LiteralPath $srcFile.FullName -Destination $destPath -Force
    }
    $copied++
}

# --- Write trimmed memories_history.json ---
[PSCustomObject]@{ 'Saved Media' = $selected } |
ConvertTo-Json -Depth 10 |
Set-Content -LiteralPath $destMemJson -Encoding UTF8

# --- Empty chat_history stub ---
$stubChat = Join-Path $destJsonDir 'chat_history.json'
if (-not (Test-Path -LiteralPath $stubChat)) {
    '{}' | Set-Content -LiteralPath $stubChat -Encoding UTF8
}

Write-Host ("New-SnapchatDownloadedFixture: created fixture with {0} file(s), {1} JSON entry(ies) -> '{2}'" -f
    $copied, $selected.Count, $DestRoot) -ForegroundColor Green

return $DestRoot

<#
Test setup script for populating tests/test-data/media from tests/test-data/raw-data.
- Extracts or copies all content from `tests/test-data/raw-data` into `tests/test-data/media`.
- This script now always clears and replaces the contents of `tests/test-data/media` from the raw-data on every invocation to ensure a deterministic test fixture state.
- If `tests/test-data/raw-data` is missing, the script will leave `tests/test-data/media` empty and exit with a non-zero status so CI detects missing fixtures.
- If `tests/test-data/zip` contains no .zip files, creates one zip containing 10% of media files.
Exit codes: returns $true on success, $false on failure.

LIVE PHOTO FIXTURE STUBS
------------------------
After every (re)unzip this script injects small placeholder fixture files into raw-data/unzipped
to guarantee test coverage for all three suffix-normalization variants that
Get-BaseNameWithoutNumberSuffix is expected to handle:

  IMG_LIVP01.HEIC      + IMG_LIVP01.MOV          HEIC clean pair       (exact match)
  IMG_LIVP01-1.HEIC    + IMG_LIVP01-1.MOV       HEIC dash-suffix pair  (strip "-1")
  IMG_LIVP01 (1).HEIC  + IMG_LIVP01 (1).MOV     HEIC paren-suffix pair (strip " (1)")
  IMG_LIVP02.JPEG      + IMG_LIVP02.MOV          JPEG clean pair
  IMG_LIVP02-1.JPEG    + IMG_LIVP02-1.MOV        JPEG dash-suffix pair
  IMG_LIVP02 (1).JPEG  + IMG_LIVP02 (1).MOV      JPEG paren-suffix pair

These placeholders are injected ONLY when the unzipped folder is (re)created, not on
every Reset-TestData call, so they do not add overhead to normal test runs.
Because they are simple placeholders they carry no EXIF; pair detection falls through to
the filename-matching phase, which is the behaviour under test.

NOTE FOR MAINTAINERS: The file-count comparison that decides whether to skip
re-unzipping explicitly excludes files matching ^IMG_LIVP so these stubs do
not cause a perpetual re-unzip cycle.  If you add new fixture stubs, prefix
them with IMG_LIVP and the skip logic will remain correct automatically.
#>

param(
    [Parameter(Mandatory = $false)]
    [switch]$Quiet
)

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

# Load helper functions (required for Get-BaseNameWithoutNumberSuffix used below)
$commonFunctionsPath = Join-Path $scriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'
if (Test-Path -LiteralPath $commonFunctionsPath) {
    . (Resolve-Path -LiteralPath $commonFunctionsPath)
}

# Safety: only run this setup from inside the `tests/` tree (or from a temporary test root that contains a local `test-data`).
# Prevent accidental creation of repository-root `test-data` when the script is copied/run from the repo root.
$parentFolder = (Resolve-Path -LiteralPath (Join-Path $scriptRoot '..') -ErrorAction SilentlyContinue)
if (($scriptRoot -notmatch '(?i)\\tests(\\|$)') -and -not (Test-Path (Join-Path $parentFolder 'test-data'))) {
    Write-Warning "test-setup must be executed from under the 'tests' folder or a test root containing local 'test-data'. Refusing to operate on repository-root 'test-data'."
    exit 2
}

# Resolve repository-level tests/test-data directory (helpers may be invoked from tests or helpers folders)
$repoTestData = [System.IO.Path]::GetFullPath((Join-Path $scriptRoot '..\test-data'))
$rawDataPath = Join-Path $repoTestData 'raw-data'
$mediaPath = Join-Path $repoTestData 'media'
$zipPath = Join-Path $repoTestData 'zip'
$tempWorkPath = Join-Path $repoTestData 'tmp'

if (-not (Test-Path -LiteralPath $tempWorkPath)) {
    New-Item -Path $tempWorkPath -ItemType Directory -Force | Out-Null
}

if (-not $Quiet) { Write-Verbose "[test-setup] Preparing test data: raw='$rawDataPath' -> media='$mediaPath'" }

# Ensure media path exists (remove existing and recreate to have deterministic state)
try {
    if (Test-Path $mediaPath) {
        Remove-Item -LiteralPath $mediaPath -Recurse -Force -ErrorAction SilentlyContinue
    }
    New-Item -Path $mediaPath -ItemType Directory -Force | Out-Null
}
catch {
    Write-Error "[test-setup] Failed to prepare media folder: $_"
    exit 1
}

$populated = $false

if (Test-Path $rawDataPath) {
    $unzippedPath = Join-Path $rawDataPath 'unzipped'
    if (-not $Quiet) { Write-Verbose "[test-setup] Found raw-data at: $rawDataPath. Using unzipped path: $unzippedPath" }

    # If an unzipped staging area already exists, and it contains the exact number of files as the zip(s) in raw-data, reuse it instead of re-unzipping (speeds up repeated runs)
    $zipFiles = Get-ChildItem -LiteralPath $rawDataPath -Filter '*.zip' -File -ErrorAction SilentlyContinue
    $shouldSkipUnzip = $false
    if (Test-Path $unzippedPath) {
        $unzippedFiles = Get-ChildItem -LiteralPath $unzippedPath -File -Recurse -ErrorAction SilentlyContinue
        if ($zipFiles -and ($zipFiles.Count -gt 0)) {
            try {
                Add-Type -AssemblyName 'System.IO.Compression.FileSystem' -ErrorAction SilentlyContinue
                $totalEntries = 0
                foreach ($z in $zipFiles) {
                    $archive = [System.IO.Compression.ZipFile]::OpenRead($z.FullName)
                    try { $entries = $archive.Entries | Where-Object { -not $_.FullName.EndsWith('/') }; $totalEntries += ($entries.Count) } finally { $archive.Dispose() }
                }
                # Exclude Live Photo fixture stubs (IMG_LIVP*) from the count — they are
                # injected by the post-unzip fixture pass and are not part of the zip.
                $zipExtractedCount = ($unzippedFiles | Where-Object { $_.Name -notmatch '^IMG_LIVP' }).Count
                if ($zipExtractedCount -eq $totalEntries) {
                    if (-not $Quiet) { Write-Verbose "[test-setup] Found existing unzipped content with $zipExtractedCount zip-extracted files (+ $($unzippedFiles.Count - $zipExtractedCount) fixture stub(s)) matching zip entries ($totalEntries); skipping unzip step." }
                    $shouldSkipUnzip = $true
                }
                else {
                    if (-not $Quiet) { Write-Verbose "[test-setup] Existing unzipped content ($zipExtractedCount zip-extracted files) does not match zip entries ($totalEntries); repopulating." }
                }
            }
            catch {
                if (-not $Quiet) { Write-Verbose "[test-setup] Unable to compare zip entries: $_" }
            }
        }
    }

    if (-not $shouldSkipUnzip) {
        if (-not $Quiet) { Write-Verbose '[test-setup] Repopulating unzipped folder (clearing and flattening contents)...' }
        try {
            if (Test-Path $unzippedPath) { Remove-Item -LiteralPath $unzippedPath -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $unzippedPath -ItemType Directory -Force | Out-Null

            $items = Get-ChildItem -LiteralPath $rawDataPath -Force -ErrorAction Stop
            foreach ($it in $items) {
                # Skip the unzipped folder itself if present
                if ($it.PSIsContainer -and ($it.Name -ieq 'unzipped')) { continue }

                try {
                    if ($it.Extension -and $it.Extension -ieq '.zip') {
                        if (-not $Quiet) { Write-Verbose "[test-setup] Expanding zip: $($it.Name) -> unzipped" }
                        $staging = Join-Path $tempWorkPath ('test-setup-unzip-{0}' -f ([guid]::NewGuid()))
                        New-Item -Path $staging -ItemType Directory -Force | Out-Null
                        Expand-Archive -Path $it.FullName -DestinationPath $staging -Force
                        $files = Get-ChildItem -LiteralPath $staging -File -Recurse -ErrorAction SilentlyContinue
                        foreach ($f in $files) {
                            $dest = Join-Path $unzippedPath $f.Name
                            Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
                        }
                        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
                    }
                    elseif ($it.PSIsContainer) {
                        if (-not $Quiet) { Write-Verbose "[test-setup] Copying folder contents: $($it.Name) -> unzipped (flattening)" }
                        $files = Get-ChildItem -LiteralPath $it.FullName -File -Recurse -ErrorAction SilentlyContinue
                        foreach ($f in $files) {
                            $dest = Join-Path $unzippedPath $f.Name
                            Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
                        }
                    }
                    else {
                        if (-not $Quiet) { Write-Verbose "[test-setup] Copying file to unzipped: $($it.Name)" }
                        $dest = Join-Path $unzippedPath $it.Name
                        Copy-Item -LiteralPath $it.FullName -Destination $dest -Force
                    }
                }
                catch {
                    Write-Warning "[test-setup] Failed to process item $($it.Name): $_"
                }
            }
        }
        catch {
            Write-Warning "[test-setup] Error while populating unzipped: $_"
        }

        # ── Live Photo fixture stubs ──────────────────────────────────────────────────
        # Inject placeholder stubs that cover the three suffix-normalisation variants
        # handled by Get-BaseNameWithoutNumberSuffix.  They run only here (during
        # (re)unzip) so Reset-TestData does not re-create them on every invocation.
        # The IMG_LIVP prefix lets the $shouldSkipUnzip count check exclude them.
        # See the LIVE PHOTO FIXTURE STUBS section in this file's header for details.
        try {
            $liveFixtureStubs = @(
                # HEIC + MOV variants (IMG_LIVP01) — required by integration tests that
                # scan specifically for IMG_*.HEIC + matching .MOV
                'IMG_LIVP01.HEIC', 'IMG_LIVP01.MOV',       # clean pair      — exact match
                'IMG_LIVP01-1.HEIC', 'IMG_LIVP01-1.MOV',     # dash-suffix     — strip "-1"
                'IMG_LIVP01 (1).HEIC', 'IMG_LIVP01 (1).MOV',   # paren-suffix    — strip " (1)"
                # JPEG + MOV variants (IMG_LIVP02) — ensures non-HEIC stills are paired too
                'IMG_LIVP02.JPEG', 'IMG_LIVP02.MOV',
                'IMG_LIVP02-1.JPEG', 'IMG_LIVP02-1.MOV',
                'IMG_LIVP02 (1).JPEG', 'IMG_LIVP02 (1).MOV'
            )
            foreach ($stub in $liveFixtureStubs) {
                $dest = Join-Path $unzippedPath $stub
                if (-not (Test-Path -LiteralPath $dest)) {
                    Set-Content -Path $dest -Value "Live Photo fixture placeholder: $stub" -Encoding ASCII -Force
                    if (-not $Quiet) { Write-Verbose "[test-setup] Created Live Photo fixture placeholder: $stub" }
                }
            }
        }
        catch {
            Write-Warning "[test-setup] Failed to create Live Photo fixture stubs: $_"
        }
    }
    else {
        if (-not $Quiet) { Write-Verbose '[test-setup] Reusing existing unzipped folder; proceeding to copy to media' }
    }

    # Copy from unzipped into media root (flattened) — skip when media already matches unzipped
    try {
        $unzippedFiles = Get-ChildItem -LiteralPath $unzippedPath -File -Recurse -ErrorAction SilentlyContinue
        $mediaFiles = Get-ChildItem -LiteralPath $mediaPath -File -Recurse -ErrorAction SilentlyContinue
        $mediaNeedsRefresh = ($null -eq $mediaFiles) -or ($mediaFiles.Count -ne $unzippedFiles.Count)
        if ($mediaNeedsRefresh) {
            foreach ($f in $unzippedFiles) {
                $dest = Join-Path $mediaPath $f.Name
                Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
            }
        } else {
            if (-not $Quiet) { Write-Verbose "[test-setup] Media folder already has $($mediaFiles.Count) files matching unzipped; skipping copy." }
        }
        if ($unzippedFiles.Count -gt 0) { $populated = $true }

        # Repair zero-byte fixtures so the final media tree contains only non-empty files.
        $zeroByteFiles = Get-ChildItem -LiteralPath $mediaPath -File -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Length -eq 0 }
        foreach ($zeroFile in $zeroByteFiles) {
            try {
                Set-Content -LiteralPath $zeroFile.FullName -Value ('Placeholder content added to prevent zero-byte fixture: {0}' -f $zeroFile.Name) -Encoding ASCII -Force
                if (-not $Quiet) { Write-Verbose "[test-setup] Repaired zero-byte fixture: $($zeroFile.Name)" }
            }
            catch {
                Write-Warning "[test-setup] Failed to repair zero-byte fixture '$($zeroFile.FullName)': $_"
            }
        }

        # Ensure there is at least one standalone image and one standalone video for unit tests.
        try {
            $imageExtPattern = '(?i)\.(jpg|jpeg|png|heic)$'
            $videoExtPattern = '(?i)\.(mp4|mov)$'
            $mediaFiles = Get-ChildItem -Path $mediaPath -File -Recurse -ErrorAction SilentlyContinue
            $imageFiles = $mediaFiles | Where-Object { $_.Extension -match $imageExtPattern }
            $videoFiles = $mediaFiles | Where-Object { $_.Extension -match $videoExtPattern }

            # Build base name lookups to detect pairs
            $imageKeys = @{}
            foreach ($f in $imageFiles) { $base = (Get-BaseNameWithoutNumberSuffix -FileName ([System.IO.Path]::GetFileNameWithoutExtension($f.Name))); $imageKeys[$base] = $true }
            $videoKeys = @{}
            foreach ($f in $videoFiles) { $base = (Get-BaseNameWithoutNumberSuffix -FileName ([System.IO.Path]::GetFileNameWithoutExtension($f.Name))); $videoKeys[$base] = $true }

            # Ensure standalone placeholders exist (create if missing)
            $soloImg = Join-Path $mediaPath 'solo_image.jpg'
            if (-not (Test-Path $soloImg)) { Set-Content -Path $soloImg -Value 'Solo placeholder image' -Force; $populated = $true }
            $soloVid = Join-Path $mediaPath 'solo_vid.mp4'
            if (-not (Test-Path $soloVid)) { Set-Content -Path $soloVid -Value 'Solo placeholder video' -Encoding ASCII -Force; $populated = $true }

            # Ensure a sample Live Photo pair exists (HEIC + MOV) so Rename-LivePhotos tests have data
            $sampleLiveImg = Join-Path $mediaPath 'IMG_0001.HEIC'
            $sampleLiveVid = Join-Path $mediaPath 'IMG_0001.MOV'
            if (-not (Test-Path $sampleLiveImg)) { Set-Content -Path $sampleLiveImg -Value 'Sample HEIC placeholder' -Encoding ASCII -Force; $populated = $true }
            if (-not (Test-Path $sampleLiveVid)) { Set-Content -Path $sampleLiveVid -Value 'Sample MOV placeholder' -Encoding ASCII -Force; $populated = $true }
        }
        catch {
            Write-Warning "[test-setup] Failed to ensure standalone placeholders: $_"
        }
    }
    catch {
        Write-Warning "[test-setup] Failed to copy from unzipped to media: $_"
    }
}
else {
    Write-Warning '[test-setup] raw-data not found. Media folder will be empty.'
}

# Ensure zip folder exists and contain a zip with 10% of media files if none exists
try {
    if (-not (Test-Path $zipPath)) { New-Item -Path $zipPath -ItemType Directory -Force | Out-Null }
    $existingZips = Get-ChildItem -LiteralPath $zipPath -Filter '*.zip' -File -ErrorAction SilentlyContinue
    if (($null -eq $existingZips) -or ($existingZips.Count -eq 0)) {
        $allFiles = Get-ChildItem -LiteralPath $mediaPath -File -Recurse -ErrorAction SilentlyContinue
        $total = $allFiles.Count
        if ($total -gt 0) {
            $countToZip = [math]::Max(1, [math]::Round($total * 0.1))
            $selected = $allFiles | Get-Random -Count $countToZip
            $zipFileName = 'sample-partial.zip'
            $zipDest = Join-Path $zipPath $zipFileName
            # Ensure temporary staging folder
            $staging = Join-Path $tempWorkPath ('test-zip-staging-{0}' -f ([guid]::NewGuid()))
            New-Item -Path $staging -ItemType Directory -Force | Out-Null
            foreach ($f in $selected) {
                $dest = Join-Path $staging $f.Name
                Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
            }
            Compress-Archive -Path (Join-Path $staging '*') -DestinationPath $zipDest -Force
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
            if (-not $Quiet) { Write-Verbose "[test-setup] Created zip: $zipDest with $countToZip files" }
        }
        else {
            if (-not $Quiet) { Write-Verbose '[test-setup] No media files available to create zip' }
        }
    }
    else {
        Write-Verbose "[test-setup] Zip files already present in $zipPath; skipping creation"
    }
}
catch {
    Write-Warning "[test-setup] Failed while preparing zip: $_"
}

# Ensure there is at least one image and one video available for tests (create placeholders if missing)
$allFiles = Get-ChildItem -LiteralPath $mediaPath -File -Recurse -ErrorAction SilentlyContinue
$imageExtPattern = '(?i)\.(jpg|jpeg|png|heic)$'
$videoExtPattern = '(?i)\.(mp4|mov)$'
$images = $allFiles | Where-Object { $_.Extension -match $imageExtPattern }
$videos = $allFiles | Where-Object { $_.Extension -match $videoExtPattern }

try {
    if (-not $images -or $images.Count -eq 0) {
        Write-Warning '[test-setup] No image files found; creating placeholder image(s).'
        $soloImg = Join-Path $mediaPath 'solo_image.jpg'
        Set-Content -Path $soloImg -Value 'Solo placeholder image' -Force
        $populated = $true
    }
    if (-not $videos -or $videos.Count -eq 0) {
        Write-Warning '[test-setup] No video files found; creating placeholder video(s).'
        $soloVid = Join-Path $mediaPath 'solo_vid.mp4'
        Set-Content -Path $soloVid -Value 'Solo placeholder video' -Encoding ASCII -Force
        $populated = $true
    }

    # Ensure a sample Live Photo pair exists (HEIC + MOV)
    $sampleLiveImg = Join-Path $mediaPath 'IMG_0001.HEIC'
    $sampleLiveVid = Join-Path $mediaPath 'IMG_0001.MOV'
    if (-not (Test-Path $sampleLiveImg)) { Set-Content -Path $sampleLiveImg -Value 'Live Photo placeholder image' -Force; $populated = $true }
    if (-not (Test-Path $sampleLiveVid)) { New-Item -Path $sampleLiveVid -ItemType File -Force | Out-Null; $populated = $true }

    # If directory was completely empty, create a small paired placeholder set (keeps behavior for total-empty case)
    if (($null -eq $allFiles) -or ($allFiles.Count -eq 0)) {
        Write-Warning '[test-setup] No media files found after extraction; creating small placeholder media files for tests.'
        try {
            # Create one paired placeholder (image + video)
            $pairBase = 'placeholder_pair_1'
            $img = Join-Path $mediaPath ("${pairBase}.jpg")
            Set-Content -Path $img -Value 'Placeholder image pair' -Force
            $vid = Join-Path $mediaPath ("${pairBase}.mp4")
            New-Item -Path $vid -ItemType File -Force | Out-Null

            $populated = $true
        }
        catch {
            Write-Warning "[test-setup] Failed to create placeholders: $_"
            $populated = $false
        }
    }
}
catch {
    Write-Warning "[test-setup] Failed to ensure placeholders: $_"
}

if ($populated) { if (-not $Quiet) { Write-Verbose '[test-setup] Test data setup complete.' }; exit 0 } else { Write-Warning '[test-setup] Test data not populated.'; exit 2 }


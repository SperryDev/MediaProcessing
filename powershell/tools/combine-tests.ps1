<#
.SYNOPSIS
    Combines multiple test files into consolidated test files per the consolidation plan.
    Run from the repo root: pwsh -NoProfile -File tools/combine-tests.ps1
#>
param(
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$localDir = Join-Path $repoRoot 'tests\local'
$helpersDir = Join-Path $repoRoot 'tests\helpers'

# ─── Consolidation plan ───────────────────────────────────────────────────────
# Each entry: OutputName => array of source file names (without path)
$groups = [ordered]@{

    'local.orchestrators.module-infrastructure.tests.ps1' = @(
        'local.invoke-media-processing.legacy-removed.tests.ps1'
        'local.invoke-media-processing.deprecation.tests.ps1'
        'local.clean-media.exports.tests.ps1'
        'local.no-csv-usage.tests.ps1'
        'local.install-media-processing.tests.ps1'
        'local.convert-filesfromcsv.tests.ps1'
        'local.rename-filesfromcsv.tests.ps1'
        'local.invoke-media-processing.tests.ps1'
        'local.global-settings.tests.ps1'
    )

    'local.helpers.core.date-parsing.tests.ps1' = @(
        'local.convert-from-exifdate.datadriven.tests.ps1'
        'local.get-exifdatefromrow.datadriven.tests.ps1'
        'local.offset-time.helpers.tests.ps1'
        'local.common-functions.helpers.tests.ps1'
        'local.report-changedfiles.tests.ps1'
    )

    'local.helpers.core.batch-json.tests.ps1' = @(
        'local.split-batchfilerecords.tests.ps1'
        'local.batchjson.helpers.tests.ps1'
        'local.get-filelistbatch-phase1.tests.ps1'
    )

    'local.helpers.core.media-source-detection.tests.ps1' = @(
        'local.get-mediasource.tests.ps1'
        'local.camera-mode-detection.tests.ps1'
        'local.test-isfrontcamera.tests.ps1'
        'local.get-livephotopairs.tests.ps1'
    )

    'local.steps.metadata-operations.tests.ps1' = @(
        'local.metadata-schema.tests.ps1'
        'local.pending-meta-and-naming.tests.ps1'
        'local.write-mediametadata.tests.ps1'
    )

    'local.steps.rename-files.tests.ps1' = @(
        'local.rename-image-files.tests.ps1'
        'local.rename-livephotos-orphan.tests.ps1'
    )

    'local.steps.video-conversion.tests.ps1' = @(
        'local.convert-mov-to-mp4.tests.ps1'
        'local.add-embedded-thumbnail.tests.ps1'
        'local.ramdisk-convert.tests.ps1'
    )

    # local.steps.convert-still-media.tests.ps1 — KEEP AS-IS

    'local.steps.duplicate-detection.tests.ps1' = @(
        'local.find-media-duplicates.tests.ps1'
        'local.remove-zipduplicates.tests.ps1'
    )

    'local.steps.zip-and-unzip.tests.ps1' = @(
        'local.remove-zip-duplicates.tests.ps1'
        'local.invoke-unzip-media.tests.ps1'
    )

    # local.helpers.core.cross-batch-duplicates.tests.ps1 — KEEP AS-IS

    'local.clean-media.tests.ps1' = @(
        'local.clean-media.behavior.tests.ps1'
        'local.destdir.tests.ps1'
    )

    # local.import-snapchat-metadata.tests.ps1 — KEEP AS-IS
    # local.steps.enrich-mediametadata.tests.ps1 — KEEP AS-IS

    'local.helpers.core.geocoding.tests.ps1' = @(
        'local.geocoding-cache.tests.ps1'
        'local.geocoding-cache.geo-precluster-job.tests.ps1'
    )

    'local.steps.logging-and-integrity.tests.ps1' = @(
        'local.logging.tests.ps1'
        'local.check-integrity.tests.ps1'
    )

    'local.steps.media-input-and-metadata-reading.tests.ps1' = @(
        'local.media-input-context.tests.ps1'
        'local.read-batchchunkmetadata.tests.ps1'
    )

    'local.helpers.system.imdisk-and-setup.tests.ps1' = @(
        'local.imdisk-resolution.tests.ps1'
        'local.test-imdisk-backing.tests.ps1'
        'local.test-setup.tests.ps1'
        'local.testdata-availability.tests.ps1'
        'local.cleanup-ramdisks.tests.ps1'
    )
}

$helpersGroup = @{
    'helpers.policies-and-infrastructure.tests.ps1' = @(
        'enforce-no-zero-length-root-files.tests.ps1'
        'helpers.exported-members.tests.ps1'
        'helpers.diag-invoke-optional-function.tests.ps1'
        'helpers.enforce-ffmpeg-mocking.tests.ps1'
        'helpers.batch-canonicalization.tests.ps1'
        'enforce-test-data-location.tests.ps1'
        'helpers.mock-invoke-ffmpeg.tests.ps1'
        'ensure-example-prereqs.tests.ps1'
    )
}

# ─── Patterns to strip from non-first files ──────────────────────────────────
# These lines at the top of a file are "preamble" that should appear only once.
$preamblePatterns = @(
    '^\.\s+"?\$PSScriptRoot[\\/]\.\.[\\/]helpers[\\/]TestTimeout\.ps1"?'
    '^Set-PerTestTimeout\s+-Seconds\s+\d+'
)

function Get-MaxTimeout {
    param([string[]]$Files)
    $max = 10
    foreach ($f in $Files) {
        $content = Get-Content -LiteralPath $f -ErrorAction SilentlyContinue
        foreach ($line in $content) {
            if ($line -match 'Set-PerTestTimeout\s+-Seconds\s+(\d+)') {
                $val = [int]$Matches[1]
                if ($val -gt $max) { $max = $val }
            }
        }
    }
    return $max
}

function Test-HasInModuleScope {
    param([string]$FilePath)
    $content = Get-Content -LiteralPath $FilePath -Raw
    return ($content -match '(?m)^InModuleScope\b')
}

function Test-HasTopLevelModuleImport {
    param([string]$FilePath)
    $content = Get-Content -LiteralPath $FilePath -Raw
    return ($content -match '(?m)^\$__modulePath\b')
}

function Get-BodyContent {
    <#
    .SYNOPSIS
        Returns the file content with preamble lines stripped.
        Strips: TestTimeout sourcing, Set-PerTestTimeout, and top-level $__modulePath/Remove-Module/Import-Module lines
        (those that appear BEFORE the first Describe or InModuleScope block).
    #>
    param([string]$FilePath)

    $lines = Get-Content -LiteralPath $FilePath
    $result = [System.Collections.ArrayList]::new()
    $pastPreamble = $false

    foreach ($line in $lines) {
        if (-not $pastPreamble) {
            # Check if this line is part of the preamble
            $isPreamble = $false
            foreach ($pat in $preamblePatterns) {
                if ($line -match $pat) { $isPreamble = $true; break }
            }
            # Also strip top-level module import lines (before first Describe/InModuleScope)
            if ($line -match '^\$__modulePath\s*=') { $isPreamble = $true }
            if ($line -match '^Remove-Module\s+-Name\s+MediaProcessing') { $isPreamble = $true }
            if ($line -match '^Import-Module\s+\(Resolve-Path') { $isPreamble = $true }

            if ($isPreamble) { continue }

            # Skip leading blank lines after stripping preamble
            if ([string]::IsNullOrWhiteSpace($line) -and $result.Count -eq 0) { continue }

            $pastPreamble = $true
        }
        [void]$result.Add($line)
    }

    # Trim trailing blank lines
    while ($result.Count -gt 0 -and [string]::IsNullOrWhiteSpace($result[$result.Count - 1])) {
        $result.RemoveAt($result.Count - 1)
    }

    return ($result -join "`n")
}

function Build-CombinedFile {
    param(
        [string]$OutputName,
        [string[]]$SourceFiles,
        [string]$SourceDir
    )

    $fullPaths = $SourceFiles | ForEach-Object { Join-Path $SourceDir $_ }

    # Verify all source files exist
    foreach ($fp in $fullPaths) {
        if (-not (Test-Path -LiteralPath $fp)) {
            Write-Warning "Source file not found: $fp"
            return $null
        }
    }

    # Determine max timeout across all source files
    $timeout = Get-MaxTimeout -Files $fullPaths

    # Check if any source uses InModuleScope (needs top-level module import)
    $needsTopLevelImport = $false
    foreach ($fp in $fullPaths) {
        if (Test-HasInModuleScope -FilePath $fp) {
            $needsTopLevelImport = $true
            break
        }
    }

    # Build the combined content
    $sb = [System.Text.StringBuilder]::new()

    # Preamble
    [void]$sb.AppendLine('. "$PSScriptRoot/..\helpers\TestTimeout.ps1"')
    [void]$sb.AppendLine("Set-PerTestTimeout -Seconds $timeout")
    [void]$sb.AppendLine('')

    if ($needsTopLevelImport) {
        [void]$sb.AppendLine('$__modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"')
        [void]$sb.AppendLine('Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue')
        [void]$sb.AppendLine('Import-Module (Resolve-Path -LiteralPath $__modulePath).Path -Force')
        [void]$sb.AppendLine('')
    }

    # Section comment + body for each source file
    for ($i = 0; $i -lt $SourceFiles.Count; $i++) {
        $srcName = $SourceFiles[$i]
        $fp = $fullPaths[$i]

        # Check for duplicate content (skip exact duplicates)
        if ($i -gt 0) {
            $prevContent = Get-Content -LiteralPath $fullPaths[$i - 1] -Raw
            $thisContent = Get-Content -LiteralPath $fp -Raw
            if ($prevContent -eq $thisContent) {
                Write-Host "  Skipping duplicate: $srcName (identical to $($SourceFiles[$i-1]))" -ForegroundColor Yellow
                continue
            }
        }

        $body = Get-BodyContent -FilePath $fp

        if (-not [string]::IsNullOrWhiteSpace($body)) {
            [void]$sb.AppendLine("# region ── $srcName ──")
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine($body)
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine("# endregion ── $srcName ──")
            [void]$sb.AppendLine('')
        }
    }

    return $sb.ToString().TrimEnd() + "`n"
}

# ─── Process local/ groups ────────────────────────────────────────────────────
Write-Host "`n=== Processing local/ test groups ===" -ForegroundColor Cyan

# Track all source files that will be consumed
$consumedLocalFiles = [System.Collections.ArrayList]::new()

foreach ($entry in $groups.GetEnumerator()) {
    $outName = $entry.Key
    $sources = $entry.Value
    $outPath = Join-Path $localDir $outName

    Write-Host "`nBuilding: $outName" -ForegroundColor Green
    Write-Host "  Sources: $($sources -join ', ')"

    foreach ($s in $sources) { [void]$consumedLocalFiles.Add($s) }

    if ($DryRun) {
        $totalLines = ($sources | ForEach-Object { (Get-Content (Join-Path $localDir $_)).Count } | Measure-Object -Sum).Sum
        Write-Host "  [DRY RUN] Would create $outPath (~$totalLines lines)" -ForegroundColor Yellow
        continue
    }

    $content = Build-CombinedFile -OutputName $outName -SourceFiles $sources -SourceDir $localDir
    if ($null -ne $content) {
        Set-Content -LiteralPath $outPath -Value $content -Encoding UTF8 -NoNewline
        $lineCount = (Get-Content -LiteralPath $outPath).Count
        Write-Host "  Created: $outPath ($lineCount lines)" -ForegroundColor Green
    }
}

# ─── Process helpers/ group ───────────────────────────────────────────────────
Write-Host "`n=== Processing helpers/ test groups ===" -ForegroundColor Cyan

$consumedHelperFiles = [System.Collections.ArrayList]::new()

foreach ($entry in $helpersGroup.GetEnumerator()) {
    $outName = $entry.Key
    $sources = $entry.Value
    $outPath = Join-Path $helpersDir $outName

    Write-Host "`nBuilding: $outName" -ForegroundColor Green
    Write-Host "  Sources: $($sources -join ', ')"

    foreach ($s in $sources) { [void]$consumedHelperFiles.Add($s) }

    if ($DryRun) {
        $totalLines = ($sources | ForEach-Object { (Get-Content (Join-Path $helpersDir $_)).Count } | Measure-Object -Sum).Sum
        Write-Host "  [DRY RUN] Would create $outPath (~$totalLines lines)" -ForegroundColor Yellow
        continue
    }

    $content = Build-CombinedFile -OutputName $outName -SourceFiles $sources -SourceDir $helpersDir
    if ($null -ne $content) {
        Set-Content -LiteralPath $outPath -Value $content -Encoding UTF8 -NoNewline
        $lineCount = (Get-Content -LiteralPath $outPath).Count
        Write-Host "  Created: $outPath ($lineCount lines)" -ForegroundColor Green
    }
}

# ─── Report files to delete ──────────────────────────────────────────────────
Write-Host "`n=== Files to delete ===" -ForegroundColor Cyan

# Keep-as-is files (not consumed, not in any group)
$keepAsIs = @(
    'local.steps.convert-still-media.tests.ps1'
    'local.helpers.core.cross-batch-duplicates.tests.ps1'
    'local.import-snapchat-metadata.tests.ps1'
    'local.steps.enrich-mediametadata.tests.ps1'
)

$localToDelete = $consumedLocalFiles | Where-Object { $_ -notin $keepAsIs } | Where-Object {
    # Don't delete the output file names
    $_ -notin $groups.Keys
} | Sort-Object -Unique

$helpersToDelete = $consumedHelperFiles | Where-Object {
    $_ -notin $helpersGroup.Keys
} | Sort-Object -Unique

Write-Host "`nLocal files to delete ($($localToDelete.Count)):" -ForegroundColor Yellow
$localToDelete | ForEach-Object { Write-Host "  $_" }

Write-Host "`nHelper files to delete ($($helpersToDelete.Count)):" -ForegroundColor Yellow
$helpersToDelete | ForEach-Object { Write-Host "  $_" }

if (-not $DryRun) {
    Write-Host "`nDeleting consumed source files..." -ForegroundColor Red
    foreach ($f in $localToDelete) {
        $fp = Join-Path $localDir $f
        if (Test-Path -LiteralPath $fp) {
            Remove-Item -LiteralPath $fp -Force
            Write-Host "  Deleted: $f" -ForegroundColor DarkGray
        }
    }
    foreach ($f in $helpersToDelete) {
        $fp = Join-Path $helpersDir $f
        if (Test-Path -LiteralPath $fp) {
            Remove-Item -LiteralPath $fp -Force
            Write-Host "  Deleted: $f" -ForegroundColor DarkGray
        }
    }
}

Write-Host "`n=== Done ===" -ForegroundColor Cyan
Write-Host "Combined $($consumedLocalFiles.Count) local files into $($groups.Count) files"
Write-Host "Combined $($consumedHelperFiles.Count) helper files into $($helpersGroup.Count) file"
Write-Host "Kept as-is: $($keepAsIs -join ', ')"

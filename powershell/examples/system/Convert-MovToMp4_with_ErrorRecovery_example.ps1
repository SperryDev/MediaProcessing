<#
.SYNOPSIS
    Demonstrates ffmpeg error recovery and automatic fallback strategies through the public Repair-MediaFiles -Perf -Step Convert entrypoint.

.DESCRIPTION
    This example showcases how Repair-MediaFiles -Perf -Step Convert automatically handles common ffmpeg conversion errors
    by applying progressive fallback strategies:

    1. **Original Strategy** - Attempts the initial command (preserves metadata and audio)
    2. **Re-encoding Strategy** - If codec copy fails, re-encodes video to fix compatibility issues
    3. **No Audio Strategy** - Strips audio if audio codec problems occur
    4. **Error Correction Strategy** - Uses error recovery flags for corrupted or problematic input
    5. **Lower Quality Strategy** - Falls back to lower quality settings if all else fails

    The system automatically detects which strategy worked and reports it in the conversion details.

.EXAMPLE
    # Basic usage - error recovery happens automatically
    $result = Repair-MediaFiles -Perf -Step Convert -SourcePath 'C:\Photos\ProblematicMOVs' -DeleteOriginal
    $result.Details | ForEach-Object {
        if ($_.Strategy -ne 'Original') {
            Write-Host "Recovered: $($_.Source) using strategy: $($_.Strategy)"
        }
    }

.NOTES
    - Error recovery is automatic; no configuration needed
    - Reports show which fallback strategy was used for each file
    - Recovered files maintain basic functionality, though quality may be reduced in last-resort scenarios
    - Check conversion Details to identify which files required special handling
#>

# 1. Import the module
$modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
Import-Module $modulePath -Force

# 2. Example 1: Convert with automatic error recovery
Write-Host "=== Example: Automatic Error Recovery ===" -ForegroundColor Cyan
$testPath = 'C:\MyProblematicMOVs'

if (Test-Path $testPath) {
    $result = Repair-MediaFiles -Perf -Step Convert -SourcePath $testPath -DeleteOriginal

    Write-Host "Conversion Summary:"
    Write-Host "  Converted: $($result.Converted)"
    Write-Host "  Failed: $($result.Failed)"
    Write-Host "  Deleted: $($result.Deleted)"

    # Show recovery strategies used
    $recovered = @($result.Details | Where-Object { $_.Strategy -and $_.Strategy -ne 'Original' })
    if ($recovered.Count -gt 0) {
        Write-Host "`nFiles Recovered via Fallback Strategies:" -ForegroundColor Yellow
        $recovered | ForEach-Object {
            Write-Host "  - $(Split-Path $_.Source -Leaf): $($_.Strategy)" -ForegroundColor Green
        }
    }
}
else {
    Write-Host "Test path not found. Create example MOV files in: $testPath" -ForegroundColor Yellow
}

# 3. Example 2: Generate batch and convert with detailed reporting
Write-Host "`n=== Example: Batch Conversion with Detailed Reporting ===" -ForegroundColor Cyan

if (Test-Path $testPath) {
    # Convert directly using the public entrypoint.
    $result = Repair-MediaFiles -Perf -Step Convert -SourcePath $testPath

    # Analyze results
    Write-Host "`nDetailed Conversion Results:"
    $result.Details | ForEach-Object {
        $status = if ($_.Action -match 'Converted') { '✓ Converted' } else { '✗ Failed' }
        $strategy = if ($_.Strategy -and $_.Strategy -ne 'Original') { " [$($_.Strategy)]" } else { '' }
        Write-Host "  ${status}: $(Split-Path $_.Source -Leaf)$strategy"

        if ($_.Message) {
            Write-Host "           Message: $($_.Message.Substring(0, [Math]::Min(70, $_.Message.Length)))"
        }
    }
}

# 4. Example 3: Using with hardware acceleration and error recovery
Write-Host "`n=== Example: Hardware Acceleration with Error Recovery ===" -ForegroundColor Cyan

if (Test-Path $testPath) {
    # Prefer hardware encoders; system will automatically fall back to software if needed
    $result = Repair-MediaFiles -Perf -Step Convert -SourcePath $testPath `
        -VideoEncoderPreference @('h264_nvenc', 'h264_qsv', 'libx264') `
        -DeleteOriginal

    Write-Host "Conversion completed with error recovery:"
    Write-Host "  Total processed: $(($result.Details).Count)"
    Write-Host "  Successful: $($result.Converted)"
    Write-Host "  Failed: $($result.Failed)"
    Write-Host "  Deleted originals: $($result.Deleted)"
}

Write-Host "`nError recovery features enabled automatically!" -ForegroundColor Green



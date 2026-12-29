<#
.SYNOPSIS
Cleans up existing RAM disks and temp directories before running examples or launch.

.DESCRIPTION
Removes any mounted RAM disks (R: drive) and temporary media converter directories
to prevent conflicts when launching examples or debug sessions.
#>

Write-Host 'Cleaning up existing RAM disks and temp directories...' -ForegroundColor Yellow

try {
    # Import the ProcessingTemp helper to access Remove-RamDiskForConvert.
    # Support both the normal repo layout and test stubs that place the helper under src\helpers.
    $ProcessingTempPath = Join-Path $PSScriptRoot '..\src\helpers\system\ProcessingTemp.ps1'
    if (-not (Test-Path $ProcessingTempPath)) {
        $altProcessingTempPath = Join-Path $PSScriptRoot '..\src\helpers\ProcessingTemp.ps1'
        if (Test-Path $altProcessingTempPath) {
            $ProcessingTempPath = $altProcessingTempPath
        }
    }

    if (Test-Path $ProcessingTempPath) {
        . $ProcessingTempPath
    }

    $ramDriveLetters = [System.Collections.Generic.List[string]]::new()

    # Prefer querying ImDisk directly so we clean up whatever drive letter was actually used.
    # Invoke-ImDisk is dot-sourced from ProcessingTemp.ps1 above and handles both real exe and stubs.
    if (Get-Command Invoke-ImDisk -ErrorAction SilentlyContinue) {
        try {
            $imdiskList = Invoke-ImDisk -Args @('-l')
            if ($imdiskList -is [array]) { $imdiskList = $imdiskList -join "`n" }
            $listStr = [string]$imdiskList

            # Format A (stub / legacy): 'Device: R: backing: physical memory'
            foreach ($match in [regex]::Matches($listStr, 'Device:\s*([A-Z]):')) {
                $letter = $match.Groups[1].Value.ToUpper() + ':'
                if (-not $ramDriveLetters.Contains($letter)) { $null = $ramDriveLetters.Add($letter) }
            }

            # Format B (real imdisk -l): '\Device\ImDiskN' — no drive letter in bulk list.
            # Query each unit individually with -l -u N to get 'Drive letter: X'.
            if ($ramDriveLetters.Count -eq 0) {
                $unitNums = [regex]::Matches($listStr, '\\Device\\ImDisk(\d+)') | ForEach-Object { [int]$_.Groups[1].Value }
                foreach ($unit in $unitNums) {
                    try {
                        $unitOut = (Invoke-ImDisk -Args @('-l', '-u', "$unit")) -join "`n"
                        if ($unitOut -match 'Drive letter:\s*([A-Z])') {
                            $letter = $Matches[1].ToUpper() + ':'
                            if (-not $ramDriveLetters.Contains($letter)) { $null = $ramDriveLetters.Add($letter) }
                        }
                    }
                    catch { Write-Verbose "Failed to query ImDisk unit $unit`: $($_.Exception.Message)" }
                }
            }
        }
        catch {
            Write-Verbose "Failed to enumerate ImDisk devices: $($_.Exception.Message)"
        }
    }

    # Fallback: if enumeration failed, still try the preferred drive used by the project.
    if ($ramDriveLetters.Count -eq 0 -and (Test-Path -LiteralPath 'R:\')) {
        $null = $ramDriveLetters.Add('R:')
    }

    $removedRamDisks = 0
    if (Get-Command Remove-RamDiskForConvert -ErrorAction SilentlyContinue) {
        foreach ($driveLetter in $ramDriveLetters) {
            try {
                $removeResult = Remove-RamDiskForConvert -DriveLetter $driveLetter -ErrorAction SilentlyContinue
                if ($removeResult -and $removeResult.Success) {
                    $removedRamDisks++
                    Write-Host "  ✓ Removed RAM disk $driveLetter" -ForegroundColor Green
                }
                else {
                    $reason = if ($removeResult -and $removeResult.Error) { $removeResult.Error } else { 'Unknown failure' }
                    Write-Host "  ! Failed to remove RAM disk ${driveLetter}: $reason" -ForegroundColor Yellow
                }
            }
            catch {
                Write-Host "  ! Failed to remove RAM disk ${driveLetter}: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    }

    if ($ramDriveLetters.Count -eq 0) {
        Write-Host '  • No existing ImDisk RAM disks detected.' -ForegroundColor DarkGray
    }

    # Remove any leftover MediaConverterTemp directories under %TEMP%
    $tempDirs = @(Get-ChildItem -Path $env:TEMP -Directory -Filter 'MediaConverterTemp*' -ErrorAction SilentlyContinue)
    $removedTempDirs = 0
    if ($tempDirs) {
        foreach ($dir in $tempDirs) {
            try {
                Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
                $removedTempDirs++
            }
            catch {
                Write-Verbose "Ignored cleanup error for $($dir.FullName): $_"
            }
        }
        Write-Host "  ✓ Removed $removedTempDirs temporary director$(if ($removedTempDirs -eq 1) { 'y' } else { 'ies' }) under %TEMP%" -ForegroundColor Green
    }

    # Also remove leftover root temp folders on candidate RAM drives when present.
    $rootCandidates = @('R:', 'S:', 'T:', 'U:', 'V:', 'W:', 'X:', 'Y:', 'Z:') | Select-Object -Unique
    $removedRootDirs = 0
    foreach ($driveLetter in $rootCandidates) {
        $driveRoot = "$driveLetter\"
        if (-not (Test-Path -LiteralPath $driveRoot)) { continue }

        try {
            $rootTempDirs = @(Get-ChildItem -Path $driveRoot -Directory -Filter 'MediaConverterTemp*' -ErrorAction SilentlyContinue)
            foreach ($dir in $rootTempDirs) {
                try {
                    Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
                    $removedRootDirs++
                }
                catch {
                    Write-Verbose "Ignored root cleanup error for $($dir.FullName): $($_.Exception.Message)"
                }
            }
        }
        catch {
            Write-Verbose "Failed to inspect $driveRoot for root temp folders: $($_.Exception.Message)"
        }
    }

    if ($removedRootDirs -gt 0) {
        Write-Host "  ✓ Removed $removedRootDirs RAM-drive temp director$(if ($removedRootDirs -eq 1) { 'y' } else { 'ies' })" -ForegroundColor Green
    }

    Write-Host "RAM disk cleanup complete. Removed $removedRamDisks RAM disk(s)." -ForegroundColor Green
}
catch {
    Write-Host "Warning during RAM disk cleanup: $_" -ForegroundColor Yellow
}


# Test-IsAdmin delegated to `src/CommonFunctions.ps1` — single canonical implementation lives there.
# Copy-FilesToTemp delegated to `src/BatchJson.ps1` — single canonical implementation lives there.

<#
.SYNOPSIS
    Attempts to create an ImDisk-backed RAM disk for fast file conversions.
.DESCRIPTION
    Selects an available drive letter, computes a safe size based on system RAM, and formats the device to NTFS for use as a temporary working area.
.PARAMETER Force
    When set, ignores RAM availability thresholds.
.PARAMETER PreferredDriveLetter
    Preferred drive letter to attempt.
.EXAMPLE
    New-RamDiskForConvert -PreferredDriveLetter 'R'
.OUTPUTS
    PSCustomObject { Success, TempPath, DriveLetter, SizeGB, Error, Diagnostics }
#>

# Helper: detect pagefile/virtual memory mentions in ImDisk output
function Test-ImDiskBackingUsesPagefile {
    param([Parameter(Mandatory = $true)][string]$CreateOut, [Parameter(Mandatory = $false)][string]$ImDiskList)
    $combined = "$CreateOut`n$ImDiskList"
    $lower = if ($combined) { $combined.ToLower() } else { '' }
    return ($lower.Contains('pagefile') -or $lower.Contains('page file') -or $lower.Contains('virtual memory') -or $lower.Contains('paged') -or $lower -match '\bvm\b' -or $lower.Contains('swap'))
}

# Helper to invoke imdisk in a way that respects module-scoped mocks (Pester) and captures output reliably
function Invoke-ImDisk {

    # Resolution strategy (robust + test-friendly):
    # - Prefer the external imdisk executable when present (normal-production case).
    # - Honor module/session stubs when FORCE_IMDISK_TESTS is set (test-mode).
    # - Fall back to session-level or module-scoped functions only when exe is not available
    #   (or when explicit test stubs should override behavior).

    try {
        # If tests explicitly force stubs, prefer module/session stubs first so test injection wins
        if ($env:FORCE_IMDISK_TESTS) {
            $moduleFn = Get-Command -Name 'MediaProcessing\imdisk' -ErrorAction SilentlyContinue
            if ($moduleFn -and $moduleFn.CommandType -eq 'Function' -and $moduleFn.ScriptBlock) {
                Write-Verbose 'Invoke-ImDisk: FORCE_IMDISK_TESTS=1 -> invoking module-scoped imdisk stub'
                try { return & $moduleFn.ScriptBlock @Args } catch { Write-Verbose "Invoke-ImDisk: module stub threw: $($_.Exception.Message)" }
            }

            $fn = Get-ChildItem -Path Function: -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'imdisk' } | Select-Object -First 1
            if ($fn -and $fn.ScriptBlock) {
                Write-Verbose 'Invoke-ImDisk: FORCE_IMDISK_TESTS=1 -> invoking session-level imdisk stub'
                try { return & $fn.ScriptBlock @Args } catch { Write-Verbose "Invoke-ImDisk: session stub threw: $($_.Exception.Message)" }
            }
        }

        # Prefer the real executable located on the SYSTEM PATH — specifically prefer the Windows system copy when present.
        $exeList = Get-Command imdisk -CommandType Application, ExternalScript -ErrorAction SilentlyContinue
        $exe = $null
        if ($exeList) {
            # Prefer an exact system32 imdisk.exe when present
            $system32Path = [IO.Path]::Combine($env:windir, 'System32', 'imdisk.exe')
            $exe = $exeList | Where-Object { $_.Definition -and ($_.Definition -ieq $system32Path) } | Select-Object -First 1
            if (-not $exe) { $exe = $exeList | Where-Object { $_.Definition -and $_.Definition -match '\\imdisk\.exe$' } | Select-Object -First 1 }
        }

        if ($exe -and -not $env:FORCE_IMDISK_TESTS) {
            # Use the resolved executable path explicitly to avoid any function shadowing
            if ($exe.Definition) { $exePath = $exe.Definition } elseif ($exe.Path) { $exePath = $exe.Path } else { $exePath = $exe.Source }
            Write-Verbose "Invoke-ImDisk: invoking executable -> $exePath"
            try {
                $out = & $exePath @Args 2>&1
                return $out
            }
            catch { Write-Verbose "Invoke-ImDisk: exe invocation failed: $($_.Exception.Message)"; return "__IMDISK_INVOKE_ERROR__: $($_.Exception.Message)" }
        }

        # If no executable (or not forcing test stubs), attempt module-scoped function first (legacy/test-friendly)
        $moduleFn = Get-Command -Name 'MediaProcessing\imdisk' -ErrorAction SilentlyContinue
        if ($moduleFn -and $moduleFn.CommandType -eq 'Function' -and $moduleFn.ScriptBlock) {
            try {
                $modOut = & $moduleFn.ScriptBlock @Args
                if ($modOut -and ($modOut -isnot [string] -or -not $modOut.ToString().StartsWith('__IMDISK_INVOKE_ERROR__'))) {
                    return $modOut
                }
                else {
                    Write-Verbose "Invoke-ImDisk: module-scoped imdisk returned error marker or empty — falling back to other resolvers: $modOut"
                }
            }
            catch {
                Write-Verbose "Invoke-ImDisk: module-scoped imdisk threw an exception — continuing to next resolver: $($_.Exception.Message)"
            }
        }

        # Session-level function (last-resort / user override)
        $fn = Get-ChildItem -Path Function: -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'imdisk' } | Select-Object -First 1
        if ($fn -and $fn.ScriptBlock) {
            try {
                $fnOut = & $fn.ScriptBlock @Args
                if ($fnOut -and ($fnOut -isnot [string] -or -not $fnOut.ToString().StartsWith('__IMDISK_INVOKE_ERROR__'))) {
                    return $fnOut
                }
                else {
                    Write-Verbose "Invoke-ImDisk: session-level imdisk returned error marker or empty — falling back: $fnOut"
                }
            }
            catch {
                Write-Verbose "Invoke-ImDisk: session-level imdisk threw an exception — continuing: $($_.Exception.Message)"
            }
        }
    }
    catch { Write-Verbose "Invoke-ImDisk: resolution probe failed: $($_.Exception.Message)" }

    # Final fallback — let standard command resolution attempt to run 'imdisk'
    try {
        $out = & imdisk @Args 2>&1
        return $out
    }
    catch { return "__IMDISK_INVOKE_ERROR__: $($_.Exception.Message)" }
}

function script:Get-MemoryStats {
    [CmdletBinding()]
    param()

    $stats = [PSCustomObject]@{
        FreeRamGB = 0.0
        TotalRamGB = 0.0
    }

    try {
        $availMB = (Get-Counter '\Memory\Available MBytes' -ErrorAction Stop).CounterSamples[0].CookedValue
        $stats.FreeRamGB = [math]::Round($availMB / 1024, 1)
    }
    catch {
        try {
            $osInfo = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
            $stats.FreeRamGB = [math]::Round($osInfo.FreePhysicalMemory / 1KB / 1KB, 1)
        }
        catch { Write-Verbose "Get-MemoryStats: failed to query free RAM: $($_.Exception.Message)" }
    }

    try {
        if (-not $stats.TotalRamGB -or $stats.TotalRamGB -eq 0) {
            $osInfo = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
            $stats.TotalRamGB = [math]::Round($osInfo.TotalVisibleMemorySize / 1KB / 1KB, 1)
        }
    }
    catch { Write-Verbose "Get-MemoryStats: failed to query total RAM: $($_.Exception.Message)" }

    return $stats
}

function script:Get-AvailableRamGB {
    [CmdletBinding()]
    param()

    return (script:Get-MemoryStats).FreeRamGB
}

function script:Test-DirectoryWritable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    try {
        if (-not (Test-Path -LiteralPath $Path)) {
            New-Item -Path $Path -ItemType Directory -Force | Out-Null
        }

        $testFile = Join-Path $Path '__temp_write_test.tmp'
        Set-Content -LiteralPath $testFile -Value 'ok' -ErrorAction Stop
        Remove-Item -LiteralPath $testFile -Force -ErrorAction SilentlyContinue
        return $true
    }
    catch {
        Write-Verbose "Test-DirectoryWritable: path '$Path' is not writable: $($_.Exception.Message)"
        return $false
    }
}

function script:Ensure-WritableDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    try {
        return [bool](script:Test-DirectoryWritable -Path $Path)
    }
    catch {
        Write-Verbose "Ensure-WritableDirectory: failed for '$Path': $($_.Exception.Message)"
        return $false
    }
}

function script:Get-DiskTypeForPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    try {
        $root = [System.IO.Path]::GetPathRoot($Path)
        if ($root -and $root -match '^[A-Z]:\\$') {
            $driveLetter = $root.Substring(0, 1)
            if ('RSTUVWXYZ'.Contains($driveLetter)) { return 'RAM disk' }
        }
    }
    catch { Write-Verbose "Get-DiskTypeForPath: failed to determine disk type for '$Path': $($_.Exception.Message)" }
    return 'local temp'
}

function New-RamDiskForConvert {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [switch]$Force,
        [string]$PreferredDriveLetter,
        [Parameter(Mandatory = $false)][int]$SizeGB = 0
    )

    <#
    Simplified implementation (keeps public contract):
    - Tries a minimal ImDisk creation (1GB) when elevated and ImDisk is available.
    - Returns Success=$true only for a real RAM-disk mount (DriveLetter + TempPath).
    - Returns clear diagnostic failures so callers can fall back to local temp folders.
    #>

    Write-Verbose "New-RamDiskForConvert: entered (Force=$Force, PreferredDriveLetter=$PreferredDriveLetter)"

    # normalize preferred letter
    $preferred = $null
    if ($PreferredDriveLetter) {
        $p = $PreferredDriveLetter.Trim()
        if ($p.Length -gt 0) { $preferred = $p.Substring(0, 1).ToUpper() }
    }
    Write-Verbose "New-RamDiskForConvert: normalized preferred='$preferred'"

    $diag = [System.Collections.ArrayList]::new()

    $memoryStats = script:Get-MemoryStats
    $freeRamGB = $memoryStats.FreeRamGB
    $totalRamGB = $memoryStats.TotalRamGB
    Write-Verbose "New-RamDiskForConvert: RAM stats FreeRamGB=$freeRamGB TotalRamGB=$totalRamGB"
    $diag.Add("FreeRamGB=$freeRamGB; TotalRamGB=$totalRamGB") | Out-Null

    if (-not $Force -and $freeRamGB -lt 1) {
        $diag.Add('Insufficient free RAM (<1GB)') | Out-Null
        return [pscustomobject]@{ Success = $false; Error = 'Not enough free RAM'; TempPath = $null; DriveLetter = $null; SizeGB = 0; Diagnostics = $diag.ToArray() }
    }

    $isElevated = Test-IsAdmin
    if (-not $isElevated) {
        $diag.Add('Not elevated — will request UAC elevation') | Out-Null
        Write-Verbose 'New-RamDiskForConvert: not elevated — will attempt UAC elevation to create RAM disk'
    }

    $imdisk = Get-Command imdisk -ErrorAction SilentlyContinue
    try { $fn = Get-ChildItem Function: -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'imdisk$' } | Select-Object -First 1 ; if ($fn) { $imdisk = $fn } } catch { Write-Verbose "New-ProcessingTempFolder: Function lookup failed: $($_.Exception.Message)" }
    if (-not $imdisk) { $diag.Add('ImDisk not found') | Out-Null; return [pscustomobject]@{ Success = $false; Error = 'ImDisk not found'; TempPath = $null; DriveLetter = $null; SizeGB = 0; Diagnostics = $diag.ToArray() } }

    $letters = 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z'
    if ($preferred) { $letters = , $preferred + ($letters | Where-Object { $_ -ne $preferred }) }
    $selected = $letters | Where-Object { -not (Test-Path (($_) + ':\')) } | Select-Object -First 1
    if (-not $selected) { $diag.Add('No free drive letter') | Out-Null; return [pscustomobject]@{ Success = $false; Error = 'No free drive letter'; TempPath = $null; DriveLetter = $null; SizeGB = 0; Diagnostics = $diag.ToArray() } }
    $ramDiskLetter = "${selected}:"

    $sizeGB = if ($SizeGB -gt 0) { $SizeGB } else { [math]::Max(1, [int]($freeRamGB - 4)) }
    $diag.Add("Computed RAM disk size: ${sizeGB}GB") | Out-Null

    try {
        if ($PSCmdlet.ShouldProcess($ramDiskLetter, "Create ImDisk RAM disk ${sizeGB}G")) {
            if ($isElevated) {
                # Elevated: invoke imdisk directly in the current process
                $createOut = (Invoke-ImDisk @('-a', '-o', 'awe', '-s', ("${sizeGB}G"), '-m', $ramDiskLetter, '-p', '/fs:ntfs /q /y /v:MediaConverterTemp'))
                if ($createOut -is [array]) { $createOut = $createOut -join "`n" } else { $createOut = [string]$createOut }
                $diag.Add("imdisk -a output:`n$createOut") | Out-Null

                if ($createOut -match 'Control program for the ImDisk Virtual Disk Driver' -or $createOut -match '^Syntax:') { $diag.Add('ImDisk returned help output (invocation failed)') | Out-Null; return [pscustomobject]@{ Success = $false; Error = 'ImDisk invocation returned help'; TempPath = $null; DriveLetter = $ramDiskLetter; SizeGB = $sizeGB; Diagnostics = $diag.ToArray() } }

                $imdiskList = (Invoke-ImDisk @('-l'))
                if ($imdiskList -is [array]) { $imdiskList = $imdiskList -join "`n" } else { $imdiskList = [string]$imdiskList }
                $diag.Add("imdisk -l output:`n$imdiskList") | Out-Null

                if (Test-ImDiskBackingUsesPagefile -CreateOut $createOut -ImDiskList $imdiskList) {
                    try { Invoke-ImDisk @('-D', '-m', $ramDiskLetter) | Out-Null } catch { Write-Verbose "New-ProcessingTempFolder: ImDisk cleanup failed: $($_.Exception.Message)" }
                    $diag.Add('Detected pagefile/virtual backing') | Out-Null
                    return [pscustomobject]@{ Success = $false; Error = 'ImDisk used virtual memory backing (pagefile); physical memory required'; TempPath = $null; DriveLetter = $ramDiskLetter; SizeGB = $sizeGB; Diagnostics = $diag.ToArray() }
                }
            }
            else {
                # Not elevated: launch an elevated subprocess via UAC to run imdisk.
                # -o awe always uses physical memory so no pagefile check is needed.
                Write-Verbose 'New-RamDiskForConvert: requesting UAC elevation to create ImDisk RAM disk'
                $tmpScript = Join-Path $env:TEMP ('imdisk_elevate_{0}.ps1' -f [guid]::NewGuid())
                $createOut = $null
                try {
                    Set-Content -LiteralPath $tmpScript -Value "imdisk -a -o awe -s ${sizeGB}G -m `"$ramDiskLetter`" -p `"/fs:ntfs /q /y /v:MediaConverterTemp`"" -Encoding UTF8
                    $proc = Start-Process -FilePath 'pwsh' `
                        -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $tmpScript) `
                        -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
                    $createOut = "UAC-elevated ExitCode=$($proc.ExitCode)"
                    $diag.Add($createOut) | Out-Null
                }
                catch {
                    # User declined UAC or elevation is unavailable — caller will fall back to local temp
                    $diag.Add("UAC elevation declined or failed: $($_.Exception.Message)") | Out-Null
                    return [pscustomobject]@{ Success = $false; Error = 'UAC elevation was declined; RAM disk not created'; TempPath = $null; DriveLetter = $null; SizeGB = $sizeGB; Diagnostics = $diag.ToArray() }
                }
                finally {
                    Remove-Item -LiteralPath $tmpScript -Force -ErrorAction SilentlyContinue
                }
                # Verify the elevated subprocess actually mounted the drive
                if (-not (Test-Path ($ramDiskLetter + '\'))) {
                    $diag.Add("Drive $ramDiskLetter not present after UAC elevation") | Out-Null
                    return [pscustomobject]@{ Success = $false; Error = 'RAM disk not mounted after UAC elevation'; TempPath = $null; DriveLetter = $ramDiskLetter; SizeGB = $sizeGB; Diagnostics = $diag.ToArray() }
                }
            }
            Start-Sleep -Seconds 1
        }
        else { $diag.Add('Creation skipped via ShouldProcess') | Out-Null; return [pscustomobject]@{ Success = $false; Error = 'WhatIf: Creation skipped'; TempPath = $null; DriveLetter = $ramDiskLetter; SizeGB = $sizeGB; Diagnostics = $diag.ToArray() } }

        # Set root early so all fallback paths below can reference it safely.
        $ramDiskRoot = $ramDiskLetter + '\'
        # Wait for the OS to register the new volume and for the filesystem to be NTFS; retry briefly.
        $drv = $ramDiskLetter.TrimEnd(':')
        # Allow longer time for the OS to register and mount the new volume as NTFS (format + driver attach can be slow on some systems)
        $waitMs = 15000
        $interval = 200
        $elapsed = 0
        $vol = $null
        while ($elapsed -lt $waitMs) {
            try { $vol = Get-Volume -DriveLetter $drv -ErrorAction SilentlyContinue } catch { $vol = $null }
            if ($vol -and $vol.FileSystem -and ($vol.FileSystem -ieq 'NTFS')) { break }
            Start-Sleep -Milliseconds $interval
            $elapsed += $interval
        }
        if (-not $vol -or -not $vol.FileSystem -or ($vol.FileSystem -ne 'NTFS')) {
            # Fallback: if imdisk reported formatting complete or the drive root is accessible, verify writability and accept the mount.
            if ($createOut -and ($createOut -match 'Format complete' -or (-not [string]::IsNullOrEmpty($ramDiskRoot) -and (Test-Path -LiteralPath $ramDiskRoot)))) {
                $ramTemp = if ($ramDiskRoot) { [System.IO.Path]::Combine($ramDiskRoot, 'MediaConverterTemp') } else { $null }
                try {
                    if ($ramTemp -and -not (Test-Path -LiteralPath $ramTemp)) { New-Item -Path $ramTemp -ItemType Directory -Force | Out-Null }
                    $testFile = if ($ramTemp) { [System.IO.Path]::Combine($ramTemp, '.__ramdisk_test.tmp') } else { $null }
                    Set-Content -LiteralPath $testFile -Value 'ok' -ErrorAction Stop
                    Remove-Item -LiteralPath $testFile -Force -ErrorAction SilentlyContinue
                    $diag.Add("Volume $drv accessible after fallback check") | Out-Null
                }
                catch {
                    $diag.Add("Volume $drv fallback writability check failed: $($_.Exception.Message)") | Out-Null
                    return [pscustomobject]@{ Success = $false; Error = 'Volume not ready or not NTFS'; TempPath = $null; DriveLetter = $ramDiskLetter; SizeGB = $sizeGB; Diagnostics = $diag.ToArray() }
                }
            }
            else {
                $diag.Add("Volume $drv file system not ready/NTFS after ${waitMs}ms; observed=$($vol.FileSystem -as [string])") | Out-Null
                return [pscustomobject]@{ Success = $false; Error = 'Volume not ready or not NTFS'; TempPath = $null; DriveLetter = $ramDiskLetter; SizeGB = $sizeGB; Diagnostics = $diag.ToArray() }
            }
        }

        $ramTemp = if ($ramDiskRoot) { [System.IO.Path]::Combine($ramDiskRoot, 'MediaConverterTemp') } else { $null }
        try { if ($ramTemp -and -not (Test-Path -LiteralPath $ramTemp)) { New-Item -Path $ramTemp -ItemType Directory -Force | Out-Null } } catch { Write-Verbose "New-ProcessingTempFolder: Directory creation failed: $($_.Exception.Message)" }
        $testFile = if ($ramTemp) { [System.IO.Path]::Combine($ramTemp, '.__ramdisk_test.tmp') } else { $null }
        Set-Content -LiteralPath $testFile -Value 'ok' -ErrorAction Stop
        Remove-Item -LiteralPath $testFile -Force -ErrorAction SilentlyContinue

        return [pscustomobject]@{ Success = $true; TempPath = $ramTemp; DriveLetter = $ramDiskLetter; SizeGB = $sizeGB; Error = $null; Diagnostics = $diag.ToArray() }
    }
    catch { $diag.Add("Exception: $($_.Exception.Message)") | Out-Null; return [pscustomobject]@{ Success = $false; Error = $_.Exception.Message; TempPath = $null; DriveLetter = $ramDiskLetter; SizeGB = 0; Diagnostics = $diag.ToArray() } }
}



# Add Remove-RamDiskForConvert and Remove-ProcessingTempFolder implementations
<#
.SYNOPSIS
    Removes an ImDisk RAM disk identified by drive letter.
.PARAMETER DriveLetter
    Drive letter to remove (e.g., 'R' or 'R:').
.EXAMPLE
    Remove-RamDiskForConvert -DriveLetter 'R:'
.OUTPUTS
    PSCustomObject { Success, Error, Diagnostics }
#>
function Remove-RamDiskForConvert {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$DriveLetter
    )

    $diag = [System.Collections.ArrayList]::new()
    try {
        $d = $DriveLetter.Trim()
        if ($d -notmatch ':$') { $d = $d + ':' }
        $diag.Add("Removing drive: $d") | Out-Null
        try {
            if ($PSCmdlet.ShouldProcess($d, 'Remove ImDisk device')) {
                $isElevated = $false
                try { $isElevated = Test-IsAdmin } catch { Write-Verbose "Remove-RamDiskForConvert: Test-IsAdmin failed — $($_.Exception.Message)" }

                if ($isElevated) {
                    $outObj = Invoke-ImDisk @('-D', '-m', $d)
                    $out = if ($outObj -is [array]) { $outObj -join "`n" } else { [string]$outObj }
                    $diag.Add("imdisk -D output:`n$out") | Out-Null
                }
                else {
                    # Not elevated: remove via a one-shot elevated subprocess.
                    $tmpScript = Join-Path $env:TEMP ('imdisk_remove_{0}.ps1' -f [guid]::NewGuid())
                    try {
                        Set-Content -LiteralPath $tmpScript -Value "imdisk -D -m `"$d`"" -Encoding UTF8
                        $proc = Start-Process -FilePath 'pwsh' `
                            -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $tmpScript) `
                            -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
                        $diag.Add("UAC-elevated remove ExitCode=$($proc.ExitCode)") | Out-Null
                    }
                    catch {
                        $diag.Add("UAC removal failed/declined: $($_.Exception.Message)") | Out-Null
                        return [pscustomobject]@{ Success = $false; Error = 'UAC elevation was declined; RAM disk not removed'; Diagnostics = $diag.ToArray() }
                    }
                    finally {
                        Remove-Item -LiteralPath $tmpScript -Force -ErrorAction SilentlyContinue
                    }
                }
            }
            else {
                $diag.Add('Removal skipped via ShouldProcess') | Out-Null
                return [pscustomobject]@{ Success = $false; Error = 'WhatIf: Removal skipped'; Diagnostics = $diag.ToArray() }
            }
        }
        catch { $diag.Add("imdisk -D failed: $_") | Out-Null }
        # Poll until the drive root disappears (imdisk -D can be asynchronous).
        # Give up after ~10 seconds.
        $root = $d + '\'
        for ($i = 0; $i -lt 10; $i++) {
            Start-Sleep -Seconds 1
            if (-not (Test-Path -LiteralPath $root)) { break }
        }
        if (Test-Path -LiteralPath $root) {
            $diag.Add('Drive still present after removal attempt') | Out-Null
            return [pscustomobject]@{ Success = $false; Error = 'Drive still present'; Diagnostics = $diag.ToArray() }
        }
        return [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = $diag.ToArray() }
    }
    catch {
        $diag.Add("Exception: $($_.Exception.Message)") | Out-Null
        return [pscustomobject]@{ Success = $false; Error = $_.Exception.Message; Diagnostics = $diag.ToArray() }
    }
}

<#
.SYNOPSIS
    Removes temporary processing areas (RAM disk or local temp folder) and optionally clears an env var.
.PARAMETER TempResult
    PSCustomObject returned by New-ProcessingTempFolder (preferred) describing the temp allocation.
.PARAMETER TempPath
    Alternative path to remove when TempResult is not available.
.PARAMETER RamDiskCreated
    Indicates whether the temp area was a RAM disk.
.PARAMETER DriveLetter
    DriveLetter of the RAM disk when applicable.
.PARAMETER ClearEnvVarName
    Optional environment variable name to clear after removal.
.EXAMPLE
    Remove-ProcessingTempFolder -TempResult $res -ClearEnvVarName 'ConvertMovTempPath'
.OUTPUTS
    PSCustomObject { Success, Error, Diagnostics }
#>
function Remove-ProcessingTempFolder {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)]$TempResult,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][bool]$RamDiskCreated,
        [Parameter(Mandatory = $false)][string]$DriveLetter,
        [Parameter(Mandatory = $false)][string]$ClearEnvVarName
    )

    $diag = [System.Collections.ArrayList]::new()

    if ($TempResult) {
        try {
            if ($TempResult -is [pscustomobject]) {
                $TempPath = $TempResult.TempPath
                $RamDiskCreated = [bool]$TempResult.RamDiskCreated
                $DriveLetter = $TempResult.DriveLetter
            }
        }
        catch { $diag.Add("Invalid TempResult object: $($_.Exception.Message)") | Out-Null }
    }

    if ($ClearEnvVarName) {
        try {
            $null = Get-Item -Path "Env:${ClearEnvVarName}" -ErrorAction SilentlyContinue
            $diag.Add("ClearEnvVarRequested=$ClearEnvVarName; CurrentValue=$([Environment]::GetEnvironmentVariable($ClearEnvVarName))") | Out-Null
        }
        catch { $diag.Add("Failed to read env var ${ClearEnvVarName}: $($_.Exception.Message)") | Out-Null }
    }

    # Infer DriveLetter from TempPath when it wasn't explicitly set.
    # This handles reused RAM disks: New-ProcessingTempFolder returns RamDiskCreated=$false
    # and DriveLetter=$null when it reuses an existing disk. Remove-ProcessingTempFolder
    # must still unmount it.
    if (-not $DriveLetter -and $TempPath) {
        $inferred = [System.IO.Path]::GetPathRoot($TempPath)  # e.g. 'R:\'
        if ($inferred -and $inferred -match '^[A-Z]:\\$') {
            $letter = $inferred.TrimEnd('\')
            # Confirm this drive letter is an active MediaConverterTemp RAM disk via PSDrive description.
            # Get-PSDrive works without elevation; Get-Volume requires elevation and returns nothing otherwise.
            try {
                $match = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
                Where-Object { $_.Description -eq 'MediaConverterTemp' -and $_.Name -and ("$($_.Name):" -eq $letter) }
                if ($match) {
                    $DriveLetter = $letter
                    $diag.Add("Inferred RAM disk drive letter '$DriveLetter' from PSDrive description 'MediaConverterTemp' (TempPath '$TempPath')") | Out-Null
                }
            }
            catch { $diag.Add("Failed to infer drive letter via Get-PSDrive: $($_.Exception.Message)") | Out-Null }
        }
    }

    # Prefer removing RAM disk when indicated or when a MediaConverterTemp drive letter can be inferred.
    if ($DriveLetter) {
        try {
            $diag.Add("Removing RAM disk at: $DriveLetter") | Out-Null
            $res = Remove-RamDiskForConvert -DriveLetter $DriveLetter
            if ($res -and $res.Success) {
                if ($ClearEnvVarName) { Remove-Item -Path "Env:${ClearEnvVarName}" -ErrorAction SilentlyContinue }
                return [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = $diag.ToArray() }
            }
            else {
                $err = if ($res) { $res.Error } else { 'Unknown error removing RAM disk' }
                $diag.Add("Remove-RamDiskForConvert failed: $err") | Out-Null
                return [pscustomobject]@{ Success = $false; Error = $err; Diagnostics = $diag.ToArray() }
            }
        }
        catch { $diag.Add("Exception removing RAM disk: $($_.Exception.Message)") | Out-Null; return [pscustomobject]@{ Success = $false; Error = $_.Exception.Message; Diagnostics = $diag.ToArray() } }
    }

    # Otherwise, remove regular temp folder when present
    if ($TempPath -and (Test-Path -LiteralPath $TempPath)) {
        try {
            $diag.Add("Removing local temp folder: $TempPath") | Out-Null
            if ($PSCmdlet.ShouldProcess($TempPath, 'Remove temp folder')) {
                # Suppress PS native 'Removed N of M files' progress (folders inflate N past M)
                $oldPref = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
                try { Remove-Item -LiteralPath $TempPath -Recurse -Force -ErrorAction Stop }
                finally { $ProgressPreference = $oldPref }
            }
            else {
                $diag.Add('Removal skipped via ShouldProcess') | Out-Null
                return [pscustomobject]@{ Success = $false; Error = 'WhatIf: Removal skipped'; Diagnostics = $diag.ToArray() }
            }
            if ($ClearEnvVarName) { Remove-Item -Path "Env:${ClearEnvVarName}" -ErrorAction SilentlyContinue }
            return [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = $diag.ToArray() }
        }
        catch { $diag.Add("Failed to remove temp folder: $($_.Exception.Message)") | Out-Null; return [pscustomobject]@{ Success = $false; Error = $_.Exception.Message; Diagnostics = $diag.ToArray() } }
    }

    $diag.Add('Nothing to remove (no temp path or RAM disk detected)') | Out-Null
    return [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = $diag.ToArray() }
}

<#
.SYNOPSIS
    Allocates a temporary processing folder, preferring a RAM disk when available.
.PARAMETER ForceRamDisk
    Force creation of a RAM disk even if free RAM is limited.
.PARAMETER PreferredDriveLetter
    Preferred drive letter to request for a RAM disk (if available).
.PARAMETER BaseTempPath
    Use a provided base path for temp allocation instead of a RAM disk.
.PARAMETER AllowFallbackLocal
    When $false, do not fall back to a local temp folder on RAM disk allocation failure.
.PARAMETER RamDiskProvider
    Test injection hook for providing a RAM disk during tests.
.PARAMETER TestWritability
    Optional scriptblock to test writability of a created temp location.
.EXAMPLE
    New-ProcessingTempFolder -ForceRamDisk
.OUTPUTS
    PSCustomObject { Success, TempPath, RamDiskCreated, DriveLetter, InPlace, Error, Diagnostics }
    InPlace = $true means no temp folder was allocated; callers should process files in their source location.
#>
function Try-ReuseProcessingRamDisk {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$PreferredDriveLetter,
        [Parameter(Mandatory = $true)][long]$RequiredBytes,
        [Parameter(Mandatory = $true)][double]$ProcessingSizeMultiplier,
        [Parameter(Mandatory = $false)][ScriptBlock]$RamDiskProvider
    )

    $diag = [System.Collections.ArrayList]::new()
    $neededBytes = if ($RequiredBytes -gt 0) { [long][math]::Ceiling($RequiredBytes * $ProcessingSizeMultiplier) } else { 512MB }
    $result = [pscustomobject]@{
        TempPath = $null
        DriveLetter = $null
        CandidateLetter = $null
        CandidateBytes = 0L
        Error = $null
        Diagnostics = @()
    }

    if ($RamDiskProvider) {
        $result.Diagnostics = $diag.ToArray()
        return $result
    }

    try {
        $ourVolumes = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
            Where-Object { $_.Description -eq 'MediaConverterTemp' -and $_.Name }

        $reusePrefLetter = $null
        if ($PreferredDriveLetter) {
            $p = $PreferredDriveLetter.Trim()
            if ($p.Length -gt 0) { $reusePrefLetter = $p.Substring(0, 1).ToUpper() }
        }
        if ($reusePrefLetter) {
            $ourVolumes = @($ourVolumes | Where-Object { $_.Name -eq $reusePrefLetter }) +
                @($ourVolumes | Where-Object { $_.Name -ne $reusePrefLetter })
        }

        foreach ($vol in $ourVolumes) {
            $letter = [string]$vol.Name
            $root = "${letter}:\"
            if (-not (Test-Path -LiteralPath $root)) { continue }

            try {
                $free = Get-AvailableSpace -Path $root
                if ($null -eq $free) {
                    $diag.Add("Reuse probe: ${letter}: could not query free space") | Out-Null
                    continue
                }
                if ($free -lt $neededBytes) {
                    $candidateBytes = 0L
                    if (($null -ne $vol.Used) -and ($null -ne $vol.Free)) {
                        $candidateBytes = [long]($vol.Used + $vol.Free)
                    }
                    $diag.Add("Reuse probe: ${letter}: insufficient space (free=$([math]::Round($free/1MB,0)) MB, need=$([math]::Round($neededBytes/1MB,0)) MB, size=$([math]::Round($candidateBytes/1MB,0)) MB)") | Out-Null
                    if ($candidateBytes -gt $result.CandidateBytes) {
                        $result.CandidateLetter = $letter
                        $result.CandidateBytes = $candidateBytes
                    }
                    continue
                }

                $reuseTemp = [System.IO.Path]::Combine($root, 'MediaConverterTemp')
                if (-not (Test-Path -LiteralPath $reuseTemp)) { New-Item -Path $reuseTemp -ItemType Directory -Force | Out-Null }
                $testFile = [System.IO.Path]::Combine($reuseTemp, '__temp_write_test.tmp')
                Set-Content -LiteralPath $testFile -Value 'ok' -ErrorAction Stop
                Remove-Item -LiteralPath $testFile -Force -ErrorAction SilentlyContinue
                $freeGB = [math]::Round($free / 1GB, 1)
                $diag.Add("Reusing existing MediaConverterTemp disk on ${letter}: (freeGB=$freeGB)") | Out-Null
                Write-Verbose "New-ProcessingTempFolder: reusing existing MediaConverterTemp disk on ${letter}: (freeGB=$freeGB)"

                $result.TempPath = $reuseTemp
                $result.DriveLetter = $null
                $result.Diagnostics = $diag.ToArray()
                return $result
            }
            catch {
                $diag.Add("Reuse probe: ${letter}: not writable — $($_.Exception.Message)") | Out-Null
                Write-Verbose "New-ProcessingTempFolder: ${letter}: write test failed — $($_.Exception.Message)"
            }
        }
    }
    catch {
        $diag.Add("Reuse probe: Get-PSDrive scan failed: $($_.Exception.Message)") | Out-Null
        $result.Error = $_.Exception.Message
    }

    $result.Diagnostics = $diag.ToArray()
    return $result
}
function New-ProcessingTempFolder {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [switch]$ForceRamDisk,
        [string]$PreferredDriveLetter,
        [string]$BaseTempPath,
        [bool]$AllowFallbackLocal = $true,
        [ScriptBlock]$RamDiskProvider,
        [ScriptBlock]$TestWritability,
        [long]$RequiredBytes = 0,
        [long]$ModelReserveBytes = 0
    )
    <#
    .NOTES
        Prefer creation of RAM disks backed by physical memory. Pagefile-backed RAM disks are not permitted.
    #>

    Write-Verbose "New-ProcessingTempFolder: entered (ForceRamDisk=$ForceRamDisk, PreferredDriveLetter=$PreferredDriveLetter, BaseTempPath=$BaseTempPath, AllowFallbackLocal=$AllowFallbackLocal, HasRamProvider=$([bool]$RamDiskProvider), RequiredBytes=$RequiredBytes, ModelReserveBytes=$ModelReserveBytes)"

    $diag = [System.Collections.ArrayList]::new()
    $processingSizeMultiplier = 1.5
    $RamThresholdGB = 2   # require >2 GB available before attempting RAM disk
    $RamReserveGB = 4   # keep this much free RAM for ffmpeg/exiftool operations
    $requiredWorkingBytes = if ($RequiredBytes -gt 0) { [long][math]::Ceiling($RequiredBytes * $processingSizeMultiplier) } else { 0 }

    # If an explicit base path was provided, try to use it first
    if ($BaseTempPath) {
        try {
            if (script:Ensure-WritableDirectory -Path $BaseTempPath) {
                $diag.Add("Using provided BaseTempPath: $BaseTempPath") | Out-Null
                return [pscustomobject]@{ Success = $true; TempPath = $BaseTempPath; RamDiskCreated = $false; DriveLetter = $null; InPlace = $false; IsShared = $false; Error = $null; Diagnostics = $diag.ToArray() }
            }
            throw 'BaseTempPath is not writable'
        }
        catch {
            $diag.Add("Failed to use BaseTempPath: $($_.Exception.Message)") | Out-Null
            return [pscustomobject]@{ Success = $false; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $false; IsShared = $false; Error = 'Failed to create base temp path'; Diagnostics = $diag.ToArray() }
        }
    }

    # --- Smart temp allocation: query available RAM to decide strategy ---
    $freeRamGB = script:Get-AvailableRamGB
    $diag.Add("FreeRamGB=$freeRamGB") | Out-Null
    $diag.Add("ModelReserveBytes=$ModelReserveBytes") | Out-Null

    $recreateCandidateLetter = $null
    $recreateCandidateBytes = 0L
    $reuseResult = Try-ReuseProcessingRamDisk -PreferredDriveLetter $PreferredDriveLetter -RequiredBytes $RequiredBytes -ProcessingSizeMultiplier $processingSizeMultiplier -RamDiskProvider $RamDiskProvider
    if ($reuseResult.Diagnostics) { $diag.AddRange($reuseResult.Diagnostics) | Out-Null }
    if ($reuseResult.TempPath) {
        return [pscustomobject]@{ Success = $true; TempPath = $reuseResult.TempPath; RamDiskCreated = $false; DriveLetter = $reuseResult.DriveLetter; InPlace = $false; IsShared = $false; Error = $null; Diagnostics = $diag.ToArray() }
    }

    $recreateCandidateLetter = $reuseResult.CandidateLetter
    $recreateCandidateBytes = $reuseResult.CandidateBytes

    # If we found an existing MediaConverterTemp disk that is too small, remove it before creating a new one., remove it before creating a new one.
    # This reclaims RAM regardless of whether $RequiredBytes was specified by the caller.
    # When $RequiredBytes is unknown (0), use 512 MB as a conservative sentinel so we don't
    # remove a disk when there is clearly not enough RAM to create a new one anyway.
    if ($recreateCandidateLetter) {
        $reserveBytes = [long]($RamReserveGB * 1GB + $ModelReserveBytes)
        $freeNowBytes = [long][math]::Floor($freeRamGB * 1GB)
        $freeAfterRecycleBytes = $freeNowBytes + $recreateCandidateBytes
        $effectiveRequired = if ($requiredWorkingBytes -gt 0) { $requiredWorkingBytes } else { [long]512MB }
        if (($freeAfterRecycleBytes - $reserveBytes) -ge $effectiveRequired) {
            $diag.Add("Recycle probe: removing existing ImDisk ${recreateCandidateLetter}: to reclaim memory for resize") | Out-Null
            Write-Verbose "New-ProcessingTempFolder: removing existing ImDisk ${recreateCandidateLetter}: to reclaim memory for resize"
            try {
                $removeRes = Remove-RamDiskForConvert -DriveLetter ("${recreateCandidateLetter}:")
                if ($removeRes -and $removeRes.Diagnostics) { $diag.AddRange($removeRes.Diagnostics) | Out-Null }
                if ($removeRes -and $removeRes.Success) {
                    try {
                        $availMB2 = (Get-Counter '\Memory\Available MBytes' -ErrorAction Stop).CounterSamples[0].CookedValue
                        $freeRamGB = [math]::Round($availMB2 / 1024, 1)
                    }
                    catch {
                        try {
                            $osInfo2 = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
                            $freeRamGB = [math]::Round($osInfo2.FreePhysicalMemory / 1KB / 1KB, 1)
                        }
                        catch { Write-Verbose "Recycle probe: CimInstance RAM query failed — $($_.Exception.Message)" }
                    }
                    $diag.Add("Recycle probe: removed ${recreateCandidateLetter}: and refreshed FreeRamGB=$freeRamGB") | Out-Null
                }
                else {
                    $diag.Add("Recycle probe: failed to remove ${recreateCandidateLetter}: ($($removeRes.Error)) — skipping RAM disk creation to avoid duplicate mounts") | Out-Null
                    Write-Verbose "New-ProcessingTempFolder: recycle removal of ${recreateCandidateLetter}: failed; will not create a second RAM disk"
                    $recreateCandidateLetter = $null  # signal: do not proceed to RAM disk creation
                }
            }
            catch {
                $diag.Add("Recycle probe: exception removing ${recreateCandidateLetter}: $($_.Exception.Message) — skipping RAM disk creation") | Out-Null
                $recreateCandidateLetter = $null
            }
        }
    }

    # Attempt RAM disk when forced, a test provider is supplied, or there is enough free RAM.
    # If a recycle removal was attempted but failed ($recreateCandidateLetter cleared above) the
    # flag stays $false so we do not create a second disk alongside the still-mounted old one.
    $recycleBlockedRam = ($null -eq $recreateCandidateLetter -and $recreateCandidateBytes -gt 0)
    $shouldAttemptRam = (-not $recycleBlockedRam) -and ($ForceRamDisk -or $RamDiskProvider -or ($freeRamGB -gt $RamThresholdGB))

    if ($shouldAttemptRam) {
        $reserveBytes = [long]($RamReserveGB * 1GB + $ModelReserveBytes)
        $freeRamBytes = [long][math]::Floor($freeRamGB * 1GB)
        $usableRamBytes = $freeRamBytes - $reserveBytes
        if ($usableRamBytes -lt 0) { $usableRamBytes = 0 }
        $usableRamGB = [int][math]::Floor($usableRamBytes / 1GB)
        $diag.Add("EffectiveReserveBytes=$reserveBytes") | Out-Null
        $diag.Add("UsableRamGB=$usableRamGB") | Out-Null

        if ($usableRamGB -lt 1) {
            $diag.Add('Usable RAM after model and system reserve is below 1 GB; skipping RAM disk creation.') | Out-Null
            Write-Verbose 'New-ProcessingTempFolder: available RAM after reserve is below 1 GB; skipping RAM disk creation.'
            $shouldAttemptRam = $false
        }
        else {
            $diskSizeGB = [math]::Max(1, $usableRamGB)
            if ($RequiredBytes -gt 0) {
                $cappedGB = [int][math]::Max(1, [math]::Ceiling($requiredWorkingBytes / 1GB))
                if ($cappedGB -lt $diskSizeGB) {
                    $diag.Add("DiskSizeCapped: cappedGB=${cappedGB}, ramBasedGB=$diskSizeGB, requiredWorkingBytes=$requiredWorkingBytes, multiplier=$processingSizeMultiplier") | Out-Null
                    Write-Verbose "New-ProcessingTempFolder: capping disk size from ${diskSizeGB}GB to ${cappedGB}GB (RequiredBytes=$RequiredBytes, RequiredWorkingBytes=$requiredWorkingBytes, Multiplier=$processingSizeMultiplier)"
                    $diskSizeGB = $cappedGB
                }
                if ($requiredWorkingBytes -gt ($diskSizeGB * 1GB)) {
                    $diag.Add("Required working size ($requiredWorkingBytes bytes) exceeds candidate RAM disk size ($([math]::Round($diskSizeGB * 1GB,0)) bytes); allocating maximum available RAM disk instead.") | Out-Null
                    Write-Verbose "New-ProcessingTempFolder: requiredWorkingBytes ($requiredWorkingBytes) exceeds diskSizeGB ($diskSizeGB), allocating maximum available RAM disk instead."
                }
            }
        }
        try {
            Write-Verbose "New-ProcessingTempFolder: HasRamProvider=$([bool]$RamDiskProvider); RamProviderIsScriptBlock=$($RamDiskProvider -is [scriptblock])"
            $diag.Add("HasRamProvider=$([bool]$RamDiskProvider)") | Out-Null
            $diag.Add("RamProviderIsScriptBlock=$($RamDiskProvider -is [scriptblock])") | Out-Null
            Write-Verbose "New-ProcessingTempFolder: attempting RAM disk (diskSizeGB=$diskSizeGB)"
            if ($RamDiskProvider) {
                $ramResult = & $RamDiskProvider
            }
            else {
                $ramResult = New-RamDiskForConvert -Force:$ForceRamDisk -PreferredDriveLetter $PreferredDriveLetter -SizeGB $diskSizeGB
            }
            Write-Verbose "New-ProcessingTempFolder: ramResult=`n$($ramResult | Out-String)"
            if ($ramResult -and $ramResult.Diagnostics) { $diag.AddRange($ramResult.Diagnostics) | Out-Null }

            if ($ramResult -and $ramResult.Success -and $ramResult.TempPath) {
                # Ensure directory exists and is writable
                try {
                    $testFile = Join-Path $ramResult.TempPath '__temp_write_test.tmp'
                    if (-not (Test-Path -LiteralPath $ramResult.TempPath)) { New-Item -Path $ramResult.TempPath -ItemType Directory -Force | Out-Null }
                    if ($TestWritability) {
                        $ok = & $TestWritability -ArgumentList $ramResult.TempPath
                        if (-not $ok) { throw 'Test writability failed' }
                    }
                    else {
                        Set-Content -LiteralPath $testFile -Value 'ok' -ErrorAction Stop
                        Remove-Item -LiteralPath $testFile -Force -ErrorAction SilentlyContinue
                    }
                }
                catch {
                    $diag.Add("RAM disk mount not writable after creation: $($_.Exception.Message)") | Out-Null
                    # Fall through to next strategy
                    $ramResult = $null
                }

                if ($ramResult) {
                    $diag.Add("RAM disk temp path usable: $($ramResult.TempPath)") | Out-Null
                    return [pscustomobject]@{ Success = $true; TempPath = $ramResult.TempPath; RamDiskCreated = $true; DriveLetter = $ramResult.DriveLetter; InPlace = $false; IsShared = $false; Error = $null; Diagnostics = $diag.ToArray() }
                }
            }
            else {
                $diag.Add("RAM disk not available: $($ramResult.Error)") | Out-Null
                Write-Verbose "New-ProcessingTempFolder: RAM disk unavailable — $($ramResult.Error). Falling back to local temp."
            }
        }
        catch {
            $diag.Add("Exception attempting RAM disk: $($_.Exception.Message)") | Out-Null
        }
    }
    else {
        $diag.Add("Skipping RAM disk: FreeRamGB=$freeRamGB is below threshold of ${RamThresholdGB}GB") | Out-Null
        Write-Verbose "New-ProcessingTempFolder: RAM disk skipped — free RAM ${freeRamGB}GB is below ${RamThresholdGB}GB threshold. Use -ForceRamDisk to override."
    }

    # If local fallback disallowed, return an explicit failure
    if (-not $AllowFallbackLocal) {
        $diag.Add('Local temp fallback disallowed; no RAM disk available') | Out-Null
        return [pscustomobject]@{ Success = $false; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $false; IsShared = $false; Error = 'No RAM disk available and local fallback disallowed'; Diagnostics = $diag.ToArray() }
    }

    # --- Secondary fallback: system disk if SSD or NVMe ---
    $sysDiskType = 'Unknown'
    try { $sysDiskType = Get-SystemDiskType } catch { $diag.Add("Get-SystemDiskType failed: $($_.Exception.Message)") | Out-Null }
    $diag.Add("SystemDiskType=$sysDiskType") | Out-Null

    if ($sysDiskType -eq 'SSD' -or $sysDiskType -eq 'NVMe') {
        try {
            # Avoid creating a system temp folder when required bytes won’t fit.
            if (($RequiredBytes -gt 0) -and ($requiredWorkingBytes -gt 0)) {
                try {
                    $sysAvailable = Get-AvailableSpace -Path $env:SystemDrive
                }
                catch {
                    $sysAvailable = $null
                }
                if ($null -ne $sysAvailable -and $sysAvailable -lt $requiredWorkingBytes) {
                    $diag.Add("System disk fallback not used: requiredWorkingBytes ($requiredWorkingBytes bytes) exceeds available space ($sysAvailable bytes)") | Out-Null
                    throw 'Insufficient system disk space for temp fallback'
                }
            }

            $folder = Join-Path "$env:SystemDrive\MediaProcessingTemp" ([guid]::NewGuid().ToString())
            New-Item -Path $folder -ItemType Directory -Force | Out-Null
            try { Set-IndexingDisabled -Path $folder | Out-Null } catch { Write-Verbose "Set-IndexingDisabled failed for ${folder}: $($_.Exception.Message)" }
            $diag.Add("Created system disk temp folder: $folder") | Out-Null
            return [pscustomobject]@{ Success = $true; TempPath = $folder; RamDiskCreated = $false; DriveLetter = $null; InPlace = $false; IsShared = $false; Error = $null; Diagnostics = $diag.ToArray() }
        }
        catch {
            $diag.Add("Failed to create system disk temp folder: $($_.Exception.Message)") | Out-Null
        }
    }

    # --- Final fallback: process files in-place (no temp copy) ---
    $diag.Add("Falling back to in-place processing (SystemDiskType=$sysDiskType, insufficient RAM for RAM disk)") | Out-Null
    return [pscustomobject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; IsShared = $false; Error = $null; Diagnostics = $diag.ToArray() }
}

function Get-ProcessingTempAllocation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][long]$RequiredBytes,
        [Parameter(Mandatory = $false)][string]$BaseTempPath,
        [Parameter(Mandatory = $false)][switch]$AllowFallbackLocal,
        [Parameter(Mandatory = $false)][long]$ModelReserveBytes = 0
    )

    $tempAlloc = $null
    try {
        $tempAlloc = New-ProcessingTempFolder -BaseTempPath $BaseTempPath -AllowFallbackLocal:$AllowFallbackLocal -RequiredBytes $RequiredBytes -ModelReserveBytes $ModelReserveBytes
    }
    catch {
        Write-Verbose "Get-ProcessingTempAllocation: New-ProcessingTempFolder threw: $_"
        $tempAlloc = [pscustomobject]@{ Success = $false; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; IsShared = $false; Error = $_.Exception.Message; Diagnostics = @($_.Exception.Message) }
    }

    if ($tempAlloc -and $tempAlloc.TempPath) {
        try {
            if (-not (Test-Path -LiteralPath $tempAlloc.TempPath)) {
                Write-Verbose "Get-ProcessingTempAllocation: allocated temp path '$($tempAlloc.TempPath)' is unavailable; falling back to in-place."
                $tempAlloc = [pscustomobject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; IsShared = $false; Error = 'Temp path unavailable'; Diagnostics = $tempAlloc.Diagnostics }
            }
        }
        catch {
            Write-Verbose "Get-ProcessingTempAllocation: temp path validation failed: $($_.Exception.Message)"
            $tempAlloc = [pscustomobject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; IsShared = $false; Error = 'Temp path validation failed'; Diagnostics = $tempAlloc.Diagnostics }
        }
    }

    if ($tempAlloc -and $tempAlloc.TempPath) {
        $diskType = script:Get-DiskTypeForPath -Path $tempAlloc.TempPath
        $tempAlloc | Add-Member -NotePropertyName 'DiskType' -NotePropertyValue $diskType -Force
    }
    else {
        $tempAlloc | Add-Member -NotePropertyName 'DiskType' -NotePropertyValue 'in-place' -Force
    }

    return $tempAlloc
}

<#
.SYNOPSIS
    Returns the usable working-space capacity in bytes for the given temp allocation.
.DESCRIPTION
    When InPlace, returns the default 2 GB in-place cap.
    When a TempPath is set, queries free space on that drive.
    Falls back to 2 GB when the drive query fails.
.PARAMETER TempResult
    The PSCustomObject returned by New-ProcessingTempFolder.
.OUTPUTS
    System.Int64 — usable bytes
.EXAMPLE
    $bytes = Get-TempCapacityBytes -TempResult $alloc
#>
function Get-TempCapacityBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$TempResult
    )

    if ($TempResult.InPlace) { return 2GB }

    if ($TempResult.TempPath) {
        try {
            $drive = [System.IO.Path]::GetPathRoot($TempResult.TempPath)
            if ($drive -and (Test-Path -LiteralPath $drive)) {
                $available = Get-AvailableSpace -Path $drive
                if ($null -ne $available -and $available -gt 0) { return $available }
            }
        }
        catch { Write-Verbose "Get-TempCapacityBytes: failed to query drive: $($_.Exception.Message)" }
    }

    return 2GB
}

<#
.SYNOPSIS
    Disables Windows Search indexing on a folder and saves the prior attribute state.
.DESCRIPTION
    Sets the NotContentIndexed attribute on the target folder so the Windows Search
    Indexer does not compete for I/O while the pipeline processes files there.
    The returned state object must be passed to Resume-FolderIndexing in the
    orchestrator's finally block to restore the original indexing behaviour.
.PARAMETER Path
    Absolute path to the folder whose indexing should be suspended.
.OUTPUTS
    PSCustomObject { Path, Changed, OriginalAttributes }
.EXAMPLE
    $indexState = Suspend-FolderIndexing -Path 'D:\Photos'
    try { ... } finally { if ($null -ne $indexState) { Resume-FolderIndexing -State $indexState } }
#>
function Suspend-FolderIndexing {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        # Optional human-readable label used in the log message (e.g. 'source media', 'temp folder').
        # When omitted the path alone is used.
        [Parameter(Mandatory = $false)][string]$Label
    )

    $result = [PSCustomObject]@{ Path = $Path; Changed = $false; OriginalAttributes = $null }

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        Write-Verbose "Suspend-FolderIndexing: '$Path' not found or not a directory — skipping."
        return $result
    }

    try {
        $item = Get-Item -LiteralPath $Path -ErrorAction Stop
        $originalAttribs = $item.Attributes
        $alreadyDisabled = ($originalAttribs -band [System.IO.FileAttributes]::NotContentIndexed) -ne 0

        if (-not $alreadyDisabled) {
            $item.Attributes = $originalAttribs -bor [System.IO.FileAttributes]::NotContentIndexed
            $result.Changed = $true
            $result.OriginalAttributes = $originalAttribs
            $logTarget = if (-not [string]::IsNullOrWhiteSpace($Label)) { "$Label '$Path'" } else { "'$Path'" }
            Write-ProcessingLog -Level 'Info' -EventType 'Setup' -Function 'Suspend-FolderIndexing' `
                -Message "Temporarily disabling Windows Search indexing on $logTarget."
        }
        else {
            Write-Verbose "Suspend-FolderIndexing: indexing already disabled on '$Path' — no change."
        }
    }
    catch {
        Write-Verbose "Suspend-FolderIndexing: failed to read/set attributes on '$Path': $($_.Exception.Message)"
    }

    return $result
}

<#
.SYNOPSIS
    Restores the Windows Search indexing state saved by Suspend-FolderIndexing.
.DESCRIPTION
    Clears the NotContentIndexed attribute from the folder when it was set by
    Suspend-FolderIndexing, returning the folder to its pre-processing state.
    Safe to call when State is $null or unchanged.
.PARAMETER State
    The PSCustomObject returned by Suspend-FolderIndexing.
.EXAMPLE
    Resume-FolderIndexing -State $indexState
#>
function Resume-FolderIndexing {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$State
    )

    if ($null -eq $State -or -not $State.Changed) { return }

    try {
        if (-not (Test-Path -LiteralPath $State.Path -PathType Container)) {
            Write-Verbose "Resume-FolderIndexing: '$($State.Path)' no longer exists — skipping restore."
            return
        }
        $item = Get-Item -LiteralPath $State.Path -ErrorAction Stop
        $item.Attributes = $State.OriginalAttributes
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Resume-FolderIndexing' `
            -Outcome 'success' -Message "Restored Windows Search indexing state on '$($State.Path)'."
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'FunctionSummary' -Function 'Resume-FolderIndexing' `
            -Outcome 'warning' -Message "Failed to restore indexing state on '$($State.Path)': $($_.Exception.Message)"
    }
}


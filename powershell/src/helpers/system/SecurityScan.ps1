<#
.SYNOPSIS
    Windows Defender scanning helpers for the MediaProcessing pipeline.
.DESCRIPTION
    Wraps Windows Defender (MpCmdRun.exe / Defender PowerShell module) to provide
    synchronous on-demand scanning of temp and source directories during pipeline
    chunk processing. Exclusions are registered after a clean scan to prevent
    Defender's real-time protection from interfering with high-throughput file I/O,
    and are always removed in the caller's finally block.

    Public functions:
        Test-DefenderAvailable       — checks whether Defender is usable on this host
        Invoke-DefenderScan          — synchronous custom scan via MpCmdRun.exe
        Add-DefenderExclusion        — adds a path to Defender's exclusion list
        Remove-DefenderExclusion     — removes a path from Defender's exclusion list
#>

# ---------------------------------------------------------------------------
# Private constants / helpers
# ---------------------------------------------------------------------------

$script:MpCmdRunPath = $null  # resolved lazily by Get-MpCmdRunPath

function Get-MpCmdRunPath {
    # Return cached path once resolved.
    if (-not [string]::IsNullOrWhiteSpace($script:MpCmdRunPath)) {
        return $script:MpCmdRunPath
    }

    # Allow test/CI override via global variable.
    try {
        $override = (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction Stop).Value
        if (-not [string]::IsNullOrWhiteSpace($override)) {
            $script:MpCmdRunPath = $override
            return $script:MpCmdRunPath
        }
    }
    catch {
        Write-Verbose "Get-MpCmdRunPath: global override lookup failed: $($_.Exception.Message)"
    }

    # Windows Defender platform updates install MpCmdRun.exe to a versioned
    # directory under ProgramData rather than the legacy ProgramFiles path.
    # Pick the highest version available.
    $platformBase = 'C:\ProgramData\Microsoft\Windows Defender\Platform'
    if (Test-Path -LiteralPath $platformBase) {
        $latest = Get-ChildItem -LiteralPath $platformBase -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            Select-Object -First 1
        if ($latest) {
            $candidate = Join-Path $latest.FullName 'MpCmdRun.exe'
            if (Test-Path -LiteralPath $candidate) {
                $script:MpCmdRunPath = $candidate
                return $script:MpCmdRunPath
            }
        }
    }

    # Legacy path — Windows 10 RTM / Windows Server without platform updates.
    $legacy = Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'
    if (Test-Path -LiteralPath $legacy) {
        $script:MpCmdRunPath = $legacy
        return $script:MpCmdRunPath
    }

    return $null
}

<#
.SYNOPSIS
    Returns $true when Windows Defender is available and usable on this host.
.DESCRIPTION
    Checks for the Defender PowerShell module AND the MpCmdRun.exe binary.
    Returns $false with a Verbose note on Server Core, non-Windows, or headless
    CI runners where Defender is absent.  Callers should gate all scan operations
    on this function so the pipeline degrades gracefully rather than throwing.
.OUTPUTS
    [bool]
#>
function Test-DefenderAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Defender only ships on Windows.
    if (-not $IsWindows -and $PSVersionTable.PSEdition -ne 'Desktop') {
        Write-Verbose 'Test-DefenderAvailable: non-Windows host — Defender not available.'
        return $false
    }

    # Check for MpCmdRun.exe (required for synchronous custom scans).
    $mpCmdPath = Get-MpCmdRunPath
    if ([string]::IsNullOrWhiteSpace($mpCmdPath) -or -not (Test-Path -LiteralPath $mpCmdPath)) {
        Write-Verbose "Test-DefenderAvailable: MpCmdRun.exe not found at '$mpCmdPath' — Defender not available."
        return $false
    }

    # The Defender PowerShell module may not be exposed in pwsh sessions even when
    # MpCmdRun.exe is present and usable. Treat MpCmdRun presence as sufficient for
    # scanning, and let Invoke-DefenderScan fall back to exit-code-only detection
    # if Get-MpThreatDetection is unavailable.
    if (-not (Get-Module -Name Defender -ListAvailable -ErrorAction SilentlyContinue)) {
        Write-Verbose 'Test-DefenderAvailable: Defender PowerShell module not available; scan will run with limited threat detail (exit-code fallback).'
    }

    return $true
}

<#
.SYNOPSIS
    Performs a synchronous custom scan of a directory using MpCmdRun.exe.
.DESCRIPTION
    Uses MpCmdRun.exe -Scan -ScanType 3 (synchronous custom path scan), then
    queries Get-MpThreatDetection for new detections reported after the scan
    started.  Returns a structured result object so callers can inspect threats
    and map them back to batch file records.

    Must be called after Test-DefenderAvailable returns $true.
.PARAMETER ScanPath
    Absolute path to the directory or file to scan.
.OUTPUTS
    PSCustomObject {
        Clean          [bool]         — $true when no threats detected
        Threats        [array]        — array of { TempFilePath, ThreatId, ThreatName, Action }
        ScannedPath    [string]
        ScannedAt      [string]       — UTC ISO-8601 timestamp
        ExitCode       [int]          — MpCmdRun.exe exit code (0 = clean/success)
        ScanOutput     [string]       — captured stdout/stderr from MpCmdRun.exe
    }
#>
function Invoke-DefenderScan {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][string]$ScanPath,
        [Parameter(Mandatory = $false)][int]$Files = 0
    )

    $scanStartTime = [datetime]::UtcNow
    $scannedAt = $scanStartTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $scanMsg = if ($Files -gt 0) { "[AV] Scanning '$ScanPath' ($Files file(s))..." } else { "[AV] Scanning '$ScanPath'..." }
    Write-ProcessingLog -Level 'Info' -EventType 'SecurityScanStart' -Function 'Invoke-DefenderScan' `
        -Message $scanMsg

    # Run MpCmdRun.exe synchronously.  -ScanType 3 = custom scan (path-based).
    # MpCmdRun.exe returns 0 on clean/success and non-zero when threats are found.
    $mpArgs = @('-Scan', '-ScanType', '3', '-File', $ScanPath, '-DisableRemediation')
    $scanOutput = $null
    $exitCode = -1
    $stdoutPath = [System.IO.Path]::GetTempFileName()
    $stderrPath = [System.IO.Path]::GetTempFileName()
    try {
        $proc = Start-Process -FilePath (Get-MpCmdRunPath) -ArgumentList $mpArgs `
            -Wait -PassThru -NoNewWindow -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        $exitCode = $proc.ExitCode
        $stdout = if (Test-Path -LiteralPath $stdoutPath) { [System.IO.File]::ReadAllText($stdoutPath) } else { '' }
        $stderr = if (Test-Path -LiteralPath $stderrPath) { [System.IO.File]::ReadAllText($stderrPath) } else { '' }
        $scanOutput = (($stdout, $stderr) -join [Environment]::NewLine).Trim()
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'SecurityScanError' -Function 'Invoke-DefenderScan' `
            -Message "MpCmdRun.exe failed to start: $($_.Exception.Message)"
        return [PSCustomObject]@{
            Clean       = $true   # fail-open: do not block pipeline on Defender startup failure
            Threats     = @()
            ScannedPath = $ScanPath
            ScannedAt   = $scannedAt
            ExitCode    = $exitCode
            ScanOutput  = $_.Exception.Message
        }
    }
    finally {
        if (Test-Path -LiteralPath $stdoutPath) { Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $stderrPath) { Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue }
    }

    # Query new detections that occurred during or after the scan start time.
    $threats = [System.Collections.ArrayList]::new()
    try {
        $detections = Get-MpThreatDetection -ErrorAction Stop |
            Where-Object { $_.InitialDetectionTime -ge $scanStartTime }

        foreach ($det in $detections) {
            $threatName = $null
            try {
                $threat = Get-MpThreat -ThreatID $det.ThreatID -ErrorAction Stop
                $threatName = $threat.ThreatName
            }
            catch { $threatName = "ThreatID:$($det.ThreatID)" }

            # Resources is a string array of affected file paths.
            $affectedPaths = if ($det.Resources -is [array]) { @($det.Resources) }
                             elseif ($null -ne $det.Resources) { @([string]$det.Resources) }
                             else { @() }

            foreach ($res in $affectedPaths) {
                [void]$threats.Add([PSCustomObject]@{
                    TempFilePath = $res
                    ThreatId     = $det.ThreatID
                    ThreatName   = $threatName
                    Action       = if ($det.CleaningAction) { [string]$det.CleaningAction } else { 'Detected' }
                })
            }
        }
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'SecurityScanError' -Function 'Invoke-DefenderScan' `
            -Message "Get-MpThreatDetection failed: $($_.Exception.Message). Falling back to exit code only."
        # If exit code indicates no threat, treat as clean.
        if ($exitCode -eq 0) {
            return [PSCustomObject]@{
                Clean       = $true
                Threats     = @()
                ScannedPath = $ScanPath
                ScannedAt   = $scannedAt
                ExitCode    = $exitCode
                ScanOutput  = $scanOutput
            }
        }
        # Non-zero exit + can't read detections: report as potentially dirty so the pipeline aborts safely.
        [void]$threats.Add([PSCustomObject]@{
            TempFilePath = $ScanPath
            ThreatId     = $null
            ThreatName   = "Unknown (MpCmdRun exit=$exitCode; Get-MpThreatDetection unavailable)"
            Action       = 'Unknown'
        })
    }

    $clean = ($threats.Count -eq 0)

    if ($clean) {
        $cleanMsg = if ($Files -gt 0) {
            "[AV] Scan complete: clean (scanned={0}, threats=0, exitCode={1})." -f $Files, $exitCode
        } else {
            "[AV] Scan complete: clean (threats=0, exitCode={0})." -f $exitCode
        }
        Write-ProcessingLog -Level 'Info' -EventType 'SecurityScanClean' -Function 'Invoke-DefenderScan' `
            -Message $cleanMsg
    }
    else {
        Write-ProcessingLog -Level 'Error' -EventType 'SecurityThreatDetected' -Function 'Invoke-DefenderScan' `
            -Message ("[AV] Scan complete: THREATS DETECTED ({0}) in '{1}'." -f $threats.Count, $ScanPath)
        foreach ($t in $threats) {
            Write-ProcessingLog -Level 'Warning' -EventType 'SecurityScanThreat' -Function 'Invoke-DefenderScan' `
                -FileName ([System.IO.Path]::GetFileName($t.TempFilePath)) `
                -Message "THREAT DETECTED: '$($t.ThreatName)' in '$($t.TempFilePath)'."
        }
    }

    return [PSCustomObject]@{
        Clean       = $clean
        Threats     = $threats.ToArray()
        ScannedPath = $ScanPath
        ScannedAt   = $scannedAt
        ExitCode    = $exitCode
        ScanOutput  = $scanOutput
    }
}

<#
.SYNOPSIS
    Adds a path to Windows Defender's exclusion list and records it for later cleanup.
.DESCRIPTION
    Calls Add-MpPreference -ExclusionPath, then appends the path to $ExclusionList so
    the caller's finally block can remove it unconditionally.  The path is appended to
    ExclusionList BEFORE Add-MpPreference is called so that a partial failure on a second
    path still records the first for cleanup.

    Requires administrator privileges.  When not elevated, logs a Warning and returns
    without registering the exclusion (scan still runs; pipeline performance may degrade).
.PARAMETER Path
    Absolute path to exclude.
.PARAMETER ExclusionList
    The [System.Collections.ArrayList] maintained by the caller. The path is added to this
    list so the caller can iterate and call Remove-DefenderExclusion in its finally block.
.OUTPUTS
    [bool] — $true when the exclusion was successfully registered.
#>
function Add-DefenderExclusion {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.ArrayList]$ExclusionList
    )

    if (-not (Test-IsAdmin)) {
        Write-ProcessingLog -Level 'Warning' -EventType 'SecurityExclusionSkipped' -Function 'Add-DefenderExclusion' `
            -Message ("[AV] Real-time protection remains active (not elevated): '{0}'." -f $Path)
        return $false
    }

    # Record the path before calling Add-MpPreference so the finally/cleanup path
    # can attempt Remove-DefenderExclusion even if the Add partially failed.
    if ($ExclusionList -notcontains $Path) {
        [void]$ExclusionList.Add($Path)
    }

    try {
        Add-MpPreference -ExclusionPath $Path -Force -ErrorAction Stop
        Write-ProcessingLog -Level 'Info' -EventType 'SecurityExclusionAdded' -Function 'Add-DefenderExclusion' `
            -Message ("[AV] Real-time protection disabled to improve performance for: '{0}'." -f $Path)
        return $true
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'SecurityExclusionError' -Function 'Add-DefenderExclusion' `
            -Message "Add-MpPreference failed for '$Path': $($_.Exception.Message)"
        return $false
    }
}

<#
.SYNOPSIS
    Removes a path from Windows Defender's exclusion list.
.DESCRIPTION
    Safe to call when not elevated or when the path is not currently excluded.
    Logs a Warning on failure rather than throwing so that a failed removal
    during finally cleanup does not mask the original pipeline exit reason.
.PARAMETER Path
    Absolute path to remove from the exclusion list.
.OUTPUTS
    [bool] — $true when the removal succeeded (or path was not excluded).
#>
function Remove-DefenderExclusion {
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    if (-not (Test-IsAdmin)) {
        Write-Verbose "Remove-DefenderExclusion: not administrator — skipping removal for '$Path'."
        return $false
    }

    try {
        Remove-MpPreference -ExclusionPath $Path -ErrorAction Stop
        Write-ProcessingLog -Level 'Info' -EventType 'SecurityExclusionRemoved' -Function 'Remove-DefenderExclusion' `
            -Message ("[AV] Real-time protection re-enabled for: '{0}'." -f $Path)
        return $true
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'SecurityExclusionError' -Function 'Remove-DefenderExclusion' `
            -Message "Remove-MpPreference failed for '$Path': $($_.Exception.Message)"
        return $false
    }
}


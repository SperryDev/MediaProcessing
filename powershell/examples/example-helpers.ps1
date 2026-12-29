<#
Shared helpers for example scripts.
Dot-source from example scripts alongside sanity-checks.ps1.

    $sanityPath = Join-Path $PSScriptRoot 'sanity-checks.ps1'
    if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }
    $helpersPath = Join-Path $PSScriptRoot 'example-helpers.ps1'
    if (Test-Path -LiteralPath $helpersPath) { . $helpersPath }
#>

# Normalise a path: strip trailing slashes and convert to canonical Windows form.
function script:Resolve-InputPath {
    param([string]$p)
    [System.IO.Path]::GetFullPath($p.TrimEnd('/\'))
}

# Initialize the debug output file used by integration tests.
function script:Initialize-ExampleDebugOut {
    $path = Join-Path $env:TEMP 'example_output_debug.txt'
    '' | Out-File -FilePath $path -Encoding UTF8 -Force
    return $path
}

# Start a stopwatch and return it.
function script:Start-ExampleTimer { return [System.Diagnostics.Stopwatch]::StartNew() }

# Write the elapsed time from a stopwatch to stdout.
function script:Write-ExampleElapsed {
    param([System.Diagnostics.Stopwatch]$Timer)
    $Timer.Stop()
    $e = $Timer.Elapsed
    Write-Output ('Elapsed: {0:D2}h {1:D2}m {2:D2}.{3:D3}s' -f $e.Hours, $e.Minutes, $e.Seconds, $e.Milliseconds)
}

# Assert that Repair-MediaFiles is available after the module load; exit 1 if not.
function script:Assert-RepairMediaFilesAvailable {
    if (Get-Command -Name 'Repair-MediaFiles' -ErrorAction SilentlyContinue) { return }
    $loaded = Get-Module -Name 'MediaProcessing' -ErrorAction SilentlyContinue
    $modPath = if ($loaded) { $loaded.Path } else { '<not-loaded>' }
    Write-Error (('Repair-MediaFiles is unavailable after module load. MediaProcessing module path: {0}. ' +
        "Run the 'Import-Module-Local' task (or re-import .\src\MediaProcessing.psm1) and retry.") -f $modPath)
    exit 1
}

# Return total byte count for all files under a path.
function script:Get-ExampleEstimatedProcessingBytes {
    param([Parameter(Mandatory = $true)][string]$SourcePath)
    [int64]$total = 0
    try {
        foreach ($f in @(Get-ChildItem -LiteralPath $SourcePath -File -Recurse -ErrorAction Stop)) {
            try { $total += $f.Length } catch { }
        }
    } catch { }
    return $total
}

# Format a byte count as a human-readable string, using the module helper when available.
function script:Format-ExampleFileSize {
    param([Parameter(Mandatory = $true)][Int64]$Bytes)
    if (Get-Command -Name Format-FileSize -ErrorAction SilentlyContinue) {
        return (Format-FileSize -Bytes $Bytes)
    }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N2} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function script:Ensure-ExampleDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    $resolvedPath = script:Resolve-InputPath $Path
    if (-not (Test-Path -LiteralPath $resolvedPath)) {
        try {
            New-Item -ItemType Directory -Path $resolvedPath -Force | Out-Null
        }
        catch {
            throw "Failed to create directory '$resolvedPath': $($_.Exception.Message)"
        }
    }
    return $resolvedPath
}

function script:Get-ExampleSourcePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    $resolvedPath = script:Resolve-InputPath $Path
    if (-not (Test-Path -LiteralPath $resolvedPath)) {
        throw "Source path '$resolvedPath' not found."
    }

    return $resolvedPath
}

function script:Get-ExampleDestDir {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][string]$ExampleName = 'example'
    )

    if ([string]::IsNullOrWhiteSpace($DestDir)) {
        $DestDir = Join-Path $env:TEMP ('{0}_dest_{1}' -f $ExampleName, [guid]::NewGuid())
    }

    return script:Ensure-ExampleDirectory -Path $DestDir
}

function script:Write-ExampleLaunchHeader {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ScriptName,
        [Parameter(Mandatory = $true)][hashtable]$BoundParameters
    )

    # Title in yellow
    $title = $ScriptName
    Write-Host $title -ForegroundColor Yellow

    if ($BoundParameters.Count -eq 0) { return }

    # Build rows — skip switches that were not explicitly passed (already filtered by BoundParameters)
    $rows = [System.Collections.ArrayList]::new()
    foreach ($key in ($BoundParameters.Keys | Sort-Object)) {
        $val = $BoundParameters[$key]
        $display = if ($val -is [switch]) { if ($val.IsPresent) { 'true' } else { continue } } else { [string]$val }
        [void]$rows.Add([PSCustomObject]@{ Parameter = $key; Value = $display })
    }

    if ($rows.Count -eq 0) { return }

    $colW = ($rows | ForEach-Object { $_.Parameter.Length } | Measure-Object -Maximum).Maximum

    Write-Host '  Passed Arguments:' -ForegroundColor White
    foreach ($row in $rows) {
        Write-Host ('  {0}' -f $row.Parameter.PadRight($colW)) -ForegroundColor Yellow -NoNewline
        Write-Host ('  {0}' -f $row.Value)
    }
    Write-Output ''
}

function script:Reset-InstagramExampleExport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$InstagramExportPath,
        [Parameter(Mandatory = $false)][string]$DestDir
    )

    $InstagramExportPath = script:Resolve-InputPath $InstagramExportPath
    if (-not [string]::IsNullOrWhiteSpace($DestDir)) {
        $DestDir = script:Resolve-InputPath $DestDir
    }

    Write-Output 'Resetting Instagram test dirs...'
    if (-not [string]::IsNullOrWhiteSpace($DestDir)) {
        $destInstagram = Join-Path $DestDir 'instagram'
        if (Test-Path -LiteralPath $destInstagram) {
            Remove-Item -LiteralPath $destInstagram -Recurse -Force
            Write-Output "  Removed: $destInstagram"
        }
    }

    $cleanupSubdirs = @('media', 'your_instagram_activity', 'activity', 'export_test_set')
    foreach ($sub in $cleanupSubdirs) {
        $path = Join-Path $InstagramExportPath $sub
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Recurse -Force
            Write-Output "  Removed: $path"
        }
    }

    $zipCandidates = @(
        (Join-Path $InstagramExportPath 'export_test_set.zip'),
        (Join-Path $InstagramExportPath 'instagram_export_set.zip'),
        (Join-Path (Split-Path $InstagramExportPath -Parent) 'export_test_set.zip'),
        (Join-Path (Split-Path $InstagramExportPath -Parent) 'instagram_export_set.zip'),
        (Join-Path $InstagramExportPath 'export_test_set\export_test_set.zip'),
        (Join-Path $InstagramExportPath 'export_test_set\instagram_export_set.zip')
    ) | Select-Object -Unique

    $zipPath = $zipCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $zipPath) {
        Write-Error ('Instagram test zip not found. Checked: ' + ($zipCandidates -join ', '))
        return $false
    }

    if (-not (Test-Path -LiteralPath $InstagramExportPath)) {
        New-Item -ItemType Directory -Path $InstagramExportPath -Force | Out-Null
    }

    Expand-Archive -Path $zipPath -DestinationPath $InstagramExportPath -Force
    Write-Output "  Extracted: $zipPath -> $InstagramExportPath"

    $rootMedia = Join-Path $InstagramExportPath 'media'
    if (-not (Test-Path -LiteralPath $rootMedia)) {
        $nestedRoot = Get-ChildItem -LiteralPath $InstagramExportPath -Directory -ErrorAction SilentlyContinue |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'media') } |
            Select-Object -First 1

        if ($nestedRoot) {
            Get-ChildItem -LiteralPath $nestedRoot.FullName -Force -ErrorAction SilentlyContinue |
            ForEach-Object { Move-Item -LiteralPath $_.FullName -Destination $InstagramExportPath -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $nestedRoot.FullName) {
                Remove-Item -LiteralPath $nestedRoot.FullName -Recurse -Force -ErrorAction SilentlyContinue
            }
            Write-Output "  Flattened: $($nestedRoot.FullName) -> $InstagramExportPath"
        }
    }

    $requiredDirs = @(
        'media', 'media/posts', 'media/stories', 'media/reels',
        'media/archived_posts', 'media/profile_photos', 'media/other',
        'your_instagram_activity', 'your_instagram_activity/media',
        'activity', 'activity/media'
    )
    foreach ($dir in $requiredDirs) {
        $fullPath = Join-Path $InstagramExportPath $dir
        if (-not (Test-Path -LiteralPath $fullPath)) {
            New-Item -ItemType Directory -Path $fullPath -Force | Out-Null
        }
    }

    Write-Output 'Reset complete.'
    Write-Output ''
    return $true
}


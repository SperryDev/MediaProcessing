# Ensures libvips (vipsthumbnail) is installed and working for MediaProcessing
# Usage: Run this script as admin or user before running the pipeline, or call from your installer

function Get-WinGetLinkTargetDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    try {
        $item = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($item.LinkType -and $item.ResolvedTarget) {
            return Split-Path -Path $item.ResolvedTarget -Parent
        }
        if ($item.LinkType -and $item.Target) {
            return Split-Path -Path $item.Target -Parent
        }
    }
    catch {
        Write-Verbose "Get-WinGetLinkTargetDirectory failed for '$Path': $($_.Exception.Message)"
    }

    return $null
}

function Get-KnownLibVipsDirectories {
    $roots = @(
        "$env:ProgramFiles\vips",
        "$env:ProgramFiles\libvips",
        "$env:ProgramFiles(x86)\vips",
        "$env:ProgramFiles(x86)\libvips",
        "$env:LOCALAPPDATA\Programs\vips",
        "$env:LOCALAPPDATA\Programs\libvips"
    )

    $dirs = [System.Collections.Generic.List[string]]::new()
    foreach ($root in $roots) {
        if ([string]::IsNullOrWhiteSpace($root)) { continue }
        $dirs.Add($root)
        $dirs.Add("$root\bin")

        if (Test-Path -LiteralPath $root) {
            foreach ($sub in Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue) {
                $dirs.Add($sub.FullName)
                $dirs.Add("$($sub.FullName)\bin")
            }
        }
    }

    return $dirs | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique
}

function Find-LibVipsBinDirectory {
    foreach ($dir in Get-KnownLibVipsDirectories) {
        $candidate = Join-Path $dir 'vipsthumbnail.exe'
        if (Test-Path -LiteralPath $candidate) {
            return $dir
        }
    }

    return $null
}

function Add-DirectoryToPath {
    param(
        [Parameter(Mandatory = $true)][string]$Directory
    )

    if (-not (Test-Path -LiteralPath $Directory)) { return }

    if ($env:Path -notlike "*$Directory*") {
        $env:Path = "$Directory;$env:Path"
    }

    $userPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
    if ($userPath -notlike "*$Directory*") {
        [System.Environment]::SetEnvironmentVariable('Path', "$Directory;$userPath", 'User')
    }
}

function Ensure-LibVips {
    Write-Host 'Checking for vipsthumbnail (libvips)...'
    $vips = Get-Command vipsthumbnail -ErrorAction SilentlyContinue
    if (-not $vips) {
        Write-Host 'vipsthumbnail not found. Attempting to install libvips via WinGet...'
        try {
            winget install -e --id libvips.libvips -h
        }
        catch {
            Write-Warning 'WinGet install failed. Please install libvips manually from https://www.libvips.org/install.html'
            return
        }
        $vips = Get-Command vipsthumbnail -ErrorAction SilentlyContinue
        if (-not $vips) {
            Write-Warning 'vipsthumbnail still not found after install. Please check your PATH and try again.'
            return
        }
    }

    # Test runtime behavior.
    $test = & vipsthumbnail --version 2>&1
    if ($LASTEXITCODE -eq -1073741515 -or $test -match '(?i)dll|not found|missing|failed to run') {
        Write-Warning 'vipsthumbnail is installed but failed to run; probing known libvips install locations.'

        $vipsBinDir = Find-LibVipsBinDirectory
        if (-not $vipsBinDir -and $vips) {
            $resolvedDir = Get-WinGetLinkTargetDirectory -Path $vips.Source
            if ($resolvedDir -and (Test-Path -LiteralPath (Join-Path $resolvedDir 'vipsthumbnail.exe'))) {
                $vipsBinDir = $resolvedDir
            }
        }

        if ($vipsBinDir) {
            Write-Host "Found candidate libvips bin directory: $vipsBinDir"
            Add-DirectoryToPath -Directory $vipsBinDir
            $test = & vipsthumbnail --version 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host 'vipsthumbnail is now working after updating PATH.'
                return
            }
        }

        Write-Warning 'vipsthumbnail still failed after probing known install paths.'
        Write-Warning 'Please ensure the full libvips installation is present and that the bin directory is on PATH.'
        Write-Host 'You may need to reboot or log out/in after installation.'
    }
    else {
        Write-Host 'vipsthumbnail is installed and working.'
    }
}

Ensure-LibVips

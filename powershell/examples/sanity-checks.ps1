<#
Shared sanity checks for example scripts.
Place in `examples/sanity-checks.ps1` and dot-source from example scripts so they all
use the same validation logic before invoking module functions.

When an example is executed against a path under `tests/` in the workspace we
also automatically ensure the canonical `tests/test-data` tree exists.  If the
folder is missing (or raw fixtures have been added) the helper will invoke the
`tests/helpers/test-setup.ps1` script to populate/refresh the media files.  This
makes running examples manually behave the same way the automated integration
tests do, without requiring the user to explicitly prepare test fixtures.
#>

function Import-ExampleModule {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModuleName = 'MediaProcessing',
        [Parameter(Mandatory = $false)][string]$ModulePath = (Join-Path $PSScriptRoot '..\src\MediaProcessing.psm1'),
        [switch]$Force
    )

    # If already loaded and not forcing a reload, nothing to do
    if (-not $Force -and (Get-Module -Name $ModuleName)) { return $true }

    $showImportNameWarnings = ($DebugPreference -ne 'SilentlyContinue') -or ($env:MEDIAPROCESSING_DEBUG -eq '1')

    # Prefer explicit path when available
    if ($ModulePath -and (Test-Path -LiteralPath $ModulePath)) {
        try {
            $resolvedModulePath = (Resolve-Path -LiteralPath $ModulePath).Path
            if ($showImportNameWarnings) {
                Import-Module -Name $resolvedModulePath -Force -ErrorAction Stop
            }
            else {
                Import-Module -Name $resolvedModulePath -DisableNameChecking -Force -ErrorAction Stop
            }
            return $true
        }
        catch { Write-Verbose "Import-ExampleModule: failed to import from path: $($_.Exception.Message)"; return $false }
    }

    # Fallback: try importing by module name if available in PSModulePath
    if (Get-Module -ListAvailable -Name $ModuleName) {
        try {
            if ($showImportNameWarnings) {
                Import-Module -Name $ModuleName -Force:$Force -ErrorAction Stop
            }
            else {
                Import-Module -Name $ModuleName -DisableNameChecking -Force:$Force -ErrorAction Stop
            }
            return $true
        }
        catch { Write-Verbose "Import-ExampleModule: failed to import by name: $($_.Exception.Message)"; return $false }
    }

    return $false
}

function Ensure-ExamplePrereqs {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$RequireFFmpeg,
        [switch]$RequireExifTool,
        [string]$ModuleName = 'MediaProcessing',
        [string]$DebugOut = $null,
        [string]$ErrFile = $null
    )

    # Path check
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Error "Path '$Path' not found. Aborting."
        return $false
    }

    # If the user has pointed at a path under the workspace's tests folder,
    # make sure the shared test-data tree exists so the example will have files
    # to operate on. This guards the integration-example tests which invoke
    # examples with `-Path $workspace/tests/...`.
    # Attempt to derive workspace root from this script file's location
    $workspaceRoot = $null
    if ($MyInvocation.MyCommand.Path) {
        $scriptDir = Split-Path -Path $MyInvocation.MyCommand.Path -Parent
        $workspaceRoot = Split-Path -Path (Split-Path -Path $scriptDir -Parent) -Parent
    }
    # If dot-sourced, the invocation path may be null; fallback to current working directory
    if (-not $workspaceRoot) {
        $workspaceRoot = (Get-Location).Path
    }
    # check whether the provided path lies under the workspace's "tests" directory
    # use full paths and relative computation to avoid StartsWith edge cases
    Write-Verbose "Ensure-ExamplePrereqs: computed workspaceRoot='$workspaceRoot' (current location=$(Get-Location))"
    try {
        $fullPath = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
        $fullRoot = (Resolve-Path -LiteralPath $workspaceRoot -ErrorAction Stop).Path.TrimEnd('\')
        $rel = $fullPath.Substring($fullRoot.Length).TrimStart('\')
    }
    catch {
        # fallback to simple prefix check if resolution fails
        $rel = $null
    }
    if ($rel -and ($rel -like 'tests\*' -or $rel -eq 'tests')) {
        Write-Verbose "Ensure-ExamplePrereqs: path '$Path' is under workspace tests (workspaceRoot='$workspaceRoot', relative='$rel')"
        $testDataDir = Join-Path $workspaceRoot 'tests\test-data'
        $rawDataDir = Join-Path $testDataDir 'raw-data'
        $setupScript = Join-Path $workspaceRoot 'tests\helpers\test-setup.ps1'

        # Run setup when media is missing/empty, OR when raw-data contains direct
        # (non-zip) files that are not yet present in media.
        # Counting only the media subfolder avoids counting raw-data files themselves.
        $mediaDir = Join-Path $testDataDir 'media'
        $mediaFileCount = if (Test-Path -LiteralPath $mediaDir) {
            @(Get-ChildItem -LiteralPath $mediaDir -File -Recurse -ErrorAction SilentlyContinue).Count
        }
        else { 0 }
        $rawDirectFiles = if (Test-Path -LiteralPath $rawDataDir) {
            @(Get-ChildItem -LiteralPath $rawDataDir -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -ine '.zip' })
        }
        else { @() }
        $missingInMedia = @($rawDirectFiles | Where-Object { -not (Test-Path -LiteralPath (Join-Path $mediaDir $_.Name)) })
        $shouldRunSetup = ($mediaFileCount -eq 0) -or ($missingInMedia.Count -gt 0)
        if ($shouldRunSetup -and (Test-Path -LiteralPath $setupScript)) {
            Write-Output 'Test media folder is empty — rebuilding from raw-data (one-time setup, please wait)...'
            try {
                & $setupScript
            }
            catch {
                Write-Warning "Ensure-ExamplePrereqs: test-setup invocation failed: $($_.Exception.Message)"
            }
        }

        # after attempted population, verify that the test-data directory still
        # exists; if the setup script was unavailable or failed to create it, we
        # can't proceed.
        if (-not (Test-Path -LiteralPath $testDataDir)) {
            Write-Error "Example run under tests requires test-data at $testDataDir"
            return $false
        }

        # make sure there are no obviously invalid movie files. We warn about
        # these now but no longer abort, since temporary test copies often include
        # placeholder MOVs (zero bytes) which would otherwise prevent examples from
        # running.
        try {
            $badMovies = Get-ChildItem -Path $Path -Filter '*.mov' -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.Length -eq 0 }
            if ($badMovies) {
                Write-Debug "Found zero-byte MOV in test-data: $($badMovies[0].FullName)"
                # intentional no return; let examples proceed so they can handle
                # or ignore empty files. Previously we returned $false here.
            }
        }
        catch {
            Write-Verbose "Ensure-ExamplePrereqs: failed scanning for bad MOVs: $($_.Exception.Message)"
        }
    }
    # Ensure module is available. Inside a Pester run, skip force-reload to preserve
    # any module-scoped mocks registered by the test. Outside Pester (manual example
    # runs), always force-reload so that source changes take effect without needing to
    # restart the PowerShell session.
    $insidePester = [bool](Get-Module -Name 'Pester' -ErrorAction SilentlyContinue)
    $moduleAlreadyLoaded = [bool](Get-Module -Name $ModuleName)
    $forceReload = -not ($insidePester -and $moduleAlreadyLoaded)
    if (-not (Import-ExampleModule -ModuleName $ModuleName -ModulePath (Join-Path $PSScriptRoot '..\src\MediaProcessing.psm1') -Force:$forceReload)) {
        $msg = "$ModuleName module not found; example may fail."
        if ($DebugOut) { $msg | Out-File -FilePath $DebugOut -Append -Encoding UTF8 }
        Write-Warning $msg
        return $false
    }

    # Optional tool checks
    if ($RequireFFmpeg) {
        # Prefer a mocked/Test helper when available so tests can control ffmpeg availability
        $ffmpegAvailable = $null
        # Check for a module-scoped Test-FFmpegAvailable (injected by tests) first
        if (Test-Path -Path 'Function:\MediaProcessing\Test-FFmpegAvailable') {
            try { $ffmpegAvailable = (& (Get-Item -Path 'Function:\MediaProcessing\Test-FFmpegAvailable').Value) } catch { $ffmpegAvailable = $null }
        }
        elseif (Get-Command -Name 'Test-FFmpegAvailable' -ErrorAction SilentlyContinue) {
            $ffmpegAvailable = Test-FFmpegAvailable
        }
        else {
            $ffmpegAvailable = (Get-Command -Name 'ffmpeg' -ErrorAction SilentlyContinue)
        }

        if (-not $ffmpegAvailable) {
            $msg = 'ffmpeg not available; conversion requested but ffmpeg is unavailable. Aborting.'
            if ($ErrFile) { $msg | Out-File -FilePath $ErrFile -Append -Encoding UTF8 }
            Write-Warning $msg
            return $false
        }
    }

    if ($RequireExifTool) {
        $exifAvailable = $null
        if (Test-Path -Path 'Function:\MediaProcessing\Test-ExifToolAvailable') {
            try { $exifAvailable = (& (Get-Item -Path 'Function:\MediaProcessing\Test-ExifToolAvailable').Value) } catch { $exifAvailable = $null }
        }
        elseif (Get-Command -Name 'Test-ExifToolAvailable' -ErrorAction SilentlyContinue) {
            try { $exifAvailable = Test-ExifToolAvailable } catch { $exifAvailable = $null }
        }
        else {
            $exifAvailable = (Get-Command -Name 'exiftool' -ErrorAction SilentlyContinue)
        }

        if (-not $exifAvailable) {
            $msg = 'exiftool not found; EXIF-dependent steps may be limited. Provide -BatchJsonPath if necessary.'
            if ($DebugOut) { $msg | Out-File -FilePath $DebugOut -Append -Encoding UTF8 }
            Write-Warning $msg
            return $false
        }
    }

    return $true
}

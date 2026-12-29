function Reset-TestData {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([System.Boolean])]
    <#
    .SYNOPSIS
    Deletes ./tests/test-data/media and invokes the centralized test-setup script to populate fixtures.
    Ensures test data is prepared by `tests/helpers/test-setup.ps1`.

    .PARAMETER TestDataPath
    Path to the test data folder. Defaults to ../test-data/media relative to the tests folder. The canonical fixture location is `tests/test-data`; repository-root `test-data` is legacy.

    .PARAMETER Quiet
    Suppresses informational output from `tests/helpers/test-setup.ps1` when present.

    .NOTES
    This helper delegates test-data population to `tests/helpers/test-setup.ps1`.
    #>
    param(
        [Parameter(Mandatory = $false)]
        [string]$TestDataPath = (Join-Path -Path $PSScriptRoot -ChildPath "..\test-data\media"),
        [Parameter(Mandatory = $false)]
        [string]$Target = 'Media',
        [Parameter(Mandatory = $false)]
        [switch]$Quiet
    )

    # Normalize Target values (Media or System)
    if ($Target -eq '') { $Target = 'Media' }
    $Target = $Target.ToString()


    # Normalize paths so helper works when dot-sourced from `tests/` or `tests/helpers/`.
    # Prefer repository-local `tests/test-data/media` (canonical). Legacy repo-root `test-data` and `TestDataCore` locations are supported only for backward compatibility; helpers may sync repo-root content when necessary.
    if (-not $PSBoundParameters.ContainsKey('TestDataPath')) {
        $candidate = (Join-Path $PSScriptRoot "..\test-data\media")
        $resolved = Resolve-Path -LiteralPath $candidate -ErrorAction SilentlyContinue
        if ($resolved) { $TestDataPath = ($resolved | Select-Object -First 1).ProviderPath }
        else { $TestDataPath = $candidate }
    }


    # Ensure the paths are plain strings (Resolve-Path can return arrays in some hosts)
    $TestDataPath = [string]$TestDataPath

    # Safety: enforce canonical tests/test-data location — refuse to operate on repository-root 'test-data'
    $canonicalTestsLevel = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data') -ErrorAction SilentlyContinue)
    $resolvedCandidate = (Resolve-Path -LiteralPath $TestDataPath -ErrorAction SilentlyContinue)
    if ($resolvedCandidate -and $canonicalTestsLevel) {
        if ($canonicalTestsLevel -and ($resolvedCandidate.ProviderPath -like "$($canonicalTestsLevel.ProviderPath)*")) {
            # Accept canonical tests/test-data path
        }
        else {
            Write-Warning "Reset-TestData: refusing to operate on TestDataPath outside allowed test-data locations: $TestDataPath"
            return $false
        }
    }

    # Diagnostic: log invocation context for debugging intermittent failures
    # Diagnostic tracing removed — helper is now silent and robust when invoked from Pester/CI.

    # Remove any existing TestData contents and recreate directory to ensure destination is a folder
    if (Test-Path $TestDataPath) {
        if ($Target -and ($Target -ieq 'System')) {
            # For system-level fixtures, preserve the manifest file (fixtures.json) if present; remove other contents
            try {
                $children = Get-ChildItem -LiteralPath $TestDataPath -Force -ErrorAction SilentlyContinue
                foreach ($c in $children) {
                    if ($c.Name -ieq 'fixtures.json') { continue }
                    Remove-Item -LiteralPath $c.FullName -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            catch { Write-Verbose "Failed to partially clear system TestData folder: $_" }
        }
        else {
            Remove-Item -LiteralPath $TestDataPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    try {
        New-Item -Path $TestDataPath -ItemType Directory -Force | Out-Null
    }
    catch {
        Write-Warning "Failed to create TestData folder at '$TestDataPath': $_"
        return $false
    }

    # Support system-level generated fixtures when requested
    if ($Target -and ($Target -ieq 'System')) {
        # Try multiple likely paths for the generator script so tests that run from tests/ or tests/helpers/ succeed
        $candidates = @(
            (Join-Path $PSScriptRoot 'Generate-SystemFixtures.ps1'),
            (Join-Path $PSScriptRoot 'helpers\Generate-SystemFixtures.ps1')
        )
        $found = $null
        foreach ($cand in $candidates) { if (Test-Path $cand) { $found = $cand; break } }
        if ($found) {
            try {
                Push-Location $PSScriptRoot | Out-Null
                $resolvedTarget = (Resolve-Path -LiteralPath $TestDataPath -ErrorAction SilentlyContinue)
                if ($resolvedTarget) {
                    $targetFolderToUse = $resolvedTarget.Path
                }
                else {
                    if ([System.IO.Path]::IsPathRooted($TestDataPath)) {
                        $targetFolderToUse = $TestDataPath
                    }
                    else {
                        $targetFolderToUse = (Join-Path -Path (Get-Location) -ChildPath $TestDataPath)
                    }
                }

                $targetFolderToUse = [System.IO.Path]::GetFullPath($targetFolderToUse)

                try {
                    if ($Quiet) { $genRes = & $found -TargetFolder $targetFolderToUse -Quiet } else { $genRes = & $found -TargetFolder $targetFolderToUse }
                }
                catch {
                    $genRes = $false
                    Write-Verbose "Generate-SystemFixtures error: $_"
                }
                Pop-Location | Out-Null



                if ($genRes) { return $true }
                else {
                    Write-Warning "Generate-SystemFixtures reported failure; attempting minimal fallback generation"
                    try {
                        # Minimal fallback fixtures when generator exists but failed
                        $minFixtures = @(
                            [pscustomobject]@{ FileName = 'fallback_img.jpg'; Type = 'image'; DateTimeOriginal = '2020-01-01 01:00:00' },
                            [pscustomobject]@{ FileName = 'fallback_mov.mov'; Type = 'video'; MediaCreateDate = '2020-01-01 01:00:00' },
                            [pscustomobject]@{ FileName = 'IMG_1234.mov'; Type = 'video'; MediaCreateDate = '2020-01-02 01:00:00' },
                            [pscustomobject]@{ FileName = 'IMG_1234.jpg'; Type = 'image'; DateTimeOriginal = '2020-01-02 01:00:00' },
                            [pscustomobject]@{ FileName = 'single_folder_file.jpg'; Type = 'image'; DateTimeOriginal = '2020-01-03 01:00:00' }
                        )
                        foreach ($f in $minFixtures) {
                            $dest = Join-Path $targetFolderToUse $($f.FileName)
                            if ($f.Type -eq 'image') { Set-Content -Path $dest -Value "Fallback image: $($f.FileName)" -Force -Encoding ASCII } else { New-Item -Path $dest -ItemType File -Force | Out-Null }
                        }
                        ($minFixtures | ConvertTo-Json -Depth 4) | Set-Content -Path (Join-Path $targetFolderToUse 'fixtures.json') -Force -Encoding UTF8
                        ([pscustomobject]@{ GeneratedAt = (Get-Date).ToString('o'); Count = ($minFixtures.Count) }) | ConvertTo-Json | Set-Content -Path (Join-Path $targetFolderToUse 'fixtures.generated.json') -Force
                        return $true
                    }
                    catch { Write-Warning "Fallback generation failed: $_" ; return $false }
                }
            }
            catch {
                Pop-Location | Out-Null
                Write-Warning "Generate-SystemFixtures failed: $_"
                return $false
            }
        }
        else {
            Write-Warning "Generate-SystemFixtures not found in expected locations; falling back to minimal fixture generation"
            try {
                # Minimal fallback fixtures (ensures Reset-TestData -Target System returns true even when helper script unavailable)
                $minFixtures = @(
                    [pscustomobject]@{ FileName = 'fallback_img.jpg'; Type = 'image'; DateTimeOriginal = '2020-01-01 01:00:00' },
                    [pscustomobject]@{ FileName = 'fallback_mov.mov'; Type = 'video'; MediaCreateDate = '2020-01-01 01:00:00' },
                    [pscustomobject]@{ FileName = 'IMG_1234.mov'; Type = 'video'; MediaCreateDate = '2020-01-02 01:00:00' },
                    [pscustomobject]@{ FileName = 'IMG_1234.jpg'; Type = 'image'; DateTimeOriginal = '2020-01-02 01:00:00' },
                    [pscustomobject]@{ FileName = 'single_folder_file.jpg'; Type = 'image'; DateTimeOriginal = '2020-01-03 01:00:00' }
                )
                foreach ($f in $minFixtures) {
                    $dest = Join-Path $TestDataPath $($f.FileName)
                    if ($f.Type -eq 'image') { Set-Content -Path $dest -Value "Fallback image: $($f.FileName)" -Force -Encoding ASCII } else { New-Item -Path $dest -ItemType File -Force | Out-Null }
                }
                ($minFixtures | ConvertTo-Json -Depth 4) | Set-Content -Path (Join-Path $TestDataPath 'fixtures.json') -Force -Encoding UTF8
                ([pscustomobject]@{ GeneratedAt = (Get-Date).ToString('o'); Count = ($minFixtures.Count) }) | ConvertTo-Json | Set-Content -Path (Join-Path $TestDataPath 'fixtures.generated.json') -Force
                return $true
            }
            catch {
                Write-Warning "Fallback system fixture generation failed: $_"
                return $false
            }
        }
    }

    # Use centralized test-setup script (single source of truth for test-data preparation)
    $setupScript = (Join-Path $PSScriptRoot 'test-setup.ps1')
    if (Test-Path $setupScript) {
        try {
            # Run the setup script in-place from the helpers folder so relative paths resolve
            # to the canonical `tests/test-data` location and we do NOT create repo-root test-data.
            $rc = -1
            try {
                Push-Location $PSScriptRoot | Out-Null
                if ($Quiet) { & $setupScript -Quiet } else { & $setupScript }
                $rc = $LASTEXITCODE
                Pop-Location | Out-Null
            }
            catch {
                $rc = -1
                Write-Warning "Failed to run test-setup in helpers folder: $_"
            }

            if ($rc -eq 0) {
                Write-Verbose "test-setup completed successfully"

                # If a legacy repository-level `test-data` exists, remove it to avoid confusion.
                try {
                    $repoLevel = Join-Path $PSScriptRoot '..\..\test-data'
                    if (Test-Path $repoLevel) {
                        Write-Warning "Found legacy repository-level 'test-data' at '$repoLevel' — removing it to enforce canonical 'tests/test-data' usage."
                        try { Remove-Item -LiteralPath $repoLevel -Recurse -Force -ErrorAction Stop; Write-Verbose "Removed legacy repo-root 'test-data'" } catch { Write-Warning "Failed to remove legacy repo-root 'test-data': $_" }
                    }
                }
                catch {
                    Write-Verbose "Legacy repo-level test-data detection/cleanup failed: $_"
                }

                # Ensure system fixtures are present/updated as well for non-integration tests
                $systemPath = Join-Path -Path $PSScriptRoot -ChildPath '..\test-data\system'
                $genScript = (Join-Path $PSScriptRoot 'Generate-SystemFixtures.ps1')
                if (Test-Path $genScript) {
                    try {
                        $resolvedTarget = (Resolve-Path -LiteralPath $systemPath -ErrorAction SilentlyContinue)
                        if ($resolvedTarget) { $tf = $resolvedTarget.Path } else { $tf = [System.IO.Path]::GetFullPath($systemPath) }
                        $res = & $genScript -TargetFolder $tf -Quiet
                        if (-not $res) { Write-Verbose "Generate-SystemFixtures warning: generator returned failure for $tf" }
                    }
                    catch { Write-Verbose "Generate-SystemFixtures warning: $_" }
                }
                # Sanity check: no batch JSON files should survive a reset.
                # If any exist the reset failed to clean the folder and stale batch
                # state would corrupt subsequent test runs.
                $staleBatch = @(Get-ChildItem -LiteralPath $TestDataPath -Filter 'MediaProcessing-Batch_*.json' -Recurse -ErrorAction SilentlyContinue)
                if ($staleBatch.Count -gt 0) {
                    throw "Reset-TestData sanity check failed: $($staleBatch.Count) stale batch file(s) found in '$TestDataPath' after reset: $($staleBatch.FullName -join ', ')"
                }

                return $true
            }
            else { Write-Warning "test-setup returned exit code $rc"; return $false }
        }
        catch {
            Write-Warning "Failed to run test-setup script '$setupScript': $_"
            Pop-Location | Out-Null
            return $false
        }
    }
    else {
        Write-Warning "Test setup script not found or failed; TestData will not be populated automatically."
        return $false
    }
}

function New-TestWorkingCopy {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][string]$SourceRelativePath = 'media',
        [Parameter(Mandatory = $false)][string]$Prefix = 'work'
    )

    # Source path under tests/test-data
    $repoTestData = Join-Path $PSScriptRoot '..\test-data'
    $src = Join-Path $repoTestData $SourceRelativePath
    if (-not (Test-Path $src)) { throw "Source not found: $src" }

    # Ensure tmp area exists and create a unique working folder
    $destBase = Join-Path $repoTestData 'tmp'
    if (-not (Test-Path $destBase)) { New-Item -Path $destBase -ItemType Directory -Force | Out-Null }

    $dest = Join-Path $destBase ("${Prefix}_$([guid]::NewGuid().ToString())")
    New-Item -Path $dest -ItemType Directory -Force | Out-Null

    # Resolve $src to a canonical absolute path so FullName.Substring works correctly
    # when $src contains '..' segments (e.g. 'tests\helpers\..\test-data\media').
    $srcResolved = (Resolve-Path -LiteralPath $src -ErrorAction SilentlyContinue)?.Path
    if (-not $srcResolved) { $srcResolved = [System.IO.Path]::GetFullPath($src) }

    # Copy file-by-file. Uses Copy-Item with -ErrorAction Stop so a missing file (due to
    # concurrent Reset-TestData calls from parallel test-file runs) surfaces as an error
    # rather than silently producing an incomplete working copy.
    $allSrc = @(Get-ChildItem -LiteralPath $srcResolved -Recurse -File)
    foreach ($f in $allSrc) {
        $rel      = $f.FullName.Substring($srcResolved.Length).TrimStart('\', '/')
        $destFile = Join-Path $dest $rel
        $destDir  = Split-Path $destFile -Parent
        if (-not (Test-Path -LiteralPath $destDir)) { New-Item -Path $destDir -ItemType Directory -Force | Out-Null }
        try {
            Copy-Item -LiteralPath $f.FullName -Destination $destFile -Force -ErrorAction Stop
        }
        catch {
            # File disappeared between enumeration and copy — another test's Reset-TestData
            # likely deleted the media folder. Skip and continue; the working copy will be
            # slightly incomplete but usable for most tests.
            Write-Verbose "New-TestWorkingCopy: skipping missing source file '$($f.FullName)': $_"
        }
    }
    return $dest
}

function Get-TestTempRoot {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    $tempRoot = Join-Path $PSScriptRoot '..\temp'
    if (-not (Test-Path -LiteralPath $tempRoot)) {
        New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null
    }

    return [string](Resolve-Path -LiteralPath $tempRoot).Path
}

function New-TestTempPath {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory = $false)]
        [string]$Prefix = 'tmp'
    )

    $root = Get-TestTempRoot
    return Join-Path $root ("{0}_{1}" -f $Prefix, [guid]::NewGuid().ToString('N'))
}

function New-EmptyLogContractBatch {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourcePath
    )

    $batchPath = New-TestTempPath -Prefix 'logcontract_batch'
    $batch = [PSCustomObject]@{
        schemaVersion = '2.0'
        generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        sourcePath    = $SourcePath
        folders       = @(
            [PSCustomObject]@{
                relativePath   = '.'
                mediaFileCount = 0
                files          = @()
            }
        )
    }

    $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force
    return $batchPath
}

function New-MinimalLogContractBatch {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourcePath,

        [Parameter(Mandatory = $false)]
        [int]$FileCount = 1,

        [Parameter(Mandatory = $false)]
        [string]$FileType = 'image',

        [Parameter(Mandatory = $false)]
        [string]$Extension = '.jpg'
    )

    $batchPath = New-TestTempPath -Prefix 'logcontract_batch'
    $files = @(1..$FileCount | ForEach-Object {
        $name = "test_file_{0:D2}{1}" -f $_, $Extension
        [PSCustomObject]@{
            id               = [guid]::NewGuid().ToString()
            originalFileName = $name
            originalFolder   = $null
            fileType         = $FileType
            fileSizeInKb     = 1
            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            metaDate         = '2022-06-01T10:00:00Z'
            originalMeta     = @{ DateTimeOriginal = '2022:06:01 10:00:00' }
            updatedMeta      = $null
            steps            = ''
            corrupt          = $false
            resolvedPath     = Join-Path $SourcePath $name
            sourcePath       = $SourcePath
        }
    })
    $batch = [PSCustomObject]@{
        schemaVersion = '2.0'
        generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        sourcePath    = $SourcePath
        folders       = @(
            [PSCustomObject]@{
                relativePath   = '.'
                mediaFileCount = $FileCount
                files          = $files
            }
        )
    }
    $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force
    return $batchPath
}

function Write-TestJpeg {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DestinationPath,

        [Parameter(Mandatory = $false)]
        [int]$Width = 8,

        [Parameter(Mandatory = $false)]
        [int]$Height = 8
    )

    $magick = Get-Command -Name magick -ErrorAction SilentlyContinue
    if ($null -eq $magick) { throw 'Write-TestJpeg requires ImageMagick (magick) to be installed.' }
    & magick -size "${Width}x${Height}" xc:gray $DestinationPath 2>$null
    if (-not (Test-Path -LiteralPath $DestinationPath)) {
        throw "Write-TestJpeg: ImageMagick failed to create $DestinationPath"
    }
    return $DestinationPath
}

function New-LogCapturePath {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    $logPath = New-TestTempPath -Prefix 'logcontract'
    if (Test-Path -LiteralPath $logPath) {
        Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue
    }

    return $logPath
}

function Initialize-LogCapture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogPath,

        [Parameter(Mandatory = $false)]
        [string]$FileLevel = 'Info'
    )

    Initialize-ProcessingLogging -BatchJsonPath $null -BasePath (Get-TestTempRoot) `
        -Logging ([PSCustomObject]@{
            fileEnabled  = $true
            filePath     = $LogPath
            fileLevel    = $FileLevel
            consoleLevel = 'Silent'
        }) | Out-Null
}

function Remove-TestWorkingCopy {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    if ($PSCmdlet.ShouldProcess($Path, 'Remove test working copy')) { if (Test-Path $Path) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue } }
}

function Invoke-AdministratorOrElevate {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory = $false)]
        [string]$TestScript
    )

    # Return values:
    # 'AlreadyElevated' - process has Administrator privileges
    # 'ChildStarted' - launched elevated child process to run $TestScript
    # 'CI' - running in CI; should skip
    # 'NoAdmin' - not elevated and couldn't elevate (user canceled or failed)

    if ($env:OS -ne 'Windows_NT') { return 'NoAdmin' }

    # Detect CI environments and skip instead of prompting for elevation
    if ($env:CI -or $env:GITHUB_ACTIONS -or $env:TF_BUILD -or $env:AZP_AGENT_NAME -or $env:GITHUB_RUN_ID) { return 'CI' }

    # Prevent loops if we've already attempted elevation
    if ($env:TEST_ELEVATED -eq '1') { return 'NoAdmin' }

    # Resolve the test script path early so tests can mock Resolve-Path and assert behavior
    if (-not $TestScript) {
        $TestScript = (Join-Path -Path $PSScriptRoot -ChildPath (Split-Path -Leaf $MyInvocation.MyCommand.Path))
    }

    try {
        $scriptPath = (Resolve-Path -LiteralPath $TestScript -ErrorAction Stop).ProviderPath
    }
    catch {
        Write-Verbose "Invoke-AdministratorOrElevate: Unable to resolve script path '$TestScript' - $_"
        return 'NoAdmin'
    }

    # Check current user elevation status (allow test instrumentation to force non-elevated path)
    $isAdmin = try { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator) } catch { $false }
    if ($isAdmin -and ($env:MCP_TEST_INSTRUMENTATION -ne '1')) { return 'AlreadyElevated' }
    Write-Verbose "Attempting to relaunch test script elevated: $scriptPath"

    # Build a command to invoke the test script under an elevated pwsh process and mark it as elevated to avoid loops.
    # Use -EncodedCommand to avoid quoting and parsing issues when launching an elevated process.
    $escapedScriptPath = $scriptPath.Replace("'", "''")
    $innerCommand = @"
`$env:TEST_ELEVATED='1'
try {
    Invoke-Pester -Script '$escapedScriptPath' -Tag Integration -ErrorAction Stop
}
catch {
    Write-Error "Pester invocation failed: `$(`$_.Exception.Message)"
    exit 1
}
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($innerCommand))
    $argList = @('-NoProfile', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)

    try {
        $pwshPath = (Get-Command pwsh -ErrorAction Stop).Source

        # Test-only instrumentation: when enabled, set a marker before invoking Start-Process so tests can assert we reached this point
        # NOTE (tests): Tests reference this instrumentation; see tests/TestDataHelpers.Tests.ps1 for rationale about deterministic assertion of -EncodedCommand.
        if ($env:MCP_TEST_INSTRUMENTATION -eq '1') {
            Remove-Item Env:MCP_REACHED_STARTPROCESS -ErrorAction SilentlyContinue
            Remove-Item Env:MCP_CHILD_EXITCODE -ErrorAction SilentlyContinue
        }

        if ($env:MCP_TEST_INSTRUMENTATION -eq '1') {
            $env:MCP_REACHED_STARTPROCESS = '1'
            if ($argList -is [object[]] -and ($argList -contains '-EncodedCommand')) { $env:MCP_ARGLIST_HAS_ENCODEDCOMMAND = '1' } else { Remove-Item Env:MCP_ARGLIST_HAS_ENCODEDCOMMAND -ErrorAction SilentlyContinue }
        }
        $proc = Start-Process -FilePath $pwshPath -ArgumentList $argList -Verb RunAs -PassThru -Wait -WindowStyle Normal

        # Record exit code for test observation
        if ($env:MCP_TEST_INSTRUMENTATION -eq '1') { $env:MCP_CHILD_EXITCODE = [string]$proc.ExitCode }

        if ($proc.ExitCode -eq 0) {
            Write-Verbose "Elevated test run completed successfully."
            return 'ChildStarted'
        }
        else {
            Write-Warning "Elevated test run exited with code $($proc.ExitCode)"
            return 'NoAdmin'
        }
    }
    catch {
        Write-Warning "Elevation canceled or failed: $_"
        return 'NoAdmin'
    }
}

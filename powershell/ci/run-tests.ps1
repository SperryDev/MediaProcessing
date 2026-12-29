<#
CI helper to run tests in a clean session, avoiding site-installed module collisions.
Usage: pwsh -NoProfile -File .\ci\run-tests.ps1
#>
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Resolve-Path (Join-Path $ScriptRoot '..')
$modulePath = Join-Path $RepoRoot 'src\MediaProcessing.psm1'
Write-Output "Preparing to run tests. Module path: $modulePath"

# Put local src at the front of PSModulePath to avoid loading installed copies
$origPSModulePath = $env:PSModulePath
$workspaceSrc = (Join-Path $RepoRoot 'src')
$env:PSModulePath = "$workspaceSrc;$env:PSModulePath"
Write-Output "Adjusted PSModulePath to prefer workspace src: $workspaceSrc"

# Remove any loaded module copy
Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue

# Import local module by path
Import-Module $modulePath -Force -ErrorAction Stop
Write-Output "Imported MediaProcessing from: $modulePath"

# Run tests
Write-Output "Checking trailing whitespace..."
$checkScript = Join-Path $RepoRoot 'scripts\check_trailing_whitespace.ps1'
& pwsh -NoProfile -File $checkScript -Root $RepoRoot

# Remove legacy repo-root 'test-data' if present (transient test-setup or local runs may create it)
$legacyTestData = Join-Path $RepoRoot 'test-data'
if (Test-Path $legacyTestData) {
    Write-Verbose "Removing legacy repo-root test-data at: $legacyTestData"
    try { Remove-Item -LiteralPath $legacyTestData -Recurse -Force -ErrorAction SilentlyContinue } catch { Write-Verbose "Failed to remove legacy test-data: $_" }
}

# Run test-data path pre-check to fail fast on policy violations
Write-Output "Running test data path pre-check..."
$checkTestData = Join-Path $RepoRoot 'scripts\check-test-data-paths.ps1'
& pwsh -NoProfile -File $checkTestData
if ($LASTEXITCODE -ne 0) { Write-Error 'Test data path policy check failed.'; Exit $LASTEXITCODE }

Write-Output "Ensuring Pester v5 is available..."
$requiredPesterVersion = '5.8.1'
$installed = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
if ($installed -and $installed.Version.Major -ge 5) {
    Write-Output "Pester $($installed.Version) is available, importing..."
    Import-Module -Name Pester -RequiredVersion $installed.Version -Force -ErrorAction Stop
}
else {
    Write-Output "Installing Pester $requiredPesterVersion for test run..."
    try {
        Install-Module -Name Pester -RequiredVersion $requiredPesterVersion -Force -Scope CurrentUser -SkipPublisherCheck -ErrorAction Stop
        Import-Module -Name Pester -RequiredVersion $requiredPesterVersion -Force -ErrorAction Stop
    }
    catch {
        Write-Warning "Installing or importing Pester $requiredPesterVersion failed: $($_.Exception.Message)"
        $alt = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -ge 5 } | Sort-Object Version -Descending | Select-Object -First 1
        if ($alt) {
            Write-Output "Found alternate Pester $($alt.Version), importing that version..."
            Import-Module -Name Pester -RequiredVersion $alt.Version -Force -ErrorAction Stop
        }
        else {
            throw "Pester v5 is required but could not be installed or found."
        }
    }
}
Write-Output "Using Pester version: $((Get-Module Pester).Version)"

# Remove any existing ImDisk RAM drives before running tests to avoid stale state from prior runs.
$imdiskCmd = Get-Command imdisk -ErrorAction SilentlyContinue
$isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($imdiskCmd -and $isElevated) {
    try {
        $imdiskList = & imdisk -l 2>&1 | Out-String
        $driveMatches = [regex]::Matches($imdiskList, 'Device:\s*([A-Z]):')
        foreach ($m in $driveMatches) {
            $letter = $m.Groups[1].Value.ToUpper() + ':'
            Write-Output "Removing existing ImDisk RAM drive: $letter"
            try { & imdisk -D -m $letter 2>&1 | Out-Null } catch { Write-Warning "Failed to remove ImDisk drive ${letter}: $_" }
        }
    }
    catch { Write-Warning "ImDisk pre-test cleanup failed: $_" }
}

Write-Output "Running Pester tests in ordered suites: helpers → system → local → integration..."

# Run PSA and stamp timestamp so the agent knows when it last ran
Write-Output "Running PSA (PSScriptAnalyzer)..."
$psaSettings = Join-Path $RepoRoot 'PSScriptAnalyzerSettings.psd1'
$psaResults = Invoke-ScriptAnalyzer -Path (Join-Path $RepoRoot 'src'), (Join-Path $RepoRoot 'tests') -Recurse -Settings $psaSettings -ErrorAction SilentlyContinue
$psaErrors = @($psaResults | Where-Object { $_.Severity -eq 'Error' })
if ($psaErrors.Count -gt 0) {
    $psaErrors | ForEach-Object { Write-Warning "PSA [$($_.Severity)] $($_.ScriptName):$($_.Line) — $($_.RuleName): $($_.Message)" }
    throw "PSA found $($psaErrors.Count) error(s). Fix before proceeding."
}
$psaWarnings = @($psaResults | Where-Object { $_.Severity -eq 'Warning' })
if ($psaWarnings.Count -gt 0) {
    $psaWarnings | ForEach-Object { Write-Warning "PSA [$($_.Severity)] $($_.ScriptName):$($_.Line) — $($_.RuleName): $($_.Message)" }
    Write-Output "PSA: $($psaWarnings.Count) warning(s) (non-fatal)"
} else {
    Write-Output "PSA: clean"
}
(Get-Date -Format 'o') | Set-Content -LiteralPath (Join-Path $RepoRoot '.psa-last-run') -Encoding UTF8

# Run suites in the requested order and aggregate results so CI fails fast but still reports totals
$suites = @(
    @{ Name = 'helpers'; Path = (Join-Path $RepoRoot 'tests\helpers') },
    @{ Name = 'system' ; Path = (Join-Path $RepoRoot 'tests\system') },
    @{ Name = 'local'  ; Path = (Join-Path $RepoRoot 'tests\local') },
    @{ Name = 'integration'; Path = (Join-Path $RepoRoot 'tests\integration') }
)

$agg = @{ FailedCount = 0; PassedCount = 0; SkippedCount = 0; TotalCount = 0 }
foreach ($suite in $suites) {
    if (-not (Test-Path $suite.Path)) {
        Write-Output "Skipping suite '$($suite.Name)' (path not found): $($suite.Path)"
        continue
    }

    Write-Output "Running suite: $($suite.Name) — $($suite.Path)"
    try {
        $r = Invoke-Pester -Script $suite.Path -PassThru -ErrorAction Stop
    }
    catch {
        Write-Error "Suite '$($suite.Name)' threw an exception during Pester execution: $($_.Exception.Message)"
        $r = [PSCustomObject]@{ FailedCount = 1; PassedCount = 0; SkippedCount = 0; TotalCount = 0 }
    }

    # Aggregate counts (Invoke-Pester returns objects with these numeric properties)
    $agg.FailedCount  += ($r.FailedCount  -as [int])
    $agg.PassedCount  += ($r.PassedCount  -as [int])
    $agg.SkippedCount += ($r.SkippedCount -as [int])
    $agg.TotalCount   += ($r.TotalCount   -as [int])

    if ($r.FailedCount -gt 0) {
        Write-Error "Suite '$($suite.Name)' had failures: $($r.FailedCount)"
        break
    }
}

# Create a results-like object compatible with the old checks
$results = [PSCustomObject]@{
    FailedCount  = $agg.FailedCount
    PassedCount  = $agg.PassedCount
    SkippedCount = $agg.SkippedCount
    TotalCount   = $agg.TotalCount
}

# Restore PSModulePath
$env:PSModulePath = $origPSModulePath

if ($results.FailedCount -gt 0) {
    throw "Tests failed: $($results.FailedCount) failed"
}
else {
    Write-Output "All tests passed"

    # Report changed files summary (if helper available)
    $changedHelper = Join-Path $RepoRoot 'tests\helpers\ChangedFilesHelpers.ps1'
    if (Test-Path $changedHelper) {
        . $changedHelper
        $info = Get-ChangedFilesInfo -RepoRoot $RepoRoot
        if ($info.Count -ge 0) {
            Write-Output "Changed files (total): $($info.Count)"
            if ($info.GitCount -ge 0) { Write-Output "  Tracked/untracked (git): $($info.GitCount)" }
            if ($info.IgnoredCount -gt 0) { Write-Output "  Ignored dir files: $($info.IgnoredCount)" }
            if ($info.Count -gt 0) { $info.Files | ForEach-Object { Write-Output "  $_" } }
        }
        else {
            Write-Output "Changed files: unknown - $($info.Error)"
        }
    }

    return 0
}

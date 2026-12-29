<#
Shared test helper — per-test timeout utilities for local tests
Use in a Describe block as:
    . "$PSScriptRoot/..\helpers\TestTimeout.ps1"
    Set-PerTestTimeout -Seconds 10
    BeforeEach { Start-PerTestTimer }
    AfterEach  { Assert-PerTestTimer }

To override the limit for a single test, call Set-ThisTestTimeout inside the It block:
    It "slow test" {
        Set-ThisTestTimeout -Seconds 60
        # ... test body
    }

Functions:
- Set-PerTestTimeout   -Seconds <int>  # default timeout for all tests in this file
- Set-ThisTestTimeout  -Seconds <int>  # override for the current test only (cleared by Start-PerTestTimer)
- Start-PerTestTimer                   # record test start time (clears any per-test override)
- Assert-PerTestTimer [-Seconds <int>] # assert elapsed <= effective limit (throws on exceed)
#>

function Set-PerTestTimeout {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][ValidateRange(1, 3600)][int]$Seconds = 10
    )
    if ($PSCmdlet.ShouldProcess('PerTestTimeout', 'Set per-test timeout')) { $script:PerTestTimeoutSeconds = $Seconds }
}

function Set-ThisTestTimeout {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][ValidateRange(1, 3600)][int]$Seconds
    )
    if ($PSCmdlet.ShouldProcess('ThisTestTimeout', 'Set this-test timeout override')) { $script:__ThisTestTimeoutSeconds = $Seconds }
}

function Start-PerTestTimer {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    if ($PSCmdlet.ShouldProcess('PerTestTimer', 'Record start time')) {
        $script:__TestStart = Get-Date
        $script:__ThisTestTimeoutSeconds = $null   # clear any previous per-test override
    }
}

function Assert-PerTestTimer {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][ValidateRange(1, 3600)][int]$Seconds
    )
    if (-not $PSCmdlet.ShouldProcess('PerTestTimer', 'Assert per-test timeout')) { return }
    $start = $script:__TestStart -as [datetime]
    if ($null -eq $start) { return }
    $limit = if ($PSBoundParameters.ContainsKey('Seconds')) { $Seconds } `
        elseif ($script:__ThisTestTimeoutSeconds) { $script:__ThisTestTimeoutSeconds } `
        elseif ($script:PerTestTimeoutSeconds) { $script:PerTestTimeoutSeconds } `
        else { 10 }
    if ((New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt $limit) {
        throw "Test exceeded ${limit}s timeout"
    }
}

function Test-ShouldCommandAvailable {
    $command = Get-Command -Name Should -CommandType Cmdlet,Function -ErrorAction SilentlyContinue
    if ($null -eq $command) { return $false }
    if ($command.ModuleName -ne 'Pester') { return $false }
    return $true
}

$loadedPester = Get-Module -Name Pester -ErrorAction SilentlyContinue
$preferred = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -eq 5 } | Sort-Object Version -Descending | Select-Object -First 1
if (-not $preferred) {
    $preferred = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -ge 5 } | Sort-Object Version -Descending | Select-Object -First 1
}

if ($loadedPester) {
    if ($preferred -and $loadedPester.Version -ne $preferred.Version) {
        if ($loadedPester.Version.Major -gt 5 -and $preferred.Version.Major -eq 5) {
            Write-Warning "Pester version $($loadedPester.Version) is already loaded. This repository prefers Pester 5.x, but the current shell cannot switch assembly versions. Continuing with the loaded Pester module."
        }
        else {
            Remove-Module -Name Pester -Force -ErrorAction SilentlyContinue
            $loadedPester = $null
        }
    }
    elseif ($loadedPester.Version.Major -lt 5 -or -not (Test-ShouldCommandAvailable)) {
        Remove-Module -Name Pester -Force -ErrorAction SilentlyContinue
        $loadedPester = $null
    }
}

if (-not $loadedPester -or -not (Test-ShouldCommandAvailable)) {
    try {
        if ($preferred) {
            Import-Module -Name Pester -RequiredVersion $preferred.Version -Force -ErrorAction Stop
        }
        else {
            Import-Module -Name Pester -Force -ErrorAction Stop
        }

        if (-not (Test-ShouldCommandAvailable)) {
            throw 'Pester imported but the Should operator is unavailable.'
        }
    }
    catch {
        Write-Warning "TestTimeout: failed to import a valid Pester module: $($_.Exception.Message)"
        throw
    }
}

function global:Write-PesterTestHeader {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Name
    )

    if (-not $Name) {
        $p = $null
        foreach ($scope in 0..3) {
            $p = Get-Variable -Name '____Pester' -Scope $scope -ErrorAction SilentlyContinue
            if ($null -ne $p) { break }
        }

        if ($null -ne $p) {
            $p = $p.Value
            if ($p -is [hashtable] -and $p.ContainsKey('CurrentTest')) {
                $Name = $p['CurrentTest'].Name
            }
            elseif ($p.PSObject.Properties.Name -contains 'CurrentTest') {
                $Name = $p.CurrentTest.Name
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($Name)) {
        return
    }

    $header = "=== TEST: $Name ==="
    Write-Verbose $header
}

function global:Initialize-PesterTestHeader {
    [CmdletBinding()]
    param()

    BeforeEach {
        Write-PesterTestHeader
    }

    AfterEach {
        # Best-effort cleanup for tests that use Start-Job/Start-ThreadJob directly
        # or indirectly (e.g. async batch writes). Lingering jobs can keep VS Code
        # test runs in a non-complete state even when all assertions are green.
        try {
            $jobs = @(Get-Job -ErrorAction SilentlyContinue)
            foreach ($j in $jobs) {
                try { Stop-Job -Job $j -ErrorAction SilentlyContinue } catch { $null = $_ }
                try { Remove-Job -Job $j -Force -ErrorAction SilentlyContinue } catch { $null = $_ }
            }
        }
        catch {
            # best-effort cleanup only
        }
    }

    AfterAll {
        try {
            $existingTestDrive = Get-PSDrive -Name 'TestDrive' -ErrorAction SilentlyContinue
            if ($null -ne $existingTestDrive) {
                Remove-PSDrive -Name 'TestDrive' -Force -ErrorAction SilentlyContinue
            }
        }
        catch {
            # best-effort cleanup only
        }
    }
}

# Guard against stale TestDrive registrations leaking across file boundaries
# (for example from interrupted/aborted runs in the same session). Pester owns
# TestDrive and recreates it as needed; this pre-cleanup avoids noisy
# "A drive with the name 'TestDrive' already exists" errors during discovery.
try {
    $existingTestDrive = Get-PSDrive -Name 'TestDrive' -ErrorAction SilentlyContinue
    if ($null -ne $existingTestDrive) {
        Remove-PSDrive -Name 'TestDrive' -Force -ErrorAction SilentlyContinue
    }
}
catch {
    # best-effort cleanup only
}

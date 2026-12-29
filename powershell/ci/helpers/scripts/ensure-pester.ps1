<#
Ensures Pester v5 is installed for local developer environments.
Usage: pwsh -NoProfile -File .\ci\helpers\scripts\ensure-pester.ps1
#>
param(
    [string]$RequiredVersion = '5.4.1'
)

Write-Output "Checking for Pester (>= $RequiredVersion)..."
$installed = Get-Module -ListAvailable -Name Pester | Sort-Object Version -Descending | Select-Object -First 1
if ($installed -and $installed.Version -ge [version]$RequiredVersion) {
    Write-Output "Pester $($installed.Version) already available. Importing..."
    Import-Module -Name Pester -RequiredVersion $RequiredVersion -ErrorAction Stop
    exit 0
}

Write-Output "Installing Pester $RequiredVersion to CurrentUser scope..."
try {
    Install-Module -Name Pester -RequiredVersion $RequiredVersion -Force -Scope CurrentUser -SkipPublisherCheck -ErrorAction Stop
    Import-Module -Name Pester -RequiredVersion $RequiredVersion -Force -ErrorAction Stop
    Write-Output "Pester $RequiredVersion installed and imported successfully."
    exit 0
} catch {
    Write-Error "Failed to install/import Pester $RequiredVersion: $($_.Exception.Message)"
    exit 1
}

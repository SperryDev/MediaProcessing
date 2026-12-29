<#
Standalone PSA runner. Stamps .psa-last-run on completion.
Usage: pwsh -NoProfile -File .\ci\run-psa.ps1
#>
$RepoRoot = Resolve-Path (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) '..')
$psaSettings = Join-Path $RepoRoot 'PSScriptAnalyzerSettings.psd1'

Write-Output "Running PSA..."
$results = Invoke-ScriptAnalyzer -Path (Join-Path $RepoRoot 'src'), (Join-Path $RepoRoot 'tests') -Recurse -Settings $psaSettings -ErrorAction SilentlyContinue

$errors   = @($results | Where-Object { $_.Severity -eq 'Error' })
$warnings = @($results | Where-Object { $_.Severity -eq 'Warning' })
$infos    = @($results | Where-Object { $_.Severity -eq 'Information' })

if ($errors.Count -gt 0) {
    $errors | ForEach-Object { Write-Warning "ERROR  $($_.ScriptName):$($_.Line) [$($_.RuleName)] $($_.Message)" }
}
if ($warnings.Count -gt 0) {
    $warnings | ForEach-Object { Write-Warning "WARN   $($_.ScriptName):$($_.Line) [$($_.RuleName)] $($_.Message)" }
}
if ($infos.Count -gt 0) {
    $infos | ForEach-Object { Write-Output "INFO   $($_.ScriptName):$($_.Line) [$($_.RuleName)] $($_.Message)" }
}

Write-Output "PSA complete: $($errors.Count) error(s), $($warnings.Count) warning(s), $($infos.Count) info(s)"
(Get-Date -Format 'o') | Set-Content -LiteralPath (Join-Path $RepoRoot '.psa-last-run') -Encoding UTF8

if ($errors.Count -gt 0) { exit 1 } else { exit 0 }

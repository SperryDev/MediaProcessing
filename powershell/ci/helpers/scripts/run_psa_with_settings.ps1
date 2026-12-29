# Run PSScriptAnalyzer against ./src using the repo settings file and save JSON results
if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
    Install-Module -Name PSScriptAnalyzer -Force -Scope CurrentUser -ErrorAction Stop
}
Import-Module PSScriptAnalyzer -ErrorAction Stop
$results = Invoke-ScriptAnalyzer -Path .\src -Recurse -Settings .\PSScriptAnalyzerSettings.psd1 -Severity @('Warning','Error')
$results | ConvertTo-Json -Depth 6 | Out-File psa-results.json -Encoding UTF8
Write-Output "PSScriptAnalyzer complete. Found $($results.Count) issues. Results saved to psa-results.json"
if ($results.Count -gt 0) { $results | Select-Object RuleName, Severity, FileName, Line | Format-Table -AutoSize }

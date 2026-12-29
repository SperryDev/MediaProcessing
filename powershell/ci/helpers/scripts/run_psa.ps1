# Runs PSScriptAnalyzer across workspace and writes JSON results
if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
    Install-Module -Name PSScriptAnalyzer -Force -Scope CurrentUser -ErrorAction Stop
}
Import-Module PSScriptAnalyzer -ErrorAction Stop
$results = Invoke-ScriptAnalyzer -Path .\src -Recurse -Settings .\PSScriptAnalyzerSettings.psd1 -Severity @('Warning','Error')
$summary = [PSCustomObject]@{
    Count = $results.Count
    Issues = $results | Select-Object RuleName,Severity,ScriptName,Line,Message
}
$summary | ConvertTo-Json -Depth 5 | Out-File -FilePath 'e:\PsScripts\pwn_psa_results.json' -Encoding UTF8
Write-Output "PSScriptAnalyzer complete. Found $($results.Count) issues. Results saved to e:\PsScripts\pwn_psa_results.json"

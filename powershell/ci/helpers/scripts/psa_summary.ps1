$r = Get-Content 'e:\PsScripts\pwn_psa_results.json' | ConvertFrom-Json
$r.Issues | Group-Object RuleName | Sort-Object -Property Count -Descending | Select-Object -First 15 | ForEach-Object { "$($_.Count) $($_.Name)" } | Out-String | Write-Output

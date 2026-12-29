$pattern = "^(local|integration|system|helpers)\.[a-z0-9\-\.]+\.tests\.ps1$"
$files = Get-ChildItem -Path .\tests -Recurse -Filter *.tests.ps1 -File
$bad = @()
foreach ($f in $files) {
    if ($f.DirectoryName -match '\\tests\\system' -and ($f.Name -match '^system\.')) { continue }
    if ($f.DirectoryName -match '\\tests\\helpers' -and ($f.Name -match '^helpers\.')) { continue }
    if ($f.Name -notmatch $pattern) { $bad += $f.FullName }
}
if ($bad.Count -gt 0) { Write-Output "Naming violations found:"; $bad | ForEach-Object { Write-Output "  $_" }; exit 2 } else { Write-Output "All test filenames conform to policy."; exit 0 }

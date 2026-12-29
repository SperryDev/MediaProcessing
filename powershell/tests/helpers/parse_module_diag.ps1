$errors = $null
$path = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
[System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors) | Out-Null
if ($errors) { $errors | Format-List -Force } else { Write-Output "No parse errors" }

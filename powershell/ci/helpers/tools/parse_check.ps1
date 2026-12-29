$p=(Get-Item $PSScriptRoot\..\src\MediaProcessing.psm1).FullName
$tokens=[ref]$null
$errors=[ref]$null
[System.Management.Automation.Language.Parser]::ParseFile($p, $tokens, $errors) | Out-Null
if ($errors.Value) { $errors.Value | ForEach-Object { "Error: $($_.Message) at Line:$($_.Extent.StartLineNumber) Col:$($_.Extent.StartColumnNumber) -> '$([string]$($_.Extent.Text).Trim())'" } } else { Write-Output 'No parse errors' }

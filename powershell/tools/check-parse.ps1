param([string]$FilePath = 'f:\PsScripts\tests\local\local.convert-still-media.tests.ps1')
$tokens = $null
$errors = $null
[System.Management.Automation.Language.Parser]::ParseFile($FilePath, [ref]$tokens, [ref]$errors)
if ($errors -and $errors.Count -gt 0) {
    foreach ($err in $errors) {
        Write-Host ("ERR line {0}: {1}" -f $err.Extent.StartLineNumber, $err.Message)
    }
} else {
    Write-Host "No parse errors in $FilePath"
}

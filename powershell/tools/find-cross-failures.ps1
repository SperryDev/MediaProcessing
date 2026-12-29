Import-Module ./src/MediaProcessing.psm1 -DisableNameChecking -Force
try {
    $r = Invoke-Pester -Script tests/local -PassThru -Output None -ErrorAction Stop
}
catch {
    Write-Error "Pester invocation failed: $($_.Exception.Message)"
    Exit 1
}
Write-Host "Passed=$($r.PassedCount) Failed=$($r.FailedCount) Skipped=$($r.SkippedCount)"
foreach ($t in $r.Failed) {
    Write-Host "---"
    Write-Host "TEST: $($t.ExpandedName)"
    if ($t.ScriptBlock -and $t.ScriptBlock.File) {
        Write-Host "FILE: $($t.ScriptBlock.File):$($t.ScriptBlock.StartPosition.StartLine)"
    }
    $msg = "$($t.ErrorRecord)"
    if ($msg.Length -gt 300) { $msg = $msg.Substring(0, 300) }
    Write-Host "ERR:  $msg"
}

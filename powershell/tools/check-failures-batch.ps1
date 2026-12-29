try {
    $r = Invoke-Pester -Path 'F:\PsScripts\tests\local' -PassThru -Output None -ErrorAction Stop
}
catch {
    Write-Error "Pester invocation failed: $($_.Exception.Message)"
    Exit 1
}
Write-Host "Total=$($r.TotalCount) Passed=$($r.PassedCount) Failed=$($r.FailedCount) Skipped=$($r.SkippedCount)"
foreach ($t in $r.Failed) {
    Write-Host ""
    Write-Host "FAIL: $($t.ExpandedName)"
    Write-Host "  File: $($t.ScriptBlock.File):$($t.ScriptBlock.StartPosition.StartLine)"
    Write-Host "  Error: $($t.ErrorRecord.Exception.Message)"
}

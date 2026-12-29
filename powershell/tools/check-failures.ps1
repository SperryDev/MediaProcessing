foreach ($f in Get-ChildItem 'tests/local/*.tests.ps1') {
    try {
        $r = Invoke-Pester -Script $f.FullName -PassThru -Output None -ErrorAction Stop
    }
    catch {
        Write-Error "Pester invocation failed for $($f.Name): $($_.Exception.Message)"
        Exit 1
    }
    if ($r.FailedCount -gt 0) {
        Write-Host "FAIL: $($f.Name) -- $($r.FailedCount) failed"
        foreach ($t in $r.Failed) {
            Write-Host "  -> $($t.ExpandedName)"
            Write-Host "     $($t.ErrorRecord.Exception.Message)"
        }
    }
}

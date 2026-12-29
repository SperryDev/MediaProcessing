try {
    $r = Invoke-Pester -Script .\tests -ExcludeTag Integration -PassThru -ErrorAction Stop
}
catch {
    Write-Error "Pester invocation failed: $($_.Exception.Message)"
    Exit 1
}
$r | Select-Object PassedCount,FailedCount,SkippedCount,TotalCount | ConvertTo-Json -Depth 3

# Orchestrator Pattern

All orchestrators must follow this structure.

## Key rules

**Step counting:** Pre-compute `$stepTotal` before `Initialize-OrchestratorProgressBar`. Conditional steps increment `$stepTotal` only when the condition is true: `$stepTotal = 5; if ($checkDedup) { $stepTotal++ }`.

**Cancellation:** Use `$cancelled = $false`. Test `Test-ProcessingCancellationRequested` at natural step boundaries. When triggered, skip remaining work and fall through to `finally`. Log cancellation in `finally` before cleanup.

**Folder indexing:** Suspend indexing on every path the orchestrator writes to. Collect state in `$indexStates` (ArrayList). Resume all in `finally` — never skip on error.

**Logging contract:**
- `FunctionStart` at entry
- `StepStart` (with `StepIndex`, `StepTotal`, `Action`) before each step
- Pre-action count `Starting <action> for <N> file(s).` after filtering, before mutation
- `FunctionSummary` with `Outcome=` on every return path (success, early return, cancellation, failure)

**RAM temp:** Copy working set to `New-ProcessingTempFolder` after first scan. Run all pipeline steps on temp. Conversions write directly to source. Write-back moves non-converted files from temp → source using `updatedFileName` (fallback `originalFileName`). `Sync-FileDates` runs on source after write-back.

## Skeleton

```powershell
$indexStates = [System.Collections.ArrayList]::new()
foreach ($__p in @($absPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique) {
    [void]$indexStates.Add((Suspend-FolderIndexing -Path $__p))
}

Register-ProcessingCancellationHandler
Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function '<Name>' -Message "Starting..."
$cancelled = $false
$tempAlloc = $null
try {
    Initialize-OrchestratorProgressBar -Label '<Name>' -Total $stepTotal

    # per step:
    $stepIndex++
    Advance-OrchestratorProgressBar
    Write-ProcessingLog -Level 'Info' -EventType 'StepStart' -Function '<Name>' `
        -StepIndex $stepIndex -StepTotal $stepTotal -Action '<StepName>' `
        -Message ("Step {0} of {1}: <StepName>" -f $stepIndex, $stepTotal)

    if (Test-ProcessingCancellationRequested) { $cancelled = $true; return }
}
finally {
    if ($cancelled) {
        Write-ProcessingLog -Level 'Warning' -EventType 'UserCancellation' -Function '<Name>' `
            -Signal (Get-ProcessingCancellationSignal) -Message 'Pipeline execution cancelled by user.'
    }
    Clear-AllProgressBars
    Unregister-ProcessingCancellationHandler
    if ($null -ne $tempAlloc) { Remove-ProcessingTempFolder -TempResult $tempAlloc }
    foreach ($__state in $indexStates) { Resume-FolderIndexing -State $__state }
}
Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function '<Name>' -Outcome 'success' -Message "..."
```

> `$__p` / `$__state` double-underscore prefix prevents variable collision in nested loops.

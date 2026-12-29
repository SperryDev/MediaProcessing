# Dot-Sourcing Patterns

Use the `.` operator (not `&`) to load helpers — loads functions into caller's scope with no invocation overhead.

**Never `& $mod { FunctionName }` in per-file loops** — ~8.7 ms/call = ~17 min for 118k files.

## Inside the module (`src/MediaProcessing.psm1`)

```powershell
foreach ($script in $scriptFunctions) {
    $scriptPath = Join-Path $PSScriptRoot $script
    if (Test-Path $scriptPath) { . $scriptPath }
}
```

## In external scripts

```powershell
$moduleRoot = Resolve-Path (Join-Path $PSScriptRoot '..\src')
. (Join-Path $moduleRoot 'helpers\CommonFunctions.ps1')
```

## In Pester tests

```powershell
BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
}
Describe '...' {
    It '...' { InModuleScope MediaProcessing { ... } }
}
```

To test private helpers directly, dot-source the helper file in `BeforeAll` alongside the module import.

## `BatchJson.ps1` exception

**Never dot-source `BatchJson.ps1` into external scripts.** It uses `script:`-scoped state that must live in exactly one scope. If an external script needs one function from it, inline a local copy of just that function.

## Private helpers and exports

Never add private functions to `FunctionsToExport` or `Export-ModuleMember` to make them testable. Use `InModuleScope MediaProcessing {}` (with module imported before the `Describe` block) or dot-source the helper `.ps1` directly in the test.

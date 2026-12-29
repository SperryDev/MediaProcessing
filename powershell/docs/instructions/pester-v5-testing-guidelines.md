# Pester v5 Testing Guidelines

## Project-specific rules

- Place ALL code inside Pester blocks (`BeforeAll`, `Describe`, `Context`, `It`). No top-level script logic.
- `BeforeAll` variables are available to child blocks as read-only. `BeforeEach`, `It`, and `AfterEach` share scope.
- Use `-TestCases` / `-ForEach` for parameterized tests instead of duplicating `It` blocks.
- Never call `Set-ItResult -Skipped` — assert deterministically or mock the prerequisite.

## `InModuleScope` mock closure trap

Variables defined outside `InModuleScope` (e.g. in `BeforeAll`) are invisible inside mock scriptblocks unless explicitly captured:

```powershell
BeforeAll {
    $testBatch = @{ folders = @() }
    InModuleScope MediaProcessing {
        # BAD — $testBatch is $null inside here
        Mock Read-BatchJson { return $testBatch }

        # GOOD — .GetNewClosure() captures the enclosing scope
        Mock Read-BatchJson { return $testBatch }.GetNewClosure()
    }
}
```

Applies to any mock inside `InModuleScope` that references paths, batch objects, or test fixtures defined in the outer scope.

## File-sink assertions

Validate `Write-ProcessingLog` output via the file sink, not console text matching. Example pattern:

```powershell
$logPath = Join-Path $TestDrive 'processing.log'
# configure log sink to $logPath in BeforeAll
It 'emits FunctionStart' {
    $lines = Get-Content $logPath
    $lines | Should -Contain ($lines | Where-Object { $_ -match 'FunctionStart' })
}
```

## Assertions quick-ref

`-Be`, `-BeExactly`, `-Not -Be`, `-Contain`, `-BeIn`, `-HaveCount`, `-BeGreaterThan`, `-BeLessThan`, `-Match`, `-Like`, `-BeNullOrEmpty`, `-BeOfType`, `-BeTrue`, `-BeFalse`, `-Exist`, `-FileContentMatch`, `-Throw`, `-Not -Throw`

Mock assertions: `Should -Invoke CommandName -Exactly N -ParameterFilter { ... }`

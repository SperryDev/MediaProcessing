# FaceDetection.ps1 Test Coverage Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Create `tests/local/local.face-detection.tests.ps1` with full branch coverage (21 tests) for the three private functions in `src/helpers/system/FaceDetection.ps1`.

**Architecture:** All tests run inside `InModuleScope MediaProcessing` so private functions are accessible without being exported. `Get-FaceDetectionResults` tests use a temp PowerShell stub script as the fake Python executable. `Get-FaceDetectionPeople` tests mock `Get-FaceDetectionResults` at the module level so the Python subprocess is never exercised.

**Tech Stack:** Pester 5, PowerShell 7, InModuleScope, Mock with -ModuleName and -ParameterFilter, temp file stubs.

---

## Files

- **Create:** `tests/local/local.face-detection.tests.ps1`
- **Read (reference only, do not modify):**
  - `src/helpers/system/FaceDetection.ps1` — the code under test
  - `tests/helpers/TestTimeout.ps1` — timeout infrastructure (dot-sourced at top of every local test file)
  - `tests/local/local.ai-enrichment.tests.ps1` — reference for `InModuleScope` + `Mock -ModuleName` patterns

---

## Critical context before writing any code

**`FaceDetection.ps1` has three private functions (never exported):**

```powershell
# Test-FaceDetectionAvailable
param([string]$ModelPath)  # optional
# Returns $true/$false — checks Get-Command python, then Test-OnnxRuntimeAvailable

# Get-FaceDetectionResults
param([string]$ImagePath,    # mandatory
      [string]$ModelPath,    # optional
      [string]$Provider = 'auto',             # ValidateSet auto/cpu/gpu
      [double]$ConfidenceThreshold = 0.5)
# Throws if ImagePath missing; returns @() on any failure; returns parsed JSON on success
# Invokes: & $pythonCmd.Source @pythonArgs 2>&1
# where $pythonCmd = Get-Command -Name python

# Get-FaceDetectionPeople
param([string]$ImagePath, [string]$ModelPath,
      [string]$Provider = 'auto', [double]$ConfidenceThreshold = 0.5)
# Calls Get-FaceDetectionResults internally
# Returns @('Unknown Person') for 1 face
# Returns @('Unknown Person 1', ..., 'Unknown Person N') for N > 1 faces
```

**How the python invocation works (critical for stub design):**
```powershell
$pythonCmd = Get-Command -Name python -ErrorAction SilentlyContinue
# ...
$output = & $pythonCmd.Source @pythonArgs 2>&1
if ($LASTEXITCODE -ne 0) { return @() }
$json = [string]::Join('`n', $output)
return $json | ConvertFrom-Json
```
The mock must make `Get-Command -Name python` return an object whose `.Source` is a real executable path — we use a temp `.ps1` script invoked via `pwsh`.

**Module import pattern (copy exactly):**
```powershell
. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe 'local.face-detection' {
    Initialize-PesterTestHeader

    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    }

    BeforeEach { Start-PerTestTimer }
    AfterEach  { Assert-PerTestTimer }
}
```

---

## Task 1: Scaffold file and `Test-FaceDetectionAvailable` — ModelPath not found

**Files:**
- Create: `tests/local/local.face-detection.tests.ps1`

- [ ] **Step 1: Create the file with the scaffold and first test**

```powershell
. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe 'local.face-detection' {
    Initialize-PesterTestHeader

    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    }

    BeforeEach { Start-PerTestTimer }
    AfterEach  { Assert-PerTestTimer }

    # -----------------------------------------------------------------------
    Context 'Test-FaceDetectionAvailable' {
    # -----------------------------------------------------------------------

        It 'returns false when ModelPath is specified but does not exist' {
            InModuleScope MediaProcessing {
                $result = Test-FaceDetectionAvailable -ModelPath 'C:\does\not\exist\model.onnx'
                $result | Should -BeFalse
            }
        }

    } # end Context Test-FaceDetectionAvailable

} # end Describe
```

- [ ] **Step 2: Run the test to verify it passes**

```powershell
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.face-detection.tests.ps1 -Verbose"
```

Expected: 1 test, 1 passed.

- [ ] **Step 3: Commit**

```powershell
git add tests/local/local.face-detection.tests.ps1
git commit -m "test: scaffold face-detection tests, first availability check"
```

---

## Task 2: `Test-FaceDetectionAvailable` — Python-present cases

**Files:**
- Modify: `tests/local/local.face-detection.tests.ps1`

- [ ] **Step 1: Add 3 tests inside the existing `Context 'Test-FaceDetectionAvailable'` block, after the first It**

```powershell
        It 'returns true when Python is available and ModelPath is omitted' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }

                $result = Test-FaceDetectionAvailable
                $result | Should -BeTrue
            }
        }

        It 'returns true when Python is available and ModelPath exists on disk' {
            InModuleScope MediaProcessing {
                $tmpModel = Join-Path $env:TEMP "mock_model_$PID.onnx"
                New-Item -Path $tmpModel -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }

                    $result = Test-FaceDetectionAvailable -ModelPath $tmpModel
                    $result | Should -BeTrue
                }
                finally { Remove-Item -LiteralPath $tmpModel -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns true when Python is absent but Test-OnnxRuntimeAvailable returns true' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith { $null }

                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'Test-OnnxRuntimeAvailable' } `
                    -MockWith { [PSCustomObject]@{ Name = 'Test-OnnxRuntimeAvailable' } }

                Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing `
                    -MockWith { return $true }

                $result = Test-FaceDetectionAvailable
                $result | Should -BeTrue
            }
        }
```

- [ ] **Step 2: Run to verify 4 tests pass**

```powershell
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.face-detection.tests.ps1 -Verbose"
```

Expected: 4 passed.

- [ ] **Step 3: Commit**

```powershell
git add tests/local/local.face-detection.tests.ps1
git commit -m "test: add Test-FaceDetectionAvailable python-present cases"
```

---

## Task 3: `Test-FaceDetectionAvailable` — no Python, ONNX false/absent

**Files:**
- Modify: `tests/local/local.face-detection.tests.ps1`

- [ ] **Step 1: Add 2 more tests inside the same Context block**

```powershell
        It 'returns false when Python is absent and Test-OnnxRuntimeAvailable returns false' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith { $null }

                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'Test-OnnxRuntimeAvailable' } `
                    -MockWith { [PSCustomObject]@{ Name = 'Test-OnnxRuntimeAvailable' } }

                Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing `
                    -MockWith { return $false }

                $result = Test-FaceDetectionAvailable
                $result | Should -BeFalse
            }
        }

        It 'returns false when neither Python nor Test-OnnxRuntimeAvailable is available' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith { $null }

                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'Test-OnnxRuntimeAvailable' } `
                    -MockWith { $null }

                $result = Test-FaceDetectionAvailable
                $result | Should -BeFalse
            }
        }
```

- [ ] **Step 2: Run to verify 6 tests pass**

```powershell
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.face-detection.tests.ps1 -Verbose"
```

Expected: 6 passed.

- [ ] **Step 3: Commit**

```powershell
git add tests/local/local.face-detection.tests.ps1
git commit -m "test: complete Test-FaceDetectionAvailable coverage (6 cases)"
```

---

## Task 4: Python stub infrastructure + `Get-FaceDetectionResults` scaffold

**Files:**
- Modify: `tests/local/local.face-detection.tests.ps1`

The python stub is a `.ps1` script placed in `$env:TEMP` that the mock `Get-Command python` returns as `.Source`. It is invoked via `pwsh -File <stub>`. The stub reads a control file written by each test to know what JSON to emit and what exit code to return.

- [ ] **Step 1: Add `BeforeAll`/`AfterAll` for the stub and a `Context 'Get-FaceDetectionResults'` block with the throw test**

Add this Context block immediately after the closing `}` of `Context 'Test-FaceDetectionAvailable'`:

```powershell
    # -----------------------------------------------------------------------
    Context 'Get-FaceDetectionResults' {
    # -----------------------------------------------------------------------

        BeforeAll {
            # Write a stub script that reads control files to decide output/exit code
            $script:StubPath = Join-Path $env:TEMP "MockPython_FaceDetect_$PID.ps1"
            $script:StubControlJson  = Join-Path $env:TEMP "MockPython_FaceDetect_${PID}_out.json"
            $script:StubControlCode  = Join-Path $env:TEMP "MockPython_FaceDetect_${PID}_exit.txt"
            $script:StubArgsLog      = Join-Path $env:TEMP "MockPython_FaceDetect_${PID}_args.txt"

            @'
param()
# Log args for inspection
$args | Out-File -LiteralPath $env:STUB_ARGS_LOG -Encoding UTF8 -Force
$exitCode = 0
if (Test-Path -LiteralPath $env:STUB_CONTROL_CODE) {
    $exitCode = [int](Get-Content -LiteralPath $env:STUB_CONTROL_CODE -Raw).Trim()
}
if ($exitCode -eq 0 -and (Test-Path -LiteralPath $env:STUB_CONTROL_JSON)) {
    Get-Content -LiteralPath $env:STUB_CONTROL_JSON -Raw
}
exit $exitCode
'@ | Set-Content -LiteralPath $script:StubPath -Encoding UTF8

            # Helper: configure stub output for next test
            $script:SetStubOutput = {
                param([string]$Json = '', [int]$ExitCode = 0)
                if ($Json) { $Json | Set-Content -LiteralPath $script:StubControlJson -Encoding UTF8 }
                elseif (Test-Path -LiteralPath $script:StubControlJson) { Remove-Item -LiteralPath $script:StubControlJson -Force }
                "$ExitCode" | Set-Content -LiteralPath $script:StubControlCode -Encoding UTF8
                if (Test-Path -LiteralPath $script:StubArgsLog) { Remove-Item -LiteralPath $script:StubArgsLog -Force }
            }

            # Helper: mock Get-Command python → stub via pwsh
            $script:MockPython = {
                # Must be called inside InModuleScope
                $stubPath = $script:StubPath
                $argsLog  = $script:StubArgsLog
                $ctrlJson = $script:StubControlJson
                $ctrlCode = $script:StubControlCode
                $env:STUB_ARGS_LOG      = $argsLog
                $env:STUB_CONTROL_JSON  = $ctrlJson
                $env:STUB_CONTROL_CODE  = $ctrlCode

                # pwsh.exe is the real host; stub is a .ps1
                $pwshPath = (Get-Command pwsh -ErrorAction Stop).Source
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith {
                        [PSCustomObject]@{
                            Name   = 'python'
                            Source = "$using:pwshPath"
                        }
                    }.GetNewClosure()

                # The actual invocation in FaceDetection.ps1 is:
                #   & $pythonCmd.Source @pythonArgs
                # which becomes: pwsh.exe <runner.py> --input-file ...
                # We intercept by shadowing the runner path check and injecting our stub.
                # Simplest: mock Test-Path for the runner so it returns $true,
                # and mock the runner path to point to our stub.
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith ([scriptblock]::Create(@"
[PSCustomObject]@{ Name = 'python'; Source = '$pwshPath' }
"@))
            }
        }

        AfterAll {
            foreach ($f in @($script:StubPath, $script:StubControlJson, $script:StubControlCode, $script:StubArgsLog)) {
                if ($f -and (Test-Path -LiteralPath $f)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'throws when ImagePath does not exist' {
            InModuleScope MediaProcessing {
                { Get-FaceDetectionResults -ImagePath 'C:\no\such\file.jpg' } | Should -Throw -ExceptionType ([System.Exception]) -ExpectedMessage "*not found*"
            }
        }

    } # end Context Get-FaceDetectionResults
```

- [ ] **Step 2: Run to verify 7 tests pass**

```powershell
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.face-detection.tests.ps1 -Verbose"
```

Expected: 7 passed.

- [ ] **Step 3: Commit**

```powershell
git add tests/local/local.face-detection.tests.ps1
git commit -m "test: add Get-FaceDetectionResults stub infrastructure and throw test"
```

---

## Task 5: `Get-FaceDetectionResults` — no Python, no runner, non-zero exit

**Files:**
- Modify: `tests/local/local.face-detection.tests.ps1`

- [ ] **Step 1: Add 3 tests inside `Context 'Get-FaceDetectionResults'`, after the throw test**

```powershell
        It 'returns empty array when Python is not on PATH' {
            InModuleScope MediaProcessing {
                $tmpImg = Join-Path $env:TEMP "face_test_img_$PID.jpg"
                New-Item -Path $tmpImg -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { $null }

                    $result = Get-FaceDetectionResults -ImagePath $tmpImg
                    $result | Should -BeNullOrEmpty
                }
                finally { Remove-Item -LiteralPath $tmpImg -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns empty array when InferFaceTags.py runner script is not found' {
            # The runner path is computed as: Join-Path $PSScriptRoot '..\..\tools\InferFaceTags.py'
            # We mock Get-Command python to return a valid object, but mock Test-Path for the runner to $false.
            InModuleScope MediaProcessing {
                $tmpImg = Join-Path $env:TEMP "face_test_img_$PID.jpg"
                New-Item -Path $tmpImg -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }

                    # Shadow Test-Path so the runner path check returns $false.
                    # FaceDetection.ps1 uses Test-Path -LiteralPath $runner.
                    # We match on the runner filename.
                    Mock -CommandName Test-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $LiteralPath -like '*InferFaceTags.py' } `
                        -MockWith { $false }

                    # The image-existence check runs first (also Test-Path) — allow it through
                    # by not filtering on it (the ParameterFilter above only matches the runner path).

                    $result = Get-FaceDetectionResults -ImagePath $tmpImg
                    $result | Should -BeNullOrEmpty
                }
                finally { Remove-Item -LiteralPath $tmpImg -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns empty array when Python exits non-zero' {
            InModuleScope MediaProcessing {
                $tmpImg = Join-Path $env:TEMP "face_test_img_$PID.jpg"
                New-Item -Path $tmpImg -ItemType File -Force | Out-Null

                & $script:SetStubOutput -ExitCode 1

                try {
                    $pwshPath = (Get-Command pwsh -ErrorAction Stop).Source
                    $stubPath = $script:StubPath
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith ([scriptblock]::Create("[PSCustomObject]@{ Name='python'; Source='$pwshPath' }"))

                    Mock -CommandName Test-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $LiteralPath -like '*InferFaceTags.py' } `
                        -MockWith { $true }

                    # Redirect the runner path to our stub by mocking Join-Path for the runner
                    Mock -CommandName Join-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $ChildPath -eq '..\..\tools\InferFaceTags.py' } `
                        -MockWith { $stubPath }

                    $result = Get-FaceDetectionResults -ImagePath $tmpImg
                    $result | Should -BeNullOrEmpty
                }
                finally { Remove-Item -LiteralPath $tmpImg -Force -ErrorAction SilentlyContinue }
            }
        }
```

- [ ] **Step 2: Run to verify 10 tests pass**

```powershell
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.face-detection.tests.ps1 -Verbose"
```

Expected: 10 passed.

- [ ] **Step 3: Commit**

```powershell
git add tests/local/local.face-detection.tests.ps1
git commit -m "test: add Get-FaceDetectionResults no-python/no-runner/non-zero-exit cases"
```

---

## Task 6: `Get-FaceDetectionResults` — success path and arg forwarding

**Files:**
- Modify: `tests/local/local.face-detection.tests.ps1`

The shared mock helper for "python present + runner redirected to stub" is a scriptblock defined in the Context `BeforeAll`. Each test calls it inside `InModuleScope` after setting stub output.

- [ ] **Step 1: Add a `BeforeEach` helper scriptblock to the Context `BeforeAll` (insert before the closing `}`)**

Add this inside the existing `Context 'Get-FaceDetectionResults' > BeforeAll` block, at the end:

```powershell
            # Full python+runner mock — call inside InModuleScope after SetStubOutput
            $script:ApplyFullPythonMock = {
                $pwshPath = (Get-Command pwsh -ErrorAction Stop).Source
                $stubPath = $script:StubPath
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith ([scriptblock]::Create("[PSCustomObject]@{ Name='python'; Source='$pwshPath' }"))
                Mock -CommandName Test-Path -ModuleName MediaProcessing `
                    -ParameterFilter { $LiteralPath -like '*InferFaceTags.py' } `
                    -MockWith { $true }
                Mock -CommandName Join-Path -ModuleName MediaProcessing `
                    -ParameterFilter { $ChildPath -eq '..\..\tools\InferFaceTags.py' } `
                    -MockWith { $stubPath }
            }
```

- [ ] **Step 2: Add 4 success/arg tests inside the Context block**

```powershell
        It 'returns parsed objects when Python exits 0 with valid JSON' {
            InModuleScope MediaProcessing {
                $tmpImg = Join-Path $env:TEMP "face_test_img_$PID.jpg"
                New-Item -Path $tmpImg -ItemType File -Force | Out-Null
                & $script:SetStubOutput -Json '[{"path":"placeholder","faceCount":2}]' -ExitCode 0
                & $script:ApplyFullPythonMock
                try {
                    $result = Get-FaceDetectionResults -ImagePath $tmpImg
                    $result | Should -Not -BeNullOrEmpty
                    $result[0].faceCount | Should -Be 2
                }
                finally { Remove-Item -LiteralPath $tmpImg -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'includes --model-path in args when ModelPath is provided' {
            InModuleScope MediaProcessing {
                $tmpImg   = Join-Path $env:TEMP "face_test_img_$PID.jpg"
                $tmpModel = Join-Path $env:TEMP "face_test_model_$PID.onnx"
                New-Item -Path $tmpImg   -ItemType File -Force | Out-Null
                New-Item -Path $tmpModel -ItemType File -Force | Out-Null
                & $script:SetStubOutput -Json '[]' -ExitCode 0
                & $script:ApplyFullPythonMock
                try {
                    Get-FaceDetectionResults -ImagePath $tmpImg -ModelPath $tmpModel | Out-Null
                    $argsLog = $script:StubArgsLog
                    $logged  = if (Test-Path -LiteralPath $argsLog) { Get-Content -LiteralPath $argsLog -Raw } else { '' }
                    $logged | Should -Match '--model-path'
                    $logged | Should -Match [regex]::Escape($tmpModel)
                }
                finally {
                    Remove-Item -LiteralPath $tmpImg   -Force -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath $tmpModel -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'forwards Provider and ConfidenceThreshold to the python args' {
            InModuleScope MediaProcessing {
                $tmpImg = Join-Path $env:TEMP "face_test_img_$PID.jpg"
                New-Item -Path $tmpImg -ItemType File -Force | Out-Null
                & $script:SetStubOutput -Json '[]' -ExitCode 0
                & $script:ApplyFullPythonMock
                try {
                    Get-FaceDetectionResults -ImagePath $tmpImg -Provider 'gpu' -ConfidenceThreshold 0.7 | Out-Null
                    $argsLog = $script:StubArgsLog
                    $logged  = if (Test-Path -LiteralPath $argsLog) { Get-Content -LiteralPath $argsLog -Raw } else { '' }
                    $logged | Should -Match '--provider'
                    $logged | Should -Match 'gpu'
                    $logged | Should -Match '--confidence-threshold'
                    $logged | Should -Match '0\.7'
                }
                finally { Remove-Item -LiteralPath $tmpImg -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns empty array and does not throw when an exception occurs' {
            InModuleScope MediaProcessing {
                $tmpImg = Join-Path $env:TEMP "face_test_img_$PID.jpg"
                New-Item -Path $tmpImg -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }

                    Mock -CommandName Test-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $LiteralPath -like '*InferFaceTags.py' } `
                        -MockWith { $true }

                    Mock -CommandName Join-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $ChildPath -eq '..\..\tools\InferFaceTags.py' } `
                        -MockWith { throw 'Simulated exception from Join-Path' }

                    $result = { Get-FaceDetectionResults -ImagePath $tmpImg } | Should -Not -Throw
                    $result | Should -BeNullOrEmpty
                }
                finally { Remove-Item -LiteralPath $tmpImg -Force -ErrorAction SilentlyContinue }
            }
        }
```

- [ ] **Step 3: Run to verify 14 tests pass**

```powershell
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.face-detection.tests.ps1 -Verbose"
```

Expected: 14 passed.

- [ ] **Step 4: Commit**

```powershell
git add tests/local/local.face-detection.tests.ps1
git commit -m "test: add Get-FaceDetectionResults success and arg-forwarding cases"
```

---

## Task 7: `Get-FaceDetectionPeople` — all 7 cases

**Files:**
- Modify: `tests/local/local.face-detection.tests.ps1`

All tests here mock `Get-FaceDetectionResults` at the module level. No python stub needed.

- [ ] **Step 1: Add `Context 'Get-FaceDetectionPeople'` block after the closing `}` of `Context 'Get-FaceDetectionResults'`**

```powershell
    # -----------------------------------------------------------------------
    Context 'Get-FaceDetectionPeople' {
    # -----------------------------------------------------------------------

        BeforeAll {
            # All tests in this context create a real temp image file
            # so the existence check in Get-FaceDetectionResults passes,
            # but Get-FaceDetectionResults itself is mocked.
            $script:PeopleTestImg = Join-Path $env:TEMP "face_people_test_$PID.jpg"
            New-Item -Path $script:PeopleTestImg -ItemType File -Force | Out-Null
        }

        AfterAll {
            if (Test-Path -LiteralPath $script:PeopleTestImg) {
                Remove-Item -LiteralPath $script:PeopleTestImg -Force -ErrorAction SilentlyContinue
            }
        }

        It 'returns empty array when Get-FaceDetectionResults returns empty' {
            InModuleScope MediaProcessing -ArgumentList $script:PeopleTestImg {
                param($img)
                Mock -CommandName Get-FaceDetectionResults -ModuleName MediaProcessing -MockWith { return @() }
                $result = Get-FaceDetectionPeople -ImagePath $img
                $result | Should -BeNullOrEmpty
            }
        }

        It 'returns empty array when no result record matches ImagePath' {
            InModuleScope MediaProcessing -ArgumentList $script:PeopleTestImg {
                param($img)
                Mock -CommandName Get-FaceDetectionResults -ModuleName MediaProcessing -MockWith {
                    return @([PSCustomObject]@{ path = 'C:\other\image.jpg'; faceCount = 3 })
                }
                $result = Get-FaceDetectionPeople -ImagePath $img
                $result | Should -BeNullOrEmpty
            }
        }

        It 'returns empty array when matching record lacks faceCount property' {
            InModuleScope MediaProcessing -ArgumentList $script:PeopleTestImg {
                param($img)
                Mock -CommandName Get-FaceDetectionResults -ModuleName MediaProcessing -MockWith {
                    return @([PSCustomObject]@{ path = $img })  # no faceCount
                }
                $result = Get-FaceDetectionPeople -ImagePath $img
                $result | Should -BeNullOrEmpty
            }
        }

        It 'returns empty array when faceCount is 0' {
            InModuleScope MediaProcessing -ArgumentList $script:PeopleTestImg {
                param($img)
                Mock -CommandName Get-FaceDetectionResults -ModuleName MediaProcessing -MockWith {
                    return @([PSCustomObject]@{ path = $img; faceCount = 0 })
                }
                $result = Get-FaceDetectionPeople -ImagePath $img
                $result | Should -BeNullOrEmpty
            }
        }

        It 'returns @("Unknown Person") when faceCount is 1' {
            InModuleScope MediaProcessing -ArgumentList $script:PeopleTestImg {
                param($img)
                Mock -CommandName Get-FaceDetectionResults -ModuleName MediaProcessing -MockWith {
                    return @([PSCustomObject]@{ path = $img; faceCount = 1 })
                }
                $result = Get-FaceDetectionPeople -ImagePath $img
                $result | Should -HaveCount 1
                $result[0] | Should -Be 'Unknown Person'
            }
        }

        It 'returns @("Unknown Person 1","Unknown Person 2") when faceCount is 2' {
            InModuleScope MediaProcessing -ArgumentList $script:PeopleTestImg {
                param($img)
                Mock -CommandName Get-FaceDetectionResults -ModuleName MediaProcessing -MockWith {
                    return @([PSCustomObject]@{ path = $img; faceCount = 2 })
                }
                $result = Get-FaceDetectionPeople -ImagePath $img
                $result | Should -HaveCount 2
                $result[0] | Should -Be 'Unknown Person 1'
                $result[1] | Should -Be 'Unknown Person 2'
            }
        }

        It 'returns 5-element array in correct order when faceCount is 5' {
            InModuleScope MediaProcessing -ArgumentList $script:PeopleTestImg {
                param($img)
                Mock -CommandName Get-FaceDetectionResults -ModuleName MediaProcessing -MockWith {
                    return @([PSCustomObject]@{ path = $img; faceCount = 5 })
                }
                $result = Get-FaceDetectionPeople -ImagePath $img
                $result | Should -HaveCount 5
                $result[0] | Should -Be 'Unknown Person 1'
                $result[2] | Should -Be 'Unknown Person 3'
                $result[4] | Should -Be 'Unknown Person 5'
            }
        }

    } # end Context Get-FaceDetectionPeople
```

- [ ] **Step 2: Run to verify all 21 tests pass**

```powershell
pwsh -NoProfile -Command "Invoke-Pester -Script tests\local\local.face-detection.tests.ps1 -Verbose"
```

Expected: 21 passed, 0 failed.

- [ ] **Step 3: Commit**

```powershell
git add tests/local/local.face-detection.tests.ps1
git commit -m "test: add all Get-FaceDetectionPeople cases (21 tests total)"
```

---

## Task 8: Full CI pass

- [ ] **Step 1: Run full CI**

```powershell
pwsh -NoProfile -File .\ci\run-tests.ps1
```

Expected: all tests pass, no regressions in other test files.

- [ ] **Step 2: If any failures, investigate and fix before marking done**

Check which test file failed, read the error, fix in the relevant file.

- [ ] **Step 3: Final commit if any fixes were needed**

```powershell
git add -A
git commit -m "test: fix CI regressions after face-detection test addition"
```

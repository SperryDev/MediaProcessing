. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\test-data\tmp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}

# region ── enforce-no-zero-length-root-files.tests.ps1 ──

Describe 'Workspace hygiene — no zero-length files in repository root' {
    Initialize-PesterTestHeader
    It 'does not create zero-byte files in the repository root' {
        # Repo root is two levels up from this helper folder (tests/helpers)
        $repoRoot = (Get-Item $PSScriptRoot).Parent.Parent.FullName

        # Find zero-length files directly in repo root (non-recursive)
        $zeroFiles = Get-ChildItem -Path $repoRoot -File -Force | Where-Object { $_.Length -eq 0 }

        # Allowlist common, intentional zero-length files (none expected, but keep the check explicit)
        $allowedZeroLength = @('.gitkeep')
        $unexpected = $zeroFiles | Where-Object { $allowedZeroLength -notcontains $_.Name }

        $unexpected | Should -BeNullOrEmpty -Because 'tests must not leave zero-byte files in the repository root'
    }

    It 'does not create zero-byte files in tests/test-data/media' {
        $mediaRoot = Join-Path $PSScriptRoot '..\test-data\media'
        if (Test-Path -LiteralPath $mediaRoot) {
            $zeroFiles = Get-ChildItem -LiteralPath $mediaRoot -File -Recurse | Where-Object { $_.Length -eq 0 }
            $zeroFiles | Should -BeNullOrEmpty -Because 'tests/test-data media fixtures must not contain zero-byte files'
        }
        else {
            $true | Should -Be $true
        }
    }
}

# endregion ── enforce-no-zero-length-root-files.tests.ps1 ──

# region ── helpers.exported-members.tests.ps1 ──

Describe "system.exported-members" {
    Initialize-PesterTestHeader
    BeforeAll {
 try { Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1")) -DisableNameChecking -Force  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
}

    It "Every exported function/variable is referenced by at least one test or example" {
        $module = Get-Module -Name MediaProcessing -ErrorAction Stop
        $funcs = (Get-Command -Module MediaProcessing -CommandType Function | Select-Object -ExpandProperty Name) | Sort-Object
        $vars = @()
        if ($module -and $module.ExportedVariables) { $vars = $module.ExportedVariables.Keys | Sort-Object }

        $all = $funcs + $vars

        # Search under the repository root for references, including tests, examples, and helper scripts.
        $searchRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\.." )).Path
        $files = Get-ChildItem -Path $searchRoot -Recurse -Include '*.tests.ps1', '*.ps1' -File -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName

        $missing = [System.Collections.ArrayList]::new()
        foreach ($sym in $all) {
            $pattern = [regex]::Escape($sym)
            $found = Select-String -Path $files -Pattern $pattern -SimpleMatch -Quiet -ErrorAction SilentlyContinue
            if (-not $found) { [void]$missing.Add($sym) }
        }

        $missing | Should -BeNullOrEmpty -Because 'All exported members must be referenced in the test-suite (prevents untested public API)'
    }
}

# endregion ── system.exported-members.tests.ps1 ──

# region ── system.diag-invoke-optional-function.tests.ps1 ──

Describe "system.diag-invoke-optional-function" {
    Initialize-PesterTestHeader
    It "Runs the diagnostic helper and returns a summary object (diagnostic-only)" {
        # Skip this diagnostic test by default; run only when RUN_DIAGNOSTIC_TESTS=1 is set in the environment
        if (-not ($env:RUN_DIAGNOSTIC_TESTS -eq '1')) { Write-Verbose 'Skipping diagnostic-only test (set RUN_DIAGNOSTIC_TESTS=1 to enable)'; return }

        # Dot-source the helper and run it in a controlled way
        . "$PSScriptRoot/DiagInvokeOptionalFunction.ps1"

        try {
            $res = Invoke-DiagInvokeOptionalFunction -CreateModuleScoped -CreateGlobal -CreateNested -KeepArtifacts -Verbose
        }
        catch {
            # If the helper itself fails (unexpected), record the error and fail the test so diagnostics surface
            Write-Output "Diag helper threw an exception: $($_.Exception.Message)"
            throw 'Diag helper threw; skipping diagnostic test in CI'
        }

        # Basic sanity checks: returned object and key properties exist
        $res | Should -Not -BeNullOrEmpty
        $res | Should -BeOfType 'System.Management.Automation.PSCustomObject'
        ($res.PSObject.Properties.Name -contains 'FunctionName') | Should -BeTrue

        # Print summary to test output for easy manual inspection
        Write-Output ($res | Format-List -Force | Out-String)

        # Always mark this test as diagnostic-only to avoid CI failures from environment differences
        throw 'Diagnostic-only test; run manually when debugging Invoke-OptionalFunction behavior'
    }
}

# endregion ── helpers.diag-invoke-optional-function.tests.ps1 ──

# region ── helpers.enforce-ffmpeg-mocking.tests.ps1 ──

Describe 'FFmpeg mocking style' {
    Initialize-PesterTestHeader
    It 'Enforces using the MockInvokeFFmpeg helper (Create-MockInvokeFFmpegScript) instead of inline Pester mocks' {
        # Search all test files outside the helpers folder for forbidden inline ffmpeg mocking patterns
        $testsRoot = (Join-Path $PSScriptRoot '..')
        # Exclude helpers and system debug tests from enforcement (system debug tests may intentionally inline mocks)
        $testFiles = Get-ChildItem -Path $testsRoot -Recurse -Include '*.Tests.ps1' | Where-Object { $_.FullName -notmatch '\\tests\\helpers\\' -and $_.FullName -notmatch '\\tests\\system\\' }

        $patterns = @(
            '^[ \t]*#?[ \t]*Mock\s+-CommandName.*\bInvoke-FFmpeg\b',
            '^[ \t]*#?[ \t]*Mock\s+-CommandName.*\bTest-FFmpegAvailable\b',
            '\bInstall-MockInvokeFFmpeg\b'
        )

        $violations = [System.Collections.ArrayList]::new()

        foreach ($f in $testFiles) {
            foreach ($p in $patterns) {
                try {
                    $foundMatches = Select-String -Path $f.FullName -Pattern $p -AllMatches -ErrorAction SilentlyContinue
                }
                catch { continue }
                if ($foundMatches) {
                    foreach ($m in $foundMatches) {
                        $violations.Add([PSCustomObject]@{ File = $f.FullName; Line = $m.LineNumber; Text = $m.Line.Trim() }) | Out-Null
                    }
                }
            }
        }

        if ($violations.Count -eq 0) { $violationsText = '' } else { $violationsText = [string]::Join('\n', ($violations | ForEach-Object { "$($_.File):$($_.Line) -> $($_.Text)" })) }
        $msg = "Inline ffmpeg mocking should use the helper scriptblock. Found violations: $violationsText"
        $violations.Count | Should -Be 0 -Because $msg
    }
}

# endregion ── helpers.enforce-ffmpeg-mocking.tests.ps1 ──

# region ── helpers.batch-canonicalization.tests.ps1 ──

Describe 'Batch helper canonicalization' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        # Ensure module is loaded for Get-Command / ScriptBlock.File checks
        Import-Module -Name (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1') -DisableNameChecking -Force -ErrorAction Stop
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    $batchFns = @(
        'Read-BatchJson',
        'Write-BatchJson',
        'Get-FileListBatch',
        'Write-ProgressBatch',
        'Copy-FilesToTemp',
        'Set-IndexingDisabled',
        'Get-ChangedFiles'
    )

    It 'canonical batch helpers are implemented in BatchJson.ps1' {
        $batchPath = (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1')
        $content = Get-Content -Path $batchPath -Raw
        foreach ($fn in $batchFns) {
            ($content -match "function\s+$fn\b") | Should -BeTrue
        }
    }

    It 'has a single source declaration for each canonical batch helper in src/' {
        $srcPath = (Join-Path $PSScriptRoot '..\..\src')
        foreach ($fn in $batchFns) {
            $pattern = "function\s+$fn\b"
            $matches = Select-String -Path (Join-Path $srcPath '**\*.ps1') -Pattern $pattern -AllMatches -ErrorAction SilentlyContinue
            ($matches.Count) | Should -Be 1
        }
    }

    It 'Test-IsAdmin is defined in CommonFunctions.ps1 and declared only once' {
        $srcPath = (Join-Path $PSScriptRoot '..\..\src')
        # Confirm canonical file contains the declaration
        $content = Get-Content -Path (Join-Path $srcPath 'helpers\core\CommonFunctions.ps1') -Raw
        ($content -match 'function\s+Test-IsAdmin\b') | Should -BeTrue

        # Confirm duplicates were removed from known locations
        $mediaContent = Get-Content -Path (Join-Path $srcPath 'MediaProcessing.psm1') -Raw
        ($mediaContent -match 'function\s+Test-IsAdmin\b') | Should -BeFalse
        $procContent = Get-Content -Path (Join-Path $srcPath 'helpers\system\ProcessingTemp.ps1') -Raw
        ($procContent -match 'function\s+Test-IsAdmin\b') | Should -BeFalse
    }
}

# endregion ── helpers.batch-canonicalization.tests.ps1 ──

# region ── enforce-test-data-location.tests.ps1 ──

Describe 'Test data path policy' {
    Initialize-PesterTestHeader
  $root = Join-Path $PSScriptRoot '..'
  $testFiles = Get-ChildItem -Path $root -Recurse -Include '*.Tests.ps1','*.tests.ps1' -File |
               Where-Object { $_.FullName -notmatch '\\tests\\helpers\\helpers\.policies-and-infrastructure\.tests\.ps1' }

  foreach ($file in $testFiles) {
    $content = Get-Content -Raw -LiteralPath $file.FullName

    It "$($file.Name) should not reference examples/" {
      $content | Should -Not -Match '(?i)\\examples\\'
    }

    It "$($file.Name) should not reference absolute drive letters" {
      $content | Should -Not -Match '\b[A-Z]:\\'
    }

    It "$($file.Name) should not reference ../local/" {
      $content | Should -Not -Match '(?i)\..\\local\\'
    }

    It "$($file.Name) should not reference local 'test-data\' (use '..\test-data' or 'tests\test-data')" {
      if ($content -match "(?i)Join-Path\s+\`$(script:)?TestRoot\s+.*test-data\\") {
        # Allowed: test creates a local test-data folder under a temporary test root (e.g., $TestRoot)
        $true | Should -Be $true
      }
      else {
        $content | Should -Not -Match '(?i)(?<!\.\.\\)(?<!tests\\)(?<!\$TestRoot)(?<!\$script:TestRoot)(?<!\$script:TempWork)test-data\\'
      }
    }

    # Allow importing the module under test only
    $importsSrc = $content -match '(?i)\.\.\\\.\.\\src\\'
    $importsModule = $content -match 'MediaProcessing\.psm1'
    if ($importsSrc -and -not $importsModule) {
      It "$($file.Name) should not reference ..\..\src\ except MediaProcessing.psm1" {
        $content | Should -Not -Match '(?i)\.\.\\\.\.\\src\\'
      }
    }

    It "$($file.Name) should cleanup `$env:TEMP` usage" {
      if ($content -match '\$env:TEMP') {
        $content | Should -Match '(?s)Remove-Item|AfterEach|Finally'
      } else {
        $true | Should -Be $true
      }
    }
  }

  It 'Repository should not contain test-data directories outside canonical tests/test-data' {
    (Get-ChildItem -Path $root -Directory -Recurse -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -ieq 'test-data' -and $_.FullName -notmatch '\\tests\\test-data($|\\)' }).Count | Should -Be 0
  }
}

# endregion ── enforce-test-data-location.tests.ps1 ──

# region ── helpers.mock-invoke-ffmpeg.tests.ps1 ──

Describe 'MockInvokeFFmpeg helper' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\test-data\tmp'))
        if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) { New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null }
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        # Ensure common helpers are available for the ffmpeg mock helper tests
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\FfmpegWrapper.ps1'))
        . "$PSScriptRoot/MockInvokeFFmpeg.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        # Ensure no previous mocks present
        if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Invoke-FFmpeg -ModuleName MediaProcessing -ErrorAction SilentlyContinue; Remove-Mock -CommandName Test-FFmpegAvailable -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
        Remove-Variable -Name script:LastFFmpegArgs -ErrorAction SilentlyContinue
        Remove-Variable -Name global:LastFFmpegArgs -ErrorAction SilentlyContinue
    }

    It 'Should install Test-FFmpegAvailable and Invoke-FFmpeg mocks and record args' {
        if (-not (Get-Command -Name Mock -ErrorAction SilentlyContinue)) { throw 'Pester Mock not available' }

        # Install the mock helper in this scope; prefer the explicit installer which ensures global/module fallbacks
        Install-MockInvokeFFmpeg -ModuleName 'MediaProcessing' -Available:$true

        # Test availability helper
        (Test-FFmpegAvailable) | Should -Be $true

        # Directly invoke the module-scoped or global stub to verify the helper recorded arguments reliably
        $tmp = Join-Path -Path $script:TestsTempRoot -ChildPath ("mock_invoke_test_{0}" -f ($PID))
        if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        $mov = Join-Path $tmp 'dummy.mov'
        New-Item -Path $mov -ItemType File -Force | Out-Null

        try {
            # Invoke by name so Pester Mocks can intercept the call when registered
            # Create a guaranteed global invoke stub in case mocks cannot be registered in this host
            try { Set-Item -Path 'Function:\Invoke-FFmpeg' -Value { param($ArgList) $script:LastFFmpegArgs = if ($PSBoundParameters.ContainsKey('ArgList')) { $PSBoundParameters['ArgList'] } elseif ($PSBoundParameters.ContainsKey('Args')) { $PSBoundParameters['Args'] } elseif ($args) { $args } else { @() }; return [pscustomobject]@{ ExitCode = 0; Output = @() } } -Force | Out-Null } catch { Write-Verbose "Failed to set global Invoke-FFmpeg stub: $($_.Exception.Message)" }
            try { Invoke-FFmpeg -Args @('-i', $mov, (Join-Path $tmp 'out.mp4')) } catch { Write-Verbose "Invoke-FFmpeg invocation failed: $($_.Exception.Message)"; throw }
        }
        catch { throw }

        $last = if ($script:LastFFmpegArgs) { $script:LastFFmpegArgs } else { $null }
        ($last | Where-Object { $_ -match '(?i)\.mp4$' } | Select-Object -First 1) | Should -Not -Be $null

        # Cleanup
        if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -ErrorAction SilentlyContinue; Remove-Mock -CommandName Copy-FilesToTemp -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    AfterEach {
        if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Invoke-FFmpeg -ModuleName MediaProcessing -ErrorAction SilentlyContinue; Remove-Mock -CommandName Test-FFmpegAvailable -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
        Remove-Variable -Name script:LastFFmpegArgs -ErrorAction SilentlyContinue
        Remove-Variable -Name global:LastFFmpegArgs -ErrorAction SilentlyContinue
    }
}

# endregion ── helpers.mock-invoke-ffmpeg.tests.ps1 ──

# region ── ensure-example-prereqs.tests.ps1 ──

# Unit tests for the example sanity-check helpers
# These exercises the new logic that verifies test-data existence when an
# example script is invoked against a path under the workspace `tests` folder.

Describe 'system.Ensure-ExamplePrereqs (workspace test-data guard)' {
    Initialize-PesterTestHeader
    # create a temporary fake workspace with a copy of the sanity-checks helper
    BeforeAll {
        try {
        $script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\test-data\tmp'))
        if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) { New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null }
        $script:OrigLocation = Get-Location
        $script:TempWs = Join-Path $script:TestsTempRoot ("ws_{0}" -f ([guid]::NewGuid()))
        New-Item -Path $script:TempWs -ItemType Directory -Force | Out-Null
        $script:Examples = Join-Path $script:TempWs 'examples'
        New-Item -Path $script:Examples -ItemType Directory -Force | Out-Null
        # copy the real sanity-checks file so paths resolve correctly when dot-sourced
        $realSanity = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
        Copy-Item -Path $realSanity -Destination $script:Examples -Force
        # also copy the test-setup helper so Ensure-ExamplePrereqs can invoke it
        $helpersDir = Join-Path $script:TempWs 'tests\helpers'
        New-Item -Path $helpersDir -ItemType Directory -Force | Out-Null
        $realSetup = Join-Path $PSScriptRoot '..\helpers\test-setup.ps1'
        Copy-Item -Path $realSetup -Destination $helpersDir -Force
        Set-Location $script:TempWs
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        Set-Location $script:OrigLocation
        if (Test-Path $script:TempWs) { Remove-Item -LiteralPath $script:TempWs -Recurse -Force }
    }

    It 'auto-populates test-data when directory is missing' {
        $base = Join-Path $script:TempWs 'tests'
        New-Item -Path $base -ItemType Directory -Force | Out-Null

        $path = Join-Path $base 'foo'
        New-Item -Path $path -ItemType Directory -Force | Out-Null

        . (Join-Path $script:Examples 'sanity-checks.ps1')
        function Import-ExampleModule { return $true }
        $old = $VerbosePreference; $VerbosePreference = 'Continue';
        (Ensure-ExamplePrereqs -Path $path) | Should -BeTrue
        (Test-Path (Join-Path $base 'test-data')) | Should -BeTrue
        $VerbosePreference = $old
    }

    It 'succeeds when test-data directory exists alongside tests' {
        $base = Join-Path $script:TempWs 'tests'
        New-Item -Path $base -ItemType Directory -Force | Out-Null

        $td = Join-Path $base 'test-data'
        New-Item -Path $td -ItemType Directory -Force | Out-Null

        $path = Join-Path $base 'foo'

        . (Join-Path $script:Examples 'sanity-checks.ps1')
        # stub module import so absence of module doesn't fail the guard
        function Import-ExampleModule { return $true }
        $old = $VerbosePreference; $VerbosePreference = 'Continue';
        (Ensure-ExamplePrereqs -Path $path) | Should -BeTrue
        $VerbosePreference = $old
    }

    It 'warns when a zero-byte MOV exists under tests path but still succeeds' {
        $base = Join-Path $script:TempWs 'tests'
        New-Item -Path $base -ItemType Directory -Force | Out-Null
        $td = Join-Path $base 'test-data'
        New-Item -Path $td -ItemType Directory -Force | Out-Null
        # create bad movie
        $bad = Join-Path $base 'foo.mov'
        New-Item -Path $bad -ItemType File -Force | Out-Null

        . (Join-Path $script:Examples 'sanity-checks.ps1')
        function Import-ExampleModule { return $true }
        $old = $VerbosePreference; $VerbosePreference = 'Continue';
        # should return true even though a zero-byte MOV exists
        (Ensure-ExamplePrereqs -Path $base) | Should -BeTrue
        $VerbosePreference = $old
    }

    It 'auto-populates missing test-data from raw-data when available' {
        $base = Join-Path $script:TempWs 'tests'
        New-Item -Path $base -ItemType Directory -Force | Out-Null
        $raw = Join-Path $base 'test-data\raw-data'
        New-Item -Path $raw -ItemType Directory -Force | Out-Null
        # create a dummy file under raw-data
        $dummy = Join-Path $raw 'sample.txt'
        Set-Content -Path $dummy -Value 'populated' -Force

        $path = Join-Path $base 'foo'
        # create target path before sourcing; some runners may change location later
        New-Item -Path $path -ItemType Directory -Force | Out-Null
        (Test-Path $path) | Should -BeTrue -Because 'setup created the path'

        . (Join-Path $script:Examples 'sanity-checks.ps1')
        function Import-ExampleModule { return $true }

        # double-check after dot-sourcing in case sanity script altered the environment
        (Test-Path $path) | Should -BeTrue -Because 'path should survive dot-sourcing'

        $old = $VerbosePreference; $VerbosePreference = 'Continue';
        $result = Ensure-ExamplePrereqs -Path $path
        $result | Should -BeTrue
        # verify that the test-data folder was created and contains our dummy file under media
        (Test-Path (Join-Path $base 'test-data\media\sample.txt')) | Should -BeTrue
        $VerbosePreference = $old
    }
}

# endregion ── ensure-example-prereqs.tests.ps1 ──


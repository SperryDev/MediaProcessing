<#
Quick check: ensure tests only use fixtures under tests/test-data (with a few allowed exceptions).
Exits 0 on success, 1 on violations.
#>

param()

$RepoRoot = (Get-Location).Path
$testFiles = Get-ChildItem -Path (Join-Path $RepoRoot 'tests') -Recurse -Include '*.Tests.ps1', '*.tests.ps1' -File -ErrorAction SilentlyContinue

$violations = [System.Collections.ArrayList]::new()

foreach ($f in $testFiles) {
  # Skip the enforcement test itself and the ensure-example-prereqs helper (which intentionally references examples/)
  if ($f.Name -eq 'enforce-test-data-location.tests.ps1') { continue }
  if ($f.Name -eq 'ensure-example-prereqs.tests.ps1') { continue }
  if ($f.Name -match 'policies-and-infrastructure\.tests\.ps1$') { continue }
  # Skip machine-specific integration tests that reference real hardware paths by design
  if ($f.Name -eq 'example.Repair-SnapchatMetadata.downloaded.tests.ps1') { continue }
  $text = Get-Content -Raw -LiteralPath $f.FullName -ErrorAction SilentlyContinue

  # Check for absolute drive paths, but exclude:
  #   - regex patterns like '[A-Z]:\' or 'R:\*' in mocks/patterns
  #   - R: (RAM disk) references
  #   - paths that appear only inside string literals (clearly fake test data or error-case strings)
  $hasAbsPath = ($text -match '\b[A-Z]:\\' -or $text -match '\b[A-Z]:/')
  $hasMockExemption = ($text -match "Mock.*-like '[A-Z]:" -or $text -match 'Mock.*-match.*\[A-Z\]:' -or $text -match '(''|")R:' -or $text -match "'R:[^']*'")
  # Exempt if all [A-Z]:\ occurrences are inside single-quoted string literals (immediately preceded by ').
  # Use \b to require a word boundary (excludes e.g. 'Function:\' where the letter is mid-word).
  $hasUnquotedAbsPath = $text -match "\b(?<!['])[A-Z]:\\"
  if ($hasAbsPath -and -not $hasMockExemption -and $hasUnquotedAbsPath) {
    $violations.Add("$($f.FullName): contains absolute drive path") | Out-Null
  }

  # Flag references to the top-level `examples` folder, but allow:
  #   - `test-data\examples` (staged fixtures)
  #   - references to example script files (*_example.ps1, sanity-checks.ps1) — integration tests invoke these directly
  if ($text -match '(?i)(?<!test-data)\\examples\\' -and -not ($text -match '(?i)\\examples\\[^\\]+_example\.ps1' -or $text -match '(?i)\\examples\\sanity-checks\.ps1')) {
    $violations.Add("$($f.FullName): references examples/ (use tests/test-data instead)") | Out-Null
  }

  if ($text -match '(?i)\.\.\\local\\') {
    $violations.Add("$($f.FullName): references ../local/") | Out-Null
  }

  # Disallow src/ references except the exact allowed module import
  if (($text -match '(?i)\.\.\\\.\.\\src\\') -and -not ($text -match 'MediaProcessing\.psm1')) {
    $violations.Add("$($f.FullName): references ..\\..\\src\\ (only MediaProcessing.psm1 import is allowed)") | Out-Null
  }

  # $env:TEMP usage must include cleanup (simple heuristic)
  if ($text -match '\$env:TEMP' -and -not ($text -match '(?i)Remove-Item|Remove-Item.*-Recurse|AfterEach|Finally')) {
    $violations.Add("$($f.FullName): uses `$env:TEMP` but no obvious cleanup found") | Out-Null
  }

  # Allow creation of a test-data folder under a temp test root variable (e.g., $TestRoot, $script:TestRoot, $script:TempWs)
  $skipLocalTestData = $false
  if ($text -match "(?i)Join-Path\s+\`$(script:)?(TestRoot|TempWs)\s+.*test-data\\") { $skipLocalTestData = $true }

  # Disallow local references to `test-data\` unless prefixed with `..\` or `tests\` or created under a temporary test root like `$TestRoot`
  if (-not $skipLocalTestData -and ($text -match '(?i)(?<!\..\\)(?<!tests\\)(?<!\$TestRoot)(?<!\$script:TestRoot)(?<!\$script:TempWork)test-data\\')) {
    $violations.Add("$($f.FullName): references local 'test-data\\' (use '..\\test-data' or 'tests\\test-data', or create test-data under a temp root variable like `$TestRoot)") | Out-Null
  }
}

# Detect repository directories named 'test-data' that are not under 'tests\test-data'
$repoTestDataDirs = Get-ChildItem -Path $RepoRoot -Directory -Recurse -ErrorAction SilentlyContinue |
Where-Object { $_.Name -ieq 'test-data' -and $_.FullName -notmatch '\\tests\\test-data($|\\)' }
foreach ($d in $repoTestDataDirs) {
  $violations.Add("Directory violation: $($d.FullName): 'test-data' directory outside 'tests\\test-data'") | Out-Null
}

if ($violations.Count -gt 0) {
  Write-Host 'Test data path policy violations found:' -ForegroundColor Red
  $violations | ForEach-Object { Write-Host "- $_" }
  exit 1
}

Write-Host 'No test data path policy violations detected.' -ForegroundColor Green
exit 0

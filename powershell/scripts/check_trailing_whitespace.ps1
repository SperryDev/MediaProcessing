<#
.SYNOPSIS
Check for trailing whitespace in source and test files.

.DESCRIPTION
Scans PowerShell and related source files for trailing whitespace on lines.
Exits with code 0 if no trailing whitespace is found, 1 otherwise.

.PARAMETER Root
The root directory to start the scan from. Defaults to current directory.
#>
param(
    [string]$Root = (Get-Location).Path
)

$patterns = @('*.ps1', '*.psd1', '*.psm1', '*.md')

# Keep this check focused on authored source/test surfaces.
$includeDirs = @('ci', 'scripts', 'src', 'tests')

$excludePaths = @(
    '*\.git\*'
    '*\node_modules\*'
    '*\src\requirements\.venv\*'
    '*\tests\temp\*'
    '*\feature_plans\*'
    '*\docs\superpowers\*'
    '*\.github\*'
)

$files = [System.Collections.ArrayList]::new()

foreach ($dir in $includeDirs) {
    $scanPath = Join-Path $Root $dir
    if (-not (Test-Path -LiteralPath $scanPath)) { continue }

    $dirFiles = Get-ChildItem -Path $scanPath -Recurse -Include $patterns -File -ErrorAction SilentlyContinue |
        Where-Object { $f = $_; -not ($excludePaths | Where-Object { $f.FullName -like $_ }) }

    foreach ($df in $dirFiles) {
        [void]$files.Add($df)
    }
}

# Also include top-level markdown policy/docs files in repo root.
$rootMarkdown = Get-ChildItem -LiteralPath $Root -File -Filter '*.md' -ErrorAction SilentlyContinue |
    Where-Object { $f = $_; -not ($excludePaths | Where-Object { $f.FullName -like $_ }) }
foreach ($md in $rootMarkdown) {
    [void]$files.Add($md)
}

$violations = [System.Collections.ArrayList]::new()

foreach ($file in $files) {
    $lines = Get-Content -LiteralPath $file.FullName -ErrorAction SilentlyContinue | Measure-Object -Line
    $lineNum = 0
    foreach ($line in @(Get-Content -LiteralPath $file.FullName -ErrorAction SilentlyContinue)) {
        $lineNum++
        if ($line -match '\s+$') {
            $violations.Add("$($file.FullName):$lineNum - trailing whitespace") | Out-Null
        }
    }
}

if ($violations.Count -gt 0) {
    Write-Host "Trailing whitespace violations found:" -ForegroundColor Red
    $violations | ForEach-Object { Write-Host "  $_" }
    exit 1
}

Write-Host "No trailing whitespace violations found." -ForegroundColor Green
exit 0

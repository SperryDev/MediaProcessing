try {
    $r = Invoke-Pester -Script .\tests -ExcludeTag Integration -PassThru -ErrorAction Stop
}
catch {
    Write-Error "Pester invocation failed: $($_.Exception.Message)"
    Exit 1
}

# Compute changed files count (git + ignored directories) using helper when available
$repoRoot = (Get-Location).ProviderPath
$changedCount = -1
$changedFiles = @()
$gitCount = -1
$ignoredCount = 0
$ignoredFiles = @()

$helperPath = Join-Path $repoRoot 'tests\helpers\ChangedFilesHelpers.ps1'
if (Test-Path $helperPath) {
    . $helperPath
    $info = Get-ChangedFilesInfo -RepoRoot $repoRoot
    if ($info) {
        $changedCount = $info.Count
        $changedFiles = $info.Files
        $gitCount = $info.GitCount
        $ignoredCount = $info.IgnoredCount
        $ignoredFiles = $info.IgnoredFiles
    }
} else {
    # Fall back to git-only if helper isn't present
    try {
        if (Get-Command git -ErrorAction SilentlyContinue) {
            $out = & git -C $repoRoot status --porcelain 2>$null
            $lines = if ($out) { $out -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' } } else { @() }
            $changedCount = $lines.Count
            $changedFiles = $lines
            $gitCount = $changedCount
        }
    } catch { $changedCount = -1; $changedFiles = @() }
}

[PSCustomObject]@{
    PassedCount         = $r.PassedCount
    FailedCount         = $r.FailedCount
    TotalCount          = $r.TotalCount
    ChangedFilesCount   = $changedCount
    ChangedFiles        = $changedFiles
    GitChangedCount     = $gitCount
    IgnoredChangedCount = $ignoredCount
    IgnoredFiles        = $ignoredFiles
} | ConvertTo-Json -Depth 4

if ($r.FailedCount -gt 0) { throw "Pester reported $($r.FailedCount) failed tests" } else { return 0 }

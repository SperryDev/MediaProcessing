function Get-ChangedFilesInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [string]$RepoRoot = (Get-Location).ProviderPath
    )

    # Normalize path
    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).ProviderPath

    $gitFiles = @()
    $ignoredFiles = @()

    # If git repository exists, use git porcelain status for tracked/untracked files (ignores .gitignore)
    if (Test-Path (Join-Path $RepoRoot '.git')) {
        try {
            $null = Get-Command git -ErrorAction Stop
            $porcelain = & git -C $RepoRoot status --porcelain 2>$null
            $gitFiles = if ($porcelain) { $porcelain -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' } } else { @() }
        }
        catch {
            return [PSCustomObject]@{
                Count  = -1
                Files  = @()
                Source = 'git'
                Error  = $_.Exception.Message
            }
        }
    }

    # Additionally, include files that live under ignored test-data directories (common patterns) so test runs can report changes
    $gitignore = Join-Path $RepoRoot '.gitignore'
    if (Test-Path $gitignore) {
        try {
            $patterns = Get-Content $gitignore | ForEach-Object { $_.Trim() } | Where-Object { ($_ -ne '') -and (-not $_.StartsWith('#')) }
            foreach ($p in $patterns) {
                # Normalise pattern separators and strip leading slashes
                $pat = $p -replace '/', '\' -replace '^\\+', ''
                # Only consider patterns that look like directories or reference test-data paths to avoid scanning broad ignores
                if ($pat -match 'test-data' -or $pat.EndsWith('\') -or $pat.EndsWith('/')) {
                    # Resolve wildcard patterns if present
                    $candidate = Join-Path $RepoRoot $pat
                    try {
                        if ($candidate -like '*[*?]*') {
                            $matched = Get-ChildItem -Path $candidate -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
                        }
                        else {
                            # Trim trailing directory separator for Join-Path correctness
                            $candidateDir = $candidate.TrimEnd('\', '/')
                            if (Test-Path $candidateDir) {
                                $matched = Get-ChildItem -Path $candidateDir -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
                            }
                            else {
                                $matched = @()
                            }
                        }
                        if ($matched) { $ignoredFiles += $matched }
                    }
                    catch { Write-Verbose "Pattern match failed: $($_.Exception.Message)" }
                }
            }
        }
        catch { Write-Verbose "Get-ChangedFilesInfo: failed to parse .gitignore patterns: $($_.Exception.Message)" }
    }

    # Produce a combined listing: prefer git entries first, then canonical paths for ignored files
    $gitCount = $gitFiles.Count
    $ignoredCount = $ignoredFiles.Count
    $combinedFiles = @()
    if ($gitCount -gt 0) { $combinedFiles += $gitFiles }
    if ($ignoredCount -gt 0) { $combinedFiles += ($ignoredFiles | Sort-Object) }

    return [PSCustomObject]@{
        Count        = ($gitCount + $ignoredCount)
        Files        = $combinedFiles
        Source       = 'git+ignored'
        GitCount     = $gitCount
        IgnoredCount = $ignoredCount
        GitFiles     = $gitFiles
        IgnoredFiles = $ignoredFiles
    }
}

function Write-ChangedFilesSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [string]$RepoRoot = (Get-Location).ProviderPath
    )

    $info = Get-ChangedFilesInfo -RepoRoot $RepoRoot
    if ($null -eq $info) { Write-Output "Changed files: unknown - helper failed"; return }

    if ($info.Count -ge 0) {
        Write-Output "Changed files (total): $($info.Count)"
        if ($info.GitCount -ge 0) { Write-Output "  Tracked/untracked (git): $($info.GitCount)" }
        if ($info.IgnoredCount -gt 0) { Write-Output "  Ignored dir files: $($info.IgnoredCount)" }
        if ($info.Count -gt 0) {
            Write-Output "Files:`n$($info.Files -join "`n")"
        }
    }
    else {
        Write-Output "Changed files: unknown - $($info.Error)"
    }
}

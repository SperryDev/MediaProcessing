<#
Normalize encoding of files to UTF-8 without BOM.
Usage: pwsh -NoProfile -File .\scripts\normalize-encoding.ps1 -Paths @('src','tests')
#>
param(
    [string[]]$Paths = @('src', 'tests'),
    [switch]$Verbose
)

$encoding = New-Object System.Text.UTF8Encoding($false)

foreach ($p in $Paths) {
    Get-ChildItem -Path $p -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        $full = $_.FullName
        try {
            $bytes = [System.IO.File]::ReadAllBytes($full)
            # Detect common BOMs
            $bom = if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 'UTF8-BOM' }
                   elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { 'UTF16-LE' }
                   elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { 'UTF16-BE' }
                   else { $null }

            $text = Get-Content -Raw -LiteralPath $full

            # Re-write with UTF8 no BOM
            [System.IO.File]::WriteAllText($full, $text, $encoding)

            if ($Verbose) { Write-Host "Normalized encoding: $full (detected BOM: $bom)" }
        }
        catch {
            Write-Warning "Failed to normalize $full: $($_.Exception.Message)"
        }
    }
}

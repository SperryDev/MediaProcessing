# Grant the 'Lock pages in memory' right (SeLockMemoryPrivilege) to the current user
# Requires: Administrator

param()

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
    Write-Error 'This script must be run elevated (Administrator).'
    exit 1
}

$acct = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$export = Join-Path $env:TEMP 'secpol_export.inf'
$modified = Join-Path $env:TEMP 'secpol_modified.inf'
$backup = Join-Path $env:TEMP ('secpol_export_backup_' + (Get-Date -Format 'yyyyMMddHHmmss') + '.inf')

Write-Host "Current account: $acct"
Write-Host "Exporting current security policy to: $export"
secedit /export /cfg $export | Out-Null
if (-not (Test-Path $export)) { Write-Error 'secedit export failed'; exit 1 }
Copy-Item -Path $export -Destination $backup -Force

$lines = Get-Content -Path $export -ErrorAction Stop
$start = $null
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^\[Privilege Rights\]') { $start = $i; break }
}
if ($start -eq $null) { Write-Error 'Could not find [Privilege Rights] section in exported policy'; exit 1 }

$end = $lines.Count
for ($j = $start + 1; $j -lt $lines.Count; $j++) {
    if ($lines[$j] -match '^\[') { $end = $j; break }
}

$section = $lines[$start+1..($end-1)]
$foundLineIndex = $null
for ($k = 0; $k -lt $section.Count; $k++) {
    if ($section[$k] -match '^\s*SeLockMemoryPrivilege\s*=') { $foundLineIndex = $start + 1 + $k; break }
}

if ($foundLineIndex -ne $null) {
    $orig = $lines[$foundLineIndex]
    Write-Host "Existing SeLockMemoryPrivilege entry: $orig"
    if ($orig -match [regex]::Escape($acct)) {
        Write-Host 'Account already present in SeLockMemoryPrivilege — nothing to do.'
    }
    else {
        # Append the account (comma-separated)
        if ($orig -match '=\s*$') {
            $new = $orig + $acct
        }
        else {
            $new = $orig + ',' + $acct
        }
        $lines[$foundLineIndex] = $new
        Write-Host "Updated SeLockMemoryPrivilege entry: $new"
    }
}
else {
    $insertAt = $start + 1
    $newLine = "SeLockMemoryPrivilege = $acct"
    $lines = $lines[0..($insertAt-1)] + @($newLine) + $lines[$insertAt..($lines.Count-1)]
    Write-Host "Inserted SeLockMemoryPrivilege entry: $newLine"
}

# Write modified INF and apply
Set-Content -Path $modified -Value $lines -Force
Write-Host "Applying modified policy via secedit (this updates user rights)."
secedit /configure /db secedit.sdb /cfg $modified /areas USER_RIGHTS | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Error "secedit configure failed with exit code $LASTEXITCODE"
    Write-Host "Backup of original export: $backup"
    exit 1
}

Write-Host 'Policy applied successfully. You must log off and log back in for the privilege to appear in your logon token.'
Write-Host "Verify after re-login: whoami /priv"
Write-Host "(Backup of original policy export saved at: $backup)"

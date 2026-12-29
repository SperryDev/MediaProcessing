Import-Module -Name "$PSScriptRoot\..\src\MediaProcessing.psm1" -DisableNameChecking -Force -ErrorAction Stop

$imcmd = Get-Command imdisk -ErrorAction SilentlyContinue
Write-Host "Get-Command imdisk ->"
if ($imcmd) { $imcmd | Format-List -Force } else { Write-Host "(not found)" }

# Install a module-scoped stub that would fail if invoked
Set-Item -Path Function:\MediaProcessing\imdisk -Value { param($ArgList) $script:StubCalled = $true; throw 'stub-called' } -Force
$script:StubCalled = $false

$all = Invoke-ImDisk -Args @('-l') -Verbose 4>&1
Write-Host "StubCalled =" $script:StubCalled

$allText = ($all | ForEach-Object { if ($_ -is [System.Management.Automation.VerboseRecord]) { $_.Message } else { $_.ToString() } }) -join [Environment]::NewLine
Write-Host "---- Invoke-ImDisk output ----"
Write-Host $allText
Write-Host "---- end output ----"

# Clean up
Remove-Item -Path Function:\MediaProcessing\imdisk -ErrorAction SilentlyContinue

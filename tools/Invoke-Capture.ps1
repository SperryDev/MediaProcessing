#Requires -Version 7.2
<#
    Runs the PowerShell module on a disposable copy of some fixtures and snapshots the result.
    Model downloads, Defender exclusions and web requests are replaced inside the module, so that a
    capture changes nothing on the machine and needs no network.
#>
param(
    [Parameter(Mandatory)][string]$FixturePath,
    [Parameter(Mandatory)][string]$WorkPath,
    # The module's src folder. The module is kept outside this repository.
    [Parameter(Mandatory)][string]$ModulePath,
    [string]$Pipeline = 'gallery',
    [string]$Step
)

$ErrorActionPreference = 'Stop'

try {
    if (Test-Path -LiteralPath $WorkPath) { throw "Work path '$WorkPath' already exists; give a new one." }
    $source = New-Item -ItemType Directory -Force -Path (Join-Path $WorkPath 'source')
    $dest = New-Item -ItemType Directory -Force -Path (Join-Path $WorkPath 'dest')
    $env:TEMP = $env:TMP = (New-Item -ItemType Directory -Force -Path (Join-Path $WorkPath 'temp')).FullName
    Copy-Item -Path (Join-Path $FixturePath '*') -Destination $source -Recurse

    # The module as committed stops at its first step, so the capture runs a copy with that one line fixed.
    # Without the leading commas the summary rows flatten to text and Copy-ToTemp throws.
    $moduleCopy = Join-Path $WorkPath 'module'
    Copy-Item -LiteralPath $ModulePath -Destination $moduleCopy -Recurse
    $copyToTemp = Join-Path $moduleCopy 'steps/Copy-ToTemp.ps1'
    $text = Get-Content -LiteralPath $copyToTemp -Raw
    $patched = $text -replace '(?m)^(\s+)(\[string\[\]\]@\(''(Still Media|MOV \(->MP4\)|MP4|Other)'')', '$1,$2'
    if ($patched -eq $text) { throw 'The Copy-ToTemp patch no longer applies.' }
    Set-Content -LiteralPath $copyToTemp -Value $patched -NoNewline

    $module = Import-Module (Join-Path $moduleCopy 'MediaProcessing.psd1') -PassThru -Force
    & $module {
        param($temp)
        $script:CaptureTemp = $temp
        # No RAM disk: creating one needs elevation and takes a drive letter.
        function script:New-ProcessingTempFolder {
            $path = (New-Item -ItemType Directory -Force -Path (Join-Path $script:CaptureTemp 'work')).FullName
            [pscustomobject]@{ Success = $true; TempPath = $path; RamDiskCreated = $false; DriveLetter = $null
                InPlace = $false; IsShared = $false; Error = $null; Diagnostics = @() }
        }
        function script:Invoke-ModelPreflight { $null }
        function script:Add-DefenderExclusion { $false }
        function script:Invoke-WebRequest { throw 'Network is stubbed during capture.' }
        function script:Invoke-RestMethod { throw 'Network is stubbed during capture.' }
    } $env:TEMP

    $arguments = @{ SourcePath = $source.FullName; DestDir = $dest.FullName; Pipeline = $Pipeline }
    if ($Step) { $arguments.Step = $Step }
    Repair-MediaFiles @arguments | Out-Null

    $export = Join-Path $PSScriptRoot 'Export-Snapshot.ps1'
    & $export -Path $source.FullName -SnapshotPath (Join-Path $WorkPath 'source.json')
    & $export -Path $dest.FullName -SnapshotPath (Join-Path $WorkPath 'dest.json')

    [ordered]@{
        capturedUtc = [DateTime]::UtcNow.ToString('o')
        pipeline    = $Pipeline
        step        = $Step
        patches     = @('steps/Copy-ToTemp.ps1: summary rows kept as arrays')
        timeZone    = [TimeZoneInfo]::Local.Id
        pwsh        = $PSVersionTable.PSVersion.ToString()
        exiftool    = [string](exiftool -ver)
        ffmpeg      = [string](ffmpeg -version | Select-Object -First 1)
    } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $WorkPath 'capture.json')
    Write-Host "Captured to $WorkPath"
}
catch {
    Write-Host "Capture failed: $_"
    $null = Read-Host 'Press Enter to close'
    exit 1
}

# Reproduce Convert-MovToMp4 and inspect Invoke-FFmpeg args
Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
Import-Module "$PSScriptRoot\..\src\MediaProcessing.psm1" -DisableNameChecking -Force
. "$PSScriptRoot\..\tests\helpers\MockInvokeFFmpeg.ps1"
& (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$true) | Out-Null

$tmp = Join-Path $env:TEMP 'debug_convert_args'
if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
New-Item -Path $tmp -ItemType Directory | Out-Null
$mov = Join-Path $tmp 'dummy.mov'
New-Item -Path $mov -ItemType File -Force | Out-Null
$work = Join-Path $tmp 'work'
New-Item -Path $work -ItemType Directory -Force | Out-Null

# Write a simple batch.json used by Convert-MovToMp4
$batch = Join-Path $tmp 'batch.json'
$batchObj = [PSCustomObject]@{
    schemaVersion = '1.0'
    generatedBy   = 'debug'
    generatedAt   = (Get-Date).ToString('o')
    sourcePath    = $tmp
    files         = @(
        [PSCustomObject]@{
            id               = [guid]::NewGuid().ToString()
            folder           = $tmp
            originalFileName = 'dummy.mov'
            resolvedPath     = $mov
            newFileName      = $null
            fileType         = 'video'
            fileSize         = (Get-Item $mov).Length
            originalFileDate = (Get-Item $mov).LastWriteTime.ToString('s')
            metaDate         = '2020-10-07T01:48:19'
            originalMeta     = @{ SourceFile = $mov; DateTimeOriginal = '2020-10-07 01:48:19' }
            updatedMeta      = $null
            status           = 'pending'
            notes            = $null
        }
    )
}
$batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $batch -Encoding utf8 -Force

# Provide New-ProcessingTempFolder stub (module-global) so Convert-MovToMp4 uses $work
Set-Item -Path Function:\New-ProcessingTempFolder -Value { param($ForceRamDisk, $BaseTempPath, $AllowFallbackLocal) [pscustomobject]@{ Success = $true; TempPath = '"$work"'; RamDiskCreated = $false } } -Force

# Run conversion and capture any errors
$res = $null
try {
    $res = Convert-MovToMp4 -Path $tmp -BatchJsonPath $batch -DeleteOriginal -ErrorAction Stop
}
catch {
    Write-Output "Convert call threw: $($_.Exception.Message)"
}

Write-Output "--- Convert Result ---"
$res | Format-List -Force

Write-Output "--- script:LastFFmpegArgs ---"
if ($script:LastFFmpegArgs) { $script:LastFFmpegArgs | ForEach-Object { Write-Output "ARG: '$_'" } } else { Write-Output 'none' }

Write-Output "--- global:LastFFmpegArgs ---"
if ($global:LastFFmpegArgs) { $global:LastFFmpegArgs | ForEach-Object { Write-Output "GARG: '$_'" } } else { Write-Output 'none' }

Write-Output "--- Workspace root files (non-recursive) ---"
Get-ChildItem -Path (Resolve-Path .).Path -File | Where-Object { $_.Length -eq 0 } | Select-Object Name, Length | Format-Table -AutoSize

Write-Output "--- Temp dir contents ---"
Get-ChildItem -Path $tmp -Recurse | Select-Object FullName, Length | Format-Table -AutoSize

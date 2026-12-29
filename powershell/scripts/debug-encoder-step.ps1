Import-Module -Force -DisableNameChecking ./src/MediaProcessing.psm1
. ./tests/helpers/MockInvokeFFmpeg.ps1
& (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Output 'h264_nvenc`nlibx264')
Set-Item -Path Function:\Invoke-FFmpeg -Value { param($ArgList) return [pscustomobject]@{ ExitCode = 0; Output = @('h264_nvenc', 'libx264') } } -Force

$res = Invoke-FFmpeg -Args @('-hide_banner', '-encoders')
$out = $res.Output
$joined = ($out -join "`n")
$joinedLower = $joined.ToLower()
$tokens = ($joinedLower -split '\s+|\W+') | Where-Object { $_ -ne '' }
Write-Host "JoinedLower='$joinedLower'"
Write-Host "Tokens=[$($tokens -join ',')]"

$pref = @('hevc_nvenc', 'h264_nvenc', 'libx264')
$enc = $null
foreach ($candidate in $pref) {
    Write-Host "Checking candidate=$candidate"
    $candLower = $candidate.ToLower()
    if ($tokens -contains $candLower) { Write-Host "MATCH tokens contains $candLower"; $enc = $candidate; break }
    $pattern = "(?m)\b" + [regex]::Escape($candLower) + "\b"
    if ($joinedLower -match $pattern) { Write-Host "MATCH regex $pattern"; $enc = $candidate; break }
}
Write-Host "Final chosen: $enc"

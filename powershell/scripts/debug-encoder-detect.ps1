Import-Module -Force -DisableNameChecking ./src/MediaProcessing.psm1
. ./tests/helpers/MockInvokeFFmpeg.ps1
& (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Output 'h264_nvenc`nlibx264')
# Install explicit global and module-scoped stubs
Set-Item -Path Function:\Invoke-FFmpeg -Value { param($ArgList) return [pscustomobject]@{ ExitCode = 0; Output = @('h264_nvenc', 'libx264') } } -Force
Set-Item -Path Function:\MediaProcessing\Invoke-FFmpeg -Value { param($ArgList) return [pscustomobject]@{ ExitCode = 0; Output = @('h264_nvenc', 'libx264') } } -Force

$res = Invoke-FFmpeg -Args @('-hide_banner', '-encoders')
Write-Host 'Invoke-FFmpeg.Output:'
$res.Output | ForEach-Object { Write-Host "  -> $_" }

. ./src/helpers/CommonFunctions.ps1
$pref = Get-PreferredVideoEncoder -PreferenceList @('hevc_nvenc', 'h264_nvenc', 'libx264') -Fallback 'libx264'
Write-Host "Preferred: $($pref.Encoder)"

# Also show tokenization
$resJoined = if ($res.Output) { ($res.Output -join "`n") } else { '' }
Write-Host "JoinedLower: $($resJoined.ToLower())"
$tokens = if ($resJoined) { ($resJoined.ToLower() -split '\\s+|\\W+') | Where-Object { $_ -ne '' } } else { @() }
Write-Host "Tokens: $($tokens -join ',')"

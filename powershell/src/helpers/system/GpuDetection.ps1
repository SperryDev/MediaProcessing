# ---------------------------------------------------------------------------
# helpers\GpuDetection.ps1
#   Hardware GPU/encoder detection helpers.
#   Loaded by MediaProcessing.psm1 before GlobalSettings.ps1.
#
#   Public  (module-scoped, accessible to all callers):
#     Get-PreferredVideoEncoder  — probes ffmpeg -encoders, returns { Encoder; Args }
#
#   Private (script-scoped, not exported):
#     script:Set-GpuSettings     — WMI + nvidia-smi one-shot detection;
#                                   called once by Initialize-DestDir, result
#                                   cached in global settings JSON under 'gpu'.
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Get-PreferredVideoEncoder
#   Probes ffmpeg -encoders and returns the best encoder from PreferenceList.
#
#   Encoder arg sets:
#     av1_nvenc  : -preset p7 -cq 28 -b:v 0          (Ada+, ~30 % smaller than H.264)
#     h264_nvenc : -preset p7 -cq 19 -b:v 0
#     hevc_nvenc : -preset p7 -cq 19 -b:v 0
#     h264_amf   : -quality quality -rc cqp -qp 18/20  (AMD)
#     hevc_amf   : -quality quality -rc cqp -qp 20/22  (AMD)
#     h264_qsv   : -preset p1 -b:v 4M                  (Intel)
#     hevc_qsv   : -preset p1 -b:v 4M                  (Intel)
#     libx264    : -preset slow -crf 18                 (software fallback)
# ---------------------------------------------------------------------------
function Get-PreferredVideoEncoder {
    <#
    .SYNOPSIS
        Detects a preferred video encoder via ffmpeg and returns encoder choice and recommended args.
    .PARAMETER PreferenceList
        Optional list of encoder tokens in preference order.
        Set-GpuSettings passes a vendor-narrowed list so only the relevant family is probed.
    .PARAMETER Fallback
        Encoder to use when no preferred encoders are found (default: 'libx264').
    .OUTPUTS
        PSCustomObject { Encoder; Args }
    #>
    param(
        # Default order: NVENC (NVIDIA) → AV1 NVENC → AMF (AMD) → QSV (Intel) → software.
        # Set-GpuSettings passes a vendor-narrowed list so only the relevant family is probed.
        [string[]]$PreferenceList = @('h264_nvenc', 'hevc_nvenc', 'av1_nvenc', 'h264_amf', 'hevc_amf', 'h264_qsv', 'hevc_qsv', 'libx264'),
        [string]$Fallback = 'libx264'
    )

    try {
        # Use the module's Invoke-FFmpeg wrapper so tests can mock this call reliably.
        $res = Invoke-FFmpeg -Args @('-hide_banner', '-encoders')
        $out = $res.Output
        if ($null -eq $out) {
            $joined = ''
        }
        elseif ($out -is [string[]]) {
            $joined = $out -join "`n"
        }
        else {
            $joined = [string]$out
        }
        $joinedLower = $joined.ToLower()

        # Tokenize ffmpeg output to reduce accidental substring matches.
        $tokens = if ($joinedLower) { ($joinedLower -split '\s+|\W+') | Where-Object { $_ -ne '' } } else { @() }

        $enc = $null
        foreach ($candidate in $PreferenceList) {
            $candLower = $candidate.ToLower()
            if ($tokens -contains $candLower) { $enc = $candidate; break }
            # Fallback: whole-word regex match for tokenization edge cases.
            $pattern = "(?m)\b" + [regex]::Escape($candLower) + "\b"
            if ($joinedLower -match $pattern) { $enc = $candidate; break }
        }
        if (-not $enc) { $enc = $Fallback }

        switch ($enc.ToLower()) {
            'av1_nvenc'  { $encArgs = @('-c:v', 'av1_nvenc',  '-preset', 'p7', '-cq', '28', '-b:v', '0') }
            'h264_nvenc' { $encArgs = @('-c:v', 'h264_nvenc', '-preset', 'p7', '-cq', '19', '-b:v', '0') }
            'hevc_nvenc' { $encArgs = @('-c:v', 'hevc_nvenc', '-preset', 'p7', '-cq', '19', '-b:v', '0') }
            'h264_amf'   { $encArgs = @('-c:v', 'h264_amf',   '-quality', 'quality', '-rc', 'cqp', '-qp_i', '18', '-qp_p', '20') }
            'hevc_amf'   { $encArgs = @('-c:v', 'hevc_amf',   '-quality', 'quality', '-rc', 'cqp', '-qp_i', '20', '-qp_p', '22') }
            'h264_qsv'   { $encArgs = @('-c:v', 'h264_qsv',   '-preset', 'p1', '-b:v', '4M') }
            'hevc_qsv'   { $encArgs = @('-c:v', 'hevc_qsv',   '-preset', 'p1', '-b:v', '4M') }
            default      { $encArgs = @('-c:v', 'libx264',    '-preset', 'slow', '-crf', '18') }
        }

        return [pscustomobject]@{ Encoder = $enc; Args = $encArgs }
    }
    catch {
        return [pscustomobject]@{ Encoder = $Fallback; Args = @('-c:v', $Fallback, '-preset', 'slow', '-crf', '18') }
    }
}

# ---------------------------------------------------------------------------
# script:Set-GpuSettings  (private — not exported)
#   Detects GPU/CPU hardware capabilities ONCE per pipeline run and persists
#   the result to $Settings.gpu so every subsequent step in the same run can
#   skip expensive probes.
#
#   Detection phases (all failures are silently swallowed):
#     A. WMI Win32_VideoController — gpu name/vendor/VRAM  (~20 ms, zero deps)
#     B. WMI Win32_Processor       — logical core count    (~10 ms, zero deps)
#     C. Vendor-aware ffmpeg encoder preference list
#     D. Optional nvidia-smi       — compute capability → AV1 unlock on Ada+
#     E. ffmpeg -encoders probe via Get-PreferredVideoEncoder
#     F. CPU-tuned libx264 args    — ≥8 cores → -preset medium (faster, same quality)
#
#   Returns: PSCustomObject {
#     detectedAt; ffmpegAvailable; imageMagickAvailable;
#     gpuName; gpuVendor; gpuVramMB;
#     cpuLogicalCores; nvencGeneration;
#     videoEncoder; videoEncoderArgs; hwaccelDecode
#   }
#   hwaccelDecode: 'cuda' (NVENC), 'd3d11va' (AMD AMF), 'qsv' (Intel), or $null.
# ---------------------------------------------------------------------------
function script:Set-GpuSettings {
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$Settings
    )

    # Use Get-Command directly — the module Test-* helpers call Write-Error when
    # the tool is absent, which would produce noise here.
    $ffmpegOk = $null -ne (Get-Command ffmpeg -ErrorAction SilentlyContinue)
    $magickOk = $null -ne (Get-Command magick -ErrorAction SilentlyContinue)

    # ── Phase A: WMI GPU probe ────────────────────────────────────────────────
    $gpuName   = $null
    $gpuVendor = 'unknown'
    $gpuVramMB = $null

    try {
        # Sort by AdapterRAM descending — prefers discrete (NVIDIA/AMD) over integrated
        # (Intel) on dual-GPU laptops.  AdapterRAM may be 0 for some drivers; those sort last.
        $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue |
            Sort-Object { [long]$_.AdapterRAM } -Descending)

        if ($gpus.Count -gt 0) {
            $primary = $gpus[0]
            $gpuName = [string]$primary.Name
            $gpuVramMB = if ($primary.AdapterRAM -and [long]$primary.AdapterRAM -gt 0) {
                [int]([long]$primary.AdapterRAM / 1MB)
            }
            else { $null }

            $nameLower = $gpuName.ToLowerInvariant()
            $gpuVendor = if ($nameLower -match 'nvidia|geforce|quadro|tesla') { 'NVIDIA' }
            elseif ($nameLower -match 'radeon|amd|rx\s*\d|vega|navi') { 'AMD' }
            elseif ($nameLower -match 'intel|uhd|iris|arc') { 'Intel' }
            else { 'unknown' }
        }
    }
    catch { Write-Verbose "Set-GpuSettings: WMI GPU probe failed — $_" }

    # ── Phase B: WMI CPU probe ────────────────────────────────────────────────
    $cpuCores = $null
    try {
        $cpuCores = (Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue |
            Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
    }
    catch { Write-Verbose "Set-GpuSettings: WMI CPU probe failed — $_" }

    # ── Phase C: Vendor-aware encoder preference list ─────────────────────────
    # Start with a vendor-narrowed list; Phase D may prepend av1_nvenc for Ada GPUs.
    $preferenceList = switch ($gpuVendor) {
        'NVIDIA'  { @('h264_nvenc', 'hevc_nvenc', 'h264_qsv', 'hevc_qsv', 'libx264') }
        'AMD'     { @('h264_amf', 'hevc_amf', 'h264_qsv', 'hevc_qsv', 'libx264') }
        'Intel'   { @('h264_qsv', 'hevc_qsv', 'libx264') }
        default   { @('h264_nvenc', 'hevc_nvenc', 'av1_nvenc', 'h264_amf', 'hevc_amf', 'h264_qsv', 'hevc_qsv', 'libx264') }
    }

    # ── Phase D: nvidia-smi AV1 unlock (NVIDIA only, conditional) ────────────
    $nvencGeneration = $null
    if ($gpuVendor -eq 'NVIDIA' -and $ffmpegOk -and
        ($null -ne (Get-Command nvidia-smi -ErrorAction SilentlyContinue))) {
        try {
            $smiOut = & nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>&1
            $capStr = if ($smiOut) { ($smiOut -split "`n" | Select-Object -First 1).Trim() } else { '' }
            if ($capStr -match '^\d+\.\d+$') {
                $cap = [double]$capStr
                if ($cap -ge 8.9) {
                    # Ada Lovelace (RTX 40xx+) — AV1 hardware encode available.
                    $nvencGeneration = 'ada'
                    $preferenceList  = @('av1_nvenc', 'h264_nvenc', 'hevc_nvenc', 'h264_qsv', 'hevc_qsv', 'libx264')
                }
                elseif ($cap -ge 7.0) { $nvencGeneration = 'turing' }   # RTX 20xx / GTX 16xx
                elseif ($cap -gt 0.0) { $nvencGeneration = 'pascal' }   # GTX 10xx
            }
        }
        catch { Write-Verbose "Set-GpuSettings: nvidia-smi probe failed — $_" }
    }

    # ── Phase E: ffmpeg encoder probe (vendor-narrowed list) ─────────────────
    $enc = if ($ffmpegOk) {
        try { Get-PreferredVideoEncoder -PreferenceList $preferenceList -Fallback 'libx264' }
        catch { [pscustomobject]@{ Encoder = 'libx264'; Args = @('-c:v', 'libx264', '-preset', 'slow', '-crf', '18') } }
    }
    else {
        [pscustomobject]@{ Encoder = 'libx264'; Args = @('-c:v', 'libx264', '-preset', 'slow', '-crf', '18') }
    }

    # ── Phase F: CPU-tuned libx264 args ──────────────────────────────────────
    # On ≥8 logical-core machines, -preset medium is ~50 % faster than slow with
    # negligible quality difference at CRF 18.  Also set -threads explicitly.
    if ($enc.Encoder -eq 'libx264' -and $null -ne $cpuCores -and $cpuCores -ge 8) {
        $enc = [pscustomobject]@{
            Encoder = 'libx264'
            Args    = @('-c:v', 'libx264', '-preset', 'medium', '-crf', '18', '-threads', "$cpuCores")
        }
    }

    # ── Phase G: RawTherapee availability (for threading optimization) ──────────
    $rawTherapeeOk = $null -ne (Get-Command 'rawtherapee-cli' -ErrorAction SilentlyContinue)

    # ── Map encoder family → hwaccel decode (used by AddEmbeddedThumbnail etc.) ─
    $hwaccel = switch -Wildcard ($enc.Encoder.ToLower()) {
        '*nvenc*' { 'cuda'    }
        '*_amf'   { 'd3d11va' }
        '*qsv*'   { 'qsv'     }
        default   { $null     }
    }

    $gpuSettings = [PSCustomObject]@{
        detectedAt           = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        ffmpegAvailable      = $ffmpegOk
        imageMagickAvailable = $magickOk
        gpuName              = $gpuName
        gpuVendor            = $gpuVendor
        gpuVramMB            = $gpuVramMB
        cpuLogicalCores      = $cpuCores
        nvencGeneration      = $nvencGeneration
        videoEncoder         = $enc.Encoder
        videoEncoderArgs     = $enc.Args
        hwaccelDecode        = $hwaccel
        rawTherapeeAvailable = $rawTherapeeOk
        rawTherapeeThreads   = $cpuCores
    }

    $Settings | Add-Member -NotePropertyName 'gpu' -NotePropertyValue $gpuSettings -Force
    return $gpuSettings
}

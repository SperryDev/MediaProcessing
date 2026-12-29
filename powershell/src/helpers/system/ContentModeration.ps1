# ---------------------------------------------------------------------------
# helpers\ContentModeration.ps1
#   Content moderation helpers for the MediaProcessing pipeline.
# ---------------------------------------------------------------------------

$__onnxInference = Join-Path -Path $PSScriptRoot -ChildPath 'system\OnnxInference.ps1'
if (Test-Path -LiteralPath $__onnxInference) { . $__onnxInference }
$__localLlm = Join-Path -Path $PSScriptRoot -ChildPath 'system\LocalLlmWrapper.ps1'
if (Test-Path -LiteralPath $__localLlm) { . $__localLlm }

function Get-ContentModerationSettings {
    [CmdletBinding()]
    param()

    $defaults = [PSCustomObject]@{
        enabled             = $true
        modelPath           = Get-ContentModerationModelPath
        provider            = 'auto'
        confidenceThreshold = 0.5
        sceneTypeThresholds = [PSCustomObject]@{
            explicit   = 0.5
            topless    = 0.5
            nude_beach = 0.5
            suggestive = 0.65
        }
        exposedBreastMale   = 'ignore'
        coveredGenitalia    = 'ignore'
        labelThresholds     = [PSCustomObject]@{}
    }

    $globalSettings = Get-GlobalSettings
    $nsfw = Get-GlobalModelSettings -ModelName 'nsfwDetector'
    if ($null -eq $nsfw) {
        return $defaults
    }

    $enabled = if ($nsfw.PSObject.Properties.Name -contains 'enabled') { [bool]$nsfw.enabled } else { $true }
    $modelPath = if ($nsfw.PSObject.Properties.Name -contains 'modelPath') { [string]$nsfw.modelPath } else { $null }
    $provider = if ($nsfw.PSObject.Properties.Name -contains 'provider' -and $nsfw.provider -in @('auto','cpu','gpu')) {
        [string]$nsfw.provider
    }
    else {
        'auto'
    }
    $threshold = if ($nsfw.PSObject.Properties.Name -contains 'confidenceThreshold') {
        try { [double]$nsfw.confidenceThreshold } catch { 0.5 }
    }
    else { 0.5 }
    $sceneTypeThresholds = if ($nsfw.PSObject.Properties.Name -contains 'sceneTypeThresholds' -and $null -ne $nsfw.sceneTypeThresholds) {
        $raw = $nsfw.sceneTypeThresholds
        [PSCustomObject]@{
            explicit   = if ($raw.PSObject.Properties.Name -contains 'explicit') { try {[double]$raw.explicit} catch { 0.5 } } else { 0.5 }
            topless    = if ($raw.PSObject.Properties.Name -contains 'topless') { try {[double]$raw.topless} catch { 0.5 } } else { 0.5 }
            nude_beach = if ($raw.PSObject.Properties.Name -contains 'nude_beach') { try {[double]$raw.nude_beach} catch { 0.5 } } else { 0.5 }
            suggestive = if ($raw.PSObject.Properties.Name -contains 'suggestive') { try {[double]$raw.suggestive} catch { 0.65 } } else { 0.65 }
        }
    }
    else {
        [PSCustomObject]@{
            explicit   = 0.5
            topless    = 0.5
            nude_beach = 0.5
            suggestive = 0.65
        }
    }
    $exposedBreastMale = if ($nsfw.PSObject.Properties.Name -contains 'exposedBreastMale' -and $nsfw.exposedBreastMale -in @('ignore','suggestive','topless')) {
        [string]$nsfw.exposedBreastMale
    }
    else {
        'ignore'
    }
    $coveredGenitalia = if ($nsfw.PSObject.Properties.Name -contains 'coveredGenitalia' -and $nsfw.coveredGenitalia -in @('ignore','suggestive')) {
        [string]$nsfw.coveredGenitalia
    }
    else {
        'ignore'
    }
    $labelThresholds = if ($nsfw.PSObject.Properties.Name -contains 'labelThresholds' -and $null -ne $nsfw.labelThresholds) {
        $nsfw.labelThresholds
    }
    else {
        [PSCustomObject]@{}
    }

    $gpuVendor = if ($null -ne $globalSettings -and $null -ne $globalSettings.gpu -and $globalSettings.gpu.PSObject.Properties.Name -contains 'gpuVendor') {
        [string]$globalSettings.gpu.gpuVendor
    }
    else {
        'unknown'
    }

    if ($provider -eq 'auto') {
        if ($gpuVendor -eq 'NVIDIA') { $provider = 'gpu' } else { $provider = 'cpu' }
    }

    return [PSCustomObject]@{
        enabled             = $enabled
        modelPath           = if ([string]::IsNullOrWhiteSpace($modelPath)) { Get-ContentModerationModelPath } else { $modelPath }
        provider            = $provider
        confidenceThreshold = [double]$threshold
        sceneTypeThresholds = $sceneTypeThresholds
        exposedBreastMale   = $exposedBreastMale
        coveredGenitalia    = $coveredGenitalia
        labelThresholds     = $labelThresholds
    }
}

function Get-ContentModerationModelPath {
    [CmdletBinding()]
    param()

    $modelSettings = Get-GlobalModelSettings -ModelName 'nsfwDetector'
    $configured = if ($null -ne $modelSettings -and $modelSettings.PSObject.Properties.Name -contains 'modelPath') {
        [string]$modelSettings.modelPath
    } else { $null }

    if (-not [string]::IsNullOrWhiteSpace($configured)) {
        return $configured
    }

    $defaultPath = Join-Path $PSScriptRoot '..\..\requirements\models\nsfw_image_detection.onnx'
    $resolved = Resolve-Path -LiteralPath $defaultPath -ErrorAction SilentlyContinue
    if ($resolved) {
        return $resolved.Path
    }

    return [System.IO.Path]::GetFullPath($defaultPath)
}

function Test-ContentModerationAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModelPath
    )

    if ([string]::IsNullOrWhiteSpace($ModelPath)) {
        $ModelPath = Get-ContentModerationModelPath
    }

    if (-not [string]::IsNullOrWhiteSpace($ModelPath) -and -not (Test-Path -LiteralPath $ModelPath)) {
        return $false
    }

    if (Get-Command -Name python -ErrorAction SilentlyContinue) {
        $runner = Join-Path $PSScriptRoot '..\..\tools\InferNsfwImage.py'
        if (Test-Path -LiteralPath $runner) {
            $helpOutput = & python $runner --help 2>&1
            if ($LASTEXITCODE -eq 0) {
                return $true
            }
        }
    }

    if (Get-Command -Name Test-OnnxRuntimeAvailable -ErrorAction SilentlyContinue) {
        return Test-OnnxRuntimeAvailable -ModelPath $ModelPath
    }

    return $false
}

function Get-NsfwModelPath {
    [CmdletBinding()]
    param()

    return Get-ContentModerationModelPath
}

function Test-NsfwModelAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModelPath
    )

    if ([string]::IsNullOrWhiteSpace($ModelPath)) {
        $ModelPath = Get-NsfwModelPath
    }

    if (-not [string]::IsNullOrWhiteSpace($ModelPath) -and -not (Test-Path -LiteralPath $ModelPath)) {
        return $false
    }

    return Test-ContentModerationAvailable -ModelPath $ModelPath
}

function Get-ContentModerationResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$InputFile,
        [Parameter(Mandatory = $false)][string]$ModelPath,
        [Parameter(Mandatory = $false)][string]$Provider = 'cpu',
        [Parameter(Mandatory = $false)][double]$ConfidenceThreshold = 0.5,
        [Parameter(Mandatory = $false)][object]$SceneTypeThresholds = $null,
        [Parameter(Mandatory = $false)][string]$ExposedBreastMale = 'ignore',
        [Parameter(Mandatory = $false)][string]$CoveredGenitalia = 'ignore',
        [Parameter(Mandatory = $false)][object]$LabelThresholds = $null
    )

    if (-not (Test-Path -LiteralPath $InputFile)) {
        throw "Content moderation input file '$InputFile' not found."
    }

    if (-not [string]::IsNullOrWhiteSpace($ModelPath) -and -not (Test-Path -LiteralPath $ModelPath)) {
        throw "Content moderation model path '$ModelPath' not found."
    }

    $inputPaths = Get-Content -LiteralPath $InputFile | ConvertFrom-Json
    if (-not $inputPaths) {
        return @()
    }

    $runner = Join-Path $PSScriptRoot '..\..\tools\InferNsfwImage.py'
    $pythonArgs = @(
        $runner,
        '--input-file', $InputFile,
        '--provider', $Provider,
        '--confidence-threshold', "$ConfidenceThreshold",
        '--exposed-breast-male', $ExposedBreastMale,
        '--covered-genitalia', $CoveredGenitalia
    )
    if (-not [string]::IsNullOrWhiteSpace($ModelPath)) {
        $pythonArgs += @('--model-path', $ModelPath)
    }
    if ($null -ne $SceneTypeThresholds) {
        $thresholdJson = $SceneTypeThresholds | ConvertTo-Json -Compress
        $pythonArgs += @('--scene-type-thresholds', $thresholdJson)
    }
    if ($null -ne $LabelThresholds -and $LabelThresholds.PSObject.Properties.Count -gt 0) {
        $labelThresholdJson = $LabelThresholds | ConvertTo-Json -Compress
        $pythonArgs += @('--label-thresholds', $labelThresholdJson)
    }

    $pythonCmd = Get-Command python -ErrorAction SilentlyContinue
    if ($pythonCmd) {
        $output = & python @pythonArgs 2>&1
        if ($LASTEXITCODE -eq 0) {
            # Filter out Python stderr lines (warnings, logging) that get merged via 2>&1
            # and would break JSON parsing. Keep only lines that look like JSON content.
            $jsonLines = @($output | Where-Object { $_ -notmatch '^(WARNING|ERROR|INFO|DEBUG|CRITICAL)\b' })
            $json = $jsonLines -join "`n"
            try {
                return $json | ConvertFrom-Json
            }
            catch {
                Write-Verbose "Content moderation raw output: $($output -join "`n")"
                throw "Content moderation output was not valid JSON: $($_.Exception.Message)"
            }
        }
        Write-Verbose "Python content moderation failed: $($output -join "`n")"
    }

    if (Get-Command -Name Test-OnnxRuntimeAvailable -ErrorAction SilentlyContinue) {
        try {
            if (Test-OnnxRuntimeAvailable -ErrorAction Stop -and -not [string]::IsNullOrWhiteSpace($ModelPath)) {
                return Invoke-OnnxInference -InputPaths $inputPaths -ModelPath $ModelPath -Provider $Provider -ConfidenceThreshold $ConfidenceThreshold
            }
        }
        catch {
            Write-Verbose "ONNX runtime helper failed: $($_.Exception.Message)"
        }
    }

    if (-not $pythonCmd) {
        throw 'Content moderation requires Python and ONNX Runtime support, but neither is available.'
    }

    throw 'Content moderation failed with both Python and ONNX inference.'
}

function Test-ArtModelAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModelPath
    )

    if ([string]::IsNullOrWhiteSpace($ModelPath)) {
        $ModelPath = Get-ArtModelPath
    }

    if ([string]::IsNullOrWhiteSpace($ModelPath) -or -not (Test-Path -LiteralPath $ModelPath)) {
        return $false
    }

    try {
        return [bool](Test-OnnxRuntimeAvailable -ModelPath $ModelPath)
    }
    catch {
        return $false
    }
}

function Get-ArtModelPath {
    [CmdletBinding()]
    param()

    $settings = Get-GlobalSettings
    $configured = $null
    if ($settings -and $settings.PSObject.Properties.Name -contains 'ai' -and $settings.ai -and
        $settings.ai.PSObject.Properties.Name -contains 'models' -and $settings.ai.models -and
        $settings.ai.models.PSObject.Properties.Name -contains 'artClassification') {
        $configured = [string]$settings.ai.models.artClassification.modelPath
    }

    if (-not [string]::IsNullOrWhiteSpace($configured)) {
        return $configured
    }

    $defaultPath = Join-Path $PSScriptRoot '..\..\requirements\models\art-classifier.onnx'
    $resolved = Resolve-Path -LiteralPath $defaultPath -ErrorAction SilentlyContinue
    if ($resolved) {
        return $resolved.Path
    }

    return [System.IO.Path]::GetFullPath($defaultPath)
}

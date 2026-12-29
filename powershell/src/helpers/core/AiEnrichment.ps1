# ---------------------------------------------------------------------------
# Helper: AI enrichment configuration normalization
# ---------------------------------------------------------------------------
function Get-AiEnrichmentSettings {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][object]$Settings
    )

    $defaults = [PSCustomObject]@{
        enabled             = $true
        provider            = 'auto'
        confidenceThreshold = 'medium'
        nsfwEnabled             = $false
        nsfwModelPath           = $null
        nsfwProvider            = 'auto'
        nsfwConfidenceThreshold = 0.5
    }

    # When batch settings are supplied, read from them directly (pipeline path).
    # Fall back to global disk settings when no batch settings are provided (standalone call path).
    if ($null -ne $Settings -and $Settings.PSObject.Properties.Name -contains 'ai' -and $null -ne $Settings.ai) {
        $ai = $Settings.ai
        $enabled             = if ($ai.PSObject.Properties.Name -contains 'enabled') { [bool]$ai.enabled } else { $true }
        $provider            = if ($ai.PSObject.Properties.Name -contains 'provider' -and $ai.provider -in @('auto','cpu','gpu')) { [string]$ai.provider } else { 'auto' }
        $confidenceThreshold = if ($ai.PSObject.Properties.Name -contains 'confidenceThreshold') { [string]$ai.confidenceThreshold } else { 'medium' }

        $nsfwEnabled             = $false
        $nsfwModelPath           = $null
        $nsfwProvider            = 'auto'
        $nsfwConfidenceThreshold = 0.5

        $aiModels = if ($Settings.ai.PSObject.Properties.Name -contains 'models') { $Settings.ai.models } else { $null }
        if ($null -ne $aiModels -and $aiModels.PSObject.Properties.Name -contains 'nsfwDetector' -and $null -ne $aiModels.nsfwDetector) {
            $nsfw = $aiModels.nsfwDetector
            $nsfwEnabled             = if ($nsfw.PSObject.Properties.Name -contains 'enabled') { [bool]$nsfw.enabled } else { $false }
            $nsfwModelPath           = if ($nsfw.PSObject.Properties.Name -contains 'modelPath') { [string]$nsfw.modelPath } else { $null }
            $nsfwProvider            = if ($nsfw.PSObject.Properties.Name -contains 'provider' -and $nsfw.provider -in @('auto','cpu','gpu')) { [string]$nsfw.provider } else { 'auto' }
            $nsfwConfidenceThreshold = if ($nsfw.PSObject.Properties.Name -contains 'confidenceThreshold') { try { [double]$nsfw.confidenceThreshold } catch { 0.5 } } else { 0.5 }
        }

        return [PSCustomObject]@{
            enabled             = $enabled
            provider            = $provider
            confidenceThreshold = $confidenceThreshold
            nsfwEnabled             = $nsfwEnabled
            nsfwModelPath           = if ([string]::IsNullOrWhiteSpace($nsfwModelPath)) { $null } else { $nsfwModelPath }
            nsfwProvider            = $nsfwProvider
            nsfwConfidenceThreshold = $nsfwConfidenceThreshold
        }
    }

    # No batch settings — read from global disk configuration.
    $globalCfg = Get-GlobalSettings
    $ai = if ($null -ne $globalCfg -and $globalCfg.PSObject.Properties.Name -contains 'ai') { $globalCfg.ai } else { $null }
    if ($null -eq $ai) {
        return $defaults
    }
    $enabled             = if ($ai.PSObject.Properties.Name -contains 'enabled') { [bool]$ai.enabled } else { $true }
    $provider            = 'auto'
    $confidenceThreshold = 'medium'

    $nsfwEnabled             = $false
    $nsfwModelPath           = $null
    $nsfwProvider            = 'auto'
    $nsfwConfidenceThreshold = 0.5

    $globalAiModels = if ($null -ne $ai -and $ai.PSObject.Properties.Name -contains 'models') { $ai.models } else { $null }
    $nsfw = if ($null -ne $globalAiModels -and $globalAiModels.PSObject.Properties.Name -contains 'nsfwDetector') { $globalAiModels.nsfwDetector } else { $null }
    if ($null -ne $nsfw) {
        $nsfwEnabled             = if ($nsfw.PSObject.Properties.Name -contains 'enabled') { [bool]$nsfw.enabled } else { $false }
        $nsfwModelPath           = if ($nsfw.PSObject.Properties.Name -contains 'modelPath') { [string]$nsfw.modelPath } else { $null }
        $nsfwProvider            = if ($nsfw.PSObject.Properties.Name -contains 'provider' -and $nsfw.provider -in @('auto','cpu','gpu')) { [string]$nsfw.provider } else { 'auto' }
        $nsfwConfidenceThreshold = if ($nsfw.PSObject.Properties.Name -contains 'confidenceThreshold') { try { [double]$nsfw.confidenceThreshold } catch { 0.5 } } else { 0.5 }
    }

    return [PSCustomObject]@{
        enabled             = $enabled
        provider            = $provider
        confidenceThreshold = $confidenceThreshold
        nsfwEnabled             = $nsfwEnabled
        nsfwModelPath           = if ([string]::IsNullOrWhiteSpace($nsfwModelPath)) { $null } else { $nsfwModelPath }
        nsfwProvider            = $nsfwProvider
        nsfwConfidenceThreshold = $nsfwConfidenceThreshold
    }
}

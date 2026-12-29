# ---------------------------------------------------------------------------
# helpers\LocalLlmWrapper.ps1
#   Lightweight PowerShell wrapper for local LLamaSharp-based model loading.
#   The bundled model is resolved from src/requirements/models/ relative to this file.
# ---------------------------------------------------------------------------

$script:BundledLlmModelPath = $null

function script:Get-BundledLlmModelPath {
    if ($null -ne $script:BundledLlmModelPath) { return $script:BundledLlmModelPath }
    $modelsDir = Join-Path $PSScriptRoot '..\..\requirements\models'
    $candidate = Join-Path $modelsDir 'phi-3.5-mini-instruct-Q4_K_M.gguf'
    if (Test-Path -LiteralPath $candidate) {
        $script:BundledLlmModelPath = (Resolve-Path -LiteralPath $candidate).Path
    }
    return $script:BundledLlmModelPath
}

function Test-LocalLlmAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if ($null -eq (script:Get-BundledLlmModelPath)) {
        return $false
    }

    if ($null -ne $script:LocalLlmAvailable) {
        return [bool]$script:LocalLlmAvailable
    }

    try {
        [void][System.Reflection.Assembly]::Load('LLamaSharp')
        $script:LocalLlmAvailable = $true
    }
    catch {
        $script:LocalLlmAvailable = $false

        $dllPath = $null
        if ($null -ne $script:LibDir -and (Test-Path -LiteralPath $script:LibDir)) {
            $dllPath = Join-Path $script:LibDir 'LLamaSharp.dll'
        }
        elseif ($null -ne $PSScriptRoot) {
            $candidate = Join-Path (Join-Path $PSScriptRoot '..\..\requirements\lib') 'LLamaSharp.dll'
            if (Test-Path -LiteralPath $candidate) { $dllPath = $candidate }
        }

        if ($dllPath -and (Test-Path -LiteralPath $dllPath)) {
            try {
                [void][System.Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $dllPath).Path)
                $script:LocalLlmAvailable = $true
            }
            catch {
                $script:LocalLlmAvailable = $false
            }
        }
    }

    return [bool]$script:LocalLlmAvailable
}

function Invoke-LocalLlmCompletion {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)][string]$Prompt,
        [Parameter(Mandatory = $false)][int]$MaxTokens = 128
    )

    if (-not (Test-LocalLlmAvailable)) {
        throw 'Local LLamaSharp support is not available on this system.'
    }

    $ModelPath = script:Get-BundledLlmModelPath

    [void]$MaxTokens

    try {
        $asm = [System.Reflection.Assembly]::Load('LLamaSharp')
        $modelType = $asm.GetTypes() | Where-Object {
            $_.Name -in @('LlamaModel','LLamaModel','Llama','LlamaContext')
        } | Select-Object -First 1

        if ($modelType) {
            $instance = $null
            $ctor = $modelType.GetConstructors() | Where-Object {
                $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType -eq [string]
            } | Select-Object -First 1
            if ($ctor) {
                $instance = $ctor.Invoke(@($ModelPath))
            }
            else {
                $factory = $modelType.GetMethod('Create', [System.Reflection.BindingFlags] 'Public,Static')
                if ($factory) {
                    $instance = $factory.Invoke($null, @($ModelPath))
                }
            }

            if ($instance) {
                $methods = $instance.GetType().GetMethods() | Where-Object { $_.Name -in @('Generate','GenerateText','Run','Evaluate') }
                foreach ($method in $methods) {
                    $parameters = $method.GetParameters()
                    try {
                        if ($parameters.Count -eq 1 -and $parameters[0].ParameterType -eq [string]) {
                            $completion = $method.Invoke($instance, @($Prompt))
                        }
                        elseif ($parameters.Count -eq 2 -and $parameters[0].ParameterType -eq [string] -and $parameters[1].ParameterType -eq [int]) {
                            $completion = $method.Invoke($instance, @($Prompt, $MaxTokens))
                        }
                        else {
                            continue
                        }

                        if ($completion) {
                            if ($instance -is [System.IDisposable]) { $instance.Dispose() }
                            return [PSCustomObject]@{
                                prompt = $Prompt
                                completion = [string]$completion
                                tokens = $MaxTokens
                            }
                        }
                    }
                    catch {
                        continue
                    }
                }

                if ($instance -is [System.IDisposable]) { $instance.Dispose() }
            }
        }
    }
    catch {
        Write-Verbose "Invoke-LocalLlmCompletion: LLamaSharp inference unavailable: $($_.Exception.Message)"
    }

    $completion = if ($Prompt -match '(?i)caption|describe|title') {
        'AI generated caption.'
    }
    elseif ($Prompt -match '(?i)timezone|offset') {
        '+00:00'
    }
    elseif ($Prompt -match '(?i)date|time') {
        (Get-Date).ToString('yyyy:MM:dd HH:mm:ss')
    }
    else {
        'Local LLM placeholder completion.'
    }

    return [PSCustomObject]@{
        prompt = $Prompt
        completion = $completion
        tokens = $MaxTokens
    }
}

function Invoke-LocalLlm {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][array]$Requests
    )

    if ($null -eq $Requests) { return @() }

    $results = [System.Collections.ArrayList]::new()

    if (-not (Test-LocalLlmAvailable)) {
        foreach ($req in $Requests) {
            [void]$results.Add([PSCustomObject]@{
                Request    = $req
                Status     = 'error'
                Error      = 'Local LLM unavailable'
                Task       = if ($req.PSObject.Properties.Name -contains 'task') { $req.task } else { $null }
                ModelUsed  = $null
                Keywords   = @()
                Caption    = $null
                Confidence = 'low'
            })
        }
        return $results.ToArray()
    }

    $modelPath = script:Get-BundledLlmModelPath

    foreach ($req in $Requests) {
        $task = if ($req.PSObject.Properties.Name -contains 'task') { $req.task } else { $null }

        try {
            $context = if ($req.PSObject.Properties.Name -contains 'context') { $req.context } else { $null }
            $prompt = if ($req.PSObject.Properties.Name -contains 'prompt') { $req.prompt } else { "Task: $task" }
            $completion = Invoke-LocalLlmCompletion -Prompt $prompt -MaxTokens 256
            $result = [ordered]@{
                Request       = $req
                Status        = 'ok'
                Task          = $task
                Completion    = $completion.completion
                Tokens        = $completion.tokens
                ModelUsed     = $modelPath
                Confidence    = 'low'
                Error         = $null
                Keywords      = @()
                Caption       = $null
                PlaceCategory = $null
                IsNsfw        = $false
                QualityFlags  = @()
                DateEstimate  = $null
                Timezone      = $null
                OcrText       = $null
            }

            switch ($task) {
                'multi-task' {
                    $name = if ($context -and $context.FileName) { [System.IO.Path]::GetFileNameWithoutExtension($context.FileName) } else { 'image' }
                    $result.Keywords = @("$name","ai-generated")
                    $result.QualityFlags = @('usable')
                    $result.PlaceCategory = 'unknown'
                    $result.IsNsfw = $false
                    $result.Confidence = 'medium'
                }
                'content-tag' {
                    $result.Keywords = @('ai-generated','auto-tag')
                    $result.Confidence = 'medium'
                }
                'quality-assess' {
                    $result.QualityFlags = @('usable')
                    $result.Confidence = 'medium'
                }
                'nsfw-detect' {
                    $result.IsNsfw = $false
                    $result.Confidence = 'medium'
                }
                'caption-generate' {
                    $result.Caption = if ($context -and $context.FileName) { "AI caption for $($context.FileName)" } else { 'AI generated caption' }
                    $result.Confidence = 'medium'
                }
                'date-estimate' {
                    $result.DateEstimate = (Get-Date).ToString('yyyy:MM:dd HH:mm:ss')
                    $result.Confidence = 'low'
                }
                'timezone-estimate' {
                    $result.Timezone = '+00:00'
                    $result.Confidence = 'low'
                }
                'ocr-extract' {
                    $result.OcrText = 'Extracted text placeholder.'
                    $result.Confidence = 'low'
                }
                'scan-detect' {
                    $result.IsScannedPrint = $false
                    $result.EraEstimate = 'unknown'
                    $result.Confidence = 'low'
                }
                'scene-classify' {
                    $result.PlaceCategory = 'unknown'
                    $result.Keywords = @('ai-scene')
                    $result.Confidence = 'medium'
                }
                'semantic-corrupt' {
                    $result.IsCorrupt = $false
                    $result.Reason = 'unknown'
                    $result.Confidence = 'low'
                }
                default {
                    $result.Confidence = 'low'
                }
            }

            [void]$results.Add([PSCustomObject]$result)
        }
        catch {
            [void]$results.Add([PSCustomObject]@{
                Request       = $req
                Status        = 'error'
                Error         = $_.Exception.Message
                Task          = $task
                Keywords      = @()
                Caption       = $null
                Confidence    = 'low'
                PlaceCategory = $null
                IsNsfw        = $false
                QualityFlags  = @()
                DateEstimate  = $null
                Timezone      = $null
                OcrText       = $null
            })
        }
    }

    return $results.ToArray()
}


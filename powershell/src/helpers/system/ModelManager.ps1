# ---------------------------------------------------------------------------
# Model Lifecycle Manager
# Checks AI model files against a remote manifest on pipeline start,
# downloads updates in the background, and gates model-dependent steps.
# All functions are private (not exported from the module).
# ---------------------------------------------------------------------------

$script:ModelManifestUrl = 'https://raw.githubusercontent.com/user/PsScripts/main/src/requirements/models/model-manifest.json'

# In-process manifest cache — avoids redundant HTTP round-trips within the same pipeline run.
$script:ModelManifestCache     = $null
$script:ModelManifestCachedAt  = [datetime]::MinValue
$script:ModelManifestCacheTtl  = [timespan]::FromMinutes(5)

# Maps model name keys to the setting block name under batch.settings.processing.
# Exception: 'llm' uses batch.settings.ai (not batch.settings.processing) — handled explicitly.
$script:ModelSettingKeyMap = [ordered]@{
    nsfw            = 'nsfwDetector'
    artClassifier   = 'artClassification'
    sceneClassifier = 'sceneClassifier'
    outfitClassifier = 'outfitClassification'
    faceDetection   = 'faceDetection'
    llm             = $null
}

# Timeout in seconds for Wait-Job per model type.
$script:ModelWaitTimeoutMap = @{
    nsfw             = 300
    artClassifier    = 300
    sceneClassifier  = 300
    outfitClassifier = 300
    faceDetection    = 300
    llm              = 1800
    onnxRuntime      = 600
}

function Get-ModelSettingsBatch {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $false)][object]$Batch
    )

    if ($null -ne $Batch -and $Batch.PSObject.Properties.Name -contains 'settings' -and $null -ne $Batch.settings) {
        return $Batch
    }

    $settings = Get-GlobalSettings
    if ($null -eq $settings) {
        $settings = [PSCustomObject]@{}
    }

    return [PSCustomObject]@{ settings = $settings }
}

function Get-ModelManifestCachePath {
    $modelsDir = Join-Path $PSScriptRoot '..\..\requirements\models'
    return Join-Path $modelsDir 'model-manifest.cached.json'
}

function Get-ModelManifestPath {
    $modelsDir = Join-Path $PSScriptRoot '..\..\requirements\models'
    return Join-Path $modelsDir 'model-manifest.json'
}

function Get-ModelManifest {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    # Return in-process cache if still fresh (avoids duplicate HTTP fetches within a pipeline run).
    if ($null -ne $script:ModelManifestCache -and
        ([datetime]::UtcNow - $script:ModelManifestCachedAt) -lt $script:ModelManifestCacheTtl) {
        return $script:ModelManifestCache
    }

    $cachePath = Get-ModelManifestCachePath
    $repoPath = Get-ModelManifestPath
    $raw = $null

    try {
        $response = Invoke-WebRequest -Uri $script:ModelManifestUrl -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
        if ($response.StatusCode -eq 200) {
            $raw = $response.Content
            try {
                $raw | Set-Content -LiteralPath $cachePath -Encoding UTF8 -Force
            }
            catch {
                Write-Verbose "Get-ModelManifest: unable to write cache at '$cachePath': $($_.Exception.Message)"
            }
        }
    }
    catch {
        $__msg = $_.Exception.Message
        $__is404 = $__msg -match '404'
        $__level = if ($__is404) { 'Debug' } else { 'Warning' }
        Write-ProcessingLog -Level $__level -EventType 'ModelManifest' -Function 'Get-ModelManifest' `
            -Message "Failed to fetch remote model manifest: $__msg Attempting cached fallback."
    }

    if ($null -eq $raw -and (Test-Path -LiteralPath $cachePath)) {
        try {
            $raw = Get-Content -LiteralPath $cachePath -Raw -Encoding UTF8
        }
        catch {
            Write-Verbose "Get-ModelManifest: unable to read cache at '$cachePath': $($_.Exception.Message)"
        }
    }

    if ($null -eq $raw -and (Test-Path -LiteralPath $repoPath)) {
        try {
            $raw = Get-Content -LiteralPath $repoPath -Raw -Encoding UTF8
            Write-Verbose "Get-ModelManifest: falling back to repo manifest at '$repoPath'"
        }
        catch {
            Write-Verbose "Get-ModelManifest: unable to read repo manifest at '$repoPath': $($_.Exception.Message)"
        }
    }

    if ($null -eq $raw) {
        Write-ProcessingLog -Level 'Warning' -EventType 'ModelManifest' -Function 'Get-ModelManifest' `
            -Message 'Model manifest unavailable (no network, no cache, no repo fallback). Update checks will be skipped.'
        return $null
    }

    try {
        $obj = $raw | ConvertFrom-Json -AsHashtable
        $script:ModelManifestCache    = $obj
        $script:ModelManifestCachedAt = [datetime]::UtcNow
        return $obj
    }
    catch {
        Write-ProcessingLog -Level 'Warning' -EventType 'ModelManifest' -Function 'Get-ModelManifest' `
            -Message "Failed to parse model manifest JSON: $($_.Exception.Message)"
        return $null
    }
}

function Get-ModelCustomPath {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $false)][object]$Batch
    )

    $effectiveBatch = Get-ModelSettingsBatch -Batch $Batch

    try {
        if ($ModelName -eq 'llm') {
            return [string]$effectiveBatch.settings.ai.modelPath
        }

        $settingKey = $script:ModelSettingKeyMap[$ModelName]
        return [string]$effectiveBatch.settings.ai.models.$settingKey.modelPath
    }
    catch {
        Write-Verbose "Get-ModelCustomPath($ModelName): $($_.Exception.Message)"
        return $null
    }
}

function Test-ModelIsCustomPath {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $false)][object]$Batch
    )

    $modelPath = Get-ModelCustomPath -ModelName $ModelName -Batch $Batch
    return (-not [string]::IsNullOrWhiteSpace($modelPath))
}

function New-ModelFailureJob {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([System.Management.Automation.Job])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $true)][string]$Message
    )

    if (-not $PSCmdlet.ShouldProcess($ModelName, 'Create model failure job')) {
        return $null
    }

    return Start-ThreadJob -ScriptBlock {
        param($name, $msg)
        return @{ Success = $false; Error = "[$name] $msg" }
    } -ArgumentList $ModelName, $Message
}

function Resolve-ModelBundledPath {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $false)][hashtable]$Manifest
    )

    $modelsDir = Join-Path $PSScriptRoot '..\..\requirements\models'
    $modelsDir = [System.IO.Path]::GetFullPath($modelsDir)

    $fileNames = @{
        nsfw             = 'nsfw_image_detection.onnx'
        artClassifier    = 'art-classifier.onnx'
        sceneClassifier  = 'places365-resnet50.onnx'
        outfitClassifier = 'outfit-classifier.onnx'
        faceDetection    = 'face-detection.onnx'
        llm              = 'phi-3.5-mini-instruct-Q4_K_M.gguf'
    }

    if ($Manifest -and $Manifest.models -and $Manifest.models[$ModelName]) {
        $bundledPath = $Manifest.models[$ModelName].bundledPath
        if (-not [string]::IsNullOrWhiteSpace($bundledPath)) {
            $repoRoot = Join-Path $PSScriptRoot '..\..\..'
            $repoRoot = [System.IO.Path]::GetFullPath($repoRoot)
            return Join-Path $repoRoot $bundledPath
        }
    }

    $filename = $fileNames[$ModelName]
    if (-not $filename) { throw "Resolve-ModelBundledPath: unknown model '$ModelName'" }
    return Join-Path $modelsDir $filename
}

function Get-PreferredModelVariant {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $false)][hashtable]$Manifest
    )

    if ($null -eq $Manifest -or $null -eq $Manifest.models -or $null -eq $Manifest.models[$ModelName]) { return $null }
    $entry = $Manifest.models[$ModelName]
    if ($null -eq $entry.variants) { return $null }

    $hasInt8 = $null -ne $entry.variants.int8
    $hasFp16 = $null -ne $entry.variants.fp16

    if ($hasFp16) {
        try {
            $controllers = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
            foreach ($vc in $controllers) {
                $vendor = [string]$vc.AdapterCompatibility
                $name = [string]$vc.Name
                $ram = 0L
                try { $ram = [long]$vc.AdapterRAM } catch { $ram = 0L }
                if (($vendor -match 'NVIDIA' -or $name -match 'GeForce|Quadro|Tesla') -and $ram -ge 2GB) {
                    return 'fp16'
                }
            }
        }
        catch {
            Write-Verbose "Get-PreferredModelVariant($ModelName): unable to inspect GPU capabilities: $($_.Exception.Message)"
        }
    }

    if ($hasInt8) { return 'int8' }
    return $null
}

function Resolve-ModelManifestEntry {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $false)][hashtable]$Manifest
    )

    if ($null -eq $Manifest -or $null -eq $Manifest.models -or $null -eq $Manifest.models[$ModelName]) { return $null }

    $entry = $Manifest.models[$ModelName]
    $variantName = Get-PreferredModelVariant -ModelName $ModelName -Manifest $Manifest
    if ([string]::IsNullOrWhiteSpace($variantName)) { return $entry }
    if ($null -eq $entry.variants -or $null -eq $entry.variants[$variantName]) { return $entry }

    $variantEntry = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($k in $entry.Keys) { $variantEntry[$k] = $entry[$k] }
    foreach ($k in $entry.variants[$variantName].Keys) { $variantEntry[$k] = $entry.variants[$variantName][$k] }
    $variantEntry['selectedVariant'] = $variantName
    return $variantEntry
}

function Get-ModelOnDiskHash {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath
    )

    if (-not (Test-Path -LiteralPath $FilePath)) { return $null }

    # Sidecar cache: "<file>.sha256" stores "<hash> <ticks>" so large model files
    # are not rehashed on every run unless the file has been modified.
    $sidecar = "$FilePath.sha256"
    if (Test-Path -LiteralPath $sidecar) {
        try {
            $line = Get-Content -LiteralPath $sidecar -Raw
            $parts = $line.Trim() -split '\s+'
            if ($parts.Count -eq 2) {
                $cachedHash = $parts[0]
                $cachedTicks = [long]$parts[1]
                $currentTicks = (Get-Item -LiteralPath $FilePath).LastWriteTime.Ticks
                if ($cachedTicks -eq $currentTicks) { return $cachedHash }
            }
        }
        catch {
            Write-Verbose "Get-ModelOnDiskHash: ignoring invalid sidecar '$sidecar': $($_.Exception.Message)"
        }
    }

    $hash = (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256).Hash.ToLower()

    try {
        $ticks = (Get-Item -LiteralPath $FilePath).LastWriteTime.Ticks
        "$hash $ticks" | Set-Content -LiteralPath "$FilePath.sha256" -Encoding ASCII -Force
    }
    catch {
        Write-Verbose "Get-ModelOnDiskHash: unable to write sidecar for '$FilePath': $($_.Exception.Message)"
    }

    return $hash
}

function Get-ModelIdentityString {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelPath
    )

    $filename = [System.IO.Path]::GetFileName($ModelPath)
    if (-not (Test-Path -LiteralPath $ModelPath)) {
        return "$filename (not found)"
    }
    $hash = Get-ModelOnDiskHash -FilePath $ModelPath
    $shortHash = if ($hash) { $hash.Substring(0, 12) } else { 'unknown' }
    return "$filename (sha256: $shortHash)"
}

function Invoke-ModelUpdateJob {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([System.Management.Automation.Job])]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $true)][hashtable]$ManifestEntry,
        [Parameter(Mandatory = $true)][string]$DestPath
    )

    $downloadUrl = $ManifestEntry.downloadUrl
    $expectedHash = $ManifestEntry.sha256
    $filename = $ManifestEntry.filename
    $tmpPath = Join-Path $env:TEMP "$filename.tmp"

    Write-ProcessingLog -Level 'Info' -EventType 'ModelDownload' -Function 'ModelManager' `
        -Message "Model '$ModelName' is stale or missing — starting background download."

    return Start-ThreadJob -ScriptBlock {
        param($url, $dest, $tmp, $expected, $name)

        $result = @{ Success = $false; Error = $null }
        try {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
            Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -ErrorAction Stop
            $actual = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLower()
            if ($actual -ne $expected.ToLower()) {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                $result.Error = "SHA-256 mismatch for '$name': expected $expected, got $actual"
            }
            else {
                $destDir = Split-Path -Path $dest -Parent
                if (-not (Test-Path -LiteralPath $destDir)) {
                    New-Item -Path $destDir -ItemType Directory -Force | Out-Null
                }
                Move-Item -LiteralPath $tmp -Destination $dest -Force
                $result.Success = $true
            }
        }
        catch {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            $result.Error = $_.Exception.Message
        }

        return $result
    } -ArgumentList $downloadUrl, $DestPath, $tmpPath, $expectedHash, $ModelName
}

function Invoke-ModelPreflight {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $false)][object]$Batch
    )

    $state = @{}
    Write-ProcessingLog -Level 'Info' -EventType 'ModelCheck' -Function 'ModelManager' `
        -Message 'Validating AI models.'

    $manifest = Get-ModelManifest
    $effectiveBatch = Get-ModelSettingsBatch -Batch $Batch

    foreach ($modelName in $script:ModelSettingKeyMap.Keys) {
        $state[$modelName] = $null

        $enabled = $false
        try {
            if ($modelName -eq 'llm') {
                $enabled = [bool]$effectiveBatch.settings.ai.enabled
            }
            else {
                $settingKey = $script:ModelSettingKeyMap[$modelName]
                $enabled = [bool]$effectiveBatch.settings.ai.models.$settingKey.enabled
            }
        }
        catch {
            Write-Verbose "Invoke-ModelPreflight($modelName): unable to evaluate enabled flag: $($_.Exception.Message)"
        }

        if (-not $enabled) { continue }

        $customPath = Get-ModelCustomPath -ModelName $modelName -Batch $effectiveBatch
        $destPath = Resolve-ModelBundledPath -ModelName $modelName -Manifest $manifest

        if (-not [string]::IsNullOrWhiteSpace($customPath)) {
            if (-not (Test-Path -LiteralPath $customPath)) {
                if (Test-Path -LiteralPath $destPath) {
                    Write-ProcessingLog -Level 'Warning' -EventType 'ModelCheck' -Function 'ModelManager' `
                        -Message "Model '$modelName' custom path was not found ('$customPath'). Falling back to bundled model at '$destPath'."
                }
                else {
                    $state[$modelName] = New-ModelFailureJob -ModelName $modelName -Message "Custom model path for '$modelName' does not exist: $customPath"
                    Write-ProcessingLog -Level 'Error' -EventType 'ModelCheck' -Function 'ModelManager' `
                        -Message "Model '$modelName' is enabled with a custom path, but the file was not found: $customPath"
                    continue
                }
            }
            else {
                Write-ProcessingLog -Level 'Info' -EventType 'ModelCheck' -Function 'ModelManager' `
                    -Message "Model '$modelName' uses a custom path and is present on disk. Skipping update check."
                continue
            }
        }

        if ($null -eq $manifest -or $null -eq $manifest.models -or $null -eq $manifest.models[$modelName]) {
            if (-not (Test-Path -LiteralPath $destPath)) {
                $state[$modelName] = New-ModelFailureJob -ModelName $modelName -Message "Model '$modelName' is enabled but missing and manifest is unavailable."
                Write-ProcessingLog -Level 'Error' -EventType 'ModelCheck' -Function 'ModelManager' `
                    -Message "Model '$modelName' is enabled, but no manifest entry is available and the bundled model is missing: $destPath"
                continue
            }

            Write-ProcessingLog -Level 'Info' -EventType 'ModelCheck' -Function 'ModelManager' `
                -Message "Model '$modelName': manifest unavailable, but bundled model is present. Skipping update check."
            continue
        }

        $manifestEntry = Resolve-ModelManifestEntry -ModelName $modelName -Manifest $manifest
        if ($null -eq $manifestEntry) {
            continue
        }

        if ($manifestEntry.ContainsKey('filename')) {
            $destPath = Join-Path (Split-Path -Parent $destPath) ([string]$manifestEntry.filename)
        }
        $expectedHash = [string]$manifestEntry.sha256
        $onDiskHash = Get-ModelOnDiskHash -FilePath $destPath

        if (-not [string]::IsNullOrWhiteSpace($expectedHash) -and $onDiskHash -and $onDiskHash -eq $expectedHash.ToLower()) {
            Write-ProcessingLog -Level 'Info' -EventType 'ModelCheck' -Function 'ModelManager' `
                -Message "Model '$modelName' is current (using hash match)."
            continue
        }

        if ([string]::IsNullOrWhiteSpace($manifestEntry.downloadUrl) -or [string]::IsNullOrWhiteSpace($manifestEntry.filename)) {
            Write-ProcessingLog -Level 'Warning' -EventType 'ModelCheck' -Function 'ModelManager' `
                -Message "Model '$modelName' has incomplete manifest entry; skipping update job."
            continue
        }

        $state[$modelName] = Invoke-ModelUpdateJob -ModelName $modelName -ManifestEntry $manifestEntry -DestPath $destPath
    }

    # OnnxRuntime DLL tier check — runs independently of per-model checks.
    $state['onnxRuntime'] = $null
    if ($null -ne $manifest -and $manifest.ContainsKey('onnxPackages')) {
        if (-not (Test-OnnxLibCurrent -Manifest $manifest)) {
            $tier = Get-PreferredOnnxTier
            $tierEntry = $manifest.onnxPackages.tiers[$tier]
            if ($null -ne $tierEntry) {
                $libDir = script:Get-ModelLibDir
                $state['onnxRuntime'] = Invoke-OnnxLibUpdateJob -Tier $tier -TierEntry $tierEntry -LibDir $libDir
            }
        }
    }

    return $state
}

function Get-ModelMemoryReserveBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][object]$Batch
    )

    $manifest = Get-ModelManifest
    $maxReserveBytes = 0L
    $effectiveBatch = Get-ModelSettingsBatch -Batch $Batch

    foreach ($modelName in $script:ModelSettingKeyMap.Keys) {
        $enabled = $false
        try {
            if ($modelName -eq 'llm') {
                $enabled = [bool]$effectiveBatch.settings.ai.enabled
            }
            else {
                $settingKey = $script:ModelSettingKeyMap[$modelName]
                $enabled = [bool]$effectiveBatch.settings.ai.models.$settingKey.enabled
            }
        }
        catch {
            Write-Verbose "Get-ModelMemoryReserveBytes($modelName): unable to evaluate enabled flag: $($_.Exception.Message)"
        }

        if (-not $enabled) { continue }

        $reserveBytes = Get-ModelManifestMemoryBytes -ModelName $modelName -Manifest $manifest
        if ($reserveBytes -gt $maxReserveBytes) {
            $maxReserveBytes = $reserveBytes
        }
    }

    return $maxReserveBytes
}

function Get-ModelManifestMemoryBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $false)][object]$Manifest
    )

    $bytes = 0L
    try {
        if ($null -ne $Manifest -and $Manifest.models -and $Manifest.models[$ModelName]) {
            $entry = Resolve-ModelManifestEntry -ModelName $ModelName -Manifest $Manifest
            if ($null -ne $entry.memoryBytes) {
                $bytes = [long]$entry.memoryBytes
            }
        }
    }
    catch {
        Write-Verbose "Get-ModelManifestMemoryBytes($ModelName): unable to parse memoryBytes: $($_.Exception.Message)"
        $bytes = 0L
    }

    if ($bytes -gt 0) { return $bytes }
    return Get-DefaultModelMemoryReserveBytes -ModelName $ModelName
}

function Get-DefaultModelMemoryReserveBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName
    )

    switch ($ModelName) {
        'llm' { return 4GB }
        'nsfw' { return 512MB }
        'artClassifier' { return 512MB }
        'sceneClassifier' { return 512MB }
        'faceDetection' { return 256MB }
        'outfitClassifier' { return 512MB }
        default { return 1GB }
    }
}

function script:Get-ModelLibDir {
    $modelsDir = $PSScriptRoot
    $libDir = Join-Path (Split-Path (Split-Path $modelsDir -Parent) -Parent) 'lib'
    return [System.IO.Path]::GetFullPath($libDir)
}

function Test-OnnxLibCurrent {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $false)][hashtable]$Manifest
    )

    if ($null -eq $Manifest -or -not $Manifest.ContainsKey('onnxPackages')) { return $true }

    $tier = Get-PreferredOnnxTier
    $tierEntry = $Manifest.onnxPackages.tiers[$tier]
    if ($null -eq $tierEntry) { return $true }

    $libDir = script:Get-ModelLibDir
    $managedDll = Join-Path $libDir 'Microsoft.ML.OnnxRuntime.dll'
    $nativeDll  = Join-Path $libDir 'onnxruntime.dll'

    if (-not (Test-Path -LiteralPath $managedDll) -or -not (Test-Path -LiteralPath $nativeDll)) {
        return $false
    }

    $managedHash = (Get-FileHash -LiteralPath $managedDll -Algorithm SHA256).Hash.ToLower()
    $nativeHash  = (Get-FileHash -LiteralPath $nativeDll  -Algorithm SHA256).Hash.ToLower()

    return ($managedHash -eq [string]$tierEntry.sha256ManagedDll -and
            $nativeHash  -eq [string]$tierEntry.sha256NativeDll)
}

function Invoke-OnnxLibUpdateJob {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([System.Management.Automation.Job])]
    param(
        [Parameter(Mandatory = $true)][string]$Tier,
        [Parameter(Mandatory = $true)][hashtable]$TierEntry,
        [Parameter(Mandatory = $true)][string]$LibDir
    )

    Write-ProcessingLog -Level 'Info' -EventType 'ModelDownload' -Function 'ModelManager' `
        -Message "OnnxRuntime DLLs for tier '$Tier' are stale or missing — starting background download."

    $packages = $TierEntry.packages
    if ($null -eq $packages) {
        return Start-ThreadJob -ScriptBlock {
            return @{ Success = $false; Error = "onnxPackages.tiers.$using:Tier.packages is missing from manifest." }
        }
    }

    return Start-ThreadJob -ScriptBlock {
        param($pkgs, $libDir, $tier)

        Add-Type -AssemblyName System.IO.Compression.FileSystem

        $result = @{ Success = $false; Error = $null }
        $tmpFiles = [System.Collections.Generic.List[string]]::new()

        try {
            if (-not (Test-Path -LiteralPath $libDir)) {
                New-Item -Path $libDir -ItemType Directory -Force | Out-Null
            }

            foreach ($pkg in $pkgs) {
                $tmpPath = Join-Path $env:TEMP ("onnxruntime-$tier-$($pkg.id)-$($pkg.version).tmp.nupkg")
                [void]$tmpFiles.Add($tmpPath)

                if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue }

                Invoke-WebRequest -Uri $pkg.downloadUrl -OutFile $tmpPath -UseBasicParsing -ErrorAction Stop

                $actualHash = (Get-FileHash -LiteralPath $tmpPath -Algorithm SHA256).Hash.ToLower()
                if ($actualHash -ne $pkg.sha256.ToLower()) {
                    $result.Error = "SHA-256 mismatch for package '$($pkg.id)': expected $($pkg.sha256), got $actualHash"
                    return $result
                }

                $zip = [System.IO.Compression.ZipFile]::OpenRead($tmpPath)
                try {
                    foreach ($fileSpec in $pkg.extractFiles) {
                        $entry = $zip.GetEntry($fileSpec.zipPath)
                        if ($null -eq $entry) {
                            $result.Error = "Entry '$($fileSpec.zipPath)' not found in package '$($pkg.id)'."
                            return $result
                        }
                        $destPath = Join-Path $libDir $fileSpec.destName
                        $destTmp  = "$destPath.tmp"
                        $entryStream = $entry.Open()
                        try {
                            $fs = [System.IO.File]::Create($destTmp)
                            try { $entryStream.CopyTo($fs) }
                            finally { $fs.Dispose() }
                        }
                        finally { $entryStream.Dispose() }
                        Move-Item -LiteralPath $destTmp -Destination $destPath -Force -ErrorAction Stop
                    }
                }
                finally {
                    $zip.Dispose()
                }
            }

            $result.Success = $true
        }
        catch {
            $result.Error = $_.Exception.Message
        }
        finally {
            foreach ($f in $tmpFiles) {
                if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
            }
        }

        return $result
    } -ArgumentList $packages, $LibDir, $Tier
}

function Wait-ModelReady {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $true)][hashtable]$State
    )

    $job = $State[$ModelName]
    if ($null -eq $job) { return }

    if ($script:ModelWaitTimeoutMap[$ModelName]) {
        $timeout = $script:ModelWaitTimeoutMap[$ModelName]
    }
    else {
        $timeout = 300
    }

    $completed = Wait-Job -Job $job -Timeout $timeout
    if (-not $completed) {
        Stop-Job -Job $job -ErrorAction SilentlyContinue
        Remove-Job -Job $job -ErrorAction SilentlyContinue
        throw "Wait-ModelReady: timed out waiting for model '$ModelName' download after ${timeout}s."
    }

    $result = Receive-Job -Job $job
    Remove-Job -Job $job -ErrorAction SilentlyContinue

    if (-not $result -or -not $result.Success) {
        if ($result -and $result.Error) {
            $err = $result.Error
        }
        else {
            $err = 'unknown error'
        }
        Write-ProcessingLog -Level 'Error' -EventType 'ModelDownload' -Function 'ModelManager' `
            -Message "Model '$ModelName' download failed: $err"
        throw "Wait-ModelReady: model '$ModelName' download failed: $err"
    }

    Write-ProcessingLog -Level 'Info' -EventType 'ModelDownload' -Function 'ModelManager' `
        -Message "Model '$ModelName' download complete and verified."
}


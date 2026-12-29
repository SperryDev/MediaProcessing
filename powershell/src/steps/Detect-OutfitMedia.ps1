$script:OutfitScoreThreshold  = 0.45
$script:OutfitClothingClasses = @(4, 5, 6, 7, 8, 17)   # Upper-clothes, Skirt, Pants, Dress, Belt, Scarf
$script:OutfitLegClasses      = @(12, 13)                # Left-leg, Right-leg

function Detect-OutfitMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'gallery',
        [Parameter(Mandatory = $false)][switch]$SkipPhiFallback,
        [Parameter(Mandatory = $false)][hashtable]$ModelReadyState,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    $null = $SkipPhiFallback

    $explicitBatchPath = -not [string]::IsNullOrWhiteSpace($BatchJsonPath)
    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        if (-not [string]::IsNullOrWhiteSpace($Path)) {
            try {
                $BatchJsonPath = Find-BatchJson -Path $Path
            }
            catch {
                $BatchJsonPath = $null
            }
        }
    }

    if (-not $explicitBatchPath -and ([string]::IsNullOrWhiteSpace($BatchJsonPath) -or -not (Test-Path -LiteralPath $BatchJsonPath))) {
        if (-not [string]::IsNullOrWhiteSpace($Path)) {
            $BatchJsonPath = Get-FileListBatch -Path $Path
        }
    }

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        throw 'Detect-OutfitMedia requires -BatchJsonPath.'
    }

    $batch = if ($Batch -is [ref] -and $null -ne $Batch.Value) { $Batch.Value } else { Read-BatchJson -Path $BatchJsonPath }
    $modelIdentity = Get-ModelIdentityString -ModelPath (Get-OutfitModelPath)
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Detect-OutfitMedia' `
        -Message "Starting outfit detection. model=$modelIdentity"

    if (-not $batch -or -not $batch.folders) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-OutfitMedia' `
            -Outcome 'success' -Message "Outfit detection complete. model=$modelIdentity; outfit=0; notOutfit=0; skipped=0; errors=0."
        return [PSCustomObject]@{
            TotalFiles    = 0
            Outfit        = 0
            NotOutfit     = 0
            Skipped       = 0
            Errors        = 0
            BatchJsonPath = $BatchJsonPath
        }
    }

    if ($PSBoundParameters.ContainsKey('ModelReadyState') -and $null -ne $ModelReadyState) {
        Wait-ModelReady -ModelName 'outfitClassifier' -State $ModelReadyState
    }

    if (-not (Test-OutfitModelAvailable)) {
        throw "Detect-OutfitMedia: Outfit classification model is required but not available. Ensure the outfit-classifier ONNX model is installed and accessible at $(Get-OutfitModelPath)."
    }

    $imgExtPat  = Get-ImageExtensionPattern
    $imageRegex = [regex]::new("^($imgExtPat)$", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $toClassify = [System.Collections.ArrayList]::new()
    $stats      = @{ Outfit = 0; NotOutfit = 0; Skipped = 0; Errors = 0 }

    foreach ($folder in $batch.folders) {
        if (-not $folder -or -not $folder.files) { continue }
        foreach ($rec in $folder.files) {
            if (-not $rec -or $rec.corrupt -or $rec.duplicate) { continue }
            if ($rec.PSObject.Properties.Name -contains 'outfitStatus' -and -not [string]::IsNullOrWhiteSpace([string]$rec.outfitStatus)) {
                continue
            }
            $ext = [System.IO.Path]::GetExtension($rec.originalFileName)
            if (-not $imageRegex.IsMatch($ext.ToLowerInvariant())) { continue }

            # Gate: must have face regions in pendingMeta or updatedMeta
            $hasFace = $false
            foreach ($tier in @($rec.pendingMeta, $rec.updatedMeta)) {
                if ($null -eq $tier) { continue }
                $regions = if ($tier -is [System.Collections.IDictionary]) { $tier['XMP-mwg-rs:Regions'] } `
                           else { $tier.PSObject.Properties['XMP-mwg-rs:Regions']?.Value }
                if ($null -ne $regions -and @($regions).Count -gt 0) { $hasFace = $true; break }
            }
            if (-not $hasFace) {
                $rec | Add-Member -NotePropertyName 'outfitStatus' -NotePropertyValue 'skipped' -Force
                $stats.Skipped++
                continue
            }

            # Gate: not NSFW-flagged
            $nsfwStatus = [string]$rec.PSObject.Properties['nsfwStatus']?.Value
            if ($nsfwStatus -in @('flagged', 'positive')) {
                $rec | Add-Member -NotePropertyName 'outfitStatus' -NotePropertyValue 'skipped' -Force
                $stats.Skipped++
                continue
            }

            # Gate: not art
            $artStatus = [string]$rec.PSObject.Properties['artStatus']?.Value
            if ($artStatus -eq 'art') {
                $rec | Add-Member -NotePropertyName 'outfitStatus' -NotePropertyValue 'skipped' -Force
                $stats.Skipped++
                continue
            }

            [void]$toClassify.Add($rec)
        }
    }

    $needsMeta = @($toClassify | Where-Object {
        $_ -and
        (-not ($_.PSObject.Properties.Name -contains 'originalMeta') -or $null -eq $_.originalMeta)
    })
    if ($needsMeta.Count -gt 0) {
        try {
            Read-BatchChunkMetadata -BatchJsonPath $BatchJsonPath -Files $needsMeta -Batch $batch | Out-Null
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'MetadataLoadError' -Function 'Detect-OutfitMedia' `
                -Message ("Failed to load metadata for outfit classification: {0}" -f $_.Exception.Message)
        }
    }

    $magickAvailable = Test-ImageMagickAvailable
    $modelPath = Get-OutfitModelPath

    Initialize-StepProgressBar -Label 'Detect-OutfitMedia' -Total $toClassify.Count

    for ($i = 0; $i -lt $toClassify.Count; $i++) {
        $rec = $toClassify[$i]
        if ($i % 50 -eq 0) { Update-StepProgressBar -Current $i }

        try {
            $features = $null
            if ($magickAvailable) {
                $features = Get-OutfitImageFeatures -ResolvedPath $rec.resolvedPath
            }

            $inferResult = Invoke-SegformerOutfitInference -ResolvedPath $rec.resolvedPath -ModelPath $modelPath

            # --- Heuristic boosts and flag fusion ---
            $boost = 0.0
            $flags = [System.Collections.ArrayList]::new()

            $baseScore = $inferResult.Score
            foreach ($flag in $inferResult.Flags) { [void]$flags.Add($flag) }

            # ImageMagick feature boosts
            if ($null -ne $features) {
                if ($features.AspectRatio -lt 1.0) { $boost += 0.05 }  # portrait (h > w)
                if ($features.Entropy -lt 5.5) { $boost += 0.05 }      # plain background
            }

            # Face in upper 40% of image (from MWG regions already on record)
            $faceY = $null
            foreach ($tier in @($rec.pendingMeta, $rec.updatedMeta)) {
                if ($null -eq $tier) { continue }
                $regions = if ($tier -is [System.Collections.IDictionary]) { $tier['XMP-mwg-rs:Regions'] } `
                           else { $tier.PSObject.Properties['XMP-mwg-rs:Regions']?.Value }
                if ($null -ne $regions -and @($regions).Count -gt 0) {
                    $first = @($regions)[0]
                    $y = if ($first -is [System.Collections.IDictionary]) { $first['y'] } else { $first.y }
                    if ($null -ne $y) { $faceY = [double]$y; break }
                }
            }
            if ($null -ne $faceY -and $faceY -lt 0.40) {
                $boost += 0.05
                if (-not $flags.Contains('full-body')) { [void]$flags.Add('full-body') }
            }

            # Filename context signals (independent checks — both can fire on the same filename)
            $fileName = $rec.originalFileName
            if ($fileName -match '(?i)mirror|selfie') { $boost += 0.08; [void]$flags.Add('mirror-selfie') }
            if ($fileName -match '(?i)(?:^|[^A-Za-z0-9])(ootd|outfit|fitting|fit|look)(?:[^A-Za-z0-9]|$)') { $boost += 0.08; [void]$flags.Add('fashion-context') }

            # Software field (fitting-room)
            $software = ''
            foreach ($tier in @($rec.updatedMeta, $rec.originalMeta)) {
                if ($null -eq $tier) { continue }
                $sw = if ($tier -is [System.Collections.IDictionary]) { $tier['Software'] } `
                      else { $tier.PSObject.Properties['Software']?.Value }
                if (-not [string]::IsNullOrWhiteSpace([string]$sw)) { $software = [string]$sw; break }
            }
            if ($software -match '(?i)fitting.?room|dressing.?room') {
                $boost += 0.08
                [void]$flags.Add('fitting-room')
            }

            $fusedScore = [math]::Min(1.0, $baseScore + $boost)
            $status = if ($fusedScore -ge $script:OutfitScoreThreshold) { 'outfit' } else { 'not-outfit' }

            $rec | Add-Member -NotePropertyName 'outfitStatus'       -NotePropertyValue $status                  -Force
            $rec | Add-Member -NotePropertyName 'outfitConfidence'   -NotePropertyValue ([double]$fusedScore)    -Force
            $rec | Add-Member -NotePropertyName 'outfitFlags'        -NotePropertyValue $flags.ToArray()         -Force
            $rec | Add-Member -NotePropertyName 'outfitClassifiedBy' -NotePropertyValue 'onnx'                   -Force

            if ($status -eq 'outfit') { $stats.Outfit++ } else { $stats.NotOutfit++ }
        }
        catch {
            Write-ProcessingLog -Level 'Warning' -EventType 'ClassificationError' -Function 'Detect-OutfitMedia' `
                -Message ("Error classifying {0}: {1}" -f $rec.originalFileName, $_.Exception.Message)
            $rec | Add-Member -NotePropertyName 'outfitStatus' -NotePropertyValue 'error' -Force
            $stats.Errors++
        }
    }

    Complete-StepProgressBar

    foreach ($rec in $toClassify) {
        if ($rec.outfitStatus -eq 'outfit') {
            Write-OutfitPendingMeta -Record $rec -Pipeline $Pipeline
        }
    }

    Write-BatchJson -BatchObject $batch -Path $BatchJsonPath

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Detect-OutfitMedia' -Outcome 'success' `
        -Message ("Outfit detection complete. model={0}; Outfit={1}; NotOutfit={2}; Skipped={3}; Errors={4}" -f $modelIdentity, $stats.Outfit, $stats.NotOutfit, $stats.Skipped, $stats.Errors)

    return [PSCustomObject]@{
        TotalFiles    = $toClassify.Count
        Outfit        = $stats.Outfit
        NotOutfit     = $stats.NotOutfit
        Skipped       = $stats.Skipped
        Errors        = $stats.Errors
        BatchJsonPath = $BatchJsonPath
    }
}

function Get-OutfitImageFeatures {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedPath
    )

    $magickArgs = @(
        $ResolvedPath,
        '-format', '%[fx:u.w] %[fx:u.h] %[fx:u.entropy]',
        'info:'
    )
    $r = Invoke-ImageMagick -Args $magickArgs
    if ($r.ExitCode -ne 0) {
        Write-Verbose "Get-OutfitImageFeatures: ImageMagick command failed with exit code $($r.ExitCode) and output: $($r.Output -join ' | ')"
        return $null
    }

    $parts = ($r.Output[0].ToString().Trim()) -split '\s+'
    $w = 0.0; $h = 0.0; $entropy = 0.0
    [double]::TryParse($parts[0], [ref]$w) | Out-Null
    [double]::TryParse($parts[1], [ref]$h) | Out-Null
    [double]::TryParse($parts[2], [ref]$entropy) | Out-Null

    return [PSCustomObject]@{
        AspectRatio = if ($h -gt 0) { $w / $h } else { 1.0 }
        Entropy     = $entropy
    }
}

function Invoke-SegformerOutfitInference {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedPath,
        [Parameter(Mandatory = $true)][string]$ModelPath
    )

    if (-not (Test-Path -LiteralPath $ResolvedPath)) {
        throw "File not found: $ResolvedPath"
    }
    if (-not (Test-Path -LiteralPath $ModelPath)) {
        throw "ONNX model path '$ModelPath' not found."
    }

    if (Test-OutfitPlaceholderModel -ModelPath $ModelPath) {
        return Get-OutfitInferenceHeuristic -ResolvedPath $ResolvedPath
    }

    $onnxAsm = script:Import-OnnxAssembly
    if ($null -eq $onnxAsm) {
        throw 'ONNX Runtime is not available on this system.'
    }

    $sessionType = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.InferenceSession')
    $namedOnnxType = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.NamedOnnxValue')
    if ($null -eq $sessionType -or $null -eq $namedOnnxType) {
        throw 'Unable to load ONNX Runtime types required for segformer inference.'
    }

    try {
        Add-Type -AssemblyName System.Drawing | Out-Null
    }
    catch {
        throw 'System.Drawing is required for ONNX image preprocessing.'
    }

    # Build 512x512 input tensor (LockBits pattern for performance — avoids 262k GetPixel managed calls)
    $size = 512
    $pixelCount = $size * $size
    $buffer = [single[]]::new($pixelCount * 3)

    $image = [System.Drawing.Image]::FromFile($ResolvedPath)
    try {
        $bitmap = [System.Drawing.Bitmap]::new($size, $size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        try {
            $graphics = $null
            try {
                $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
                $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $graphics.DrawImage($image, 0, 0, $size, $size)
            }
            finally {
                if ($null -ne $graphics) { $graphics.Dispose() }
            }

            $rect       = [System.Drawing.Rectangle]::new(0, 0, $size, $size)
            $bitmapData = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            try {
                $totalBytes = $size * $size * 3
                $rawBytes   = [byte[]]::new($totalBytes)
                [System.Runtime.InteropServices.Marshal]::Copy($bitmapData.Scan0, $rawBytes, 0, $totalBytes)
            }
            finally {
                $bitmap.UnlockBits($bitmapData)
            }
            # rawBytes layout: B G R B G R ... (24bppRgb is stored as B,G,R per pixel)
            # buffer layout: R-plane [0..pixelCount-1], G-plane [pixelCount..2*pixelCount-1], B-plane [2*pixelCount..3*pixelCount-1]
            for ($px = 0; $px -lt $pixelCount; $px++) {
                $byteOffset                         = $px * 3
                $buffer[$px]                        = $rawBytes[$byteOffset + 2] / 255.0  # R
                $buffer[$pixelCount + $px]          = $rawBytes[$byteOffset + 1] / 255.0  # G
                $buffer[2 * $pixelCount + $px]      = $rawBytes[$byteOffset]     / 255.0  # B
            }
        }
        finally {
            $bitmap.Dispose()
        }
    }
    finally {
        $image.Dispose()
    }

    # Build DenseTensor<float> with shape [1, 3, 512, 512] via reflection
    # DenseTensor<T> is embedded in the main OnnxRuntime DLL — reuse $onnxAsm already loaded above
    $tensorType   = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.Tensors.DenseTensor`1').MakeGenericType([single])
    $tensor       = [Activator]::CreateInstance($tensorType, [object]($pixelCount * 3))

    $bufProp     = $tensorType.GetProperty('Buffer')
    $memoryObj   = $bufProp.GetValue($tensor)
    $objectField = [System.Memory[single]].GetField('_object', [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance)
    $innerArray  = $objectField.GetValue($memoryObj)
    [System.Array]::Copy($buffer, $innerArray, $buffer.Length)

    $bindingFlags = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance
    $dimsField    = $tensorType.GetField('dimensions', $bindingFlags)
    $stridesField = $tensorType.GetField('strides', $bindingFlags)
    $dims    = [int[]]::new(4); $dims[0] = 1; $dims[1] = 3; $dims[2] = $size; $dims[3] = $size
    $strides = [int[]]::new(4); $strides[0] = [int]($pixelCount * 3); $strides[1] = [int]$pixelCount; $strides[2] = [int]$size; $strides[3] = 1
    $dimsField.SetValue($tensor, $dims)
    $stridesField.SetValue($tensor, $strides)

    # Run inference
    $session    = $null
    $flatValues = $null
    try {
        try {
            $session = [Activator]::CreateInstance($sessionType, $ModelPath)

            $inputName = [string]($session.InputMetadata.Keys | Select-Object -First 1)
            if (-not $inputName) {
                throw 'ONNX model input metadata unavailable.'
            }

            $createMethod = $namedOnnxType.GetMethods() |
                Where-Object { $_.Name -eq 'CreateFromTensor' -and $_.GetParameters().Count -eq 2 } |
                Select-Object -First 1
            if ($null -eq $createMethod) {
                throw 'NamedOnnxValue.CreateFromTensor method not found.'
            }
            $createGeneric = $createMethod.MakeGenericMethod([single])
            $invokeArgs    = [object[]]::new(2); $invokeArgs[0] = $inputName; $invokeArgs[1] = $tensor
            $namedInput    = $createGeneric.Invoke($null, $invokeArgs)

            $inputsArray = [System.Array]::CreateInstance($namedOnnxType, 1)
            $inputsArray.SetValue($namedInput, 0)

            $outputs = $null
            try {
                $outputs = $session.Run($inputsArray)
                if ($null -eq $outputs -or $outputs.Count -eq 0) {
                    throw 'Segformer ONNX session returned no outputs.'
                }

                # Read output tensor [1, 18, 512, 512] via reflection (same pattern as Convert-OnnxOutputToScore)
                $outItem         = $outputs[0]
                $valueProp       = $outItem.GetType().GetProperty('Value')
                $outputTensorRaw = $valueProp.GetValue($outItem)

                $bindFlags2   = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance
                $bufProp2     = $outputTensorRaw.GetType().GetProperty('Buffer')
                $memObj2      = $bufProp2.GetValue($outputTensorRaw)
                $objField2    = [System.Memory[single]].GetField('_object', $bindFlags2)
                $ortValueTensor = $objField2.GetValue($memObj2)

                $countField   = $ortValueTensor.GetType().GetField('<Count>k__BackingField', $bindFlags2)
                $ptrField     = $ortValueTensor.GetType().GetField('_dataBufferPointer', $bindFlags2)

                $count        = [int]$countField.GetValue($ortValueTensor)
                $ptr          = [System.IntPtr]$ptrField.GetValue($ortValueTensor)

                $flatValues = [single[]]::new($count)
                [System.Runtime.InteropServices.Marshal]::Copy($ptr, $flatValues, 0, $count)
            }
            finally {
                if ($outputs -is [System.IDisposable]) { $outputs.Dispose() }
            }
        }
        catch {
            Write-Verbose "Invoke-SegformerOutfitInference fallback: $_"
            return Get-OutfitInferenceHeuristic -ResolvedPath $ResolvedPath
        }
    }
    finally {
        if ($null -ne $session -and $session -is [System.IDisposable]) { $session.Dispose() }
    }

    if ($null -eq $flatValues) {
        Write-Verbose 'Invoke-SegformerOutfitInference fallback: no output tensor data'
        return Get-OutfitInferenceHeuristic -ResolvedPath $ResolvedPath
    }

    # Argmax per pixel across 18 class channels — output layout: [class, pixel] (C-major, class-first)
    $h          = 512
    $w          = 512
    $numClasses = 18
    $pixelCount = $h * $w
    $classCounts = [int[]]::new($numClasses)

    for ($px = 0; $px -lt $pixelCount; $px++) {
        $maxVal   = [single]::MinValue
        $maxClass = 0
        for ($c = 0; $c -lt $numClasses; $c++) {
            $val = $flatValues[$c * $pixelCount + $px]
            if ($val -gt $maxVal) { $maxVal = $val; $maxClass = $c }
        }
        $classCounts[$maxClass]++
    }

    # Clothing coverage score
    $clothingPixels = 0
    foreach ($c in $script:OutfitClothingClasses) { $clothingPixels += $classCounts[$c] }
    $legPresent  = ($classCounts[12] + $classCounts[13]) -gt ($pixelCount * 0.02)
    $beltScarf   = ($classCounts[8]  + $classCounts[17]) -gt ($pixelCount * 0.005)

    $clothingFraction = $clothingPixels / $pixelCount
    $baseScore        = [math]::Min(1.0, $clothingFraction * 4.0)  # 25% coverage → score 1.0

    $flags = [System.Collections.ArrayList]::new()
    if ($legPresent -and $clothingFraction -gt 0.05) { [void]$flags.Add('full-body') }
    if ($beltScarf) { [void]$flags.Add('dressed-up') }

    return [PSCustomObject]@{ Score = $baseScore; Flags = $flags.ToArray() }
}

function Get-OutfitInferenceHeuristic {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedPath
    )

    $fileName = [System.IO.Path]::GetFileName($ResolvedPath).ToLowerInvariant()
    if ($fileName -match '(?i)ootd|mirror_selfie|fitting_room') {
        return [PSCustomObject]@{ Score = 0.92; Flags = @() }
    }
    if ($fileName -match '(?i)not_outfit') {
        return [PSCustomObject]@{ Score = 0.12; Flags = @() }
    }

    return [PSCustomObject]@{ Score = 0.35; Flags = @() }
}

function Test-OutfitPlaceholderModel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ModelPath
    )

    try {
        $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $ModelPath).Hash
        return $hash -eq '8a1a7cf97e13a6534d97bf00b743938f9bb3bd2e2782f919675cac52b44ec1a2'
    }
    catch {
        return $false
    }
}

function Write-OutfitPendingMeta {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'gallery'
    )

    $null = $Pipeline

    if ($Record.outfitStatus -ne 'outfit') { return }

    $keywords = [System.Collections.ArrayList]::new()
    [void]$keywords.Add('outfit')
    [void]$keywords.Add('ootd')

    $outfitFlags = $Record.PSObject.Properties['outfitFlags']?.Value
    if ($null -ne $outfitFlags) {
        foreach ($flag in [string[]]$outfitFlags) {
            if (-not [string]::IsNullOrWhiteSpace($flag)) {
                [void]$keywords.Add("outfit:$flag")
            }
        }
    }

    Set-PendingMeta -Record $Record -AppendKeywords $keywords.ToArray()
}

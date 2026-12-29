# ---------------------------------------------------------------------------
# helpers\OnnxInference.ps1
#   Lightweight ONNX Runtime helper for domain-specific image inference.
# ---------------------------------------------------------------------------

# Anchor lib dir at parse time from this file's own location.
$script:__OnnxInferenceDir = $PSScriptRoot
$script:__OnnxSessionType = $null
$script:__OnnxOptionsType = $null
$script:__OnnxNamedOnnxType = $null

function script:Get-OnnxLibDir {
    if ($script:__OnnxInferenceDir) {
        # OnnxInference.ps1 lives at src/helpers/system/ — lib is at src/requirements/lib/.
        # Keep legacy src/lib fallback for user-provided DLL drops.
        $candidate = Join-Path (Split-Path (Split-Path $script:__OnnxInferenceDir -Parent) -Parent) 'requirements\lib'
        if (Test-Path -LiteralPath $candidate) { return $candidate }

        $candidate = Join-Path (Split-Path (Split-Path $script:__OnnxInferenceDir -Parent) -Parent) 'lib'
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    return $null
}

function script:Import-OnnxAssembly {
    # Always ensure lib/ is on PATH so native provider DLLs (cudnn64_9.dll etc.)
    # are found by the Windows loader — even when the managed assembly was already
    # cached from a prior call and we short-circuit below.
    $libDir = script:Get-OnnxLibDir
    if ($libDir -and ($env:Path -notlike "*$libDir*")) {
        $env:Path = "$libDir;$env:Path"
        Write-Verbose "OnnxInference: prepended '$libDir' to process PATH for native DLL resolution."
    }

    if ($null -ne $script:__OnnxAssembly) { return $script:__OnnxAssembly }

    if ($libDir) {

        # Pre-load System.Numerics.Tensors from lib/ before the managed ONNX DLL so the
        # assembly binder finds version 9.x rather than falling back to the GAC stub.
        $tensorsDll = Join-Path $libDir 'System.Numerics.Tensors.dll'
        if (Test-Path -LiteralPath $tensorsDll) {
            try { [System.Reflection.Assembly]::LoadFrom($tensorsDll) | Out-Null }
            catch { Write-Verbose "OnnxInference: System.Numerics.Tensors pre-load failed: $($_.Exception.Message)" }
        }

        $managedDll = Join-Path $libDir 'Microsoft.ML.OnnxRuntime.dll'
        if (Test-Path -LiteralPath $managedDll) {
            try {
                $asm = [System.Reflection.Assembly]::LoadFrom($managedDll)
                $script:__OnnxAssembly = $asm
                return $asm
            }
            catch {
                Write-Verbose "OnnxInference: local DLL load failed: $($_.Exception.Message)"
            }
        }
    }

    try {
        $asm = [System.Reflection.Assembly]::Load('Microsoft.ML.OnnxRuntime')
        $script:__OnnxAssembly = $asm
        return $asm
    }
    catch {
        return $null
    }
}

function Test-OnnxGpuPrerequisites {
    <#
    .SYNOPSIS
        Returns a status object describing whether the NVIDIA CUDA prerequisites for GPU
        ONNX inference are present: cudnn64_9.dll (cuDNN 9.x) and nvinfer_10.dll (TensorRT 10.x).
    .OUTPUTS
        PSCustomObject { CudnnFound, TensorRtFound, AllPresent, MissingDlls }
    #>
    [CmdletBinding()]
    param()

    $required = @{
        'cudnn64_9.dll'  = $false
        'nvinfer_10.dll' = $false
    }

    # Probe requirements/lib first (users can drop DLLs there), then legacy src/lib, System32, SysWOW64, and PATH.
    $searchDirs = [System.Collections.Generic.List[string]]::new()
    $libDir = script:Get-OnnxLibDir
    if ($libDir -and (Test-Path -LiteralPath $libDir -PathType Container -ErrorAction SilentlyContinue)) {
        $searchDirs.Add($libDir)
    }
    foreach ($d in @("$env:SystemRoot\System32", "$env:SystemRoot\SysWOW64")) {
        if (Test-Path -LiteralPath $d -PathType Container -ErrorAction SilentlyContinue) { $searchDirs.Add($d) }
    }
    foreach ($d in ($env:Path -split ';')) {
        $d = $d.Trim()
        if ($d -and (Test-Path -LiteralPath $d -PathType Container -ErrorAction SilentlyContinue)) { $searchDirs.Add($d) }
    }

    foreach ($dll in @($required.Keys)) {
        foreach ($dir in $searchDirs) {
            if (Test-Path -LiteralPath (Join-Path $dir $dll) -ErrorAction SilentlyContinue) {
                $required[$dll] = $true
                break
            }
        }
    }

    $missing = [string[]]@($required.GetEnumerator() | Where-Object { -not $_.Value } | ForEach-Object { $_.Key })
    return [PSCustomObject]@{
        CudnnFound    = $required['cudnn64_9.dll']
        TensorRtFound = $required['nvinfer_10.dll']
        AllPresent    = $missing.Count -eq 0
        MissingDlls   = $missing
    }
}

function Test-OnnxRuntimeAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModelPath
    )

    if (-not [string]::IsNullOrWhiteSpace($ModelPath) -and -not (Test-Path -LiteralPath $ModelPath)) {
        return $false
    }

    return $null -ne (script:Import-OnnxAssembly)
}

function Invoke-OnnxInference {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][string[]]$InputPaths,
        [Parameter(Mandatory = $true)][string]$ModelPath,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$Provider = 'auto',
        [Parameter(Mandatory = $false)][double]$ConfidenceThreshold = 0.5,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit = 0,
        [Parameter(Mandatory = $false)][int]$BatchSize = 16
    )

    Write-Verbose "Invoking ONNX inference with provider=$Provider threshold=$ConfidenceThreshold batchSize=$BatchSize."

    if ($null -eq $InputPaths -or $InputPaths.Count -eq 0) {
        return @()
    }

    if (-not (Test-Path -LiteralPath $ModelPath)) {
        throw "ONNX model path '$ModelPath' not found."
    }

    $onnxAsm = script:Import-OnnxAssembly
    if ($null -eq $onnxAsm) {
        throw 'ONNX Runtime is not available on this system.'
    }

    try {
        Add-Type -AssemblyName System.Drawing | Out-Null
    }
    catch {
        throw 'System.Drawing is required for ONNX image preprocessing.'
    }

    if ($null -eq $script:__OnnxSessionType -or $null -eq $script:__OnnxOptionsType -or $null -eq $script:__OnnxNamedOnnxType) {
        $script:__OnnxSessionType = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.InferenceSession')
        $script:__OnnxOptionsType = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.SessionOptions')
        $script:__OnnxNamedOnnxType = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.NamedOnnxValue')
    }

    $sessionType   = $script:__OnnxSessionType
    $optionsType   = $script:__OnnxOptionsType
    $namedOnnxType = $script:__OnnxNamedOnnxType

    if ($null -eq $sessionType -or $null -eq $optionsType -or $null -eq $namedOnnxType) {
        throw 'Unable to load ONNX Runtime types required for inference.'
    }

    $session = $null
    $providerUsed = 'cpu'

    try {
        if ($Provider -in @('gpu', 'auto')) {
            $options = [Activator]::CreateInstance($optionsType)

            $preferredPkg = Get-PreferredOnnxPackage
            $gpuProviders = switch ($preferredPkg) {
                'Microsoft.ML.OnnxRuntime.Gpu' {
                    @(
                        @{ Name = 'CUDA';     Method = 'AppendExecutionProvider_CUDA'     },
                        @{ Name = 'TensorRT'; Method = 'AppendExecutionProvider_Tensorrt' }
                    )
                }
                'Microsoft.ML.OnnxRuntime.DirectML' {
                    @(
                        @{ Name = 'DML'; Method = 'AppendExecutionProvider_DML' }
                    )
                }
                default {
                    @()
                }
            }

            foreach ($candidate in $gpuProviders) {
                # Select the Int32 deviceId overload — all GPU providers expose one and it
                # requires no provider-options struct, making it safe to call with device 0.
                $appendMethod = $optionsType.GetMethods() | Where-Object {
                    $_.Name -eq $candidate.Method -and
                    $_.GetParameters().Count -eq 1 -and
                    $_.GetParameters()[0].ParameterType -eq [int32]
                } | Select-Object -First 1
                if ($null -eq $appendMethod) { continue }

                try {
                    $appendMethod.Invoke($options, @([int32]0)) | Out-Null
                    $session = [Activator]::CreateInstance($sessionType, $ModelPath, $options)
                    $providerUsed = $candidate.Name
                    break
                }
                catch {
                    Write-Verbose "Invoke-OnnxInference: provider '$($candidate.Name)' unavailable: $($_.Exception.Message)"
                }
            }
        }

        if ($null -eq $session) {
            $session = [Activator]::CreateInstance($sessionType, $ModelPath)
            $providerUsed = 'cpu'
        }

        $inputName = [string]($session.InputMetadata.Keys | Select-Object -First 1)
        $outputName = [string]($session.OutputMetadata.Keys | Select-Object -First 1)
        if (-not $inputName -or -not $outputName) {
            throw 'ONNX model input or output metadata unavailable.'
        }

        # Read required image size and dynamic-batch capability from model metadata.
        # Dimensions: [N, C, H, W] — -1 means dynamic axis.
        $inputDims      = [int[]]$session.InputMetadata[$inputName].Dimensions
        $modelH         = if ($inputDims.Count -ge 3 -and $inputDims[2] -gt 0) { $inputDims[2] } else { 224 }
        $modelW         = if ($inputDims.Count -ge 4 -and $inputDims[3] -gt 0) { $inputDims[3] } else { $modelH }
        # Most vision transformer models export with dynamic N but have static positional
        # embeddings that break at runtime with N>1. Always use N=1 per inference call;
        # the parallelized preprocessing still provides the throughput gain.
        $effectiveBatch = 1

        $createMethod = $namedOnnxType.GetMethods() | Where-Object { $_.Name -eq 'CreateFromTensor' -and $_.GetParameters().Count -eq 2 } | Select-Object -First 1
        if ($null -eq $createMethod) {
            throw 'NamedOnnxValue.CreateFromTensor method not found.'
        }
        $createGeneric = $createMethod.MakeGenericMethod([single])

        # Compute effective parallelism.
        # GPU with true batching (effectiveBatch > 1): single GPU session, batched session.Run().
        # GPU with N=1 constraint (ViT static positional embeddings): fall back to parallel CPU
        #   sessions — sequential GPU calls at N=1 have no throughput advantage over CPU, and
        #   parallel CPU sessions actually exploit all cores.
        # CPU: parallel sessions, one per core.
        $effectiveThrottle = if ($providerUsed -ne 'cpu' -and $effectiveBatch -gt 1) {
            0  # GPU batched path: true N>1 batching
        } elseif ($ThrottleLimit -gt 0) {
            $ThrottleLimit
        } else {
            [Math]::Max(1, [Environment]::ProcessorCount - 1)
        }

        if ($effectiveThrottle -gt 1) {
            # ---- Parallel CPU path -----------------------------------------------
            # One InferenceSession per worker; each worker processes its entire sub-batch
            # sequentially. This avoids loading the model N-images times (was ~300ms each).
            $session.Dispose(); $session = $null

            # Split input paths into $effectiveThrottle sub-batches (one per worker).
            $allPaths    = @($InputPaths)
            $totalPaths  = $allPaths.Count
            $workerCount = [Math]::Min($effectiveThrottle, $totalPaths)
            $subBatches  = [System.Collections.ArrayList]::new()
            $baseSize    = [int]([Math]::Floor($totalPaths / $workerCount))
            $remainder   = $totalPaths % $workerCount
            $offset      = 0
            for ($wi = 0; $wi -lt $workerCount; $wi++) {
                $chunkSize = $baseSize + ($wi -lt $remainder ? 1 : 0)
                $chunk     = [string[]]::new($chunkSize)
                [System.Array]::Copy($allPaths, $offset, $chunk, 0, $chunkSize)
                [void]$subBatches.Add($chunk)
                $offset += $chunkSize
            }

            $onnxDllPath       = $script:__OnnxAssembly?.Location
            $capturedInputName = $inputName
            $capturedModelH    = $modelH
            $capturedModelW    = $modelW

            # Each parallel block receives a string[] sub-batch and opens ONE session.
            $parallelResults = $subBatches | ForEach-Object -ThrottleLimit $workerCount -Parallel {
                $subBatch = $_   # string[] of paths for this worker

                $dllPath = $using:onnxDllPath
                $asm = if ($dllPath -and (Test-Path -LiteralPath $dllPath)) {
                    [System.Reflection.Assembly]::LoadFrom($dllPath)
                } else {
                    [System.Reflection.Assembly]::Load('Microsoft.ML.OnnxRuntime')
                }
                $sessionTypeP   = $asm.GetType('Microsoft.ML.OnnxRuntime.InferenceSession')
                $namedOnnxTypeP = $asm.GetType('Microsoft.ML.OnnxRuntime.NamedOnnxValue')
                $tensorTypeP    = $asm.GetType('Microsoft.ML.OnnxRuntime.Tensors.DenseTensor`1').MakeGenericType([single])

                $sessP = $null
                try {
                    $sessP = [Activator]::CreateInstance($sessionTypeP, $using:ModelPath)
                    $createMethodP  = $namedOnnxTypeP.GetMethods() | Where-Object { $_.Name -eq 'CreateFromTensor' -and $_.GetParameters().Count -eq 2 } | Select-Object -First 1
                    $createGenericP = $createMethodP.MakeGenericMethod([single])

                    $szH        = $using:capturedModelH
                    $szW        = $using:capturedModelW
                    $pixelCount = $szH * $szW
                    $bf         = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance

                    Add-Type -AssemblyName System.Drawing | Out-Null

                    $workerResults = [System.Collections.Generic.List[object]]::new()

                    foreach ($path in $subBatch) {
                        $result = [PSCustomObject]@{ path = $path; status = 'error'; score = 0.0; provider = 'cpu' }
                        try {
                            if (-not (Test-Path -LiteralPath $path)) { throw "File not found: $path" }

                            $buffer = [single[]]::new($pixelCount * 3)
                            $image = [System.Drawing.Image]::FromFile($path)
                            try {
                                $bitmap   = [System.Drawing.Bitmap]::new($szW, $szH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                                $graphics = $null
                                try {
                                    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
                                    $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                                    $graphics.DrawImage($image, 0, 0, $szW, $szH)
                                }
                                finally {
                                    if ($null -ne $graphics) { $graphics.Dispose() }
                                }
                                $rect       = [System.Drawing.Rectangle]::new(0, 0, $szW, $szH)
                                $bitmapData = $bitmap.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                                try {
                                    $stride   = [math]::Abs($bitmapData.Stride)
                                    $rawBytes = [byte[]]::new($stride * $szH)
                                    [System.Runtime.InteropServices.Marshal]::Copy($bitmapData.Scan0, $rawBytes, 0, $rawBytes.Length)
                                    for ($y = 0; $y -lt $szH; $y++) {
                                        $rowOffset = $y * $stride
                                        for ($x = 0; $x -lt $szW; $x++) {
                                            $byteOffset = $rowOffset + ($x * 3)
                                            $idx        = $y * $szW + $x
                                            $buffer[$idx]                   = $rawBytes[$byteOffset + 2] / 255.0
                                            $buffer[$pixelCount + $idx]     = $rawBytes[$byteOffset + 1] / 255.0
                                            $buffer[2 * $pixelCount + $idx] = $rawBytes[$byteOffset]     / 255.0
                                        }
                                    }
                                }
                                finally {
                                    $bitmap.UnlockBits($bitmapData)
                                    $bitmap.Dispose()
                                }
                            }
                            finally {
                                $image.Dispose()
                            }

                            $tensor   = [Activator]::CreateInstance($tensorTypeP, [object]($pixelCount * 3))
                            $bufProp  = $tensorTypeP.GetProperty('Buffer')
                            $memObj   = $bufProp.GetValue($tensor)
                            $objFld   = [System.Memory[single]].GetField('_object', $bf)
                            $innerArr = $objFld.GetValue($memObj)
                            [System.Array]::Copy($buffer, $innerArr, $buffer.Length)
                            $dims    = [int[]]::new(4); $dims[0]=1; $dims[1]=3; $dims[2]=$szH; $dims[3]=$szW
                            $strides = [int[]]::new(4); $strides[0]=[int]($pixelCount*3); $strides[1]=[int]$pixelCount; $strides[2]=[int]$szW; $strides[3]=1
                            $tensorTypeP.GetField('dimensions', $bf).SetValue($tensor, $dims)
                            $tensorTypeP.GetField('strides', $bf).SetValue($tensor, $strides)

                            $invokeArgsP    = [object[]]::new(2)
                            $invokeArgsP[0] = $using:capturedInputName
                            $invokeArgsP[1] = $tensor
                            $namedInput  = $createGenericP.Invoke($null, $invokeArgsP)
                            $inputsArray = [System.Array]::CreateInstance($namedOnnxTypeP, 1)
                            $inputsArray.SetValue($namedInput, 0)

                            $outputs = $null
                            try {
                                $outputs = $sessP.Run($inputsArray)
                                if ($null -eq $outputs -or $outputs.Count -eq 0) { throw 'No ONNX outputs.' }
                                $outItem         = $outputs[0]
                                $valuePropP      = $outItem.GetType().GetProperty('Value')
                                $outputTensorRaw = $valuePropP.GetValue($outItem)
                                $bf2             = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance
                                $tBufProp        = $outputTensorRaw.GetType().GetProperty('Buffer')
                                $tMemObj         = $tBufProp.GetValue($outputTensorRaw)
                                $tObjFld         = [System.Memory[single]].GetField('_object', $bf2)
                                $ortTensor       = $tObjFld.GetValue($tMemObj)
                                $dimsFld         = $ortTensor.GetType().GetField('<Dimensions>k__BackingField', $bf2)
                                $countFld        = $ortTensor.GetType().GetField('<Count>k__BackingField', $bf2)
                                $ptrFld          = $ortTensor.GetType().GetField('_dataBufferPointer', $bf2)
                                $shape           = [int[]]$dimsFld.GetValue($ortTensor)
                                $count           = [int]$countFld.GetValue($ortTensor)
                                $ptr             = [System.IntPtr]$ptrFld.GetValue($ortTensor)
                                $flatValues      = [single[]]::new($count)
                                [System.Runtime.InteropServices.Marshal]::Copy($ptr, $flatValues, 0, $count)
                                $rank  = $shape.Length
                                $score = switch ($rank) {
                                    2 {
                                        if ($shape[1] -eq 2 -and $count -ge 2) {
                                            $a = [double]$flatValues[0]; $b = [double]$flatValues[1]
                                            $max = [math]::Max($a, $b)
                                            [math]::Exp($b - $max) / ([math]::Exp($a - $max) + [math]::Exp($b - $max))
                                        } elseif ($shape[1] -eq 1 -and $count -ge 1) {
                                            1.0 / (1.0 + [math]::Exp(-[double]$flatValues[0]))
                                        } else { 0.0 }
                                    }
                                    1 {
                                        if ($shape[0] -eq 2 -and $count -ge 2) {
                                            $a = [double]$flatValues[0]; $b = [double]$flatValues[1]
                                            $max = [math]::Max($a, $b)
                                            [math]::Exp($b - $max) / ([math]::Exp($a - $max) + [math]::Exp($b - $max))
                                        } elseif ($shape[0] -eq 1 -and $count -ge 1) {
                                            1.0 / (1.0 + [math]::Exp(-[double]$flatValues[0]))
                                        } else { 0.0 }
                                    }
                                    default { if ($count -ge 1) { [double]$flatValues[0] } else { 0.0 } }
                                }
                                $result.score  = $score
                                $result.status = if ($score -ge $using:ConfidenceThreshold) { 'positive' } else { 'negative' }
                            }
                            finally {
                                if ($null -ne $outputs -and $outputs -is [System.IDisposable]) { $outputs.Dispose() }
                            }
                        }
                        catch {
                            $result.status = 'error'
                            $result.score  = 0.0
                        }
                        $workerResults.Add($result)
                    }
                    $workerResults
                }
                finally {
                    if ($null -ne $sessP -and $sessP -is [System.IDisposable]) { $sessP.Dispose() }
                }
            }

            $list = [System.Collections.ArrayList]::new()
            foreach ($r in @($parallelResults)) { [void]$list.Add($r) }
            return $list
        }

        # ---- GPU batched path --------------------------------------------------------
        # Preprocess all images in parallel on CPU cores, then run batched session.Run()
        # calls on the GPU. Each batch is [N,3,H,W] → output [N, numClasses].
        # $effectiveBatch is 1 when the model has a static batch dim, otherwise $BatchSize.
        $pixelCount     = $modelH * $modelW
        $floatsPerImage = $pixelCount * 3
        $tensorType     = $onnxAsm.GetType('Microsoft.ML.OnnxRuntime.Tensors.DenseTensor`1').MakeGenericType([single])
        $bindingFlags   = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance
        $bufPropBatch   = $tensorType.GetProperty('Buffer')
        $objFieldBatch  = [System.Memory[single]].GetField('_object', $bindingFlags)
        $dimsFieldBatch = $tensorType.GetField('dimensions', $bindingFlags)
        $strsFieldBatch = $tensorType.GetField('strides',    $bindingFlags)

        # Step 1: parallel preprocessing — produce one flat single[] per image.
        # index-based so results stay ordered (ForEach-Object -Parallel does not preserve order).
        $preprocessThrottle = [Math]::Max(1, [Environment]::ProcessorCount - 1)
        $indexedPaths = [System.Collections.ArrayList]::new()
        for ($i = 0; $i -lt $InputPaths.Count; $i++) {
            [void]$indexedPaths.Add([PSCustomObject]@{ Index = $i; Path = $InputPaths[$i] })
        }

        $preprocessResults = $indexedPaths | ForEach-Object -ThrottleLimit $preprocessThrottle -Parallel {
            $idx  = $_.Index
            $path = $_.Path
            $szH  = $using:modelH
            $szW  = $using:modelW
            $pc   = $szH * $szW
            $buf  = [single[]]::new($pc * 3)
            $ok   = $true
            try {
                if (-not (Test-Path -LiteralPath $path)) { throw "File not found: $path" }
                Add-Type -AssemblyName System.Drawing | Out-Null
                $img = [System.Drawing.Image]::FromFile($path)
                try {
                    $bmp = [System.Drawing.Bitmap]::new($szW, $szH, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                    $g   = $null
                    try {
                        $g = [System.Drawing.Graphics]::FromImage($bmp)
                        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                        $g.DrawImage($img, 0, 0, $szW, $szH)
                    } finally { if ($null -ne $g) { $g.Dispose() } }
                    $rect = [System.Drawing.Rectangle]::new(0, 0, $szW, $szH)
                    $bd   = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                    try {
                        $stride = [math]::Abs($bd.Stride)
                        $raw    = [byte[]]::new($stride * $szH)
                        [System.Runtime.InteropServices.Marshal]::Copy($bd.Scan0, $raw, 0, $raw.Length)
                        for ($y = 0; $y -lt $szH; $y++) {
                            $ro = $y * $stride
                            for ($x = 0; $x -lt $szW; $x++) {
                                $bo         = $ro + ($x * 3)
                                $pi         = $y * $szW + $x
                                $buf[$pi]           = $raw[$bo + 2] / 255.0  # R
                                $buf[$pc + $pi]     = $raw[$bo + 1] / 255.0  # G
                                $buf[2*$pc + $pi]   = $raw[$bo]     / 255.0  # B
                            }
                        }
                    } finally { $bmp.UnlockBits($bd); $bmp.Dispose() }
                } finally { $img.Dispose() }
            } catch {
                $ok = $false
            }
            [PSCustomObject]@{ Index = $idx; Path = $path; Buffer = $buf; OK = $ok }
        }

        # Sort back to original order.
        $ordered = @($preprocessResults | Sort-Object Index)

        # Step 2: run batched GPU inference in chunks of $effectiveBatch.
        # $effectiveBatch is 1 when the model has a static N=1 input; N when dynamic.
        $results   = [System.Collections.ArrayList]::new()
        $total     = $ordered.Count

        for ($batchStart = 0; $batchStart -lt $total; $batchStart += $effectiveBatch) {
            $batchEnd  = [Math]::Min($batchStart + $effectiveBatch, $total) - 1
            $n         = $batchEnd - $batchStart + 1
            $batchBuf  = [single[]]::new($n * $floatsPerImage)

            # Concatenate image buffers: layout is [image0_CHW | image1_CHW | ...]
            for ($bi = 0; $bi -lt $n; $bi++) {
                $src = $ordered[$batchStart + $bi].Buffer
                [System.Array]::Copy($src, 0, $batchBuf, $bi * $floatsPerImage, $floatsPerImage)
            }

            # Build [n, 3, H, W] DenseTensor.
            $batchTensor = [Activator]::CreateInstance($tensorType, [object]($n * $floatsPerImage))
            $memObj      = $bufPropBatch.GetValue($batchTensor)
            $innerArr    = $objFieldBatch.GetValue($memObj)
            [System.Array]::Copy($batchBuf, $innerArr, $batchBuf.Length)
            $dims    = [int[]]::new(4); $dims[0] = $n; $dims[1] = 3; $dims[2] = $modelH; $dims[3] = $modelW
            $strides = [int[]]::new(4); $strides[0] = [int]($floatsPerImage); $strides[1] = [int]$pixelCount; $strides[2] = [int]$modelW; $strides[3] = 1
            $dimsFieldBatch.SetValue($batchTensor, $dims)
            $strsFieldBatch.SetValue($batchTensor, $strides)

            $invokeArgs    = [object[]]::new(2)
            $invokeArgs[0] = $inputName
            $invokeArgs[1] = $batchTensor
            $namedInput    = $createGeneric.Invoke($null, $invokeArgs)
            $inputsArray   = [System.Array]::CreateInstance($namedOnnxType, 1)
            $inputsArray.SetValue($namedInput, 0)

            $outputs = $null
            $batchScores = $null
            $batchError  = $false
            try {
                $outputs = $session.Run($inputsArray)
                if ($null -eq $outputs -or $outputs.Count -eq 0) { throw 'ONNX batch returned no outputs.' }
                $outItem         = $outputs[0]
                $valueProp       = $outItem.GetType().GetProperty('Value')
                $outputTensorRaw = $valueProp.GetValue($outItem)
                $outputTensorRef = [ref]$outputTensorRaw
                $batchScores     = Convert-OnnxBatchOutputToScores -OutputTensorRef $outputTensorRef -BatchSize $n
            }
            catch {
                $batchError = $true
            }
            finally {
                if ($outputs -is [System.IDisposable]) { $outputs.Dispose() }
            }

            for ($bi = 0; $bi -lt $n; $bi++) {
                $item  = $ordered[$batchStart + $bi]
                $isErr = $batchError -or (-not $item.OK) -or ($null -eq $batchScores)
                $score = if (-not $isErr -and $bi -lt $batchScores.Count) { $batchScores[$bi] } else { 0.0 }
                [void]$results.Add([PSCustomObject]@{
                    path     = $item.Path
                    status   = if ($isErr) { 'error' } elseif ($score -ge $ConfidenceThreshold) { 'positive' } else { 'negative' }
                    score    = $score
                    provider = $providerUsed
                })
            }

            if (($results.Count % 1000) -eq 0) {
                [System.GC]::Collect()
                [System.GC]::WaitForPendingFinalizers()
            }
        }

        return $results
    }
    finally {
        if ($null -ne $session -and $session -is [System.IDisposable]) {
            $session.Dispose()
        }
    }
}

function Convert-ImageToOnnxTensor {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][ref]$Result
    )

    $size = 384
    $pixelCount = $size * $size
    $buffer = [single[]]::new($pixelCount * 3)

    $image = [System.Drawing.Image]::FromFile($FilePath)
    try {
        $bitmap = [System.Drawing.Bitmap]::new($size, $size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
        $graphics = $null
        try {
            $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
            $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $graphics.DrawImage($image, 0, 0, $size, $size)
        }
        finally {
            if ($null -ne $graphics) { $graphics.Dispose() }
        }

        # LockBits avoids expensive per-pixel GetPixel calls.
        $rect = [System.Drawing.Rectangle]::new(0, 0, $size, $size)
        $bitmapData = $bitmap.LockBits(
            $rect,
            [System.Drawing.Imaging.ImageLockMode]::ReadOnly,
            [System.Drawing.Imaging.PixelFormat]::Format24bppRgb
        )

        try {
            $stride = [math]::Abs($bitmapData.Stride)
            $rawBytes = [byte[]]::new($stride * $size)
            [System.Runtime.InteropServices.Marshal]::Copy($bitmapData.Scan0, $rawBytes, 0, $rawBytes.Length)

            for ($y = 0; $y -lt $size; $y++) {
                $rowOffset = $y * $stride
                for ($x = 0; $x -lt $size; $x++) {
                    $byteOffset = $rowOffset + ($x * 3)
                    $idx = $y * $size + $x

                    # Format24bppRgb stores pixels in B,G,R order.
                    $buffer[$idx]                   = $rawBytes[$byteOffset + 2] / 255.0
                    $buffer[$pixelCount + $idx]     = $rawBytes[$byteOffset + 1] / 255.0
                    $buffer[2 * $pixelCount + $idx] = $rawBytes[$byteOffset] / 255.0
                }
            }
        }
        finally {
            $bitmap.UnlockBits($bitmapData)
            $bitmap.Dispose()
        }
    }
    finally {
        $image.Dispose()
    }

    # DenseTensor<float> constructors require ReadOnlySpan<int> for shape (a ref struct,
    # inaccessible from PowerShell). Create as a 1D tensor then patch the internal
    # 'dimensions' and 'strides' fields to give it the correct [1,3,H,W] shape.
    $onnxAsmLocal = script:Import-OnnxAssembly
    $tensorType   = $onnxAsmLocal.GetType('Microsoft.ML.OnnxRuntime.Tensors.DenseTensor`1').MakeGenericType([single])
    $tensor = [Activator]::CreateInstance($tensorType, [object]($pixelCount * 3))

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

    $Result.Value = $tensor
}

function Convert-OnnxOutputToScore {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ref]$OutputTensorRef
    )

    $t = $OutputTensorRef.Value
    if ($null -eq $t) { throw 'ONNX output tensor is null.' }

    # DenseTensor<float> returned by ONNX wraps an OrtValueTensor<float> inside its Buffer Memory.
    # OrtValueTensor holds shape in <Dimensions>k__BackingField and raw data behind _dataBufferPointer.
    $bindingFlags = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance
    $bufProp = $t.GetType().GetProperty('Buffer')
    $memObj  = $bufProp.GetValue($t)
    $objField = [System.Memory[single]].GetField('_object', $bindingFlags)
    $ortValueTensor = $objField.GetValue($memObj)

    $dimsField  = $ortValueTensor.GetType().GetField('<Dimensions>k__BackingField', $bindingFlags)
    $countField = $ortValueTensor.GetType().GetField('<Count>k__BackingField', $bindingFlags)
    $ptrField   = $ortValueTensor.GetType().GetField('_dataBufferPointer', $bindingFlags)

    $shape = [int[]]$dimsField.GetValue($ortValueTensor)
    $count = [int]$countField.GetValue($ortValueTensor)
    $ptr   = [System.IntPtr]$ptrField.GetValue($ortValueTensor)

    $flatValues = [single[]]::new($count)
    [System.Runtime.InteropServices.Marshal]::Copy($ptr, $flatValues, 0, $count)

    $rank = $shape.Length
    switch ($rank) {
        2 {
            if ($shape[1] -eq 2 -and $count -ge 2) {
                $a = [double]$flatValues[0]; $b = [double]$flatValues[1]
                $max = [math]::Max($a, $b)
                return [math]::Exp($b - $max) / ([math]::Exp($a - $max) + [math]::Exp($b - $max))
            }
            if ($shape[1] -eq 1 -and $count -ge 1) {
                return 1.0 / (1.0 + [math]::Exp(-[double]$flatValues[0]))
            }
        }
        1 {
            if ($shape[0] -eq 2 -and $count -ge 2) {
                $a = [double]$flatValues[0]; $b = [double]$flatValues[1]
                $max = [math]::Max($a, $b)
                return [math]::Exp($b - $max) / ([math]::Exp($a - $max) + [math]::Exp($b - $max))
            }
            if ($shape[0] -eq 1 -and $count -ge 1) {
                return 1.0 / (1.0 + [math]::Exp(-[double]$flatValues[0]))
            }
        }
    }

    throw "Unsupported ONNX output tensor shape: rank=$rank shape=[$($shape -join ', ')]."
}

function Convert-OnnxBatchOutputToScores {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ref]$OutputTensorRef,
        [Parameter(Mandatory = $true)][int]$BatchSize
    )

    $t = $OutputTensorRef.Value
    if ($null -eq $t) { throw 'ONNX batch output tensor is null.' }

    $bindingFlags   = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance
    $bufProp        = $t.GetType().GetProperty('Buffer')
    $memObj         = $bufProp.GetValue($t)
    $objField       = [System.Memory[single]].GetField('_object', $bindingFlags)
    $ortValueTensor = $objField.GetValue($memObj)

    $dimsField  = $ortValueTensor.GetType().GetField('<Dimensions>k__BackingField', $bindingFlags)
    $countField = $ortValueTensor.GetType().GetField('<Count>k__BackingField', $bindingFlags)
    $ptrField   = $ortValueTensor.GetType().GetField('_dataBufferPointer', $bindingFlags)

    $shape = [int[]]$dimsField.GetValue($ortValueTensor)
    $count = [int]$countField.GetValue($ortValueTensor)
    $ptr   = [System.IntPtr]$ptrField.GetValue($ortValueTensor)

    $flatValues = [single[]]::new($count)
    [System.Runtime.InteropServices.Marshal]::Copy($ptr, $flatValues, 0, $count)

    $scores = [System.Collections.ArrayList]::new()
    $rank   = $shape.Length

    if ($rank -eq 2 -and $shape[0] -eq $BatchSize) {
        $cols = $shape[1]
        for ($i = 0; $i -lt $BatchSize; $i++) {
            $offset = $i * $cols
            $score  = if ($cols -eq 2) {
                $a = [double]$flatValues[$offset]; $b = [double]$flatValues[$offset + 1]
                $max = [math]::Max($a, $b)
                [math]::Exp($b - $max) / ([math]::Exp($a - $max) + [math]::Exp($b - $max))
            } elseif ($cols -eq 1) {
                1.0 / (1.0 + [math]::Exp(-[double]$flatValues[$offset]))
            } else { 0.0 }
            [void]$scores.Add($score)
        }
    } elseif ($rank -eq 1 -and $shape[0] -eq $BatchSize) {
        # Single-class output: one score per image
        for ($i = 0; $i -lt $BatchSize; $i++) {
            [void]$scores.Add([double]$flatValues[$i])
        }
    } else {
        # Unsupported output shape (e.g. segmentation rank=4) — return null so
        # the caller can mark each image as 'error' rather than throwing.
        return $null
    }

    return $scores
}


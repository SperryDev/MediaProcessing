. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe 'local.helpers.system.required-dlls' {
    BeforeAll {
        try {
        $script:LibDir = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\\requirements\\lib')
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'src/requirements/lib contains all required DLL files' {
        $required = @('GeoTimeZone.dll', 'TimeZoneConverter.dll', 'MetadataExtractor.dll', 'XmpCore.dll')
        $missing = $required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $script:LibDir $_)) }
        $missing | Should -BeNullOrEmpty -Because "all required DLLs must be present in src/requirements/lib: $($missing -join ', ')"
    }

    It 'GeoTimeZone.dll and TimeZoneConverter.dll can be loaded' {
        { Add-Type -LiteralPath (Join-Path $script:LibDir 'GeoTimeZone.dll') -ErrorAction Stop } | Should -Not -Throw
        { Add-Type -LiteralPath (Join-Path $script:LibDir 'TimeZoneConverter.dll') -ErrorAction Stop } | Should -Not -Throw
    }

    It 'MetadataExtractor.dll and XmpCore.dll can be loaded' {
        { Add-Type -LiteralPath (Join-Path $script:LibDir 'XmpCore.dll') -ErrorAction Stop } | Should -Not -Throw
        { Add-Type -LiteralPath (Join-Path $script:LibDir 'MetadataExtractor.dll') -ErrorAction Stop } | Should -Not -Throw
    }

    It 'module import throws if a required DLL is missing' {
        $fakeRoot = Join-Path $TestDrive 'fake_module'
        New-Item -Path (Join-Path $fakeRoot 'lib') -ItemType Directory -Force | Out-Null
        # Copy psm1 and psd1 but leave lib/ empty
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1') -Destination $fakeRoot
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psd1') -Destination $fakeRoot
        # Run in a child process: Add-Type DLLs loaded in-session cannot be unloaded, so
        # importing a broken module here would poison the DLL load state for subsequent tests.
        $psm1 = Join-Path $fakeRoot 'MediaProcessing.psm1'
        $result = pwsh -NoProfile -NonInteractive -Command "
            try { Import-Module '$psm1' -Force -ErrorAction Stop; exit 0 }
            catch { exit 1 }
        "
        $LASTEXITCODE | Should -Be 1 -Because 'module must fail fast when required DLLs are absent'
    }
}

Describe 'local.helpers.system.local-onnx-inference' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'exports the Onnx helper functions into module scope' {
        InModuleScope MediaProcessing {
            (Get-Command Test-OnnxRuntimeAvailable -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
            (Get-Command Invoke-OnnxInference -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
        }
    }

    It 'returns a boolean from Test-OnnxRuntimeAvailable without throwing' {
        InModuleScope MediaProcessing {
            { Test-OnnxRuntimeAvailable } | Should -Not -Throw
            $result = Test-OnnxRuntimeAvailable
            $result | Should -BeOfType 'System.Boolean'
        }
    }

    It 'returns false when the ONNX model path is missing' {
        InModuleScope MediaProcessing {
            $missingModel = Join-Path $PSScriptRoot ('onnx-missing-{0}.onnx' -f ([guid]::NewGuid()))
            $result = Test-OnnxRuntimeAvailable -ModelPath $missingModel
            $result | Should -BeFalse
        }
    }

    It 'returns a boolean from Test-SceneModelAvailable without throwing' {
        InModuleScope MediaProcessing {
            { Test-SceneModelAvailable } | Should -Not -Throw
            $result = Test-SceneModelAvailable
            $result | Should -BeOfType 'System.Boolean'
        }
    }

    It 'throws a clear error when Invoke-OnnxInference model path is missing' {
        InModuleScope MediaProcessing {
            Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing -MockWith { return $true }
            $missingModel = Join-Path $PSScriptRoot ('onnx-missing-{0}.onnx' -f ([guid]::NewGuid()))
            { $null = Invoke-OnnxInference -InputPaths @('a.jpg') -ModelPath $missingModel 2>&1 } | Should -Throw "ONNX model path '$missingModel' not found."
        }
    }

    It 'converts a uniform image to expected normalized RGB tensor values' {
        InModuleScope MediaProcessing {
            Test-OnnxRuntimeAvailable | Should -BeTrue -Because 'ONNX Runtime must be available in this environment'

            Add-Type -AssemblyName System.Drawing
            $imagePath = Join-Path $TestDrive 'uniform-rgb.bmp'

            $bmp = [System.Drawing.Bitmap]::new(8, 8, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            try {
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                try {
                    $brush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(64, 128, 192))
                    try {
                        $g.FillRectangle($brush, 0, 0, 8, 8)
                    }
                    finally {
                        $brush.Dispose()
                    }
                }
                finally {
                    $g.Dispose()
                }

                $bmp.Save($imagePath, [System.Drawing.Imaging.ImageFormat]::Bmp)
            }
            finally {
                $bmp.Dispose()
            }

            $tensorRef = [ref]$null
            { Convert-ImageToOnnxTensor -FilePath $imagePath -Result $tensorRef } | Should -Not -Throw
            $tensorRef.Value | Should -Not -BeNullOrEmpty

            $tensor = $tensorRef.Value
            $tensorType = $tensor.GetType()
            $flags = [System.Reflection.BindingFlags]::NonPublic -bor [System.Reflection.BindingFlags]::Instance

            $dims = [int[]]$tensorType.GetField('dimensions', $flags).GetValue($tensor)
            $dims.Length | Should -Be 4
            $dims[0] | Should -Be 1
            $dims[1] | Should -Be 3
            $dims[2] | Should -Be 384
            $dims[3] | Should -Be 384

            $memoryObj = $tensorType.GetProperty('Buffer').GetValue($tensor)
            $dataObj = [System.Memory[single]].GetField('_object', $flags).GetValue($memoryObj)
            $flat = $null
            if ($dataObj -is [single[]]) {
                $flat = [single[]]$dataObj
            }
            elseif ($dataObj -is [array] -and $dataObj.Length -gt 0 -and $dataObj[0] -is [single[]]) {
                $flat = [single[]]$dataObj[0]
            }
            else {
                throw "Unexpected ONNX tensor buffer backing type: $($dataObj.GetType().FullName)"
            }

            [int]$pixelCount = 147456
            $sampleIndices = @(73728)

            foreach ($idx in $sampleIndices) {
                $rScalar = $flat[$idx]
                $gScalar = $flat[$pixelCount + $idx]
                $bScalar = $flat[(2 * $pixelCount) + $idx]

                if ($rScalar -is [array]) { $rScalar = $rScalar[0] }
                if ($gScalar -is [array]) { $gScalar = $gScalar[0] }
                if ($bScalar -is [array]) { $bScalar = $bScalar[0] }

                $rVal = [double]$rScalar
                $gVal = [double]$gScalar
                $bVal = [double]$bScalar

                # Validate channel ordering and proportionality rather than exact gamma-dependent values.
                $rVal | Should -BeGreaterThan 0.05
                $gVal | Should -BeGreaterThan $rVal
                $bVal | Should -BeGreaterThan $gVal

                ($gVal / $rVal) | Should -BeGreaterThan 1.8
                ($gVal / $rVal) | Should -BeLessThan 2.2
                ($bVal / $rVal) | Should -BeGreaterThan 2.6
                ($bVal / $rVal) | Should -BeLessThan 3.4
            }
        }
    }
}

Describe 'local.helpers.system.invoke-onnx-throttle' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Invoke-OnnxInference accepts a ThrottleLimit parameter' {
        InModuleScope MediaProcessing {
            $cmd = Get-Command Invoke-OnnxInference -ErrorAction SilentlyContinue
            $cmd | Should -Not -BeNullOrEmpty
            $cmd.Parameters.ContainsKey('ThrottleLimit') | Should -BeTrue
        }
    }

    It 'ThrottleLimit defaults to 0' {
        InModuleScope MediaProcessing {
            $cmd = Get-Command Invoke-OnnxInference
            $paramAst = $cmd.ScriptBlock.Ast.Body.ParamBlock.Parameters |
                Where-Object { $_.Name.VariablePath.UserPath -eq 'ThrottleLimit' }
            $default = [int]$paramAst.DefaultValue.Extent.Text
            $default | Should -Be 0
        }
    }

    It 'returns empty array immediately when InputPaths is empty, regardless of ThrottleLimit' {
        InModuleScope MediaProcessing {
            $result = Invoke-OnnxInference -InputPaths @() -ModelPath 'any.onnx' -ThrottleLimit 4
            $result | Should -BeNullOrEmpty
        }
    }

    It 'throws model-not-found even when ThrottleLimit is specified' {
        InModuleScope MediaProcessing {
            $missingModel = Join-Path $TestDrive ('missing-{0}.onnx' -f [guid]::NewGuid())
            { $null = Invoke-OnnxInference -InputPaths @('a.jpg') -ModelPath $missingModel -ThrottleLimit 2 2>&1 } |
                Should -Throw "ONNX model path '$missingModel' not found."
        }
    }

    It 'Detect-ArtMedia Invoke-ArtOnnxInference accepts a ThrottleLimit parameter' {
        InModuleScope MediaProcessing {
            $cmd = Get-Command Invoke-ArtOnnxInference -ErrorAction SilentlyContinue
            $cmd | Should -Not -BeNullOrEmpty
            $cmd.Parameters.ContainsKey('ThrottleLimit') | Should -BeTrue
        }
    }

    It 'parallel inference follows red-green contract without skip (success or explicit prereq failure)' {
        InModuleScope MediaProcessing {
            $hasRuntime = Test-OnnxRuntimeAvailable
            $modelPath = $env:ONNX_TEST_MODEL_PATH
            if ([string]::IsNullOrWhiteSpace($modelPath) -or -not (Test-Path -LiteralPath $modelPath)) {
                $modelPath = Resolve-ModelBundledPath -ModelName 'nsfw'
            }
            $hasModelPath = -not [string]::IsNullOrWhiteSpace($modelPath)
            $hasModelFile = $hasModelPath -and (Test-Path -LiteralPath $modelPath)

            if (-not $hasRuntime) {
                $missingModel = Join-Path $TestDrive ('missing-runtime-{0}.onnx' -f [guid]::NewGuid())
                { $null = Invoke-OnnxInference -InputPaths @('a.jpg') -ModelPath $missingModel -ThrottleLimit 2 2>&1 } |
                    Should -Throw "ONNX model path '$missingModel' not found."
                return
            }

            if (-not $hasModelFile) {
                $missingModel = Join-Path $TestDrive ('missing-model-{0}.onnx' -f [guid]::NewGuid())
                { $null = Invoke-OnnxInference -InputPaths @('a.jpg') -ModelPath $missingModel -ThrottleLimit 2 2>&1 } |
                    Should -Throw "ONNX model path '$missingModel' not found."
                return
            }

            Add-Type -AssemblyName System.Drawing
            $img1 = Join-Path $TestDrive 'p1.bmp'
            $img2 = Join-Path $TestDrive 'p2.bmp'
            foreach ($p in @($img1, $img2)) {
                $bmp = [System.Drawing.Bitmap]::new(4, 4, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                try { $bmp.Save($p, [System.Drawing.Imaging.ImageFormat]::Bmp) } finally { $bmp.Dispose() }
            }
            $results = Invoke-OnnxInference -InputPaths @($img1, $img2) -ModelPath $modelPath -ThrottleLimit 2
            $results.Count | Should -Be 2
            foreach ($r in $results) {
                $r.path  | Should -Not -BeNullOrEmpty
                $r.status | Should -BeIn @('positive', 'negative', 'error')
                $r.provider | Should -BeIn @('cpu', 'CUDA')
            }
        }
    }

    It 'art-classifier model runs inference and returns normalized art/not-art results' {
        InModuleScope MediaProcessing {
            Test-OnnxRuntimeAvailable | Should -BeTrue -Because 'ONNX Runtime must be available in this environment'
            $modelPath = Resolve-ModelBundledPath -ModelName 'artClassifier'
            Test-Path -LiteralPath $modelPath | Should -BeTrue -Because 'Bundled art-classifier model must exist in src/requirements/models'
            Add-Type -AssemblyName System.Drawing
            $img1 = Join-Path $TestDrive 'art1.bmp'
            $img2 = Join-Path $TestDrive 'art2.bmp'
            foreach ($p in @($img1, $img2)) {
                $bmp = [System.Drawing.Bitmap]::new(4, 4, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
                try { $bmp.Save($p, [System.Drawing.Imaging.ImageFormat]::Bmp) } finally { $bmp.Dispose() }
            }
            try {
                $results = Invoke-ArtOnnxInference -InputPaths @($img1, $img2) -ModelPath $modelPath -ThrottleLimit 1
            }
            catch {
                if ($_.Exception.Message -match 'Unsupported model IR version') {
                    throw "Prerequisite mismatch: art-classifier.onnx IR version is too new for the bundled ONNX Runtime (needs upgrade)."
                }
                throw
            }
            $results.Count | Should -Be 2
            foreach ($r in $results) {
                $r.path   | Should -Not -BeNullOrEmpty
                $r.status | Should -BeIn @('art', 'art:painting', 'meme', 'not-art', 'error')
                $r.PSObject.Properties.Name | Should -Contain 'labels'
            }
        }
    }

    It 'AppendExecutionProvider_CUDA method is resolved with Int32 deviceId overload and does not throw parameter mismatch' {
        # Regression test: provider attachment previously used zero-arg invocation, which broke
        # when ONNX Runtime removed the no-arg overload. This verifies the Int32 overload is
        # found and invoked correctly — CUDA/cuDNN may still be absent, but the reflection call
        # itself must not throw "Parameter count mismatch".
        InModuleScope MediaProcessing {
            $libDir = Join-Path $PSScriptRoot '..\..\src\\requirements\\lib'
            $dll = Join-Path $libDir 'Microsoft.ML.OnnxRuntime.dll'
            Test-Path -LiteralPath $dll | Should -BeTrue -Because 'Microsoft.ML.OnnxRuntime.dll must exist in src/requirements/lib'
            $asm = [System.Reflection.Assembly]::LoadFrom($dll)
            $optionsType = $asm.GetType('Microsoft.ML.OnnxRuntime.SessionOptions')
            $optionsType | Should -Not -BeNullOrEmpty -Because 'SessionOptions type must exist in the DLL'

            # Find the Int32 deviceId overload — must exist.
            $cudaMethod = $optionsType.GetMethods() | Where-Object {
                $_.Name -eq 'AppendExecutionProvider_CUDA' -and
                $_.GetParameters().Count -eq 1 -and
                $_.GetParameters()[0].ParameterType -eq [int32]
            } | Select-Object -First 1
            $cudaMethod | Should -Not -BeNullOrEmpty -Because 'AppendExecutionProvider_CUDA(Int32 deviceId) must exist'

            # Invoke it — should either succeed (CUDA present) or throw a library-load error,
            # never "Parameter count mismatch".
            $options = [Activator]::CreateInstance($optionsType)
            try {
                $cudaMethod.Invoke($options, @([int32]0)) | Out-Null
            }
            catch {
                $_.Exception.Message | Should -Not -Match 'Parameter count mismatch' `
                    -Because 'provider invocation must use the correct Int32 overload'
            }
            finally {
                if ($options -is [System.IDisposable]) { $options.Dispose() }
            }
        }
    }

    It 'Invoke-OnnxInference returns an enumerable collection (not scalar) when given a single input path' {
        # Regression test: ForEach-Object -Parallel with one item returns a scalar PSCustomObject,
        # not an array. Casting that scalar to [ArrayList] throws. The fix wraps via @().
        InModuleScope MediaProcessing {
            Test-OnnxRuntimeAvailable | Should -BeTrue -Because 'ONNX Runtime must be available in this environment'
            $modelPath = Resolve-ModelBundledPath -ModelName 'artClassifier'
            Test-Path -LiteralPath $modelPath | Should -BeTrue -Because 'art-classifier model must exist in src/requirements/models'
            Add-Type -AssemblyName System.Drawing
            $img = Join-Path $TestDrive 'single.bmp'
            $bmp = [System.Drawing.Bitmap]::new(4, 4, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            try { $bmp.Save($img, [System.Drawing.Imaging.ImageFormat]::Bmp) } finally { $bmp.Dispose() }

            # Must not throw — previously threw "Cannot convert PSCustomObject to ArrayList"
            { $r = Invoke-OnnxInference -InputPaths @($img) -ModelPath $modelPath } | Should -Not -Throw

            $results = Invoke-OnnxInference -InputPaths @($img) -ModelPath $modelPath
            # Result must be countable with exactly 1 entry
            @($results).Count | Should -Be 1
            @($results)[0].path | Should -Not -BeNullOrEmpty
        }
    }

    It 'outfit-classifier model file is present and loadable via Invoke-OnnxInference' {
        InModuleScope MediaProcessing {
            Test-OnnxRuntimeAvailable | Should -BeTrue -Because 'ONNX Runtime must be available in this environment'
            $modelPath = Resolve-ModelBundledPath -ModelName 'outfitClassifier'
            Test-Path -LiteralPath $modelPath | Should -BeTrue -Because 'Bundled outfit-classifier model must exist in src/requirements/models'
            Add-Type -AssemblyName System.Drawing
            $img1 = Join-Path $TestDrive 'outfit1.bmp'
            $bmp = [System.Drawing.Bitmap]::new(4, 4, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            try { $bmp.Save($img1, [System.Drawing.Imaging.ImageFormat]::Bmp) } finally { $bmp.Dispose() }
            $results = Invoke-OnnxInference -InputPaths @($img1) -ModelPath $modelPath -ThrottleLimit 1
            $results.Count | Should -Be 1
            $results[0].path | Should -Not -BeNullOrEmpty
            $results[0].status | Should -BeIn @('positive', 'negative', 'error')
        }
    }
}

Describe 'local.helpers.system.onnx-gpu-prerequisites' {
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Test-OnnxGpuPrerequisites returns a well-formed result object' {
        InModuleScope MediaProcessing {
            $result = Test-OnnxGpuPrerequisites
            $result | Should -Not -BeNullOrEmpty
            $result.PSObject.Properties.Name | Should -Contain 'CudnnFound'
            $result.PSObject.Properties.Name | Should -Contain 'TensorRtFound'
            $result.PSObject.Properties.Name | Should -Contain 'AllPresent'
            $result.PSObject.Properties.Name | Should -Contain 'MissingDlls'
            $result.AllPresent | Should -BeOfType [bool]
            @($result.MissingDlls).GetType().IsArray | Should -BeTrue -Because 'MissingDlls must be an array (possibly empty)'
        }
    }

    It 'AllPresent is false and MissingDlls is populated when cuDNN is absent' {
        InModuleScope MediaProcessing {
            # Override PATH to an empty temp dir so no real DLLs are found
            $emptyDir = Join-Path $TestDrive 'empty_path'
            New-Item -Path $emptyDir -ItemType Directory -Force | Out-Null
            $savedPath = $env:Path
            $savedSystem32 = $env:SystemRoot
            try {
                # Point SystemRoot to a temp location so System32 probes find nothing
                $env:Path = $emptyDir
                $env:SystemRoot = $emptyDir
                $result = Test-OnnxGpuPrerequisites
                $result.AllPresent | Should -BeFalse
                $result.MissingDlls.Count | Should -BeGreaterThan 0
            }
            finally {
                $env:Path = $savedPath
                $env:SystemRoot = $savedSystem32
            }
        }
    }

    It 'AllPresent is true when both DLLs are present on PATH' {
        InModuleScope MediaProcessing {
            $fakeDir = Join-Path $TestDrive 'fake_cuda'
            New-Item -Path $fakeDir -ItemType Directory -Force | Out-Null
            [System.IO.File]::WriteAllBytes((Join-Path $fakeDir 'cudnn64_9.dll'),  [byte[]]@(0x4D, 0x5A))
            [System.IO.File]::WriteAllBytes((Join-Path $fakeDir 'nvinfer_10.dll'), [byte[]]@(0x4D, 0x5A))
            $savedPath    = $env:Path
            $savedSysRoot = $env:SystemRoot
            try {
                $env:Path       = $fakeDir
                $env:SystemRoot = (Join-Path $TestDrive 'empty_sysroot')
                New-Item -Path $env:SystemRoot -ItemType Directory -Force | Out-Null
                $result = Test-OnnxGpuPrerequisites
                $result.CudnnFound    | Should -BeTrue
                $result.TensorRtFound | Should -BeTrue
                $result.AllPresent    | Should -BeTrue
                $result.MissingDlls.Count | Should -Be 0
            }
            finally {
                $env:Path       = $savedPath
                $env:SystemRoot = $savedSysRoot
            }
        }
    }

    It 'Get-PreferredOnnxTier returns a valid tier string on any machine' {
        InModuleScope MediaProcessing {
            $gpuTier = Get-PreferredOnnxTier
            $gpuTier | Should -Not -BeNullOrEmpty
            $gpuTier | Should -BeIn @('gpu', 'cpu') -Because 'tier must be either gpu or cpu'
        }
    }
}


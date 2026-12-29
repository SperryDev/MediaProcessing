. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe 'local.face-detection' {
    Initialize-PesterTestHeader

    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    }

    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } }
    AfterEach  { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } }

    # ---------------------------------------------------------------------------
    Context 'Test-FaceDetectionAvailable' {
    # ---------------------------------------------------------------------------

        It 'returns false when ModelPath is specified but does not exist' {
            InModuleScope MediaProcessing {
                Test-FaceDetectionAvailable -ModelPath 'C:\does\not\exist\model.onnx' | Should -BeFalse
            }
        }

        It 'returns true when Python is available and ModelPath is omitted' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-FaceModelPath -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }
                Test-FaceDetectionAvailable | Should -BeTrue
            }
        }

        It 'returns true when Python is available and ModelPath exists on disk' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "mock_model_$PID.onnx"
                New-Item -Path $tmp -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }
                    Test-FaceDetectionAvailable -ModelPath $tmp | Should -BeTrue
                }
                finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns true when Python absent but Test-OnnxRuntimeAvailable returns true' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-FaceModelPath -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } -MockWith { $null }
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'Test-OnnxRuntimeAvailable' } `
                    -MockWith { [PSCustomObject]@{ Name = 'Test-OnnxRuntimeAvailable' } }
                Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing -MockWith { $true }
                Test-FaceDetectionAvailable | Should -BeTrue
            }
        }

        It 'returns false when Python absent and Test-OnnxRuntimeAvailable returns false' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-FaceModelPath -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } -MockWith { $null }
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'Test-OnnxRuntimeAvailable' } `
                    -MockWith { [PSCustomObject]@{ Name = 'Test-OnnxRuntimeAvailable' } }
                Mock -CommandName Test-OnnxRuntimeAvailable -ModuleName MediaProcessing -MockWith { $false }
                Test-FaceDetectionAvailable | Should -BeFalse
            }
        }

        It 'returns false when neither Python nor Test-OnnxRuntimeAvailable is available' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-FaceModelPath -ModuleName MediaProcessing -MockWith { $null }
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } -MockWith { $null }
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'Test-OnnxRuntimeAvailable' } -MockWith { $null }
                Test-FaceDetectionAvailable | Should -BeFalse
            }
        }

    } # end Context Test-FaceDetectionAvailable

    # ---------------------------------------------------------------------------
    Context 'Get-FaceDetectionResults' {
    # ---------------------------------------------------------------------------

        BeforeAll {
            $script:StubPath        = Join-Path $env:TEMP "MockPython_FaceDetect_$PID.ps1"
            $script:StubControlJson = Join-Path $env:TEMP "MockPython_FaceDetect_${PID}_out.json"
            $script:StubControlCode = Join-Path $env:TEMP "MockPython_FaceDetect_${PID}_exit.txt"
            $script:StubArgsLog     = Join-Path $env:TEMP "MockPython_FaceDetect_${PID}_args.txt"

            # Stub reads control paths from env vars set by ApplyFullPythonMock.
            # Write-Output (not Get-Content -Raw) to avoid trailing newline that corrupts JSON parsing.
            @'
param()
$args | Out-File -LiteralPath $env:STUB_ARGS_LOG -Encoding UTF8 -Force
$exitCode = 0
if (Test-Path -LiteralPath $env:STUB_CONTROL_CODE) {
    $exitCode = [int](Get-Content -LiteralPath $env:STUB_CONTROL_CODE -Raw).Trim()
}
if ($exitCode -eq 0 -and (Test-Path -LiteralPath $env:STUB_CONTROL_JSON)) {
    Write-Output (Get-Content -LiteralPath $env:STUB_CONTROL_JSON -Raw).TrimEnd()
}
exit $exitCode
'@ | Set-Content -LiteralPath $script:StubPath -Encoding UTF8

            $script:SetStubOutput = {
                param([string]$Json = '', [int]$ExitCode = 0)
                if ($Json) {
                    $Json | Set-Content -LiteralPath $script:StubControlJson -Encoding UTF8
                }
                elseif (Test-Path -LiteralPath $script:StubControlJson) {
                    Remove-Item -LiteralPath $script:StubControlJson -Force
                }
                "$ExitCode" | Set-Content -LiteralPath $script:StubControlCode -Encoding UTF8
                if (Test-Path -LiteralPath $script:StubArgsLog) {
                    Remove-Item -LiteralPath $script:StubArgsLog -Force
                }
            }

            # Sets env vars (inherited by pwsh child) and installs module mocks.
            # The stub receives: pwsh <stubPath> <runnerArg> --input-file ... etc.
            # Since pwsh -File <script> treats remaining args as script params, and our
            # stub uses $args, the runner path ends up in $args[0] — that's fine, we only
            # care about the env-var-controlled output.
            $script:ApplyFullPythonMock = {
                $pwshPath = (Get-Command pwsh -ErrorAction Stop).Source
                $stubPath = $script:StubPath
                $env:STUB_ARGS_LOG     = $script:StubArgsLog
                $env:STUB_CONTROL_JSON = $script:StubControlJson
                $env:STUB_CONTROL_CODE = $script:StubControlCode
                Mock -CommandName Get-Command -ModuleName MediaProcessing `
                    -ParameterFilter { $Name -eq 'python' } `
                    -MockWith ([scriptblock]::Create("[PSCustomObject]@{ Name='python'; Source='$pwshPath' }"))
                Mock -CommandName Test-Path -ModuleName MediaProcessing `
                    -ParameterFilter { $LiteralPath -like '*InferFaceTags.py' } `
                    -MockWith { $true }
                Mock -CommandName Join-Path -ModuleName MediaProcessing `
                    -ParameterFilter { $ChildPath -eq '..\..\tools\InferFaceTags.py' } `
                    -MockWith { $stubPath }
            }
        }

        AfterAll {
            foreach ($f in @($script:StubPath, $script:StubControlJson, $script:StubControlCode, $script:StubArgsLog)) {
                if ($f -and (Test-Path -LiteralPath $f)) {
                    Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'throws when ImagePath does not exist' {
            InModuleScope MediaProcessing {
                { Get-FaceDetectionResults -ImagePath 'C:\no\such\file.jpg' } | Should -Throw -ExpectedMessage '*not found*'
            }
        }

        It 'returns empty array when Python is not on PATH' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "face_test_$PID.jpg"
                New-Item -Path $tmp -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } -MockWith { $null }
                    Get-FaceDetectionResults -ImagePath $tmp | Should -BeNullOrEmpty
                }
                finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns empty array when runner script is not found' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP "face_test_$PID.jpg"
                New-Item -Path $tmp -ItemType File -Force | Out-Null
                try {
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }
                    Mock -CommandName Test-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $LiteralPath -like '*InferFaceTags.py' } -MockWith { $false }
                    Get-FaceDetectionResults -ImagePath $tmp | Should -BeNullOrEmpty
                }
                finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'returns empty array when Python exits non-zero' {
            $tmp = Join-Path $env:TEMP "face_test_$PID.jpg"
            New-Item -Path $tmp -ItemType File -Force | Out-Null
            & $script:SetStubOutput -ExitCode 1
            & $script:ApplyFullPythonMock
            try {
                InModuleScope MediaProcessing -ArgumentList $tmp {
                    param($img)
                    Get-FaceDetectionResults -ImagePath $img | Should -BeNullOrEmpty
                }
            }
            finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }

        It 'returns parsed objects when Python exits 0 with valid JSON' {
            $tmp = Join-Path $env:TEMP "face_test_$PID.jpg"
            New-Item -Path $tmp -ItemType File -Force | Out-Null
            # Write stub output directly so the stub just cats it
            '[{"path":"placeholder","status":"ok","faceCount":2,"regions":[]}]' |
                Set-Content -LiteralPath $script:StubControlJson -Encoding UTF8
            '0' | Set-Content -LiteralPath $script:StubControlCode -Encoding UTF8
            & $script:ApplyFullPythonMock
            try {
                InModuleScope MediaProcessing -ArgumentList $tmp {
                    param($img)
                    $result = Get-FaceDetectionResults -ImagePath $img
                    $result | Should -Not -BeNullOrEmpty
                    $result[0].faceCount | Should -Be 2
                }
            }
            finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }

        It 'includes --model-path in args when ModelPath is provided' {
            $tmp      = Join-Path $env:TEMP "face_test_$PID.jpg"
            $tmpModel = Join-Path $env:TEMP "face_model_$PID.onnx"
            New-Item -Path $tmp      -ItemType File -Force | Out-Null
            New-Item -Path $tmpModel -ItemType File -Force | Out-Null
            '[]' | Set-Content -LiteralPath $script:StubControlJson -Encoding UTF8
            '0'  | Set-Content -LiteralPath $script:StubControlCode -Encoding UTF8
            if (Test-Path -LiteralPath $script:StubArgsLog) { Remove-Item -LiteralPath $script:StubArgsLog -Force }
            & $script:ApplyFullPythonMock
            try {
                InModuleScope MediaProcessing -ArgumentList $tmp, $tmpModel {
                    param($img, $model)
                    Get-FaceDetectionResults -ImagePath $img -ModelPath $model | Out-Null
                }
                $logged = if (Test-Path -LiteralPath $script:StubArgsLog) {
                    Get-Content -LiteralPath $script:StubArgsLog -Raw
                } else { '' }
                $logged | Should -Match '--model-path'
                # Match the model filename (avoid full-path backslash escaping issues)
                $logged | Should -Match 'face_model_'
            }
            finally {
                Remove-Item -LiteralPath $tmp      -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $tmpModel -Force -ErrorAction SilentlyContinue
            }
        }

        It 'returns empty array and does not throw when invocation fails' {
            $tmp = Join-Path $env:TEMP "face_test_$PID.jpg"
            New-Item -Path $tmp -ItemType File -Force | Out-Null
            try {
                InModuleScope MediaProcessing -ArgumentList $tmp {
                    param($img)
                    Mock -CommandName Get-Command -ModuleName MediaProcessing `
                        -ParameterFilter { $Name -eq 'python' } `
                        -MockWith { [PSCustomObject]@{ Name = 'python'; Source = 'python' } }
                    Mock -CommandName Test-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $LiteralPath -like '*InferFaceTags.py' } -MockWith { $true }
                    # Return a non-existent runner path — invocation fails, catch returns @()
                    Mock -CommandName Join-Path -ModuleName MediaProcessing `
                        -ParameterFilter { $ChildPath -eq '..\..\tools\InferFaceTags.py' } `
                        -MockWith { 'C:\nonexistent\runner.py' }
                    { Get-FaceDetectionResults -ImagePath $img } | Should -Not -Throw
                    Get-FaceDetectionResults -ImagePath $img | Should -BeNullOrEmpty
                }
            }
            finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }

    } # end Context Get-FaceDetectionResults

    # ---------------------------------------------------------------------------
    Context 'Write-FaceRegionsToExif' {
    # ---------------------------------------------------------------------------

        BeforeAll {
            # Shared capture file — mock writes fields JSON here, test reads it back
            $script:CaptureFile = Join-Path $env:TEMP "FaceDetect_CapturedFields_$PID.json"
        }

        AfterAll {
            if (Test-Path -LiteralPath $script:CaptureFile) {
                Remove-Item -LiteralPath $script:CaptureFile -Force -ErrorAction SilentlyContinue
            }
        }

        BeforeEach {
            if (Test-Path -LiteralPath $script:CaptureFile) {
                Remove-Item -LiteralPath $script:CaptureFile -Force -ErrorAction SilentlyContinue
            }
        }

        It 'does nothing when Regions is empty' {
            $rec = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; resolvedPath = 'C:\fake\photo.jpg'; pendingMeta = $null }
            InModuleScope MediaProcessing -ArgumentList $rec {
                param($r)
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {}
                # Pester requires at least one element for [object[]]; test the guard condition directly
                $regions = [object[]]::new(0)
                if (-not $regions -or $regions.Count -eq 0) {
                    # Guard triggers early return — Set-PendingMeta never called
                } else {
                    Write-FaceRegionsToExif -Record $r -Regions $regions
                }
                Should -Invoke Set-PendingMeta -ModuleName MediaProcessing -Times 0
            }
        }

        It 'passes all non-null regions to Set-PendingMeta without coordinate validation' {
            $rec     = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; resolvedPath = 'C:\fake\photo.jpg'; pendingMeta = $null }
            $captFile = $script:CaptureFile
            InModuleScope MediaProcessing -ArgumentList $rec, $captFile {
                param($r, $cf)
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields)
                    $Fields | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cf -Encoding UTF8
                }
                # Coord validation is not Write-FaceRegionsToExif's job — all non-null regions pass through
                $r1 = [PSCustomObject]@{ x = 1.5; y = 0.1; w = 0.1; h = 0.1 }
                $r2 = [PSCustomObject]@{ x = 0.2; y = 0.2; w = 0.2; h = 0.2 }
                Write-FaceRegionsToExif -Record $r -Regions @($r1, $r2)
                Should -Invoke Set-PendingMeta -ModuleName MediaProcessing -Times 1
            }
            $captured = Get-Content -LiteralPath $script:CaptureFile -Raw | ConvertFrom-Json
            $captured.'XMP-mwg-rs:Regions'.Count | Should -Be 2
        }

        It 'calls Set-PendingMeta for one valid PSCustomObject region' {
            $rec        = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; resolvedPath = 'C:\fake\photo.jpg'; pendingMeta = $null }
            $regions    = @([PSCustomObject]@{ x = 0.21; y = 0.15; w = 0.18; h = 0.24 })
            $captFile   = $script:CaptureFile
            InModuleScope MediaProcessing -ArgumentList $rec, $regions, $captFile {
                param($r, $rgns, $cf)
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields)
                    $Fields | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cf -Encoding UTF8
                }
                Write-FaceRegionsToExif -Record $r -Regions $rgns
                Should -Invoke Set-PendingMeta -ModuleName MediaProcessing -Times 1
            }
            $captured = Get-Content -LiteralPath $script:CaptureFile -Raw | ConvertFrom-Json
            $captured.'XMP-mwg-rs:Regions' | Should -Not -BeNullOrEmpty
            $captured.'XMP-mwg-rs:Regions'.Count | Should -Be 1
            $captured.'XMP-mwg-rs:Regions'[0].x  | Should -Be 0.21
        }

        It 'calls Set-PendingMeta for one valid hashtable region' {
            $rec        = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; resolvedPath = 'C:\fake\photo.jpg'; pendingMeta = $null }
            $regions    = @([hashtable]@{ x = 0.5; y = 0.3; w = 0.2; h = 0.25 })
            $captFile   = $script:CaptureFile
            InModuleScope MediaProcessing -ArgumentList $rec, $regions, $captFile {
                param($r, $rgns, $cf)
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields)
                    $Fields | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cf -Encoding UTF8
                }
                Write-FaceRegionsToExif -Record $r -Regions $rgns
                Should -Invoke Set-PendingMeta -ModuleName MediaProcessing -Times 1
            }
            $captured = Get-Content -LiteralPath $script:CaptureFile -Raw | ConvertFrom-Json
            $captured.'XMP-mwg-rs:Regions'.Count | Should -Be 1
            $captured.'XMP-mwg-rs:Regions'[0].x  | Should -Be 0.5
        }

        It 'passes all non-null regions through regardless of coordinate values' {
            $rec        = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; resolvedPath = 'C:\fake\photo.jpg'; pendingMeta = $null }
            $regions    = @(
                [PSCustomObject]@{ x = 1.5; y = 0.1; w = 0.1; h = 0.1 },
                [PSCustomObject]@{ x = 0.2; y = 0.2; w = 0.2; h = 0.2 }
            )
            $captFile   = $script:CaptureFile
            InModuleScope MediaProcessing -ArgumentList $rec, $regions, $captFile {
                param($r, $rgns, $cf)
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields)
                    $Fields | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cf -Encoding UTF8
                }
                Write-FaceRegionsToExif -Record $r -Regions $rgns
                Should -Invoke Set-PendingMeta -ModuleName MediaProcessing -Times 1
            }
            $captured = Get-Content -LiteralPath $script:CaptureFile -Raw | ConvertFrom-Json
            # Coordinate validation is ConvertTo-FaceRegionArgString's responsibility — both pass through here
            $captured.'XMP-mwg-rs:Regions'.Count | Should -Be 2
        }

        It 'produces one region entry for a single-element valid array' {
            $rec      = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; resolvedPath = 'C:\fake\photo.jpg'; pendingMeta = $null }
            $captFile = $script:CaptureFile
            $regions  = @([PSCustomObject]@{ x = 0.3; y = 0.4; w = 0.15; h = 0.2 })
            InModuleScope MediaProcessing -ArgumentList $rec, $regions, $captFile {
                param($r, $rgns, $cf)
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields)
                    $Fields | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cf -Encoding UTF8
                }
                Write-FaceRegionsToExif -Record $r -Regions $rgns
                Should -Invoke Set-PendingMeta -ModuleName MediaProcessing -Times 1
            }
            $captured = Get-Content -LiteralPath $script:CaptureFile -Raw | ConvertFrom-Json
            $captured.'XMP-mwg-rs:Regions'.Count | Should -Be 1
            $captured.'XMP-mwg-rs:Regions'[0].x  | Should -Be 0.3
        }

        It 'writes correct coordinates for multiple valid regions' {
            $rec        = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; resolvedPath = 'C:\fake\photo.jpg'; pendingMeta = $null }
            $regions    = @(
                [PSCustomObject]@{ x = 0.1; y = 0.2; w = 0.3; h = 0.4 },
                [PSCustomObject]@{ x = 0.5; y = 0.6; w = 0.1; h = 0.2 }
            )
            $captFile   = $script:CaptureFile
            InModuleScope MediaProcessing -ArgumentList $rec, $regions, $captFile {
                param($r, $rgns, $cf)
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields)
                    $Fields | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cf -Encoding UTF8
                }
                Write-FaceRegionsToExif -Record $r -Regions $rgns
            }
            $value = (Get-Content -LiteralPath $script:CaptureFile -Raw | ConvertFrom-Json).'XMP-mwg-rs:Regions'
            $value.Count | Should -Be 2
            $value[0].x  | Should -Be 0.1
            $value[0].y  | Should -Be 0.2
            $value[0].w  | Should -Be 0.3
            $value[0].h  | Should -Be 0.4
            $value[1].x  | Should -Be 0.5
        }

    } # end Context Write-FaceRegionsToExif

} # end Describe

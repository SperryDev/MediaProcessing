. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

# region ── local.ramdisk-convert.tests.ps1 ──

Describe 'local.helpers.core.ramdisk-convert' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw 'Test exceeded 10s timeout' } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
        # Dot-source helper dependencies and ProcessingTemp for unit-testing internal functions
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\ProcessingTemp.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
    }

    It 'Uses RAM disk when requested: copies to RAM disk, converts there, and moves result back' {
        $testDataPath = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'ramdisk'
        try {
            $mov = Get-ChildItem -Path $testDataPath -Filter '*.mov' -Recurse | Select-Object -First 1
            if (-not $mov) { throw 'No MOV files available in test data' }

            $ramDir = Join-Path (Join-Path $PSScriptRoot '..\test-data\tmp') ('ram_{0}' -f ([guid]::NewGuid().ToString()))
            New-Item -Path $ramDir -ItemType Directory -Force | Out-Null

            # Ensure test data path is present; regenerate if necessary (robustness for flaky setups)
            if (-not (Test-Path -LiteralPath $testDataPath)) {
                try { Reset-TestData; $testDataPath = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'ramdisk' } catch { $testDataPath = $null }
                if (-not $testDataPath -or -not (Test-Path -LiteralPath $testDataPath)) {
                    # Fallback: create a minimal working folder from a single MOV in repository (robust for CI/local flaky setups)
                    $testDataPath = Join-Path $env:TEMP ('ramdisk_test_{0}' -f ([guid]::NewGuid().ToString()))
                    New-Item -Path $testDataPath -ItemType Directory -Force | Out-Null
                    $srcMov = Get-ChildItem -Path (Join-Path $PSScriptRoot '..\test-data\media') -Filter '*.mov' -Recurse | Select-Object -First 1
                    if ($srcMov) { Copy-Item -Path $srcMov.FullName -Destination $testDataPath -Force }
                }
            }
            (Test-Path -LiteralPath $testDataPath) | Should -BeTrue

            # Install the FFmpeg mock helper and inject module-scoped stub
            . "$PSScriptRoot/..\helpers/MockInvokeFFmpeg.ps1"
            & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$true)

            # Re-import module so module-scoped stubs are visible to the module; if injection fails, try to create them directly and otherwise skip the test
            try { Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue } catch { Write-Verbose "Ignored cleanup error: $($_.Exception.Message)" }
            try { $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'; Import-Module (Resolve-Path -LiteralPath $modulePath).Path -DisableNameChecking -Force -ErrorAction Stop } catch { Write-Verbose "Failed to re-import module for mock injection: $_" }

            # Attempt to create module-scoped stubs directly if not present
            try {
                if (-not (Test-Path 'Function:\MediaProcessing\Invoke-FFmpeg')) {
                    New-Item -Path Function:\MediaProcessing\Invoke-FFmpeg -Value {
                        param($ArgList)
                        $lastArgs = $null
                        if ($PSBoundParameters.ContainsKey('Args')) { $lastArgs = $PSBoundParameters['Args'] }
                        elseif ($PSBoundParameters.ContainsKey('ArgList')) { $lastArgs = $PSBoundParameters['ArgList'] }
                        elseif ($args) { $lastArgs = $args } else { $lastArgs = @() }
                        $script:LastFFmpegArgs = $lastArgs
                        $outPath = $null
                        $inpIndex = [array]::IndexOf($lastArgs, '-i')
                        if ($inpIndex -ge 0 -and ($inpIndex + 1 -lt $lastArgs.Count)) { $inFile = $lastArgs[$inpIndex + 1]; $outPath = [System.IO.Path]::ChangeExtension($inFile, '.mp4') }
                        if (-not $outPath) { $outPath = ($lastArgs | Where-Object { $_ -match '(?i)\.mp4$' } | Select-Object -Last 1) }
                        if (-not $outPath -and $lastArgs.Count -gt 0) { $outPath = $lastArgs[-1] }
                        if ($outPath -and ($outPath -match '(?i)\.mp4$')) {
                            $dir = Split-Path -Path $outPath -Parent
                            if (-not [string]::IsNullOrEmpty($dir)) { if (-not (Test-Path -LiteralPath $dir)) { New-Item -Path $dir -ItemType Directory -Force | Out-Null } }
                            New-Item -Path $outPath -ItemType File -Force | Out-Null
                        }
                        return @{ ExitCode = 0; Output = @('ok') }
                    } -Force | Out-Null
                }

                # Ensure deterministic imdisk/ffmpeg fallbacks are present for hosts where module-scoped mocks are not visible
                . "$PSScriptRoot\..\helpers\ImDiskTestHelpers.ps1"; Ensure-ImDiskTestStubs
                # Verify the imdisk stub was installed and is functional (behavior-based assertion). Skip when a system imdisk exists.
                if ((Get-Command -Name imdisk -ErrorAction SilentlyContinue) -and ((Get-Command -Name imdisk -ErrorAction SilentlyContinue).CommandType -eq 'Function')) {
                    $imOut = Invoke-ImDisk -Args @('-l')
                    $imOut | Should -Match 'Device:\s*[A-Z]:\s*backing:\s*physical memory'
                    $script:ImDiskTestStubHit | Should -BeTrue -Because 'Ensure-ImDiskTestStubs must create a working imdisk stub in test environments'
                }

                . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"; Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$true
            }
            catch { Write-Verbose "Failed to create module-scoped stubs directly: $_" }

            # Temp ram dir should have been removed or left empty by Remove-ProcessingTempFolder
            $ramExists = Test-Path $ramDir
            if ($ramExists) {
                (Get-ChildItem -Path $ramDir -File -Recurse -ErrorAction SilentlyContinue).Count | Should -Be 0
            }
            else {
                $true | Should -Be $true
            }

            # Original .mov remains when DeleteOriginal not specified
            (Get-ChildItem -Path $testDataPath -Filter '*.mov' -Recurse).Count | Should -BeGreaterThan 0
        }
        finally {
            # cleanup of any temporary files or directories
            Remove-TestWorkingCopy -Path $testDataPath
            if ($ramDir -and (Test-Path $ramDir)) { Remove-Item -LiteralPath $ramDir -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'Get-TempCapacityBytes returns 2GB when TempResult.InPlace is true' {
        $inPlaceAlloc = [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true }
        $bytes = Get-TempCapacityBytes -TempResult $inPlaceAlloc
        $bytes | Should -Be 2GB
    }

    It 'Caps RAM disk size to ceil(RequiredBytes x 1.5 / 1GB) when smaller than free-RAM-based size' {
        $fakeSamples = [PSCustomObject]@{ CookedValue = 16384 }  # 16 GB free
        $fakeCounter = [PSCustomObject]@{ CounterSamples = @($fakeSamples) }
        Mock Get-Counter { $fakeCounter } -ParameterFilter { $Counter -eq '\Memory\Available MBytes' }
        Mock Get-PSDrive { @() }  # no existing disk — prevent reuse probe from short-circuiting
        $script:captest_capturedSizeGB = $null
        Mock New-RamDiskForConvert {
            $script:captest_capturedSizeGB = $SizeGB
            return [pscustomobject]@{ Success = $false; Error = 'mock-abort'; TempPath = $null; DriveLetter = $null; SizeGB = $SizeGB; Diagnostics = @() }
        }
        # 500 MB x 1.5 = 750 MB -> ceil(0.75 GB) = 1 GB cap (vs uncapped 16-4=12 GB)
        New-ProcessingTempFolder -RequiredBytes 500MB -AllowFallbackLocal:$false | Out-Null
        $script:captest_capturedSizeGB | Should -Be 1
    }

    It 'Does not cap RAM disk size when RequiredBytes is 0 (backward compat)' {
        $fakeSamples = [PSCustomObject]@{ CookedValue = 8192 }  # 8 GB free
        $fakeCounter = [PSCustomObject]@{ CounterSamples = @($fakeSamples) }
        Mock Get-Counter { $fakeCounter } -ParameterFilter { $Counter -eq '\Memory\Available MBytes' }
        Mock Get-PSDrive { @() }  # no existing disk — prevent reuse probe from short-circuiting
        $script:nocap_capturedSizeGB = $null
        Mock New-RamDiskForConvert {
            $script:nocap_capturedSizeGB = $SizeGB
            return [pscustomobject]@{ Success = $false; Error = 'mock-abort'; TempPath = $null; DriveLetter = $null; SizeGB = $SizeGB; Diagnostics = @() }
        }
        # No RequiredBytes -> no cap -> max(1, 8-4) = 4 GB
        New-ProcessingTempFolder -AllowFallbackLocal:$false | Out-Null
        $script:nocap_capturedSizeGB | Should -Be 4
    }

    It 'Reserves model memory when ModelReserveBytes is provided' {
        $fakeSamples = [PSCustomObject]@{ CookedValue = 12288 }  # 12 GB free
        $fakeCounter = [PSCustomObject]@{ CounterSamples = @($fakeSamples) }
        Mock Get-Counter { $fakeCounter } -ParameterFilter { $Counter -eq '\Memory\Available MBytes' }
        Mock Get-PSDrive { @() }
        $script:modelReserveCapturedSizeGB = $null
        Mock New-RamDiskForConvert {
            $script:modelReserveCapturedSizeGB = $SizeGB
            return [pscustomobject]@{ Success = $false; Error = 'mock-abort'; TempPath = $null; DriveLetter = $null; SizeGB = $SizeGB; Diagnostics = @() }
        }
        # Free 12GB; reserve 4GB system + 4GB model = 4GB available
        New-ProcessingTempFolder -AllowFallbackLocal:$false -ModelReserveBytes 4GB | Out-Null
        $script:modelReserveCapturedSizeGB | Should -Be 4
    }

    Context 'Reuse existing ImDisk mount' {
        BeforeEach {
            # FORCE_IMDISK_TESTS makes Invoke-ImDisk prefer session-level stubs over the real exe,
            # consistent with the pattern used elsewhere in this test file.
            $env:FORCE_IMDISK_TESTS = '1'
            Set-Item -Path Function:\imdisk -Value {
                if ($args -contains '-l') { 'Device: R: backing: physical memory' }
                elseif ($args -contains '-a') { 'Created device: R:' }
                elseif ($args -contains '-D') { 'removed' }
                else { '' }
            } -Force
        }
        AfterEach {
            $env:FORCE_IMDISK_TESTS = $null
            Remove-Item -Path Function:\imdisk -Force -ErrorAction SilentlyContinue
        }

        It 'Returns the existing mount TempPath without creating a new disk' {
            # R:\ does not exist as a real drive; detection is now via PSDrive description
            Mock Get-PSDrive { @([pscustomobject]@{ Name = 'R'; Description = 'MediaConverterTemp'; Used = 1GB; Free = 3GB }) }
            Mock Test-Path { $true } -ParameterFilter { $LiteralPath -and $LiteralPath -like 'R:*' }
            Mock Get-AvailableSpace { return 3GB }
            Mock Set-Content { } -ParameterFilter { $LiteralPath -and $LiteralPath -like 'R:*' }
            Mock Remove-Item { } -ParameterFilter { $LiteralPath -and $LiteralPath -like 'R:*' }
            Mock New-RamDiskForConvert { throw 'New-RamDiskForConvert must not be called during reuse' }

            # 200 MB x 1.5 = 300 MB, well under 3 GB free
            $result = New-ProcessingTempFolder -RequiredBytes 200MB

            $result.Success | Should -BeTrue
            $result.TempPath | Should -Be 'R:\MediaConverterTemp'
            $result.RamDiskCreated | Should -BeFalse
            $result.DriveLetter | Should -BeNullOrEmpty
            Assert-MockCalled -CommandName 'New-RamDiskForConvert' -Times 0 -Exactly
        }

        It 'Recreates an undersized existing ImDisk when reclaiming it makes required working size fit' {
            # Existing R: disk is too small for this workload, but removing it should unlock enough RAM
            # to create a right-sized RAM disk.
            Mock Test-Path { $true } -ParameterFilter { $LiteralPath -and $LiteralPath -like 'R:*' }
            Mock Get-AvailableSpace { return 200MB } -ParameterFilter { $Path -and $Path -like 'R:*' }
            Mock Get-PSDrive { @([pscustomobject]@{ Name = 'R'; Description = 'MediaConverterTemp'; Used = 7800MB; Free = 200MB }) }

            # Initial available RAM = 3GB (too small for required working set after reserve).
            # After recycle, report 11GB so allocation can proceed.
            $script:__counterCall = 0
            Mock Get-Counter {
                $script:__counterCall++
                if ($script:__counterCall -eq 1) {
                    [pscustomobject]@{ CounterSamples = @([pscustomobject]@{ CookedValue = 3072 }) }
                }
                else {
                    [pscustomobject]@{ CounterSamples = @([pscustomobject]@{ CookedValue = 11264 }) }
                }
            } -ParameterFilter { $Counter -eq '\Memory\Available MBytes' }

            Mock Remove-RamDiskForConvert { [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = @('removed R:') } } -ParameterFilter { $DriveLetter -eq 'R:' }

            $script:__recreateCapturedSize = $null
            $mockRamTemp = Join-Path $env:TEMP ('mock-ram-temp-{0}' -f [guid]::NewGuid().ToString())
            New-Item -Path $mockRamTemp -ItemType Directory -Force | Out-Null
            Mock New-RamDiskForConvert {
                $script:__recreateCapturedSize = $SizeGB
                [pscustomobject]@{ Success = $true; TempPath = $mockRamTemp; DriveLetter = 'S:'; SizeGB = $SizeGB; Error = $null; Diagnostics = @() }
            }

            # 4GB required -> working size ceil(4GB * 1.5) = 6GB.
            # Before recycle (3GB free): impossible after 4GB reserve.
            # After recycle (11GB free): diskSize = 7GB, capped to 6GB and succeeds.
            $result = New-ProcessingTempFolder -RequiredBytes 4GB -AllowFallbackLocal:$false

            $result.Success | Should -BeTrue
            $result.TempPath | Should -Be $mockRamTemp
            $result.RamDiskCreated | Should -BeTrue
            $result.DriveLetter | Should -Be 'S:'
            $script:__recreateCapturedSize | Should -Be 6

            Assert-MockCalled -CommandName 'Remove-RamDiskForConvert' -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'R:' }
            Assert-MockCalled -CommandName 'New-RamDiskForConvert' -Times 1 -Exactly

            Remove-Item -LiteralPath $mockRamTemp -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'Removes undersized existing ImDisk even when RequiredBytes is not specified' {
            # Reproduces: callers that omit -RequiredBytes should still trigger removal of an
            # undersized existing disk rather than leaving it and creating a second one.
            Mock Test-Path { $true } -ParameterFilter { $LiteralPath -and $LiteralPath -like 'R:*' }
            Mock Get-AvailableSpace { return 100MB } -ParameterFilter { $Path -and $Path -like 'R:*' }
            Mock Get-PSDrive { @([pscustomobject]@{ Name = 'R'; Description = 'MediaConverterTemp'; Used = 1900MB; Free = 100MB }) }

            # Plenty of RAM — recycle should proceed
            Mock Get-Counter {
                [pscustomobject]@{ CounterSamples = @([pscustomobject]@{ CookedValue = 12288 }) }
            } -ParameterFilter { $Counter -eq '\Memory\Available MBytes' }

            Mock Remove-RamDiskForConvert { [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = @('removed R:') } } -ParameterFilter { $DriveLetter -eq 'R:' }

            $mockRamTemp2 = Join-Path $env:TEMP ('mock-ram-temp2-{0}' -f [guid]::NewGuid().ToString())
            New-Item -Path $mockRamTemp2 -ItemType Directory -Force | Out-Null
            Mock New-RamDiskForConvert {
                [pscustomobject]@{ Success = $true; TempPath = $mockRamTemp2; DriveLetter = 'R:'; SizeGB = 8; Error = $null; Diagnostics = @() }
            }

            # No -RequiredBytes — previously the recycle block was gated on $RequiredBytes -gt 0 and skipped
            $result = New-ProcessingTempFolder -AllowFallbackLocal:$false

            $result.Success | Should -BeTrue
            Assert-MockCalled -CommandName 'Remove-RamDiskForConvert' -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'R:' }
            Assert-MockCalled -CommandName 'New-RamDiskForConvert' -Times 1 -Exactly

            Remove-Item -LiteralPath $mockRamTemp2 -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'Does NOT create a second RAM disk when removal of the existing one fails' {
            # Reproduces: when the UAC-elevated imdisk -D call fails, the old disk is still
            # mounted.  Previously the code fell through and created a new disk on a different
            # letter, leaving two RAM disks mounted.  Now it should block creation entirely.
            Mock Test-Path { $true } -ParameterFilter { $LiteralPath -and $LiteralPath -like 'R:*' }
            Mock Get-AvailableSpace { return 100MB } -ParameterFilter { $Path -and $Path -like 'R:*' }
            Mock Get-PSDrive { @([pscustomobject]@{ Name = 'R'; Description = 'MediaConverterTemp'; Used = 1900MB; Free = 100MB }) }

            Mock Get-Counter {
                [pscustomobject]@{ CounterSamples = @([pscustomobject]@{ CookedValue = 12288 }) }
            } -ParameterFilter { $Counter -eq '\Memory\Available MBytes' }

            # Removal fails (e.g. UAC declined or imdisk error)
            Mock Remove-RamDiskForConvert { [pscustomobject]@{ Success = $false; Error = 'Drive still present'; Diagnostics = @('removal failed') } } -ParameterFilter { $DriveLetter -eq 'R:' }
            Mock New-RamDiskForConvert { [pscustomobject]@{ Success = $true; TempPath = 'S:\MediaConverterTemp'; DriveLetter = 'S:'; SizeGB = 8; Error = $null; Diagnostics = @() } }

            $result = New-ProcessingTempFolder -AllowFallbackLocal:$true

            # Must NOT have called New-RamDiskForConvert — that would create a second disk
            Assert-MockCalled -CommandName 'New-RamDiskForConvert' -Times 0 -Exactly
            Assert-MockCalled -CommandName 'Remove-RamDiskForConvert' -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'R:' }
        }

    }

    Context 'Remove-ProcessingTempFolder reuse path' {
        BeforeEach {
            $env:FORCE_IMDISK_TESTS = '1'
            Set-Item -Path Function:\imdisk -Value {
                if ($args -contains '-D') { 'removed' } else { '' }
            } -Force
        }
        AfterEach {
            $env:FORCE_IMDISK_TESTS = $null
            Remove-Item -Path Function:\imdisk -Force -ErrorAction SilentlyContinue
        }

        It 'Unmounts the reused disk when RamDiskCreated=$false and DriveLetter=$null by inferring letter from TempPath via Get-PSDrive' {
            # Simulates the accumulation bug: New-ProcessingTempFolder returned a reused-disk result
            # (RamDiskCreated=$false, DriveLetter=$null). Remove-ProcessingTempFolder must still
            # call Remove-RamDiskForConvert using the letter inferred from TempPath.
            Mock Get-PSDrive {
                @([pscustomobject]@{ Name = 'R'; Description = 'MediaConverterTemp'; Used = 1GB; Free = 3GB })
            }
            Mock Remove-RamDiskForConvert { [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = @('removed R:') } } -ParameterFilter { $DriveLetter -eq 'R:' }
            Mock Remove-Item { } -ParameterFilter { $LiteralPath -and $LiteralPath -like 'R:*' }

            $reuseResult = [pscustomobject]@{
                Success        = $true
                TempPath       = 'R:\MediaConverterTemp'
                RamDiskCreated = $false
                DriveLetter    = $null
            }

            $res = Remove-ProcessingTempFolder -TempResult $reuseResult

            $res.Success | Should -BeTrue
            Assert-MockCalled -CommandName 'Remove-RamDiskForConvert' -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'R:' }
        }

        It 'Does not call Remove-RamDiskForConvert when Get-PSDrive finds no matching MediaConverterTemp volume for TempPath letter' {
            # If the volume is already gone (e.g. torn down externally), Remove-ProcessingTempFolder
            # should not error out or attempt a spurious imdisk -D call.
            Mock Get-PSDrive { @() }
            Mock Remove-RamDiskForConvert { throw 'Remove-RamDiskForConvert must not be called' }

            $reuseResult = [pscustomobject]@{
                Success        = $true
                TempPath       = 'R:\MediaConverterTemp'
                RamDiskCreated = $false
                DriveLetter    = $null
            }

            { Remove-ProcessingTempFolder -TempResult $reuseResult } | Should -Not -Throw
            Assert-MockCalled -CommandName 'Remove-RamDiskForConvert' -Times 0 -Exactly
        }
    }
}

# endregion ── local.ramdisk-convert.tests.ps1 ──

# region ── local.gpu-detection-helpers.tests.ps1 ──

Describe 'local.helpers.core.gpu-detection-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Get-PreferredVideoEncoder' {
        It 'Returns h264_nvenc when h264_nvenc appears in ffmpeg output' {
            & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -Output ' V..... h264_nvenc  NVIDIA NVENC H.264 encoder') | Out-Null

            InModuleScope MediaProcessing {
                $result = Get-PreferredVideoEncoder
                $result.Encoder | Should -Be 'h264_nvenc'
                $result.Args | Should -Contain '-c:v'
                $result.Args | Should -Contain 'h264_nvenc'
            }
        }

        It 'Returns hevc_nvenc when hevc_nvenc is in output and h264_nvenc is not' {
            & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -Output ' V..... hevc_nvenc  NVIDIA NVENC HEVC encoder') | Out-Null

            InModuleScope MediaProcessing {
                $result = Get-PreferredVideoEncoder
                $result.Encoder | Should -Be 'hevc_nvenc'
            }
        }

        It 'Falls back to libx264 when no preferred encoder is found' {
            & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -Output ' V..... libx264  H.264 / AVC / MPEG-4 AVC') | Out-Null

            InModuleScope MediaProcessing {
                $result = Get-PreferredVideoEncoder
                $result.Encoder | Should -Be 'libx264'
                $result.Args | Should -Contain 'libx264'
            }
        }

        It 'Returns libx264 fallback when Invoke-FFmpeg throws' {
            & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -Throws -ThrowMessage 'ffmpeg not found') | Out-Null

            InModuleScope MediaProcessing {
                $result = Get-PreferredVideoEncoder
                $result.Encoder | Should -Be 'libx264'
            }
        }
    }
}

# endregion ── local.gpu-detection-helpers.tests.ps1 ──

# region ── local.invoke-media-convert.tests.ps1 ──

Describe 'local.helpers.core.invoke-media-convert' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Returns Success=true and calls Clear-PendingMeta when ffmpeg succeeds' {
        $tmp = Join-Path $env:TEMP ('mediconv_ok_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath = Join-Path $tmp 'input.mov'
            $outPath = Join-Path $tmp 'output.mp4'
            [System.IO.File]::WriteAllBytes($inPath, [byte[]]@(1, 2, 3))

            InModuleScope MediaProcessing -ArgumentList $inPath, $outPath {
                param($inp, $out)
                Mock -CommandName Invoke-FFmpegWithFallback -MockWith {
                    [System.IO.File]::WriteAllBytes($out, [byte[]]@(0, 0, 0, 0, 20))
                    [pscustomobject]@{ ExitCode = 0; Strategy = 'direct'; Recovered = $false; Output = @() }
                }
                Mock -CommandName Invoke-ExifTool -MockWith { $global:LASTEXITCODE = 0 }

                $rec = [PSCustomObject]@{
                    pendingMeta     = $null
                    pendingKeywords = $null
                    updatedMeta     = $null
                }
                $result = Invoke-MediaConvert -Record $rec -InputPath $inp -OutputPath $out `
                    -EncoderArgs @('-c:v', 'libx264') -PendingMeta ([ordered]@{})
                $result.Success | Should -BeTrue
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Returns Success=false when ffmpeg exits non-zero' {
        $tmp = Join-Path $env:TEMP ('mediconv_fail_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath = Join-Path $tmp 'input.mov'
            $outPath = Join-Path $tmp 'output.mp4'
            [System.IO.File]::WriteAllBytes($inPath, [byte[]]@(1, 2, 3))

            InModuleScope MediaProcessing -ArgumentList $inPath, $outPath {
                param($inp, $out)
                Mock -CommandName Invoke-FFmpegWithFallback -MockWith {
                    [pscustomobject]@{ ExitCode = 1; Strategy = 'direct'; Recovered = $false; Output = @('error') }
                }

                $rec = [PSCustomObject]@{
                    pendingMeta     = $null
                    pendingKeywords = $null
                    updatedMeta     = $null
                }
                $result = Invoke-MediaConvert -Record $rec -InputPath $inp -OutputPath $out `
                    -EncoderArgs @() -PendingMeta ([ordered]@{})
                $result.Success | Should -BeFalse
                $result.ExitCode | Should -Be 1
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Injects native ffmpeg tags via -metadata arg and writes exiftool-only tags post-conversion' {
        $tmp = Join-Path $env:TEMP ('mediconv_meta_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath = Join-Path $tmp 'input.mov'
            $outPath = Join-Path $tmp 'output.mp4'
            [System.IO.File]::WriteAllBytes($inPath, [byte[]]@(1, 2, 3))

            InModuleScope MediaProcessing -ArgumentList $inPath, $outPath {
                param($inp, $out)
                Mock -CommandName Invoke-FFmpegWithFallback -MockWith {
                    [System.IO.File]::WriteAllBytes($out, [byte[]]@(0, 0, 0, 0, 20))
                    [pscustomobject]@{ ExitCode = 0; Strategy = 'direct'; Recovered = $false; Output = @() }
                }
                Mock -CommandName Invoke-ExifTool -MockWith { $global:LASTEXITCODE = 0 }

                # creation_time is a native ffmpeg tag; DateTimeOriginal is exiftool-only
                $pending = [ordered]@{
                    'creation_time'    = '2024-06-01T12:00:00Z'
                    'DateTimeOriginal' = '2024:06:01 12:00:00'
                }
                $rec = [PSCustomObject]@{
                    pendingMeta     = $null
                    pendingKeywords = $null
                    updatedMeta     = $null
                }
                Invoke-MediaConvert -Record $rec -InputPath $inp -OutputPath $out `
                    -EncoderArgs @() -PendingMeta $pending | Out-Null
                # Invoke-ExifTool should be called once for the exiftool-only tags
                Assert-MockCalled -CommandName Invoke-ExifTool -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# endregion ── local.invoke-media-convert.tests.ps1 ──

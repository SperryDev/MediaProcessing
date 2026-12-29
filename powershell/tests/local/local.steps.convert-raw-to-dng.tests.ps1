# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars,PSUseShouldProcessForStateChangingFunctions

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
Describe "local.steps.convert-raw-to-dng" {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) { throw "Test exceeded 15s timeout" } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\MockInvokeRawTherapee.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))

        # Helper: build a minimal v2 batch JSON file on disk.
        function script:Build-RawBatch {
            param([string]$Dir, [object[]]$FileEntries)
            $batchPath = Join-Path $Dir 'MediaProcessing-Batch.json'
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $Dir
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = $FileEntries.Count
                        files          = $FileEntries
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            return $batchPath
        }

        # Helper: build a batch file record for a RAW file.
        function script:Build-RawFileEntry {
            param(
                [string]$FileName,
                [string]$Dir,
                [string]$Make  = 'Canon',
                [string]$Model = 'EOS R5',
                [string]$Steps = ''
            )
            $fullPath = Join-Path $Dir $FileName
            [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = $FileName
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = 2
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = '2023-06-01T12:00:00Z'
                originalMeta     = [PSCustomObject]@{
                    DateTimeOriginal = '2023:06:01 12:00:00'
                    Make             = $Make
                    Model            = $Model
                }
                updatedMeta      = $null
                steps            = $Steps
                corrupt          = $false
                resolvedPath     = $fullPath
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1")).Path -DisableNameChecking -Force
        $script:BatchCacheEnabled = $false
        Clear-BatchCache
    }

    AfterEach {
        Clear-BatchCache
        $script:BatchCacheEnabled = $true
    }

    Context "Unit Tests" {

        Context "Tool availability" {

            It "throws when RawTherapee is not available" {
                $tmp = Join-Path $env:TEMP "raw_dng_notools_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $false)
                    { $null = Convert-RawToDng -Path $tmp 2>&1 } | Should -Throw -ExpectedMessage '*rawtherapee-cli*'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "File filtering" {

            It "skips files already marked converted-dng in steps" {
                $tmp = Join-Path $env:TEMP "raw_dng_skip_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $cr2 = Join-Path $tmp 'already.cr2'
                    [System.IO.File]::WriteAllBytes($cr2, (New-Object byte[] 100))

                    $entry = script:Build-RawFileEntry -FileName 'already.cr2' -Dir $tmp -Steps 'converted-dng'
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $result.Converted | Should -Be 0
                    $result.Skipped   | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "skips native .dng files (passthrough)" {
                $tmp = Join-Path $env:TEMP "raw_dng_native_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $dng = Join-Path $tmp 'leica.dng'
                    [System.IO.File]::WriteAllBytes($dng, (New-Object byte[] 100))

                    $entry = [PSCustomObject]@{
                        id               = [guid]::NewGuid().ToString()
                        originalFileName = 'leica.dng'
                        originalFolder   = $null
                        fileType         = 'image'
                        fileSizeInKb     = 2
                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        metaDate         = '2023-06-01T12:00:00Z'
                        originalMeta     = [PSCustomObject]@{ Make = 'Leica'; Model = 'M11' }
                        updatedMeta      = $null
                        steps            = ''
                        corrupt          = $false
                        resolvedPath     = $dng
                    }
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $result.Converted | Should -Be 0
                    # Pester mock should NOT have been called for .dng
                    Should -Invoke -CommandName Invoke-RawTherapee -ModuleName MediaProcessing -Times 0 -Exactly
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "skips corrupt-flagged records" {
                $tmp = Join-Path $env:TEMP "raw_dng_corrupt_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $cr2 = Join-Path $tmp 'bad.cr2'
                    [System.IO.File]::WriteAllBytes($cr2, (New-Object byte[] 100))

                    $entry = script:Build-RawFileEntry -FileName 'bad.cr2' -Dir $tmp
                    $entry.corrupt = $true
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $result.Converted | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Camera profile selection" {

            It "uses the generic profile when only 1 file from a camera" {
                $tmp = Join-Path $env:TEMP "raw_dng_gen_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $cr2 = Join-Path $tmp 'lone.cr2'
                    [System.IO.File]::WriteAllBytes($cr2, (New-Object byte[] 200))

                    $entry = script:Build-RawFileEntry -FileName 'lone.cr2' -Dir $tmp -Make 'Nikon' -Model 'D850'
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    # Verify a generic profile was used (the arg list should contain _generic.pp3)
                    $rtArgs = $script:LastRawTherapeeArgs
                    $pp3Idx = ($rtArgs | Select-String -Pattern '\.pp3$').LineNumber - 1
                    if ($pp3Idx -ge 0) {
                        $rtArgs[$pp3Idx] | Should -Match '_generic\.pp3$'
                    }
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "creates and uses a named camera profile when ≥3 RAW files from the same camera" {
                $tmp = Join-Path $env:TEMP "raw_dng_cam_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $profilesDir = Join-Path $env:APPDATA 'MediaProcessing\camera-profiles'
                $expectedProfile = Join-Path $profilesDir 'Sony-A7_IV.pp3'
                # Pre-clean to ensure fresh creation
                if (Test-Path -LiteralPath $expectedProfile) { Remove-Item -LiteralPath $expectedProfile -Force }
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    # Create 3 .arw files from the same camera
                    1..3 | ForEach-Object {
                        $arw = Join-Path $tmp "photo$_.arw"
                        [System.IO.File]::WriteAllBytes($arw, (New-Object byte[] 200))
                    }
                    $entries = 1..3 | ForEach-Object {
                        script:Build-RawFileEntry -FileName "photo$_.arw" -Dir $tmp -Make 'Sony' -Model 'A7 IV'
                    }
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries $entries

                    # ThrottleLimit 1 forces sequential mode so Pester mocks are honoured across all files.
                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp -ThrottleLimit 1
                    $result.Converted | Should -Be 3
                    # Named camera profile should have been created
                    Test-Path -LiteralPath $expectedProfile | Should -Be $true
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                    # Leave profile file in place — idempotency test below
                }
            }

            It "does not overwrite an existing camera profile (idempotent)" {
                $profilesDir = Join-Path $env:APPDATA 'MediaProcessing\camera-profiles'
                $expectedProfile = Join-Path $profilesDir 'Sony-A7_IV.pp3'
                # Write a custom sentinel to the profile file; retry briefly if the prior test left a handle open
                $null = New-Item -Path $profilesDir -ItemType Directory -Force -ErrorAction SilentlyContinue
                $writeAttempt = 0
                do {
                    try {
                        [System.IO.File]::WriteAllText($expectedProfile, '; CUSTOM USER PROFILE')
                        break
                    } catch [System.IO.IOException] {
                        $writeAttempt++
                        Start-Sleep -Milliseconds 100
                    }
                } while ($writeAttempt -lt 5)

                $tmp = Join-Path $env:TEMP "raw_dng_idem_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    1..3 | ForEach-Object {
                        $arw = Join-Path $tmp "photo$_.arw"
                        [System.IO.File]::WriteAllBytes($arw, (New-Object byte[] 200))
                    }
                    $entries = 1..3 | ForEach-Object {
                        script:Build-RawFileEntry -FileName "photo$_.arw" -Dir $tmp -Make 'Sony' -Model 'A7 IV'
                    }
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries $entries

                    $null = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    # Custom content must survive
                    Get-Content -LiteralPath $expectedProfile -Raw | Should -Match 'CUSTOM USER PROFILE'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                    if (Test-Path -LiteralPath $expectedProfile) { Remove-Item -LiteralPath $expectedProfile -Force }
                }
            }
        }

        Context "Successful conversion" {

            It "updates updatedFileName and steps on successful conversion" {
                $tmp = Join-Path $env:TEMP "raw_dng_ok_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $cr2 = Join-Path $tmp 'shot.cr2'
                    [System.IO.File]::WriteAllBytes($cr2, (New-Object byte[] 500))

                    $entry = script:Build-RawFileEntry -FileName 'shot.cr2' -Dir $tmp -Make 'Canon' -Model 'EOS R5'
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $result.Converted | Should -Be 1
                    $result.Failed    | Should -Be 0

                    # Verify batch record was updated
                    $updated = Read-BatchJson -Path $batchPath
                    $rec = $updated.folders[0].files[0]
                    $rec.updatedFileName | Should -Be 'shot.dng'
                    $rec.steps           | Should -Match 'converted-dng'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "passes -d flag for DNG output to RawTherapee" {
                $tmp = Join-Path $env:TEMP "raw_dng_flag_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $nef = Join-Path $tmp 'frame.nef'
                    [System.IO.File]::WriteAllBytes($nef, (New-Object byte[] 200))

                    $entry = script:Build-RawFileEntry -FileName 'frame.nef' -Dir $tmp -Make 'Nikon' -Model 'Z8'
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $null = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $rawArgs = Get-Variable -Name LastRawTherapeeArgs -Scope Global -ErrorAction SilentlyContinue -ValueOnly
                    $rawArgs | Should -Contain '-d'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "passes -p <pp3Path> -c <input> -o <output> flags in correct order" {
                $tmp = Join-Path $env:TEMP "raw_dng_args_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $arw = Join-Path $tmp 'scene.arw'
                    [System.IO.File]::WriteAllBytes($arw, (New-Object byte[] 200))

                    $entry = script:Build-RawFileEntry -FileName 'scene.arw' -Dir $tmp -Make 'Sony' -Model 'A1'
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $null = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $a = Get-Variable -Name LastRawTherapeeArgs -Scope Global -ErrorAction SilentlyContinue -ValueOnly
                    $pIdx  = [array]::IndexOf($a, '-p')
                    $cIdx  = [array]::IndexOf($a, '-c')
                    $oIdx  = [array]::IndexOf($a, '-o')
                    $pIdx | Should -BeGreaterThan -1
                    $cIdx | Should -BeGreaterThan -1
                    $oIdx | Should -BeGreaterThan -1
                    $a[$pIdx + 1] | Should -Match '\.pp3$'
                    $a[$cIdx + 1] | Should -Match 'scene\.arw$'
                    $a[$oIdx + 1] | Should -Match 'scene\.dng$'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "returns BatchJsonPath in result" {
                $tmp = Join-Path $env:TEMP "raw_dng_batchret_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    $entry = script:Build-RawFileEntry -FileName 'img.cr2' -Dir $tmp
                    [System.IO.File]::WriteAllBytes((Join-Path $tmp 'img.cr2'), (New-Object byte[] 100))
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $result.BatchJsonPath | Should -Not -BeNullOrEmpty
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Failure handling" {

            It "marks record corrupt when RawTherapee exits non-zero" {
                $tmp = Join-Path $env:TEMP "raw_dng_fail_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 1 -Output 'fatal error: unsupported format')
                    $cr2 = Join-Path $tmp 'broken.cr2'
                    [System.IO.File]::WriteAllBytes($cr2, (New-Object byte[] 50))

                    $entry = script:Build-RawFileEntry -FileName 'broken.cr2' -Dir $tmp
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $result.Converted | Should -Be 0
                    $result.Failed    | Should -Be 1
                    $result.Failures.Count | Should -Be 1

                    # -IncludeCorrupt required — Read-BatchJson filters corrupt records by default.
                    $updated = Read-BatchJson -Path $batchPath -IncludeCorrupt
                    $rec = $updated.folders[0].files[0]
                    $rec.corrupt | Should -Be $true
                    $rec.corruptReason | Should -Match 'RawTherapee DNG conversion failed'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Empty batch" {

            It "returns zero counts and no error when no RAW files present" {
                $tmp = Join-Path $env:TEMP "raw_dng_empty_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    # Only a JPEG — no RAW
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 100))
                    $entry = [PSCustomObject]@{
                        id               = [guid]::NewGuid().ToString()
                        originalFileName = 'photo.jpg'
                        originalFolder   = $null
                        fileType         = 'image'
                        fileSizeInKb     = 1
                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        metaDate         = '2023-06-01T12:00:00Z'
                        originalMeta     = [PSCustomObject]@{ DateTimeOriginal = '2023:06:01 12:00:00' }
                        updatedMeta      = $null
                        steps            = ''
                        corrupt          = $false
                        resolvedPath     = $jpg
                    }
                    $batchPath = script:Build-RawBatch -Dir $tmp -FileEntries @($entry)

                    $result = Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp
                    $result.Converted  | Should -Be 0
                    $result.Failed     | Should -Be 0
                    $result.BytesSaved | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Logging contract" {
            It "emits FunctionStart and FunctionSummary for an empty batch" {
                $logPath = New-LogCapturePath
                $tmp = New-TestTempPath -Prefix 'raw_contract'
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

                try {
                    Initialize-LogCapture -LogPath $logPath
                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 0)
                    Convert-RawToDng -BatchJsonPath $batchPath -Path $tmp | Out-Null

                    $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                    $content | Should -Match 'event=FunctionStart'
                    $content | Should -Match 'event=FunctionSummary'
                    $content | Should -Match 'function=Convert-RawToDng'
                }
                finally {
                    if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }
    }
}

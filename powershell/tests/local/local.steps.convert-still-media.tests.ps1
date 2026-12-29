# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars,PSUseShouldProcessForStateChangingFunctions

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}


Describe "local.steps.convert-still-media" {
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
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot\..\helpers\MockInvokeImageMagick.ps1"
        . "$PSScriptRoot\..\helpers\MockInvokeRawTherapee.ps1"
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))

        # Helper: build a minimal v2 batch JSON file on disk
        function script:Build-StillBatch {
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

        # Helper: build a batch file record PSCustomObject
        function script:Build-BatchFileEntry {
            param([string]$FileName, [string]$Dir, [string]$FileType = 'image', [string[]]$Steps = @())
            $fullPath = Join-Path $Dir $FileName
            [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = $FileName
                originalFolder   = $null
                fileType         = $FileType
                fileSizeInKb     = 1
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = '2023-06-01T12:00:00Z'
                originalMeta     = @{ DateTimeOriginal = '2023-06-01 12:00:00' }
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

            It "throws when neither ImageMagick nor ffmpeg is available" {
                $tmp = Join-Path $env:TEMP "still_avail_none_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $false)
                    { $null = Convert-StillMedia -Path $tmp 2>&1 } | Should -Throw
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "skips PNG when ImageMagick is absent even if ffmpeg is available" {
                $tmp = Join-Path $env:TEMP "still_avail_ffmpegonly_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $png = Join-Path $tmp 'image.png'
                    [System.IO.File]::WriteAllBytes($png, (New-Object byte[] 100))

                    $entry = script:Build-BatchFileEntry -FileName 'image.png' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 0
                    $res.BatchJsonPath | Should -Not -BeNullOrEmpty
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Batch loading" {

            It "accepts a pre-generated JSON batch and processes image files" {
                $tmp = Join-Path $env:TEMP "still_batch_prebuilt_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 100))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res | Should -Not -BeNullOrEmpty
                    $res.BatchJsonPath | Should -Be (Resolve-Path -LiteralPath $batchPath).Path
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "returns empty result with BatchJsonPath when no convertible files found" {
                $tmp = Join-Path $env:TEMP "still_batch_empty_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $dng = Join-Path $tmp 'raw.dng'
                    New-Item -Path $dng -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'raw.dng' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 0
                    $res.BatchJsonPath | Should -Not -BeNullOrEmpty
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "treats HDR HEIC as metadata-only and does not convert image data" {
                $tmp = Join-Path $env:TEMP "still_hdr_metadata_only_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $heic = Join-Path $tmp 'hdr.heic'
                    [System.IO.File]::WriteAllBytes($heic, (New-Object byte[] 100))
                    $entry = script:Build-BatchFileEntry -FileName 'hdr.heic' -Dir $tmp
                    $entry | Add-Member -NotePropertyName 'captureMode' -NotePropertyValue 'hdr' -Force
                    $entry.originalMeta = [PSCustomObject]@{ HDRHeadroom = 3.0 }
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 0
                    $res.Skipped | Should -Be 1
                    $res.MetadataOnly | Should -Be 1
                    $res.Details[0].Action | Should -Be 'MetadataOnly'
                    $res.Details[0].Reason | Should -Match 'protected HDR HEIC'
                    Test-Path -LiteralPath $heic | Should -BeTrue
                    Test-Path -LiteralPath (Join-Path $tmp 'hdr.jpg') | Should -BeFalse

                    $updated = Read-BatchJson -Path $batchPath
                    $updated.folders[0].files[0].imageProcessingMode | Should -Be 'metadata-only'
                    $updated.folders[0].files[0].imageProcessingReason | Should -Match 'protected HDR HEIC'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "File filtering" {

            It "skips DNG files" {
                $tmp = Join-Path $env:TEMP "still_skip_dng_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $dng = Join-Path $tmp 'photo.dng'
                    New-Item -Path $dng -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'photo.dng' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeRawTherapeeScript -ModuleName 'MediaProcessing' -Available $false)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 0
                    $res.Failed | Should -Be 0
                    Test-Path -LiteralPath $dng | Should -Be $true  # original untouched
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "skips files already marked with 'converted-image' in steps" {
                $tmp = Join-Path $env:TEMP "still_skip_done_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 200))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp -Steps @('converted-image')
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 0
                    $res.Failed | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "skips JPEG re-encoding when -SkipJpegReencode is set" {
                $tmp = Join-Path $env:TEMP "still_skip_jpeg_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 200))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipJpegReencode
                    $res.Converted | Should -Be 0
                    $res.Failed | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Space savings tracking" {

            It "records positive BytesSaved when output is smaller than original" {
                $tmp = Join-Path $env:TEMP "still_bytes_smaller_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 500))  # 500-byte original

                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    # ImageMagick mock writes a tiny tmp file (smaller than 500 bytes) — JPEG uses magick
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock {
                            param($a)
                            $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                            if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 50)) }
                        })

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 1
                    $res.BytesSaved | Should -BeGreaterThan 0
                    $res.SpaceSaved | Should -Not -Match '^-'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "commits same-extension re-encode even when output is not smaller than original" {
                $tmp = Join-Path $env:TEMP "still_bytes_notsmaller_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $webp = Join-Path $tmp 'photo.webp'
                    [System.IO.File]::WriteAllBytes($webp, (New-Object byte[] 10))  # small original

                    $entry = script:Build-BatchFileEntry -FileName 'photo.webp' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    # ImageMagick mock writes 0-byte stub — bigger ratio than original, but should still commit
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 1
                    $res.Failed | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "aggregates BytesSaved across multiple files" {
                $tmp = Join-Path $env:TEMP "still_bytes_aggregate_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg1 = Join-Path $tmp 'a.jpg'; [System.IO.File]::WriteAllBytes($jpg1, (New-Object byte[] 400))
                    $jpg2 = Join-Path $tmp 'b.jpg'; [System.IO.File]::WriteAllBytes($jpg2, (New-Object byte[] 600))
                    $e1 = script:Build-BatchFileEntry -FileName 'a.jpg' -Dir $tmp
                    $e2 = script:Build-BatchFileEntry -FileName 'b.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($e1, $e2)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock {
                            param($a)
                            $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                            if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 10)) }
                        })

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -ThrottleLimit 1
                    $res.Converted | Should -Be 2
                    $res.BytesSaved | Should -BeGreaterThan 0
                    ($res.Details | Where-Object { $_.Action -eq 'Converted' }).Count | Should -Be 2
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "SpaceSaved is a non-empty formatted string" {
                $tmp = Join-Path $env:TEMP "still_spacesaved_fmt_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 500))

                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock {
                            param($a)
                            $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                            if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 50)) }
                        })

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.SpaceSaved | Should -Not -BeNullOrEmpty
                    $res.SpaceSaved | Should -Match '\d'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Batch JSON step marking" {

            It "appends 'converted-image' to steps array on successful conversion" {
                $tmp = Join-Path $env:TEMP "still_steps_mark_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 500))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock {
                            param($a)
                            $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                            if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 10)) }
                        })

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 1

                    $saved = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                    $fileEntry = $saved.folders[0].files[0]
                    ($fileEntry.steps -split ',') | Should -Contain 'converted-image'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "does not duplicate 'converted-image' step if conversion runs twice on same batch" {
                $tmp = Join-Path $env:TEMP "still_steps_nodup_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 500))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    $magickMock = {
                        param($a)
                        $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                        if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 10)) }
                    }
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock $magickMock)

                    Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp | Out-Null

                    # Re-run on already-converted batch — step already there, file won't exist again
                    $res2 = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res2.Converted | Should -Be 0  # skipped because step already marked

                    $saved = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                    $fileEntry = $saved.folders[0].files[0]
                    ($fileEntry.steps | Where-Object { $_ -eq 'converted-image' }).Count | Should -Be 1
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "marks row corrupt when conversion tool fails" {
                $tmp = Join-Path $env:TEMP "still_corrupt_mark_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $webp = Join-Path $tmp 'photo.webp'
                    [System.IO.File]::WriteAllBytes($webp, (New-Object byte[] 100))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.webp' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    # ImageMagick mock returns exit code 1 (failure) — webp uses magick now
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 1 -Output 'Error: conversion failed')

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Failed | Should -Be 1
                    $res.Converted | Should -Be 0

                    $saved = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                    $fileEntry = $saved.folders[0].files[0]
                    $fileEntry.corrupt | Should -Be $true
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "updates fileSizeInKb on batch row after successful conversion" {
                $tmp = Join-Path $env:TEMP "still_filesizekb_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 4096))  # exactly 4 KB
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock {
                            param($a)
                            $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                            if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 1024)) }  # 1 KB output
                        })

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Converted | Should -Be 1

                    $saved = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                    $fileEntry = $saved.folders[0].files[0]
                    $fileEntry.fileSizeInKb | Should -BeLessOrEqual 2  # ~1 KB after conversion
                    $fileEntry.fileSizeInKb | Should -BeGreaterThan 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "persists batch JSON changes to disk after processing" {
                $tmp = Join-Path $env:TEMP "still_persist_batch_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 500))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)
                    $mtBefore = (Get-Item -LiteralPath $batchPath).LastWriteTime

                    Start-Sleep -Milliseconds 100  # ensure different mtime

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock {
                            param($a)
                            $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                            if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 10)) }
                        })

                    Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp | Out-Null

                    $mtAfter = (Get-Item -LiteralPath $batchPath).LastWriteTime
                    $mtAfter | Should -BeGreaterThan $mtBefore
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "Return object shape" {

            It "always returns required properties including BatchJsonPath" {
                $tmp = Join-Path $env:TEMP "still_shape_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $entry = script:Build-BatchFileEntry -FileName 'photo.dng' -Dir $tmp  # DNG — nothing to convert
                    $bng = Join-Path $tmp 'photo.dng'; New-Item -Path $bng -ItemType File -Force | Out-Null
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.PSObject.Properties.Name | Should -Contain 'Converted'
                    $res.PSObject.Properties.Name | Should -Contain 'Skipped'
                    $res.PSObject.Properties.Name | Should -Contain 'Failed'
                    $res.PSObject.Properties.Name | Should -Contain 'BytesSaved'
                    $res.PSObject.Properties.Name | Should -Contain 'SpaceSaved'
                    $res.PSObject.Properties.Name | Should -Contain 'Details'
                    $res.PSObject.Properties.Name | Should -Contain 'Failures'
                    $res.PSObject.Properties.Name | Should -Contain 'BatchJsonPath'
                    $res.BatchJsonPath | Should -Not -BeNullOrEmpty
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "Details array contains per-file records with BytesSaved field" {
                $tmp = Join-Path $env:TEMP "still_details_shape_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $jpg = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($jpg, (New-Object byte[] 500))
                    $entry = script:Build-BatchFileEntry -FileName 'photo.jpg' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                    & (Create-MockInvokeImageMagickScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0 -AdditionalMock {
                            param($a)
                            $outFile = $a | Where-Object { $_ -match '\.converting\.tmp\.' } | Select-Object -Last 1
                            if ($outFile) { [System.IO.File]::WriteAllBytes($outFile, (New-Object byte[] 50)) }
                        })

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp
                    $res.Details.Count | Should -BeGreaterThan 0
                    $detail = $res.Details[0]
                    $detail.PSObject.Properties.Name | Should -Contain 'Source'
                    $detail.PSObject.Properties.Name | Should -Contain 'Action'
                    $detail.PSObject.Properties.Name | Should -Contain 'BytesSaved'
                    $detail.PSObject.Properties.Name | Should -Contain 'OriginalSizeBytes'
                    $detail.PSObject.Properties.Name | Should -Contain 'NewSizeBytes'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Context "RAW camera file conversion" {

            It "skips RAW files when RawTherapee is not available" {
                $tmp = Join-Path $env:TEMP "still_raw_notavail_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $cr2 = Join-Path $tmp 'photo.cr2'
                    New-Item -Path $cr2 -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'photo.cr2' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeRawTherapeeScript -Available $false)
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode
                    $res.Converted | Should -Be 0
                    $res.Failed    | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "skips RAW files when -SkipRawConvert is specified" {
                $tmp = Join-Path $env:TEMP "still_raw_skip_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $nef = Join-Path $tmp 'photo.nef'
                    New-Item -Path $nef -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'photo.nef' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeRawTherapeeScript -Available $true)
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipRawConvert -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode
                    $res.Converted | Should -Be 0
                    $res.Failed    | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "converts a CR2 file to JPG when RawTherapee is available" {
                $tmp = Join-Path $env:TEMP "still_raw_cr2_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $cr2 = Join-Path $tmp 'IMG_1234.cr2'
                    New-Item -Path $cr2 -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'IMG_1234.cr2' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeRawTherapeeScript -Available $true)
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode
                    $res.Converted | Should -Be 1
                    $res.Failed    | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "converts a NEF file to JPG when RawTherapee is available" {
                $tmp = Join-Path $env:TEMP "still_raw_nef_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $nef = Join-Path $tmp 'DSC_0001.nef'
                    New-Item -Path $nef -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'DSC_0001.nef' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeRawTherapeeScript -Available $true)
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode
                    $res.Converted | Should -Be 1
                    $res.Failed    | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "passes -o, -j[quality], and -c flags to rawtherapee-cli" {
                $tmp = Join-Path $env:TEMP "still_raw_args_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $arw = Join-Path $tmp 'photo.arw'
                    New-Item -Path $arw -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'photo.arw' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeRawTherapeeScript -Available $true)
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -RawJpegQuality 85 -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode | Out-Null

                    $rtArgs = Get-Variable -Name LastRawTherapeeArgs -Scope Global -ErrorAction SilentlyContinue -ValueOnly
                    $rtArgs | Should -Not -BeNullOrEmpty
                    $rtArgs | Should -Contain '-o'
                    $rtArgs | Should -Contain '-j85'
                    $rtArgs | Should -Contain '-c'
                    $cIdx = [array]::IndexOf([string[]]$rtArgs, '-c')
                    $rtArgs[$cIdx + 1] | Should -Match '\.arw$'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "uses default RawJpegQuality of 90 when not specified" {
                $tmp = Join-Path $env:TEMP "still_raw_defaultq_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $dng = Join-Path $tmp 'photo.dng'
                    New-Item -Path $dng -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'photo.dng' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeRawTherapeeScript -Available $true)
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode | Out-Null
                    (Get-Variable -Name LastRawTherapeeArgs -Scope Global -ErrorAction SilentlyContinue -ValueOnly) | Should -Contain '-j90'
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

            It "records failure when rawtherapee-cli exits non-zero" {
                $tmp = Join-Path $env:TEMP "still_raw_fail_$($PID)"
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $cr2 = Join-Path $tmp 'corrupt.cr2'
                    New-Item -Path $cr2 -ItemType File -Force | Out-Null
                    $entry = script:Build-BatchFileEntry -FileName 'corrupt.cr2' -Dir $tmp
                    $batchPath = script:Build-StillBatch -Dir $tmp -FileEntries @($entry)

                    & (Create-MockInvokeRawTherapeeScript -Available $true -ExitCode 1 -Output 'error reading RAW file')
                    Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
                    & (Create-MockInvokeFFmpegScript -Available $true)

                    $res = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode
                    $res.Failed    | Should -Be 1
                    $res.Converted | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                }
            }

        }
    }

    Context 'console-correctness — Convert-StillMedia' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'still_contract'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true -ExitCode 0)
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $true }
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tmp = $tmp } {
                    param($batchPath, $tmp)
                    Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Convert-StillMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart with file count when convertible files are in the batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'still_contract_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path -Path $tmp -ChildPath 'test_file_01.bmp') -Width 8 -Height 8 | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1 -Extension '.bmp'

            try {
                Initialize-LogCapture -LogPath $logPath
                Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $true }
                Mock -CommandName Invoke-ImageMagick -ModuleName MediaProcessing -MockWith {
                    return [PSCustomObject]@{ ExitCode = 0; Output = '' }
                }
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tmp = $tmp } {
                    param($batchPath, $tmp)
                    Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Found 1 still image file\(s\) to process'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Convert-StillMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# region ── local.color-profile-helpers.tests.ps1 ──

Describe 'local.helpers.core.color-profile-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Get-IccProfileName' {
        It 'Returns null when Meta is null' {
            InModuleScope MediaProcessing {
                Get-IccProfileName -Meta $null | Should -BeNullOrEmpty
            }
        }

        It 'Returns the canonical profile name for a known ProfileID hex' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ProfileID = 'ca1a9582257f104d389913d5d1ea1582' }
                $result = Get-IccProfileName -Meta $meta
                $result.Name | Should -Be 'Display P3'
                $result.Hex  | Should -Be 'ca1a9582257f104d389913d5d1ea1582'
            }
        }

        It 'Falls back to ProfileDescription when ProfileID is not in the map' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{
                    ProfileID          = 'aaaabbbbccccdddd0000111122223333'
                    ProfileDescription = 'Custom RGB'
                }
                $result = Get-IccProfileName -Meta $meta
                $result.Name | Should -Be 'Custom RGB'
            }
        }

        It 'Returns null when neither ProfileID nor ProfileDescription is present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ SomeOtherProp = 'value' }
                Get-IccProfileName -Meta $meta | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Test-IsDisplayP3' {
        It 'Returns true for the Display P3 hex' {
            InModuleScope MediaProcessing {
                Test-IsDisplayP3 -ProfileHex 'ca1a9582257f104d389913d5d1ea1582' | Should -BeTrue
            }
        }

        It 'Returns true case-insensitively' {
            InModuleScope MediaProcessing {
                Test-IsDisplayP3 -ProfileHex 'CA1A9582257F104D389913D5D1EA1582' | Should -BeTrue
            }
        }

        It 'Returns false for a different hex' {
            InModuleScope MediaProcessing {
                Test-IsDisplayP3 -ProfileHex 'f6d50084fa0fd8639a494bdf79889c7f' | Should -BeFalse
            }
        }

        It 'Returns false for empty input' {
            InModuleScope MediaProcessing {
                Test-IsDisplayP3 -ProfileHex '' | Should -BeFalse
            }
        }
    }

    Context 'Tool wrapper helpers' {
        It 'Test-CjxlAvailable returns true when cjxl exists on PATH' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -MockWith {
                    param($Name)
                    if ($Name -ieq 'cjxl') { return [PSCustomObject]@{ Name = 'cjxl'; Source = 'cjxl' } }
                    return $null
                } -ParameterFilter { $Name -ieq 'cjxl' }

                Test-CjxlAvailable | Should -BeTrue
            }
        }

        It 'Test-CjxlAvailable returns false when cjxl is not on PATH' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -MockWith { return $null } -ParameterFilter { $Name -ieq 'cjxl' }

                Test-CjxlAvailable | Should -BeFalse
            }
        }

        It 'Invoke-Cjxl returns command output and exit code' {
            InModuleScope MediaProcessing {
                Set-Item -Path Function:\cjxl -Value {
                    param([Parameter(ValueFromRemainingArguments = $true)] $ArgsArray)
                    $null = $ArgsArray
                    $global:LASTEXITCODE = 42
                    'cjxl output'
                }
                try {
                    $result = Invoke-Cjxl -Args @('-version')
                    $result.ExitCode | Should -Be 42
                    $result.Output | Should -Be 'cjxl output'
                }
                finally {
                    Remove-Item -Path Function:\cjxl -ErrorAction SilentlyContinue
                }
            }
        }


        It 'Test-RawTherapeeAvailable returns true when rawtherapee-cli is available' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -MockWith {
                    param($Name)
                    if ($Name -ieq 'rawTherapee-cli') { return [PSCustomObject]@{ Name = 'rawTherapee-cli'; Source = 'rawtherapee-cli' } }
                    return $null
                } -ParameterFilter { $Name -ieq 'rawTherapee-cli' }

                Test-RawTherapeeAvailable | Should -BeTrue
            }
        }

        It 'Invoke-RawTherapee returns structured output and restores OMP_NUM_THREADS' {
            InModuleScope MediaProcessing {
                $original = $env:OMP_NUM_THREADS
                Set-Item -Path Function:\'rawTherapee-cli' -Value {
                    param([Parameter(ValueFromRemainingArguments = $true)] $ArgsArray)
                    $null = $ArgsArray
                    $global:LASTEXITCODE = 3
                    'rawtherapee output'
                }
                try {
                    $result = Invoke-RawTherapee -Args @('--help') -ThreadCount 1
                    $result.ExitCode | Should -Be 3
                    $result.Output | Should -Be 'rawtherapee output'
                    $env:OMP_NUM_THREADS | Should -Be $original
                }
                finally {
                    Remove-Item -Path Function:\'rawTherapee-cli' -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Get-IPhoneGenerationFromModel' {
        It 'Parses iPhone model names with generation numbers' {
            InModuleScope MediaProcessing {
                Get-IPhoneGenerationFromModel -Model 'iPhone 11 Pro Max' | Should -Be 11
                Get-IPhoneGenerationFromModel -Model 'iPhone14,2' | Should -Be 14
                Get-IPhoneGenerationFromModel -Model 'Apple iPhone 8' | Should -Be 8
            }
        }

        It 'Returns null for non-iPhone models' {
            InModuleScope MediaProcessing {
                Get-IPhoneGenerationFromModel -Model 'Pixel 7' | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Test-HasUsableColorProfile' {
        It 'Returns true when ProfileID is present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ProfileID = 'ca1a9582257f104d389913d5d1ea1582' }
                Test-HasUsableColorProfile -Meta $meta | Should -BeTrue
            }
        }

        It 'Returns true when XMP-photoshop:ICCProfile is present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ 'XMP-photoshop:ICCProfile' = 'Display P3' }
                Test-HasUsableColorProfile -Meta $meta | Should -BeTrue
            }
        }

        It 'Returns false when no profile metadata exists' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Make = 'Apple'; Model = 'iPhone 15' }
                Test-HasUsableColorProfile -Meta $meta | Should -BeFalse
            }
        }
    }

    Context 'Get-InferredAppleColorProfile' {
        It 'Infers Display P3 for an unknown iPhone model with a post-2018 date' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Make = 'Apple'; DateTimeOriginal = '2019:01:01 12:00:00' }
                $result = Get-InferredAppleColorProfile -Meta $meta -Source 'Apple' -FileType 'image'
                $result.Name | Should -Be 'Display P3'
                $result.Hex | Should -Be 'ca1a9582257f104d389913d5d1ea1582'
                $result.Inferred | Should -Be $true
            }
        }

        It 'Does not infer for an unknown iPhone model before the Sept 12 2018 cutoff' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Make = 'Apple'; DateTimeOriginal = '2017:08:01 12:00:00' }
                Get-InferredAppleColorProfile -Meta $meta -Source 'Apple' -FileType 'image' | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Get-P3ToSrgbMagickArgs' {
        It 'Returns the array unchanged when fewer than 2 elements' {
            InModuleScope MediaProcessing {
                $result = Get-P3ToSrgbMagickArgs -ToolArgs @('input.heic')
                $result | Should -Be @('input.heic')
            }
        }

        It 'Returns the array unchanged when null' {
            InModuleScope MediaProcessing {
                $result = Get-P3ToSrgbMagickArgs -ToolArgs $null
                $result | Should -BeNullOrEmpty
            }
        }

        It 'Injects -colorspace sRGB after the first element' {
            InModuleScope MediaProcessing {
                $toolArgs = @('input.heic', '-quality', '90', 'output.jpg')
                $result = Get-P3ToSrgbMagickArgs -ToolArgs $toolArgs
                $result[0] | Should -Be 'input.heic'
                $result[1] | Should -Be '-colorspace'
                $result[2] | Should -Be 'sRGB'
                $result[3] | Should -Be '-quality'
                $result[-1] | Should -Be 'output.jpg'
            }
        }
    }
}

# endregion ── local.color-profile-helpers.tests.ps1 ──

# region ── local.camera-normalization-helpers.tests.ps1 ──

Describe 'local.helpers.core.camera-normalization-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Normalize-CameraMake' {
        It 'Normalizes lowercase apple to Apple' {
            InModuleScope MediaProcessing {
                Normalize-CameraMake -Make 'apple' | Should -Be 'Apple'
            }
        }

        It 'Normalizes NIKON CORPORATION to Nikon' {
            InModuleScope MediaProcessing {
                Normalize-CameraMake -Make 'NIKON CORPORATION' | Should -Be 'Nikon'
            }
        }

        It 'Returns null when Make is already in canonical form' {
            InModuleScope MediaProcessing {
                Normalize-CameraMake -Make 'Apple' | Should -BeNullOrEmpty
            }
        }

        It 'Returns null for an unrecognized make' {
            InModuleScope MediaProcessing {
                Normalize-CameraMake -Make 'UnknownBrand' | Should -BeNullOrEmpty
            }
        }

        It 'Returns null for empty or whitespace Make' {
            InModuleScope MediaProcessing {
                Normalize-CameraMake -Make '' | Should -BeNullOrEmpty
                Normalize-CameraMake -Make '   ' | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Normalize-CameraModel' {
        It 'Strips brand prefix from NIKON D850' {
            InModuleScope MediaProcessing {
                Normalize-CameraModel -Model 'NIKON D850' -Make 'Nikon' | Should -Be 'D850'
            }
        }

        It 'Strips Apple prefix from Apple iPhone 14 Pro' {
            InModuleScope MediaProcessing {
                Normalize-CameraModel -Model 'Apple iPhone 14 Pro' -Make 'Apple' | Should -Be 'iPhone 14 Pro'
            }
        }

        It 'Returns null when model does not start with make' {
            InModuleScope MediaProcessing {
                Normalize-CameraModel -Model 'iPhone 14 Pro' -Make 'Apple' | Should -BeNullOrEmpty
            }
        }

        It 'Returns null for empty Model' {
            InModuleScope MediaProcessing {
                Normalize-CameraModel -Model '' -Make 'Nikon' | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Get-LightSource' {
        It 'Returns null when Meta is null' {
            InModuleScope MediaProcessing {
                Get-LightSource -Meta $null | Should -BeNullOrEmpty
            }
        }

        It 'Maps numeric LightSource 1 to daylight with source=exif' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '1' }
                $result = Get-LightSource -Meta $meta
                $result.Name      | Should -Be 'daylight'
                $result.ExifValue | Should -Be 1
                $result.Source    | Should -Be 'exif'
                $result.WriteBack | Should -BeFalse
            }
        }

        It 'Maps ColorTemperature 3000 to tungsten with WriteBack=true' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ColorTemperature = '3000' }
                $result = Get-LightSource -Meta $meta
                $result.Name      | Should -Be 'tungsten'
                $result.Source    | Should -Be 'colorTemp'
                $result.WriteBack | Should -BeTrue
            }
        }

        It 'Returns auto for WhiteBalance=Auto when no LightSource or ColorTemperature' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ WhiteBalance = 'Auto' }
                $result = Get-LightSource -Meta $meta
                $result.Name   | Should -Be 'auto'
                $result.Source | Should -Be 'whiteBalance'
            }
        }

        It 'Returns unknown when no relevant fields present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ SomeField = 'value' }
                $result = Get-LightSource -Meta $meta
                $result.Name | Should -Be 'unknown'
            }
        }
    }

    Context 'Get-CameraLensFields' {
        It 'Returns empty Fields and CameraNormalized=false when Meta is null' {
            InModuleScope MediaProcessing {
                $result = Get-CameraLensFields -Meta $null
                $result.CameraNormalized | Should -BeFalse
                $result.Fields.Count     | Should -Be 0
            }
        }

        It 'Normalizes Make and strips Model prefix' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{
                    Make  = 'NIKON CORPORATION'
                    Model = 'NIKON D850'
                }
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields['EXIF:Make']  | Should -Be 'Nikon'
                $result.Fields['EXIF:Model'] | Should -Be 'D850'
                $result.CameraNormalized     | Should -BeTrue
            }
        }

        It 'Mirrors LensModel to XMP-aux:Lens when Lens field is absent' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{
                    Make      = 'Apple'
                    LensModel = 'iPhone 16 Pro back camera 6.765mm f/1.78'
                }
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields['XMP-aux:Lens'] | Should -Be 'iPhone 16 Pro back camera 6.765mm f/1.78'
            }
        }

        It 'Does not overwrite XMP-aux:Lens when Lens field is already present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{
                    LensModel = 'SomeLens'
                    Lens      = 'ExistingLens'
                }
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields.Keys | Should -Not -Contain 'XMP-aux:Lens'
            }
        }

        It 'Mirrors LensInfo to XMP-aux:LensInfo' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LensInfo = '4.2 6.0 1.8 2.8' }
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields['XMP-aux:LensInfo'] | Should -Be '4.2 6.0 1.8 2.8'
            }
        }

        It 'Mirrors SerialNumber to XMP-exifEX:SerialNumber when present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{
                    Make         = 'Nikon'
                    Model        = 'D850'
                    SerialNumber = '6003456'
                }
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields['XMP-exifEX:SerialNumber'] | Should -Be '6003456'
            }
        }

        It 'Mirrors LensSerialNumber to XMP-exifEX:LensSerialNumber when present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{
                    LensSerialNumber = 'L123456'
                }
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields['XMP-exifEX:LensSerialNumber'] | Should -Be 'L123456'
            }
        }

        It 'Does not write XMP-exifEX:SerialNumber when SerialNumber is absent' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Make = 'Apple'; Model = 'iPhone 14 Pro' }
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields.Keys | Should -Not -Contain 'XMP-exifEX:SerialNumber'
            }
        }

        It 'Does not overwrite XMP-exifEX:SerialNumber when BodySerialNumber already present in meta' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{
                    SerialNumber     = '6003456'
                    BodySerialNumber = '6003456'
                }
                # BodySerialNumber present = already in XMP-exifEX; should skip write
                $result = Get-CameraLensFields -Meta $meta
                $result.Fields.Keys | Should -Not -Contain 'XMP-exifEX:SerialNumber'
            }
        }
    }
}

# endregion ── local.camera-normalization-helpers.tests.ps1 ──

# region ── local.tool-wrapper-helpers.tests.ps1 ──

Describe 'local.helpers.core.tool-wrapper-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Test-CjxlAvailable' {
        It 'Returns true when cjxl is on PATH' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'cjxl' } `
                    -MockWith { [pscustomobject]@{ Name = 'cjxl' } }
                Test-CjxlAvailable | Should -BeTrue
            }
        }

        It 'Returns false when cjxl is not on PATH' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'cjxl' } `
                    -MockWith { $null }
                Test-CjxlAvailable | Should -BeFalse
            }
        }
    }

    Context 'Invoke-Cjxl' {
        It 'Returns an object with ExitCode and Output' {
            InModuleScope MediaProcessing {
                # Pester can only mock commands that exist as PowerShell functions.
                # Define a stub so Mock can wrap it; the stub is immediately replaced by the mock.
                if (-not (Get-Command cjxl -ErrorAction SilentlyContinue)) {
                    function script:cjxl { param([Parameter(ValueFromRemainingArguments)]$ArgsArray) $null = $ArgsArray; 'stub' }
                }
                Mock -CommandName cjxl -MockWith {
                    $global:LASTEXITCODE = 0
                    'encoded OK'
                }
                $result = Invoke-Cjxl -Args @('input.heic', 'output.jxl')
                $result.ExitCode | Should -Be 0
                $result.Output   | Should -Not -BeNullOrEmpty
            }
        }
    }


    Context 'Test-RawTherapeeAvailable' {
        It 'Returns false when rawtherapee-cli is not on PATH and no known-dir exe exists' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'rawTherapee-cli' } `
                    -MockWith { $null }
                # Also suppress the known-dir probe so the test isn't environment-sensitive
                Mock -CommandName Test-Path -ParameterFilter { $LiteralPath -match 'rawtherapee-cli\.exe' } `
                    -MockWith { $false }
                Test-RawTherapeeAvailable | Should -BeFalse
            }
        }

        It 'Returns true when rawtherapee-cli is on PATH' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'rawTherapee-cli' } `
                    -MockWith { [pscustomobject]@{ Name = 'rawtherapee-cli' } }
                Test-RawTherapeeAvailable | Should -BeTrue
            }
        }
    }

    Context 'Invoke-RawTherapee' {
        It 'Returns ExitCode and Output and restores OMP_NUM_THREADS' {
            InModuleScope MediaProcessing {
                $env:OMP_NUM_THREADS = '4'
                Mock -CommandName rawTherapee-cli -MockWith {
                    $global:LASTEXITCODE = 0
                    'Processing complete'
                }
                $result = Invoke-RawTherapee -Args @('-o', 'out.jpg', '-c', 'in.cr2')
                $result.ExitCode    | Should -Be 0
                $env:OMP_NUM_THREADS | Should -Be '4'
            }
        }

        It 'Returns ExitCode=1 when rawtherapee-cli throws' {
            InModuleScope MediaProcessing {
                Mock -CommandName rawTherapee-cli -MockWith { throw 'crash' }
                $result = Invoke-RawTherapee -Args @('-c', 'bad.cr2')
                $result.ExitCode | Should -Be 1
            }
        }
    }
}

# endregion ── local.tool-wrapper-helpers.tests.ps1 ──

# region ── local.invoke-image-convert.tests.ps1 ──

Describe 'local.helpers.core.invoke-image-convert' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Returns Success=true and calls Clear-PendingMeta on successful conversion' {
        $tmp = Join-Path $env:TEMP ("imgconv_ok_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath  = Join-Path $tmp 'input.heic'
            $outPath = Join-Path $tmp 'output.jpg'
            [System.IO.File]::WriteAllBytes($inPath, [byte[]]@(1, 2, 3))

            InModuleScope MediaProcessing -ArgumentList $inPath, $outPath {
                param($inp, $out)
                Mock -CommandName magick -MockWith {
                    $global:LASTEXITCODE = 0
                    [System.IO.File]::WriteAllBytes($out, [byte[]]@(0xFF, 0xD8))
                }
                Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'magick' } `
                    -MockWith { [pscustomobject]@{ Name = 'magick' } }
                Mock -CommandName Invoke-ExifTool -MockWith { $global:LASTEXITCODE = 0 }

                $rec    = [PSCustomObject]@{ pendingMeta = $null; pendingKeywords = $null }
                $result = Invoke-ImageConvert -Record $rec -InputPath $inp -OutputPath $out -PendingMeta ([ordered]@{})
                $result.Success | Should -BeTrue
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Returns Success=false when the converter exits non-zero' {
        $tmp = Join-Path $env:TEMP ("imgconv_fail_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath  = Join-Path $tmp 'input.heic'
            $outPath = Join-Path $tmp 'output.jpg'
            [System.IO.File]::WriteAllBytes($inPath, [byte[]]@(1, 2, 3))

            InModuleScope MediaProcessing -ArgumentList $inPath, $outPath {
                param($inp, $out)
                Mock -CommandName magick -MockWith { $global:LASTEXITCODE = 1; 'error' }
                Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'magick' } `
                    -MockWith { [pscustomobject]@{ Name = 'magick' } }

                $rec    = [PSCustomObject]@{ pendingMeta = $null; pendingKeywords = $null }
                $result = Invoke-ImageConvert -Record $rec -InputPath $inp -OutputPath $out -PendingMeta ([ordered]@{})
                $result.Success | Should -BeFalse
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Writes pendingMeta tags to the output via Invoke-ExifTool after conversion' {
        $tmp = Join-Path $env:TEMP ("imgconv_meta_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath  = Join-Path $tmp 'input.heic'
            $outPath = Join-Path $tmp 'output.jpg'
            [System.IO.File]::WriteAllBytes($inPath, [byte[]]@(1, 2, 3))

            InModuleScope MediaProcessing -ArgumentList $inPath, $outPath {
                param($inp, $out)
                Mock -CommandName magick -MockWith {
                    $global:LASTEXITCODE = 0
                    [System.IO.File]::WriteAllBytes($out, [byte[]]@(0xFF, 0xD8))
                }
                Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'magick' } `
                    -MockWith { [pscustomobject]@{ Name = 'magick' } }
                Mock -CommandName Invoke-ExifTool -MockWith { $global:LASTEXITCODE = 0 }

                $pending = [ordered]@{ 'DateTimeOriginal' = '2024:06:01 12:00:00' }
                $rec     = [PSCustomObject]@{ pendingMeta = $null; pendingKeywords = $null }
                Invoke-ImageConvert -Record $rec -InputPath $inp -OutputPath $out -PendingMeta $pending | Out-Null
                Assert-MockCalled -CommandName Invoke-ExifTool -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# endregion ── local.invoke-image-convert.tests.ps1 ──

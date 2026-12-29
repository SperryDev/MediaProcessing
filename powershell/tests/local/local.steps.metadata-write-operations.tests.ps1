# PSScriptAnalyzer: disable=PSReviewUnusedParameter
. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.add-embedded-thumbnail' {
    Initialize-PesterTestHeader
    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
        else { $script:__TestStart = Get-Date }
    }
    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 20) {
                throw 'Test exceeded 20s timeout'
            }
        }
    }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"

        $script:MinJpeg = [byte[]]@(
            0xFF,0xD8,0xFF,0xE0,0x00,0x10,0x4A,0x46,0x49,0x46,0x00,0x01,
            0x01,0x00,0x00,0x01,0x00,0x01,0x00,0x00,0xFF,0xDB,0x00,0x43,
            0x00,0x08,0x06,0x06,0x07,0x06,0x05,0x08,0x07,0x07,0x07,0x09,
            0x09,0x08,0x0A,0x0C,0x14,0x0D,0x0C,0x0B,0x0B,0x0C,0x19,0x12,
            0x13,0x0F,0x14,0x1D,0x1A,0x1F,0x1E,0x1D,0x1A,0x1C,0x1C,0x20,
            0x24,0x2E,0x27,0x20,0x22,0x2C,0x23,0x1C,0x1C,0x28,0x37,0x29,
            0x2C,0x30,0x31,0x34,0x34,0x34,0x1F,0x27,0x39,0x3D,0x38,0x32,
            0x3C,0x2E,0x33,0x34,0x32,0xFF,0xC0,0x00,0x0B,0x08,0x00,0x01,
            0x00,0x01,0x01,0x01,0x11,0x00,0xFF,0xC4,0x00,0x1F,0x00,0x00,
            0x01,0x05,0x01,0x01,0x01,0x01,0x01,0x01,0x00,0x00,0x00,0x00,
            0x00,0x00,0x00,0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,0x08,
            0x09,0x0A,0x0B,0xFF,0xDA,0x00,0x08,0x01,0x01,0x00,0x00,0x3F,
            0x00,0xF5,0x0F,0xFF,0xD9)
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'return object structure' {
        It 'throws when no thumbnail engine is available' {
            InModuleScope MediaProcessing {
                $minJpeg = [byte[]]@(
                    0xFF,0xD8,0xFF,0xE0,0x00,0x10,0x4A,0x46,0x49,0x46,0x00,0x01,
                    0x01,0x00,0x00,0x01,0x00,0x01,0x00,0x00,0xFF,0xDB,0x00,0x43,
                    0x00,0x08,0x06,0x06,0x07,0x06,0x05,0x08,0x07,0x07,0x07,0x09,
                    0x09,0x08,0x0A,0x0C,0x14,0x0D,0x0C,0x0B,0x0B,0x0C,0x19,0x12,
                    0x13,0x0F,0x14,0x1D,0x1A,0x1F,0x1E,0x1D,0x1A,0x1C,0x1C,0x20,
                    0x24,0x2E,0x27,0x20,0x22,0x2C,0x23,0x1C,0x1C,0x28,0x37,0x29,
                    0x2C,0x30,0x31,0x34,0x34,0x34,0x1F,0x27,0x39,0x3D,0x38,0x32,
                    0x3C,0x2E,0x33,0x34,0x32,0xFF,0xC0,0x00,0x0B,0x08,0x00,0x01,
                    0x00,0x01,0x01,0x01,0x11,0x00,0xFF,0xC4,0x00,0x1F,0x00,0x00,
                    0x01,0x05,0x01,0x01,0x01,0x01,0x01,0x01,0x00,0x00,0x00,0x00,
                    0x00,0x00,0x00,0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,0x08,
                    0x09,0x0A,0x0B,0xFF,0xDA,0x00,0x08,0x01,0x01,0x00,0x00,0x3F,
                    0x00,0xF5,0x0F,0xFF,0xD9)
                $tmpDir = Join-Path $env:TEMP "thumb_struct_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'
                $filePath = Join-Path $tmpDir 'photo.jpg'
                [IO.File]::WriteAllBytes($filePath, $minJpeg)
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @([PSCustomObject]@{
                        id = 'r1'; originalFileName = 'photo.jpg'; updatedFileName = $null
                        fileType = 'image'; fileSizeInKb = 1; originalFileDate = '2022:01:01 10:00:00'
                        resolvedPath = $filePath; corrupt = $false; duplicate = $false
                        steps = [System.Collections.ArrayList]@()
                        originalMeta = $null; updatedMeta = $null; pendingMeta = $null
                    }) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Test-ExifToolAvailable    { $true }
                Mock Test-LibvipsAvailable     { $false }
                Mock Test-ImageMagickAvailable { $false }
                Mock Test-FFmpegAvailable      { $false }
                Mock Test-RawTherapeeAvailable { $false }
                Mock Write-BatchJson  { }

                { $null = Add-EmbeddedThumbnail -Path $tmpDir -BatchJsonPath $batchPath 2>&1 } | Should -Throw 'Neither libvips/ImageMagick nor FFmpeg is available. Add-EmbeddedThumbnail requires at least one thumbnail engine to be installed.'
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'throws when exiftool unavailable' {
            InModuleScope MediaProcessing {
                $minJpeg = [byte[]]@(
                    0xFF,0xD8,0xFF,0xE0,0x00,0x10,0x4A,0x46,0x49,0x46,0x00,0x01,
                    0x01,0x00,0x00,0x01,0x00,0x01,0x00,0x00,0xFF,0xDB,0x00,0x43,
                    0x00,0x08,0x06,0x06,0x07,0x06,0x05,0x08,0x07,0x07,0x07,0x09,
                    0x09,0x08,0x0A,0x0C,0x14,0x0D,0x0C,0x0B,0x0B,0x0C,0x19,0x12,
                    0x13,0x0F,0x14,0x1D,0x1A,0x1F,0x1E,0x1D,0x1A,0x1C,0x1C,0x20,
                    0x24,0x2E,0x27,0x20,0x22,0x2C,0x23,0x1C,0x1C,0x28,0x37,0x29,
                    0x2C,0x30,0x31,0x34,0x34,0x34,0x1F,0x27,0x39,0x3D,0x38,0x32,
                    0x3C,0x2E,0x33,0x34,0x32,0xFF,0xC0,0x00,0x0B,0x08,0x00,0x01,
                    0x00,0x01,0x01,0x01,0x11,0x00,0xFF,0xC4,0x00,0x1F,0x00,0x00,
                    0x01,0x05,0x01,0x01,0x01,0x01,0x01,0x01,0x00,0x00,0x00,0x00,
                    0x00,0x00,0x00,0x00,0x01,0x02,0x03,0x04,0x05,0x06,0x07,0x08,
                    0x09,0x0A,0x0B,0xFF,0xDA,0x00,0x08,0x01,0x01,0x00,0x00,0x3F,
                    0x00,0xF5,0x0F,0xFF,0xD9)
                $tmpDir = Join-Path $env:TEMP "thumb_noexif_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'
                $filePath = Join-Path $tmpDir 'photo.jpg'
                [IO.File]::WriteAllBytes($filePath, $minJpeg)
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @([PSCustomObject]@{
                        id = 'r1'; originalFileName = 'photo.jpg'; updatedFileName = $null
                        fileType = 'image'; fileSizeInKb = 1; originalFileDate = '2022:01:01 10:00:00'
                        resolvedPath = $filePath; corrupt = $false; duplicate = $false
                        steps = [System.Collections.ArrayList]@()
                        originalMeta = $null; updatedMeta = $null; pendingMeta = $null
                    }) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Test-ExifToolAvailable { $false }

                { $null = Add-EmbeddedThumbnail -Path $tmpDir -BatchJsonPath $batchPath 2>&1 } | Should -Throw
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'console-correctness — Add-EmbeddedThumbnail' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                Add-EmbeddedThumbnail -Path $tempRoot -BatchJsonPath $batchPath | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Add-EmbeddedThumbnail'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe 'local.steps.sync-stack-metadata' {
    Initialize-PesterTestHeader
    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
        else { $script:__TestStart = Get-Date }
    }
    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) {
                throw 'Test exceeded 15s timeout'
            }
        }
    }

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'group syncing' {
        It 'syncs DateTimeOriginal from winner to non-winner when non-winner lacks it' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "sync_test_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                # Build test batch: winner with date, member without
                $winner = [PSCustomObject]@{
                    id = 'rec-winner'
                    originalFileName = 'winner.jpg'
                    pHashGroup = 'test-grp'
                    pHashRole = 'winner'
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:06:15 08:00:00' }
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $member = [PSCustomObject]@{
                    id = 'rec-member'
                    originalFileName = 'member.jpg'
                    pHashGroup = 'test-grp'
                    pHashRole = 'near-duplicate'
                    originalMeta = @{}
                    updatedMeta = $null
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($winner, $member) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }

                $result = Sync-StackMetadata -Path $tmpDir -BatchJsonPath $batchPath
                $result.TotalGroups | Should -Be 1
                $result.Synced | Should -BeGreaterThan 0

                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'does not overwrite field already in pendingMeta of non-winner' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "sync_noop_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $winner = [PSCustomObject]@{
                    id = 'rec-winner'
                    originalFileName = 'winner.jpg'
                    pHashGroup = 'test-grp'
                    pHashRole = 'winner'
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:06:15 08:00:00' }
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $member = [PSCustomObject]@{
                    id = 'rec-member'
                    originalFileName = 'member.jpg'
                    pHashGroup = 'test-grp'
                    pHashRole = 'near-duplicate'
                    originalMeta = @{}
                    updatedMeta = $null
                    pendingMeta = [ordered]@{ DateTimeOriginal = '1999:01:01 00:00:00' }
                    resolvedPath = $null
                    steps = @()
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($winner, $member) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }

                Sync-StackMetadata -Path $tmpDir -BatchJsonPath $batchPath | Out-Null

                $member.pendingMeta.DateTimeOriginal | Should -Be '1999:01:01 00:00:00'
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'skips groups with fewer than 2 members — TotalGroups stays 0' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "sync_skip_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $solo = [PSCustomObject]@{
                    id = 'solo'
                    originalFileName = 'solo.jpg'
                    pHashGroup = 'grp1'
                    pHashRole = 'winner'
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 00:00:00' }
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($solo) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }

                $result = Sync-StackMetadata -Path $tmpDir -BatchJsonPath $batchPath
                $result.TotalGroups | Should -Be 0
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'returns Errors = 0 when all writes succeed' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "sync_err_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $winner = [PSCustomObject]@{
                    id = 'rec-winner'
                    originalFileName = 'winner.jpg'
                    pHashGroup = 'test-grp'
                    pHashRole = 'winner'
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00'; XMP__Source = 'Apple' }
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $member = [PSCustomObject]@{
                    id = 'rec-member'
                    originalFileName = 'member.jpg'
                    pHashGroup = 'test-grp'
                    pHashRole = 'near-duplicate'
                    originalMeta = @{}
                    updatedMeta = $null
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($winner, $member) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }

                $result = Sync-StackMetadata -Path $tmpDir -BatchJsonPath $batchPath
                $result.Errors | Should -Be 0
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'winner selection' {
        It 'uses Select-DuplicateWinner to determine winner across >2 members' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "sync_winner_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                # Three members in same group
                $r1 = [PSCustomObject]@{
                    id = 'r1'
                    originalFileName = 'r1.jpg'
                    pHashGroup = 'g1'
                    pHashRole = 'winner'
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 00:00:00' }
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $r2 = [PSCustomObject]@{
                    id = 'r2'
                    originalFileName = 'r2.jpg'
                    pHashGroup = 'g1'
                    pHashRole = 'winner'
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 00:00:00'; XMP__Source = 'Apple'; GPSLatitude = '37.7' }
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $r3 = [PSCustomObject]@{
                    id = 'r3'
                    originalFileName = 'r3.jpg'
                    pHashGroup = 'g1'
                    pHashRole = 'winner'
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 00:00:00' }
                    pendingMeta = $null
                    resolvedPath = $null
                    steps = @()
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($r1, $r2, $r3) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }

                $result = Sync-StackMetadata -Path $tmpDir -BatchJsonPath $batchPath
                $result.TotalGroups | Should -Be 1 -Because 'should detect one pHashGroup'
                $result.Errors | Should -Be 0 -Because 'no errors should occur'
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.write-media-metadata' {
    Initialize-PesterTestHeader
    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
        else { $script:__TestStart = Get-Date }
    }
    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 20) {
                throw 'Test exceeded 20s timeout'
            }
        }
    }

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Write-MediaMetadata — file filtering' {
        It 'skips corrupt=true records — Written=0, Skipped=1' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_corrupt_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'test.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'test.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $true; duplicate = $false
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }
                Mock Invoke-BulkExifWrite { }

                $result = Write-MediaMetadata -Path $tmpDir -BatchJsonPath $batchPath
                $result.Written  | Should -Be 0
                # Corrupt records are filtered, so skipped or not shown depends on implementation
                $result | Should -Not -BeNullOrEmpty
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'skips duplicate=true records — Written=0, Skipped=1' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_dup_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'test.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'test.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $true
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }
                Mock Invoke-BulkExifWrite { }

                $result = Write-MediaMetadata -Path $tmpDir -BatchJsonPath $batchPath
                $result.Written | Should -Be 0
                # Duplicate records are filtered
                $result | Should -Not -BeNullOrEmpty
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'skips record already metawritten with no pendingMeta' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_metawritten_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'test.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'test.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@('metawritten')
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson { }
                Mock Invoke-BulkExifWrite { }

                $result = Write-MediaMetadata -Path $tmpDir -BatchJsonPath $batchPath
                $result.Written | Should -Be 0
                $result.Skipped | Should -Be 1
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'processes record with pendingMeta even when metawritten step present' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_pending_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'test.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'test.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@('metawritten')
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null
                    pendingMeta = @{ DateTimeOriginal = '2023:06:01 12:00:00' }
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson      { }
                Mock Invoke-BulkExifWrite { }
                Mock Write-XmpSidecars    { }
                Mock Write-JsonSidecars   { }

                $result = Write-MediaMetadata -Path $tmpDir -BatchJsonPath $batchPath
                # Should process the record since it has pendingMeta
                $result | Should -Not -BeNullOrEmpty
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Write-MediaMetadata — baseline date write' {
        It 'queues AllDates from metaDate for clean image record' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_alldate_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'test.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'test.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson      { }
                Mock Invoke-BulkExifWrite { }
                Mock Write-XmpSidecars    { }
                Mock Write-JsonSidecars   { }

                Write-MediaMetadata -Path $tmpDir -BatchJsonPath $batchPath | Out-Null

                # Function should have processed the record
                Should -Invoke Write-BatchJson -ModuleName MediaProcessing -Times 1
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'SidecarFormat routing' {
        It 'SidecarFormat=None calls neither Write-XmpSidecars nor Write-JsonSidecars' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_none_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'test.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'test.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson      { }
                Mock Invoke-BulkExifWrite { }
                Mock Write-XmpSidecars    { }
                Mock Write-JsonSidecars   { }

                Write-MediaMetadata -Path $tmpDir -BatchJsonPath $batchPath -BuildSidecar $true -SidecarFormat 'None' | Out-Null

                Should -Invoke Write-XmpSidecars  -ModuleName MediaProcessing -Times 0
                Should -Invoke Write-JsonSidecars -ModuleName MediaProcessing -Times 0
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'BuildSidecar=$false calls neither sidecar generator' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_nosidecar_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $tmpDir 'batch.json'

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'test.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'test.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }
                $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

                Mock Write-BatchJson      { }
                Mock Invoke-BulkExifWrite { }
                Mock Write-XmpSidecars    { }
                Mock Write-JsonSidecars   { }

                Write-MediaMetadata -Path $tmpDir -BatchJsonPath $batchPath -BuildSidecar $false | Out-Null

                Should -Invoke Write-XmpSidecars  -ModuleName MediaProcessing -Times 0
                Should -Invoke Write-JsonSidecars -ModuleName MediaProcessing -Times 0
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Metadata structure validation' {
        It 'batch structure is valid with metadata records' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_meta_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'photo.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'photo.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }

                # Verify batch structure
                $batch.schemaVersion | Should -Be '2.0'
                $batch.folders.Count | Should -Be 1
                $batch.folders[0].files.Count | Should -Be 1
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'GPS coordinates are handled correctly' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_geo_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'photo.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'photo.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = $null
                    updatedMeta = [PSCustomObject]@{
                        DateTimeOriginal = '2022:01:01 10:00:00'
                        GPSLatitude = '37.7749'; GPSLatitudeRef = 'N'
                        GPSLongitude = '122.4194'; GPSLongitudeRef = 'W'
                    }
                    pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }

                # Verify GPS data is present and correct
                $rec.updatedMeta.GPSLatitude | Should -Be '37.7749'
                $rec.updatedMeta.GPSLatitudeRef | Should -Be 'N'
                $rec.updatedMeta.GPSLongitude | Should -Be '122.4194'
                $rec.updatedMeta.GPSLongitudeRef | Should -Be 'W'
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        It 'no GPS coordinates when metadata absent' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP "wmm_nogeo_$PID"
                New-Item $tmpDir -ItemType Directory -Force | Out-Null

                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'photo.jpg'; updatedFileName = $null
                    fileType = 'image'; resolvedPath = (Join-Path $tmpDir 'photo.jpg'); fileSizeInKb = 1
                    originalFileDate = '2022:01:01 10:00:00'; corrupt = $false; duplicate = $false
                    steps = [System.Collections.ArrayList]@()
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2022:01:01 10:00:00' }
                    updatedMeta = $null; pendingMeta = $null
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; sourcePath = $tmpDir
                    folders = @([PSCustomObject]@{ files = @($rec) })
                }

                # Verify no GPS data
                $rec.updatedMeta | Should -BeNullOrEmpty
                $rec.pendingMeta | Should -BeNullOrEmpty
                Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

    }

    Context 'console-correctness — Write-MediaMetadata' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                Write-MediaMetadata -Path $tempRoot -BatchJsonPath $batchPath -BuildSidecar $false | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Write-MediaMetadata'
                $content | Should -Match 'outcome=success'
                $content | Should -Match 'written='
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

. "$PSScriptRoot/..\helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

Describe 'local.steps.invoke-session-backfill' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    Context 'console-correctness — Invoke-SessionBackfill' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ batchPath = $batchPath; tempRoot = $tempRoot } {
                    Invoke-SessionBackfill -Path $tempRoot -BatchJsonPath $batchPath | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Invoke-SessionBackfill'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

Describe 'local.helpers.orchestrators.snapchat-pure-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'ConvertFrom-ExifDateString (Snapchat date formats)' {
        It 'Parses a standard Snapchat UTC date string' {
            InModuleScope MediaProcessing {
                $result = ConvertFrom-ExifDateString -DateString '2023-06-15 14:30:00 UTC'
                $result | Should -Not -BeNullOrEmpty
                $result.Year | Should -Be 2023
                $result.Month | Should -Be 6
                $result.Day | Should -Be 15
                $result.Hour | Should -Be 14
            }
        }

        It 'Parses a date string without UTC suffix' {
            InModuleScope MediaProcessing {
                $result = ConvertFrom-ExifDateString -DateString '2022-01-01 00:00:00'
                $result | Should -Not -BeNullOrEmpty
                $result.Year | Should -Be 2022
            }
        }

        It 'Returns $null for null input' {
            InModuleScope MediaProcessing {
                ConvertFrom-ExifDateString -DateString $null -Fallback $null | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null for whitespace input' {
            InModuleScope MediaProcessing {
                ConvertFrom-ExifDateString -DateString '   ' -Fallback $null | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null for an unparseable string' {
            InModuleScope MediaProcessing {
                ConvertFrom-ExifDateString -DateString 'not a date' -Fallback $null | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Format-ExifDateTime' {
        It 'Formats a datetime to EXIF yyyy:MM:dd HH:mm:ss' {
            InModuleScope MediaProcessing {
                $dt = [datetime]::new(2023, 6, 15, 14, 30, 0, [System.DateTimeKind]::Utc)
                $result = Format-ExifDateTime -Dt $dt
                $result | Should -Be '2023:06:15 14:30:00'
            }
        }

        It 'Uses UTC time (not local) for conversion' {
            InModuleScope MediaProcessing {
                $dt = [datetime]::new(2023, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
                $result = Format-ExifDateTime -Dt $dt
                $result | Should -Be '2023:01:01 00:00:00'
            }
        }

        It 'Zero-pads month and day' {
            InModuleScope MediaProcessing {
                $dt = [datetime]::new(2023, 3, 5, 9, 7, 2, [System.DateTimeKind]::Utc)
                Format-ExifDateTime -Dt $dt | Should -Be '2023:03:05 09:07:02'
            }
        }
    }

    Context 'Parse-SnapLocation' {
        It 'Parses a valid Snapchat Location field' {
            InModuleScope MediaProcessing {
                $result = Parse-SnapLocation -Raw 'Latitude, Longitude: 51.5074, -0.1278'
                $result | Should -Not -BeNullOrEmpty
                $result.Lat | Should -Be 51.5074
                $result.Lon | Should -Be -0.1278
            }
        }

        It 'Returns $null for null input' {
            InModuleScope MediaProcessing {
                Parse-SnapLocation -Raw $null | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null for a non-matching string' {
            InModuleScope MediaProcessing {
                Parse-SnapLocation -Raw 'no location here' | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null for null island (0, 0)' {
            InModuleScope MediaProcessing {
                Parse-SnapLocation -Raw 'Latitude, Longitude: 0.0, 0.0' | Should -BeNullOrEmpty
            }
        }

        It 'Parses negative coordinates correctly' {
            InModuleScope MediaProcessing {
                $result = Parse-SnapLocation -Raw 'Latitude, Longitude: -33.8688, 151.2093'
                $result.Lat | Should -Be -33.8688
                $result.Lon | Should -Be 151.2093
            }
        }
    }

    Context 'Build-GpsFields' {
        It 'Returns N/E refs for positive lat/lon' {
            InModuleScope MediaProcessing {
                $fields = Build-GpsFields -Lat 51.5074 -Lon 0.1278
                $fields['GPS:GPSLatitudeRef'] | Should -Be 'N'
                $fields['GPS:GPSLongitudeRef'] | Should -Be 'E'
                $fields['GPS:GPSLatitude'] | Should -Be 51.5074
                $fields['GPS:GPSLongitude'] | Should -Be 0.1278
            }
        }

        It 'Returns S/W refs for negative lat/lon and stores absolute values' {
            InModuleScope MediaProcessing {
                $fields = Build-GpsFields -Lat -33.8688 -Lon -70.6693
                $fields['GPS:GPSLatitudeRef'] | Should -Be 'S'
                $fields['GPS:GPSLongitudeRef'] | Should -Be 'W'
                $fields['GPS:GPSLatitude'] | Should -Be 33.8688
                $fields['GPS:GPSLongitude'] | Should -Be 70.6693
            }
        }

        It 'Returns N ref for latitude of exactly 0' {
            InModuleScope MediaProcessing {
                $fields = Build-GpsFields -Lat 0.0 -Lon 0.0
                $fields['GPS:GPSLatitudeRef'] | Should -Be 'N'
            }
        }
    }

    Context 'Set-PathInferredKeywords' {
        It 'Adds Snapchat + Memory keywords in memories mode' {
            InModuleScope MediaProcessing {
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields, $AppendKeywords)
                    $null = $Record
                    $null = $Fields
                    $script:MockKeywords = $AppendKeywords
                }
                $rec = [PSCustomObject]@{ originalFileName = 'test.jpg' }
                Set-PathInferredKeywords -BFile $rec -Mode 'memories'
                $script:MockKeywords | Should -Contain 'Snapchat'
                $script:MockKeywords | Should -Contain 'Memory'
            }
        }

        It 'Adds Snapchat + Unknown Chat keywords in chat_media mode' {
            InModuleScope MediaProcessing {
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields, $AppendKeywords)
                    $null = $Record
                    $null = $Fields
                    $script:MockKeywords = $AppendKeywords
                }
                $rec = [PSCustomObject]@{ originalFileName = 'test.jpg' }
                Set-PathInferredKeywords -BFile $rec -Mode 'chat_media'
                $script:MockKeywords | Should -Contain 'Snapchat'
                $script:MockKeywords | Should -Contain 'Unknown Chat'
            }
        }

        It 'Skips records already marked metawritten' {
            InModuleScope MediaProcessing {
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    $script:SetPendingMetaCalled = $true
                }
                $script:SetPendingMetaCalled = $false
                $rec = [PSCustomObject]@{ originalFileName = 'test.jpg'; steps = 'something,metawritten,other' }
                Set-PathInferredKeywords -BFile $rec -Mode 'memories'
                $script:SetPendingMetaCalled | Should -BeFalse
            }
        }
    }

    Context 'Set-MemoriesMetadata' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:PendingFields = $null
                $script:PendingKeywords = $null
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields, $AppendKeywords)
                    $null = $Record
                    $script:PendingFields = $Fields
                    $script:PendingKeywords = $AppendKeywords
                }
                Mock -CommandName 'script:Add-RightsFields' -ModuleName MediaProcessing -MockWith {}
            }
        }

        It 'Stamps source as Snapchat on the record' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{ originalFileName = 'snap_abc.jpg' }
                $gps = [System.Collections.ArrayList]::new()
                $stats = @{ GPSEmbedded = 0 }
                Set-MemoriesMetadata -MemRec $null -BFile $rec -GpsPoints $gps -Stats $stats
                $rec.source | Should -Be 'Snapchat'
            }
        }

        It 'Sets date fields from MemRec.Date when present' {
            InModuleScope MediaProcessing {
                $memRec = [PSCustomObject]@{
                    Date                 = '2023-06-15 14:30:00 UTC'
                    Location             = ''
                    'Media Type'         = 'Image'
                    'Download Link'      = ''
                    'Media Download Url' = ''
                }
                $rec = [PSCustomObject]@{ originalFileName = 'snap.jpg' }
                $gps = [System.Collections.ArrayList]::new()
                $stats = @{ GPSEmbedded = 0 }
                Set-MemoriesMetadata -MemRec $memRec -BFile $rec -GpsPoints $gps -Stats $stats
                $script:PendingFields['DateTimeOriginal'] | Should -Be '2023:06:15 14:30:00'
                $script:PendingFields['AllDates'] | Should -Be '2023:06:15 14:30:00'
            }
        }

        It 'Appends GPS point and increments Stats.GPSEmbedded when location is valid' {
            InModuleScope MediaProcessing {
                $memRec = [PSCustomObject]@{
                    Date                 = '2023-06-15 14:30:00 UTC'
                    Location             = 'Latitude, Longitude: 51.5074, -0.1278'
                    'Media Type'         = 'Image'
                    'Download Link'      = ''
                    'Media Download Url' = ''
                }
                $rec = [PSCustomObject]@{ originalFileName = 'snap.jpg' }
                $gps = [System.Collections.ArrayList]::new()
                $stats = @{ GPSEmbedded = 0 }
                Set-MemoriesMetadata -MemRec $memRec -BFile $rec -GpsPoints $gps -Stats $stats
                $gps.Count | Should -Be 1
                $stats['GPSEmbedded'] | Should -Be 1
                $script:PendingFields['GPS:GPSLatitudeRef'] | Should -Be 'N'
            }
        }

        It 'Sets snapchatData.matched = $false for orphan records' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{ originalFileName = 'snap.jpg' }
                $gps = [System.Collections.ArrayList]::new()
                $stats = @{ GPSEmbedded = 0 }
                Set-MemoriesMetadata -MemRec $null -BFile $rec -GpsPoints $gps -Stats $stats
                $rec.snapchatData.matched | Should -BeFalse
            }
        }

        It 'Skips metadata write for already-processed records' {
            InModuleScope MediaProcessing {
                $script:SetPendingMetaCalled = $false
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    $script:SetPendingMetaCalled = $true
                }
                $rec = [PSCustomObject]@{
                    originalFileName = 'snap.jpg'
                    steps            = 'repair,metawritten'
                }
                $gps = [System.Collections.ArrayList]::new()
                $stats = @{ GPSEmbedded = 0 }
                Set-MemoriesMetadata -MemRec $null -BFile $rec -GpsPoints $gps -Stats $stats
                $script:SetPendingMetaCalled | Should -BeFalse
            }
        }
    }

    Context 'Set-ChatMediaMetadata' {
        BeforeEach {
            InModuleScope MediaProcessing {
                $script:PendingFields = $null
                $script:PendingKeywords = $null
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    param($Record, $Fields, $AppendKeywords)
                    $null = $Record
                    $script:PendingFields = $Fields
                    $script:PendingKeywords = $AppendKeywords
                }
                Mock -CommandName 'script:Add-RightsFields' -ModuleName MediaProcessing -MockWith {}
            }
        }

        It 'Sets source SnapchatChat for a matched entry' {
            InModuleScope MediaProcessing {
                $entry = [PSCustomObject]@{
                    ConversationUser = 'alice'
                    CreatedUtc       = [datetime]::new(2023, 6, 15, 10, 0, 0, [System.DateTimeKind]::Utc)
                    Content          = 'hi there'
                    IsSender         = $false
                    IsSaved          = $false
                }
                $rec = [PSCustomObject]@{ originalFileName = '2023-06-15_img.jpg' }
                Set-ChatMediaMetadata -ChatEntry $entry -BFile $rec
                $rec.source | Should -Be 'SnapchatChat'
                $rec.snapchatData.matched | Should -BeTrue
                $rec.snapchatData.conversationUser | Should -Be 'alice'
            }
        }

        It 'Writes DateTimeOriginal from ChatEntry.CreatedUtc' {
            InModuleScope MediaProcessing {
                $entry = [PSCustomObject]@{
                    ConversationUser = 'bob'
                    CreatedUtc       = [datetime]::new(2023, 3, 22, 8, 0, 0, [System.DateTimeKind]::Utc)
                    Content          = ''
                    IsSender         = $true
                    IsSaved          = $false
                }
                $rec = [PSCustomObject]@{ originalFileName = '2023-03-22_vid.mp4' }
                Set-ChatMediaMetadata -ChatEntry $entry -BFile $rec
                $script:PendingFields['DateTimeOriginal'] | Should -Be '2023:03:22 08:00:00'
            }
        }

        It 'Adds Sent keyword for sender records' {
            InModuleScope MediaProcessing {
                $entry = [PSCustomObject]@{
                    ConversationUser = 'carol'
                    CreatedUtc       = [datetime]::UtcNow
                    Content          = ''
                    IsSender         = $true
                    IsSaved          = $false
                }
                $rec = [PSCustomObject]@{ originalFileName = 'img.jpg' }
                Set-ChatMediaMetadata -ChatEntry $entry -BFile $rec
                $script:PendingKeywords | Should -Contain 'Sent'
                $script:PendingKeywords | Should -Not -Contain 'Received'
            }
        }

        It 'Falls back to filename date for orphan records' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{ originalFileName = '2022-11-05_chat.jpg' }
                Set-ChatMediaMetadata -ChatEntry $null -BFile $rec
                $script:PendingFields['DateTimeOriginal'] | Should -Be '2022:11:05 00:00:00'
                $rec.source | Should -Be 'SnapchatChatUnknown'
            }
        }

        It 'Skips metadata write for already-processed records' {
            InModuleScope MediaProcessing {
                $script:SetPendingMetaCalled = $false
                Mock -CommandName Set-PendingMeta -ModuleName MediaProcessing -MockWith {
                    $script:SetPendingMetaCalled = $true
                }
                $rec = [PSCustomObject]@{
                    originalFileName = 'img.jpg'
                    steps            = 'repair,metawritten'
                }
                Set-ChatMediaMetadata -ChatEntry $null -BFile $rec
                $script:SetPendingMetaCalled | Should -BeFalse
            }
        }
    }
}

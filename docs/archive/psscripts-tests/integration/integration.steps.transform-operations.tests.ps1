# PSScriptAnalyzer: disable=PSAvoidGlobalVars
# Consolidated transform operations integration suite

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

Describe "integration.steps.convert-mov-to-mp4" {
    BeforeAll {
        try {
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
        function Test-FFmpegAvailable {
            return $null -ne (Get-Command ffmpeg -ErrorAction SilentlyContinue)
        }
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1")).Path -DisableNameChecking -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
    }

    Context "Integration Tests" {
        BeforeEach {
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
            . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
            if (-not (Test-FFmpegAvailable)) { throw "FFmpeg not available" }
        }

        It "Should convert MOV to MP4 (DeleteOriginal)" {
            $sourceData = Join-Path -Path $PSScriptRoot -ChildPath "..\test-data\media"
            if (-not (Test-Path $sourceData)) { throw "Test data not present" }

            $testDataPath = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'convert_mov'
            $testsTmpRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\tmp') -ErrorAction SilentlyContinue)
            if (-not $testsTmpRoot) { New-Item -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ItemType Directory -Force | Out-Null; $testsTmpRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\tmp')) }
            $testsTmpRoot = $testsTmpRoot.ProviderPath
            $resolvedTestDataPath = (Resolve-Path -LiteralPath $testDataPath -ErrorAction SilentlyContinue)
            $actualTestDataPath = if ($resolvedTestDataPath) { $resolvedTestDataPath.ProviderPath } else { $testDataPath }
            if ($actualTestDataPath -notlike "$testsTmpRoot*") { throw "Working copy path is not under tests/test-data/tmp; aborting to avoid writing to repo-level test-data: $testDataPath" }
            $convertTemp = Join-Path $testDataPath 'convert_temp'
            New-Item -Path $convertTemp -ItemType Directory -Force | Out-Null
            try {
                Mock Test-IsSSD { param($Path) $null = $Path; return $true }
                $movFiles = Get-ChildItem -Path $testDataPath -Filter "*.mov" -Recurse
                if ($movFiles.Count -eq 0) {
                    $tmpMov = Join-Path $testDataPath 'generated_test.mov'
                    try {
                        & ffmpeg -f lavfi -i testsrc=duration=1:size=320x240:rate=10 -c:v libx264 -t 1 -y $tmpMov 2>$null
                        $movFiles = Get-ChildItem -Path $testDataPath -Filter "*.mov" -Recurse
                    }
                    catch {
                        throw "No MOV files found in tests/test-data (or working copy) and generation failed"
                    }
                }

                $batchPath = Join-Path $testDataPath 'simple_batch.json'
                $batchObj = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $testDataPath
                    description   = $null
                    settings      = [PSCustomObject]@{}
                    logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
                    folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 0
                        files          = @()
                    })
                }
                foreach ($m in $movFiles) {
                    $batchObj.folders[0].files += [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); folder = '.'; resolvedPath = $m.FullName; fileType = 'video'; fileSizeInKb = [math]::Round($m.Length / 1KB); originalFileDate = $m.LastWriteTime; status = 'pending' }
                    $batchObj.folders[0].mediaFileCount = $batchObj.folders[0].files.Count
                }
                $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                $beforeMovCount = $movFiles.Count
                $res = Convert-MovToMp4 -BatchJsonPath $batchPath -DeleteOriginal -TempPath $convertTemp

                $afterMovCount = @(Get-ChildItem -Path $testDataPath -File -Recurse | Where-Object { $_.Extension -match '\.mov$' }).Count
                $afterMp4Count = @(Get-ChildItem -Path $testDataPath -File -Recurse | Where-Object { $_.Extension -match '\.mp4$' }).Count

                $afterMp4Count | Should -BeGreaterThan 0
                $afterMovCount | Should -BeLessOrEqual $beforeMovCount
            }
            finally { Remove-TestWorkingCopy -Path $testDataPath }
        }

        It "Should preserve MOV files when DeleteOriginal not specified" {
            $sourceData = Join-Path -Path $PSScriptRoot -ChildPath "..\test-data\media"
            if (-not (Test-Path $sourceData)) { throw "Test data not present" }

            $testDataPath = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'convert_mov'
            $testsTmpRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\tmp') -ErrorAction SilentlyContinue)
            if (-not $testsTmpRoot) { New-Item -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ItemType Directory -Force | Out-Null; $testsTmpRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\tmp')) }
            $testsTmpRoot = $testsTmpRoot.ProviderPath
            $resolvedTestDataPath = (Resolve-Path -LiteralPath $testDataPath -ErrorAction SilentlyContinue)
            $actualTestDataPath = if ($resolvedTestDataPath) { $resolvedTestDataPath.ProviderPath } else { $testDataPath }
            if ($actualTestDataPath -notlike "$testsTmpRoot*") { throw "Working copy path is not under tests/test-data/tmp; aborting to avoid writing to repo-level test-data: $testDataPath" }
            $convertTemp = Join-Path $testDataPath 'convert_temp'
            New-Item -Path $convertTemp -ItemType Directory -Force | Out-Null
            try {
                Mock Test-IsSSD { param($Path) $null = $Path; return $true }
                $movFiles = Get-ChildItem -Path $testDataPath -Filter "*.mov" -Recurse
                if ($movFiles.Count -eq 0) {
                    $tmpMov = Join-Path $testDataPath 'generated_test.mov'
                    try {
                        & ffmpeg -f lavfi -i testsrc=duration=1:size=320x240:rate=10 -c:v libx264 -t 1 -y $tmpMov 2>$null
                        $movFiles = Get-ChildItem -Path $testDataPath -Filter "*.mov" -Recurse
                    }
                    catch {
                        throw "No MOV files found in tests/test-data (or working copy) and generation failed"
                    }
                }

                $batchPath = Join-Path $testDataPath 'simple_batch.json'
                $batchObj = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $testDataPath
                    description   = $null
                    settings      = [PSCustomObject]@{}
                    logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
                    folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 0
                        files          = @()
                    })
                }
                foreach ($m in $movFiles) {
                    $batchObj.folders[0].files += [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); folder = '.'; resolvedPath = $m.FullName; fileType = 'video'; fileSizeInKb = [math]::Round($m.Length / 1KB); originalFileDate = $m.LastWriteTime; status = 'pending' }
                    $batchObj.folders[0].mediaFileCount = $batchObj.folders[0].files.Count
                }
                $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                $beforeMovCount = $movFiles.Count
                $res = Convert-MovToMp4 -BatchJsonPath $batchPath -TempPath $convertTemp

                $afterMovCount = @(Get-ChildItem -Path $testDataPath -File -Recurse | Where-Object { $_.Extension -match '\.mov$' }).Count
                $afterMp4Count = @(Get-ChildItem -Path $testDataPath -File -Recurse | Where-Object { $_.Extension -match '\.mp4$' }).Count

                $afterMp4Count | Should -BeGreaterThan 0
                $afterMovCount | Should -Be $beforeMovCount
            }
            finally { Remove-TestWorkingCopy -Path $testDataPath }
        }
    }

    Context 'Example script wrapper' {
        BeforeEach {
            Reset-TestData | Out-Null
            $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("ex_convert_{0}" -f ([guid]::NewGuid().ToString()))
            New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
            $script:OldTemp = $env:TEMP
            $env:TEMP = $script:TempWork
            $destMedia = Join-Path $script:TempWork 'media'
            New-Item -Path $destMedia -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $PSScriptRoot '..\test-data\media\*') -Destination $destMedia -Recurse -Force

            $mov = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Where-Object { $_.Extension -match '(?i)\.mov$' } | Select-Object -First 1
            if (-not $mov) { New-Item -Path (Join-Path $destMedia 'dummy.mov') -ItemType File -Force | Out-Null }

            $batchPath = Join-Path $script:TempWork 'exif-stub.json'
            $movRec = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Where-Object { $_.Extension -match '(?i)\.mov$' } | Select-Object -First 1
            if (-not $movRec) { New-Item -Path (Join-Path $destMedia 'dummy.mov') -ItemType File -Force | Out-Null; $movRec = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Where-Object { $_.Extension -match '(?i)\.mov$' } | Select-Object -First 1 }
            $batchObj = [PSCustomObject]@{
                schemaVersion = '1.0'
                generatedAt   = (Get-Date).ToString('o')
                sourcePath    = $destMedia
                files         = @(
                    [PSCustomObject]@{
                        id = [guid]::NewGuid().ToString()
                        folder = $movRec.DirectoryName
                        fileType = 'video'
                        fileSizeInKb = ([math]::Round($movRec.Length/1KB))
                        originalFileDate = $movRec.LastWriteTime
                        metaDate = '2020-10-07 01:48:19'
                        originalMeta = $null
                        updatedMeta = $null
                        status = 'pending'
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'exiftool' } -MockWith { return [pscustomobject]@{ Name = 'exiftool' } }
            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return $batchPath }
            Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith { param($Path, $DeleteOriginal) $null = $Path; $null = $DeleteOriginal; return [PSCustomObject]@{ Converted = 1; BatchJsonPath = $null } }

            $work = Join-Path $script:TempWork 'work'
            New-Item -Path $work -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $work 'convert') -ItemType Directory -Force | Out-Null
            Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Success = $true; TempPath = $work; RamDiskCreated = $false } }
            $script:Example = Join-Path $PSScriptRoot '..\examples\Convert-MovToMp4_example.ps1'
        }

        AfterEach {
            if ($script:OldTemp -ne $null) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
            if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                Remove-Mock -CommandName Get-Command -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                Remove-Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            }
        }

        It "Runs Convert-MovToMp4_example.ps1 and performs conversion" {
            $out = & $script:Example -Path (Join-Path $script:TempWork 'media') -DeleteOriginal 2>&1 | Out-String
            Assert-MockCalled -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -Times 1
            ($out -match 'Conversion summary' -or $out -match 'Converted') | Should -BeTrue -Because 'Example should emit conversion summary (mocked)'
        }
    }
}

Describe 'integration.steps.convert-still-media-real' {
    BeforeAll {
        try {
        $script:CsmTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:CsmOldTemp = $env:TEMP; $env:TEMP = $script:CsmTempWork
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . "$PSScriptRoot\..\helpers\MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot\..\helpers\MockInvokeImageMagick.ps1"
        . "$PSScriptRoot\..\helpers\MockInvokeRawTherapee.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Clear-BatchCache
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -Force
    }

    AfterEach { Clear-BatchCache }

    It 'Convert-StillMedia with a real JPEG on disk completes without error when SkipJpegReencode is set' {
        $tmp = Join-Path $env:TEMP ("still_real_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $jpegPath = Join-Path $tmp 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpegPath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01))

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id               = [System.Guid]::NewGuid().ToString()
                        originalFileName = 'photo.jpg'
                        originalFolder   = '.'
                        fileType         = 'image'
                        fileSizeInKb     = 1
                        originalFileDate = (Get-Date).ToString('o')
                        metaDate         = '2024:06:01 12:00:00'
                        originalMeta     = $null
                        updatedMeta      = $null
                        steps            = $null
                        corrupt          = $false
                        duplicate        = $false
                        sourcePath       = $tmp
                        resolvedPath     = $jpegPath
                    })
                })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            & (Create-MockInvokeImageMagickScript -Available $true)
            & (Create-MockInvokeFFmpegScript -Available $true)
            & (Create-MockInvokeRawTherapeeScript -Available $false)

            $result = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp -SkipJpegReencode
            $result | Should -Not -BeNullOrEmpty
            $result.Failed | Should -Be 0
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Convert-StillMedia processes a HEIC file and marks it as converted' {
        $tmp = Join-Path $env:TEMP ("still_heic_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $heicPath = Join-Path $tmp 'photo.heic'
            [System.IO.File]::WriteAllBytes($heicPath, [byte[]]@(0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70))

            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id               = [System.Guid]::NewGuid().ToString()
                        originalFileName = 'photo.heic'
                        originalFolder   = '.'
                        fileType         = 'image'
                        fileSizeInKb     = 1
                        originalFileDate = (Get-Date).ToString('o')
                        metaDate         = '2024:06:01 12:00:00'
                        originalMeta     = $null
                        updatedMeta      = $null
                        steps            = $null
                        corrupt          = $false
                        duplicate        = $false
                        sourcePath       = $tmp
                        resolvedPath     = $heicPath
                    })
                })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            & (Create-MockInvokeImageMagickScript -Available $true)
            & (Create-MockInvokeFFmpegScript -Available $true)
            & (Create-MockInvokeRawTherapeeScript -Available $false)

            $jpegOutPath = Join-Path $tmp 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpegOutPath, [byte[]](0xFF,0xD8,0xFF,0xD9))

            $result = Convert-StillMedia -BatchJsonPath $batchPath -Path $tmp `
                -SkipJpegReencode -SkipWebPReencode -SkipPngReencode -SkipBmpReencode -SkipTiffReencode
            $result | Should -Not -BeNullOrEmpty
            $result.Converted | Should -Be 1
            $result.Failed | Should -Be 0
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    AfterAll {
        if ($null -ne $script:CsmOldTemp) { $env:TEMP = $script:CsmOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}

Describe "integration.steps.sync-file-dates" {
    BeforeAll {
        try {
        $script:SfdTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:SfdOldTemp = $env:TEMP; $env:TEMP = $script:SfdTempWork
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context "Sync file dates to EXIF dates" {
        It "Should sync file dates to EXIF dates" {
            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith {
                param($Path)
                $p = Join-Path $env:TEMP ("generated_sync_exif_{0}.json" -f [guid]::NewGuid())
                $mov = (Get-ChildItem -Path $Path -File -Include *.jpg, *.jpeg -Recurse | Select-Object -First 1)
                if ($mov) {
                    $fileRec = [PSCustomObject]@{
                        id               = [guid]::NewGuid().ToString()
                        folder           = $mov.DirectoryName
                        resolvedPath     = $mov.FullName
                        originalFileName = $mov.Name
                        fileType         = 'image'
                        fileSizeInKb     = ([math]::Round($mov.Length / 1KB))
                        originalFileDate = $mov.LastWriteTime
                        metaDate         = '2020-01-01T01:00:00'
                        originalMeta     = @{ DateTimeOriginal = '2020-01-01 01:00:00' }
                        updatedMeta      = $null
                        status           = 'pending'
                    }
                    $batchObj = [PSCustomObject]@{
                        schemaVersion = '2.0'
                        generatedAt   = (Get-Date).ToString('o')
                        sourcePath    = $Path
                        description   = $null
                        settings      = [PSCustomObject]@{}
                        logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
                        folders       = @([PSCustomObject]@{
                                relativePath   = '.'
                                mediaFileCount = 1
                                files          = @($fileRec)
                            })
                        }
                        $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $p -Encoding UTF8 -Force
                    }
                    return $p
                }

            $sourceData = Join-Path -Path $PSScriptRoot -ChildPath "..\test-data\media"
            if (-not (Test-Path $sourceData)) { throw "Test data not available" }

            $testPath = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'sync_date'
            try {
                if (Test-Path $testPath) {
                    $beforeFiles = @(Get-ChildItem -Path $testPath -File -Recurse)
                    $beforeCount = $beforeFiles.Count

                    $testFile = Get-ChildItem -Path $testPath -File -Include *.jpg, *.jpeg -Recurse | Select-Object -First 1

                    if ($testFile) {
                        $testFile.LastWriteTime = Get-Date "2020-01-01 10:00:00"

                        InModuleScope MediaProcessing -ArgumentList $testPath { param($p) Sync-FileDates -BasePath $p -Verbose }

                        $afterFiles = @(Get-ChildItem -Path $testPath -File -Recurse)
                        $afterCount = $afterFiles.Count
                        $afterCount | Should -Be $beforeCount
                        $updatedFile = Get-Item -LiteralPath $testFile.FullName
                        $updatedFile | Should -Not -BeNullOrEmpty

                        $updatedFile.LastWriteTime | Should -Be (Get-Date "2020-01-01 01:00:00")
                    }
                }
            }
            finally {
                Remove-TestWorkingCopy -Path $testPath
            }
        }
    }

    AfterAll {
        if ($null -ne $script:SfdOldTemp) { $env:TEMP = $script:SfdOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}

Describe "integration.steps.sync-file_dates.timezone" {
    BeforeAll {
        try {
        $script:TzTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:TzOldTemp = $env:TEMP; $env:TEMP = $script:TzTempWork
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -ErrorAction Stop
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))

        function script:New-TzSyncContext {
            param(
                [string]$Prefix,
                [string]$FileName,
                [string]$BatchName,
                [string]$FileType,
                [hashtable]$OriginalMeta,
                [string]$MetaDate = $null
            )
            $tmp = Join-Path $env:TEMP ("sync_tz_${Prefix}_{0}" -f ([guid]::NewGuid().ToString()))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $file = Join-Path $tmp $FileName
            New-Item -Path $file -ItemType File -Force | Out-Null
            $batch = Join-Path $env:TEMP $BatchName
            $abs = (Resolve-Path -LiteralPath $file).Path
            $fileRec = [PSCustomObject]@{
                id = [guid]::NewGuid().ToString(); folder = $tmp; resolvedPath = $abs
                fileType = $FileType; fileSizeInKb = 0; originalFileDate = (Get-Date)
                metaDate = $MetaDate; originalMeta = $OriginalMeta
                updatedMeta = $null; status = 'pending'
            }
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToString('o')
                sourcePath    = $tmp
                description   = $null
                settings      = [PSCustomObject]@{}
                logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @($fileRec)
                })
            }
            $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $batch -Encoding UTF8 -Force
            return [PSCustomObject]@{ TmpDir = $tmp; FilePath = $file; BatchPath = $batch }
        }

        function script:Remove-TzSyncContext ([PSCustomObject]$Ctx) {
            if ($Ctx.TmpDir -and (Test-Path $Ctx.TmpDir)) { Remove-Item -LiteralPath $Ctx.TmpDir -Recurse -Force -ErrorAction SilentlyContinue }
            if ($Ctx.BatchPath -and (Test-Path $Ctx.BatchPath)) { Remove-Item -LiteralPath $Ctx.BatchPath -Force -ErrorAction SilentlyContinue }
        }

        function script:Resolve-TimezoneOffset ([datetime]$Parsed, [string]$Offset) {
            if ($Offset -match '^([+-])(\d{2}):(\d{2})$') {
                $sign = if ($Matches[1] -eq '+') { 1 } else { -1 }
                $offsetSpan = [TimeSpan]::new(0, $sign * [int]$Matches[2], $sign * [int]$Matches[3], 0)
                return $Parsed - $offsetSpan
            }
            return $Parsed
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It "Applies parsed timezone-offset dates to file timestamps when batch JSON provided" {
        $ctx = script:New-TzSyncContext -Prefix 'test' -FileName 'tz_test_file.mov' -BatchName 'sync_file_dates_tz.json' `
            -FileType 'video' -MetaDate '2020-10-07T01:48:19-05:00' `
            -OriginalMeta @{ MediaCreateDate = '2020-10-07T01:48:19-05:00' }
        try {
            InModuleScope MediaProcessing -ArgumentList $ctx { param($c) Sync-FileDates -BasePath $c.TmpDir -BatchJsonPath $c.BatchPath -Verbose }
            $expected = (ConvertFrom-ExifDateString -DateString '2020-10-07T01:48:19-05:00' -Fallback $null).ToLocalTime()
            $fileTime = (Get-Item -LiteralPath $ctx.FilePath).CreationTime
            $fileTime.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be ($expected.ToString('yyyy-MM-dd HH:mm:ss'))
        }
        finally { script:Remove-TzSyncContext $ctx }
    }

    It "Handles HEIC SubSecDateTimeOriginal plus OffsetTime when syncing" {
        $ctx = script:New-TzSyncContext -Prefix 'heic' -FileName 'tz_test_file.HEIC' -BatchName 'sync_file_dates_tz_heic.json' `
            -FileType 'image' `
            -OriginalMeta @{ SubSecDateTimeOriginal = '"2020-10-07 01:48:19"'; OffsetTime = '-05:00' }
        try {
            InModuleScope MediaProcessing -ArgumentList $ctx { param($c) Sync-FileDates -BasePath $c.TmpDir -BatchJsonPath $c.BatchPath -Verbose }
            $parsed = ConvertFrom-ExifDateString -DateString '2020-10-07 01:48:19' -Fallback $null
            $expected = script:Resolve-TimezoneOffset -Parsed $parsed -Offset '-05:00'
            $fileTime = (Get-Item -LiteralPath $ctx.FilePath).CreationTime
            $fileTime.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be ($expected.ToString('yyyy-MM-dd HH:mm:ss'))
        }
        finally { script:Remove-TzSyncContext $ctx }
    }

    It "Handles JPEG SubSecDateTimeOriginal plus OffsetTime when syncing" {
        $ctx = script:New-TzSyncContext -Prefix 'jpg' -FileName 'tz_test_file.jpg' -BatchName 'sync_file_dates_tz_jpg.json' `
            -FileType 'image' `
            -OriginalMeta @{ SubSecDateTimeOriginal = '"2020-12-25 13:14:15"'; OffsetTime = '+03:00' }
        try {
            InModuleScope MediaProcessing -ArgumentList $ctx { param($c) Sync-FileDates -BasePath $c.TmpDir -BatchJsonPath $c.BatchPath -Verbose }
            $parsed = ConvertFrom-ExifDateString -DateString '2020-12-25 13:14:15' -Fallback $null
            $expected = script:Resolve-TimezoneOffset -Parsed $parsed -Offset '+03:00'
            $fileTime = (Get-Item -LiteralPath $ctx.FilePath).CreationTime
            $fileTime.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be ($expected.ToString('yyyy-MM-dd HH:mm:ss'))
        }
        finally { script:Remove-TzSyncContext $ctx }
    }

    It "Handles MOV TrackCreateDate when syncing" {
        $ctx = script:New-TzSyncContext -Prefix 'mov' -FileName 'tz_test_file.mov' -BatchName 'sync_file_dates_tz_mov.json' `
            -FileType 'video' `
            -OriginalMeta @{ TrackCreateDate = '2020-01-02 03:04:05' }
        try {
            InModuleScope MediaProcessing -ArgumentList $ctx { param($c) Sync-FileDates -BasePath $c.TmpDir -BatchJsonPath $c.BatchPath -Verbose }
            $expected = Get-BestExifDate -Rec @{ TrackCreateDate = '2020-01-02 03:04:05' } -ExtLower 'mov'
            $expected = script:Ensure-DateLocal $expected
            $fileTime = (Get-Item -LiteralPath $ctx.FilePath).CreationTime
            $fileTime.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be ($expected.ToString('yyyy-MM-dd HH:mm:ss'))
        }
        finally { script:Remove-TzSyncContext $ctx }
    }

    AfterAll {
        if ($null -ne $script:TzOldTemp) { $env:TEMP = $script:TzOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}
BeforeAll {
    try {
    . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
    Import-Module (Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1") -DisableNameChecking -Force
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

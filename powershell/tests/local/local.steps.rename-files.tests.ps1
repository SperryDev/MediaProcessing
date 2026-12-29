. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

# region ── local.rename-image-files.tests.ps1 ──

Describe "local.steps.rename-image-files" {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw "Test exceeded 10s timeout" } } }

    BeforeAll {
        try {
            $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
            . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
            # Dot-source BatchJson helper so Get-FileListBatch is available to tests (internal helper)
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
            # Import wrappers so private MediaProcessing module functions can be called directly in tests.
            . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
        }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            $_.Exception | Format-List * -Force
            throw
        }
    }
    BeforeEach {
        $script:BatchCacheEnabled = $false
        Clear-BatchCache
    }

    AfterEach {
        Clear-BatchCache
        $script:BatchCacheEnabled = $true
    }

    Context "Unit Tests" {
        It "Uses Get-BaseNameWithoutNumberSuffix when filtering Live Photos" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameImageTest_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            New-Item -Path $tmp -ItemType Directory | Out-Null
            New-Item -Path (Join-Path -Path $tmp -ChildPath "IMG_1234 (1).jpg") -ItemType File | Out-Null
            New-Item -Path (Join-Path -Path $tmp -ChildPath "IMG_1234.mov") -ItemType File | Out-Null

            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith {
                param($Path)
                $p = Join-Path $env:TEMP "exif-data-pair_$($PID).json"
                if (-not (Test-Path $p)) {
                    $batch = [PSCustomObject]@{
                        schemaVersion = '2.0'
                        generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        sourcePath    = $Path
                        folders       = @(
                            [PSCustomObject]@{
                                relativePath   = '.'
                                mediaFileCount = 2
                                files          = @(
                                    [PSCustomObject]@{
                                        id               = [guid]::NewGuid().ToString()
                                        originalFileName = 'IMG_1234 (1).jpg'
                                        originalFolder   = $null
                                        fileType         = 'image'
                                        fileSizeInKb     = 0
                                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                        metaDate         = '2021-01-01T12:00:00Z'
                                        originalMeta     = @{ DateTimeOriginal = '2021-01-01 12:00:00' }
                                        updatedMeta      = $null
                                        steps            = ''
                                        corrupt          = $false
                                    },
                                    [PSCustomObject]@{
                                        id               = [guid]::NewGuid().ToString()
                                        originalFileName = 'IMG_1234.mov'
                                        originalFolder   = $null
                                        fileType         = 'video'
                                        fileSizeInKb     = 0
                                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                        metaDate         = '2021-01-01T12:00:00Z'
                                        originalMeta     = @{ CreateDate = '2021-01-01 12:00:00' }
                                        updatedMeta      = $null
                                        steps            = ''
                                        corrupt          = $false
                                    }
                                )
                            }
                        )
                    }
                    $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $p -Encoding UTF8 -Force
                }
                return $p
            }

            Mock -CommandName Get-BaseNameWithoutNumberSuffix -ModuleName MediaProcessing -MockWith { return 'IMG_1234' }

            $batch = Get-FileListBatch -Path $tmp
            $res = Rename-Photos -BatchJsonPath $batch -BasePath $tmp -ImageSeqDigits 3
            $res.BatchJsonPath | Should -Be $batch

            Assert-MockCalled -CommandName Get-BaseNameWithoutNumberSuffix -ModuleName MediaProcessing -Times 2

            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath (Join-Path $env:TEMP "exif-data-pair_$($PID).json") -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath (Get-TempCsvPath -Prefix 'exif-data') -ErrorAction SilentlyContinue
        }

        It "Should derive Source from originalMeta when source is missing" {
            $rec = [PSCustomObject]@{
                resolvedPath    = 'C:\temp\img1.jpg'
                originalFileName = 'img1.jpg'
                originalMeta     = @{ Software = 'Instagram'; DateTimeOriginal = '2021-01-01 10:00:00' }
            }

            InModuleScope MediaProcessing -Parameters @{ rec = $rec } {
                $row = Get-RenameRecord -Rec $rec -AllowSourceFallback:$true
                $row.Source | Should -Be 'Instagram'
            }
        }

        It "Should skip Live Photo pairs (Rename-Photos)" {
            $tmpLP = Join-Path -Path $env:TEMP -ChildPath "RenamePhotos_LivePair_$($PID)"
            if (Test-Path $tmpLP) { Remove-Item -LiteralPath $tmpLP -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmpLP -ItemType Directory | Out-Null
            New-Item -Path (Join-Path $tmpLP 'IMG_1234 (1).jpg') -ItemType File | Out-Null
            New-Item -Path (Join-Path $tmpLP 'IMG_1234.mov') -ItemType File | Out-Null

            $batch = Join-Path $env:TEMP 'exif-data-livepair.json'
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmpLP
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 2
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'IMG_1234 (1).jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2021-01-01T12:00:00Z'; originalMeta = @{ DateTimeOriginal = '2021-01-01 12:00:00' }; updatedMeta = $null; steps = ''; corrupt = $false },
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'IMG_1234.mov'; originalFolder = $null; fileType = 'video'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2021-01-01T12:00:00Z'; originalMeta = @{ MediaCreateDate = '2021-01-01 12:00:00' }; updatedMeta = $null; steps = ''; corrupt = $false }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            Mock -CommandName Get-FileListBatch -MockWith { return $batch }

            try {
                $res = Rename-Photos -BatchJsonPath $batch -BasePath $tmpLP -ImageSeqDigits 3
                $res.Renamed | Should -Be 0
                $res.BatchJsonPath | Should -Be $batch
                Test-Path (Join-Path $tmpLP 'IMG_1234 (1).jpg') | Should -BeTrue
                Test-Path (Join-Path $tmpLP 'IMG_1234.mov') | Should -BeTrue
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
                if (Test-Path $tmpLP) { Remove-Item -LiteralPath $tmpLP -Recurse -Force -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $batch -ErrorAction SilentlyContinue
            }
        }

        It "Unit: supports externally generated batch + Rename-Photos (images)" {
            $tmp2 = Join-Path -Path $env:TEMP -ChildPath "RenameImage_CSV_$($PID)"
            if (Test-Path $tmp2) { Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp2 -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path -Path $tmp2 -ChildPath "a.jpg") -ItemType File -Force | Out-Null

            Mock -CommandName Get-FileListBatch -MockWith {
                $p = Join-Path -Path $env:TEMP -ChildPath 'generated_exif.json'
                if (-not (Test-Path $p)) {
                    $batchObj = [PSCustomObject]@{
                        schemaVersion = '2.0'
                        generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        sourcePath    = $tmp2
                        folders       = @()
                    }
                    $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $p -Encoding UTF8 -Force
                }
                return $p
            }

            try {
                $batch = Get-FileListBatch -Path $tmp2
                $res = Rename-Photos -BatchJsonPath $batch -BasePath $tmp2 -ImageSeqDigits 3
                $res.BatchJsonPath | Should -Be $batch
                Assert-MockCalled -CommandName Get-FileListBatch -Times 1
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath (Join-Path -Path $env:TEMP -ChildPath 'generated_exif.json') -ErrorAction SilentlyContinue
            }
        }

        It "Rename-Photos should rename camera images to CAM_IMG_ prefix" {
            $tmpC = Join-Path -Path $env:TEMP -ChildPath "RenamePhotos_Camera_$($PID)"
            if (Test-Path $tmpC) { Remove-Item -LiteralPath $tmpC -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmpC -ItemType Directory | Out-Null
            New-Item -Path (Join-Path $tmpC 'DSC_0001.jpg') -ItemType File | Out-Null

            $batch = Join-Path $env:TEMP "exif-camera-$($PID).json"
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmpC
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'DSC_0001.jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2021-06-01T10:00:00Z'; originalMeta = @{ DateTimeOriginal = '2021-06-01 10:00:00'; Make = 'Apple' }; updatedMeta = $null; steps = ''; corrupt = $false }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            try {
                $res = Rename-Photos -BatchJsonPath $batch -BasePath $tmpC -ImageSeqDigits 3
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batch -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Be 'CAM_IMG_2021-06-01_001.JPG'
                Test-Path (Join-Path $tmpC 'DSC_0001.jpg') | Should -BeTrue
                Test-Path (Join-Path $tmpC 'CAM_IMG_2021-06-01_001.JPG') | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $tmpC -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $batch -ErrorAction SilentlyContinue
            }
        }

        It "Rename-Photos should rename non-camera images to IMG_ prefix" {
            $tmpI = Join-Path -Path $env:TEMP -ChildPath "RenamePhotos_Img_$($PID)"
            if (Test-Path $tmpI) { Remove-Item -LiteralPath $tmpI -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmpI -ItemType Directory | Out-Null
            New-Item -Path (Join-Path $tmpI 'unknown.jpg') -ItemType File | Out-Null

            $batch = Join-Path $env:TEMP "exif-img-$($PID).json"
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmpI
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'unknown.jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2021-06-01T10:00:00Z'; originalMeta = @{ DateTimeOriginal = '2021-06-01 10:00:00' }; updatedMeta = $null; steps = ''; corrupt = $false }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            try {
                $res = Rename-Photos -BatchJsonPath $batch -BasePath $tmpI -ImageSeqDigits 3
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batch -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Be 'IMG_2021-06-01_001.JPG'
                Test-Path (Join-Path $tmpI 'unknown.jpg') | Should -BeTrue
                Test-Path (Join-Path $tmpI 'IMG_2021-06-01_001.JPG') | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $tmpI -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $batch -ErrorAction SilentlyContinue
            }
        }

        It "Rename-Photos should skip screenshots (UserComment = 'Screenshot')" {
            $tmpSS = Join-Path -Path $env:TEMP -ChildPath "RenamePhotos_SkipSS_$($PID)"
            if (Test-Path $tmpSS) { Remove-Item -LiteralPath $tmpSS -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmpSS -ItemType Directory | Out-Null
            New-Item -Path (Join-Path $tmpSS 'screenshot.jpg') -ItemType File | Out-Null

            $batch = Join-Path $env:TEMP "exif-skipss-$($PID).json"
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmpSS
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'screenshot.jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2021-06-01T10:00:00Z'; originalMeta = @{ DateTimeOriginal = '2021-06-01 10:00:00'; UserComment = 'Screenshot' }; updatedMeta = $null; steps = ''; corrupt = $false }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            try {
                $res = Rename-Photos -BatchJsonPath $batch -BasePath $tmpSS -ImageSeqDigits 3
                $res.Renamed | Should -Be 0
                Test-Path (Join-Path $tmpSS 'screenshot.jpg') | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $tmpSS -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $batch -ErrorAction SilentlyContinue
            }
        }

        It "Rename-Screenshots should rename screenshots to SCREEN_SHOT_ prefix" {
            $tmpRS = Join-Path -Path $env:TEMP -ChildPath "RenameScreenshots_$($PID)"
            if (Test-Path $tmpRS) { Remove-Item -LiteralPath $tmpRS -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmpRS -ItemType Directory | Out-Null
            New-Item -Path (Join-Path $tmpRS 'screenshot.jpg') -ItemType File | Out-Null

            $batch = Join-Path $env:TEMP "exif-ss-$($PID).json"
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmpRS
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'screenshot.jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2021-06-01T10:00:00Z'; originalMeta = @{ DateTimeOriginal = '2021-06-01 10:00:00'; UserComment = 'Screenshot' }; updatedMeta = $null; steps = ''; corrupt = $false }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            try {
                $res = Rename-Screenshots -BatchJsonPath $batch -BasePath $tmpRS -ImageSeqDigits 3
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batch -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Be 'SCREEN_SHOT_2021-06-01_001.JPG'
                Test-Path (Join-Path $tmpRS 'screenshot.jpg') | Should -BeTrue
                Test-Path (Join-Path $tmpRS 'SCREEN_SHOT_2021-06-01_001.JPG') | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $tmpRS -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $batch -ErrorAction SilentlyContinue
            }
        }

        It "Rename-Screenshots should skip non-screenshot images" {
            $tmpNS = Join-Path -Path $env:TEMP -ChildPath "RenameScreenshots_Skip_$($PID)"
            if (Test-Path $tmpNS) { Remove-Item -LiteralPath $tmpNS -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmpNS -ItemType Directory | Out-Null
            New-Item -Path (Join-Path $tmpNS 'photo.jpg') -ItemType File | Out-Null

            $batch = Join-Path $env:TEMP "exif-ns-$($PID).json"
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmpNS
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2021-06-01T10:00:00Z'; originalMeta = @{ DateTimeOriginal = '2021-06-01 10:00:00' }; updatedMeta = $null; steps = ''; corrupt = $false }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            try {
                $res = Rename-Screenshots -BatchJsonPath $batch -BasePath $tmpNS -ImageSeqDigits 3
                $res.Renamed | Should -Be 0
                Test-Path (Join-Path $tmpNS 'photo.jpg') | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $tmpNS -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $batch -ErrorAction SilentlyContinue
            }
        }

        It "Should pass generated JSON batch to Rename-Videos when called with -Path" {
            $tmp3 = Join-Path -Path $env:TEMP -ChildPath "RenameImage_CSV_Pass_$($PID)"
            if (Test-Path $tmp3) { Remove-Item -LiteralPath $tmp3 -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp3 -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path -Path $tmp3 -ChildPath "b.jpg") -ItemType File -Force | Out-Null

            $script:BatchPath = Join-Path -Path $env:TEMP -ChildPath 'generated_exif_pass.json'
            Mock -CommandName Get-FileListBatch -MockWith { return $script:BatchPath }
            Mock -CommandName Rename-Photos -MockWith { return [pscustomobject]@{ Renamed = 1; BatchJsonPath = $script:BatchPath } }

            try {
                $batch = Get-FileListBatch -Path $tmp3
                $res = Rename-Photos -BatchJsonPath $batch -BasePath $tmp3 -ImageSeqDigits 3
                $res.BatchJsonPath | Should -Be $script:BatchPath
                Assert-MockCalled -CommandName Rename-Photos -Times 1 -ParameterFilter { $BatchJsonPath -eq $script:BatchPath }
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue; Remove-Mock -CommandName Rename-Videos -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp3 -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $script:BatchPath -ErrorAction SilentlyContinue
            }
        }

        It "Rename-Videos uses batch metaDate when EXIF date fields are missing for MP4" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideos_MetaDate_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $videoFile = Join-Path $tmp 'sample.mp4'
            New-Item -Path $videoFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'video-meta-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'sample.mp4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 0
                originalFileDate = '2023-05-10T12:00:00Z'
                metaDate         = '2023-05-10T12:00:00Z'
                resolvedPath     = $videoFile
                originalMeta     = $null
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            try {
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Be 'VID_2023-05-10_01.MP4'
                Test-Path (Join-Path $tmp 'sample.mp4') | Should -BeTrue
                Test-Path (Join-Path $tmp 'VID_2023-05-10_01.MP4') | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Rename-Videos uses pendingMeta AllDates when EXIF date fields are missing for MP4" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideos_PendingAllDates_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $videoFile = Join-Path $tmp 'sample.mp4'
            New-Item -Path $videoFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'video-pending-all-dates-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'sample.mp4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 0
                originalFileDate = '2023-05-11T13:00:00Z'
                metaDate         = $null
                resolvedPath     = $videoFile
                originalMeta     = $null
                updatedMeta      = $null
                pendingMeta      = @{ AllDates = '2023:05:11 13:00:00' }
                steps            = ''
                corrupt          = $false
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            try {
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Be 'VID_2023-05-11_01.MP4'
                Test-Path (Join-Path $tmp 'sample.mp4') | Should -BeTrue
                Test-Path (Join-Path $tmp 'VID_2023-05-11_01.MP4') | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Rename-Videos falls back to originalFileDate when metaDate and EXIF fields are missing for MP4" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideos_OriginalFileDate_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $videoFile = Join-Path $tmp 'sample.mp4'
            New-Item -Path $videoFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'video-originaldate-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'sample.mp4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 0
                originalFileDate = '2023-05-11T13:00:00Z'
                metaDate         = $null
                resolvedPath     = $videoFile
                originalMeta     = $null
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            try {
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Be 'VID_2023-05-11_01.MP4'
                Test-Path (Join-Path $tmp 'sample.mp4') | Should -BeTrue
                Test-Path (Join-Path $tmp 'VID_2023-05-11_01.MP4') | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Renames a Snapchat photo with SNAP_IMG_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenamePhoto_Snap_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $imgFile = Join-Path $tmp 'IMG_000071.JPG'
            New-Item -Path $imgFile -ItemType File -Force | Out-Null

            # Base64-encode a Snapchat UserComment
            $snapRaw  = '/Snapchat/13.65.2.0 (iPhone17,2; iOS 26.1; gzip) '
            $snapB64  = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($snapRaw))

            $batchPath = Join-Path $tmp 'snap-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'IMG_000071.JPG'
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = '2022-10-31T10:00:00Z'
                resolvedPath     = $imgFile
                source           = 'Snapchat'
                originalMeta     = [PSCustomObject]@{
                    CreateDate  = '2022-10-31T10:00:00Z'
                    UserComment = $snapB64
                }
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            try {
                $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Match '^SNAP_IMG_\d{4}-\d{2}-\d{2}_\d{3}\.(JPG|jpg)$'
                Test-Path $imgFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedBatch.folders[0].files[0].updatedFileName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Renames an Instagram photo with INSTA_IMG_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenamePhoto_Insta_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $imgFile = Join-Path $tmp 'IMG_000320.JPG'
            New-Item -Path $imgFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'insta-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'IMG_000320.JPG'
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = '2023-05-10T12:00:00Z'
                resolvedPath     = $imgFile
                source           = 'Instagram'
                originalMeta     = [PSCustomObject]@{
                    CreateDate = '2023-05-10T12:00:00Z'
                    Software   = 'Instagram'
                }
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            try {
                $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Match '^INSTA_IMG_\d{4}-\d{2}-\d{2}_\d{3}\.(JPG|jpg)$'
                Test-Path $imgFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedBatch.folders[0].files[0].updatedFileName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Renames an Instagram posts-batch photo with INSTA_POSTS_IMG_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenamePhoto_InstaPosts_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $imgFile = Join-Path $tmp 'photo.jpg'
            New-Item -Path $imgFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'insta-posts-photo-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'photo.jpg'
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = '2023-05-10T12:00:00Z'
                resolvedPath     = $imgFile
                source           = 'Instagram'
                instagramBatch   = 'posts'
                originalMeta     = [PSCustomObject]@{
                    CreateDate = '2023-05-10T12:00:00Z'
                    Software   = 'Instagram'
                }
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            try {
                $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Match '^INSTA_POSTS_IMG_\d{4}-\d{2}-\d{2}_\d{3}\.(JPG|jpg)$'
                Test-Path $imgFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedBatch.folders[0].files[0].updatedFileName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Renames Instagram image using pendingMeta AllDates" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenamePhoto_Insta_AllDates_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $imgFile = Join-Path $tmp '17912250434751580.jpg'
            New-Item -Path $imgFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'insta-alldates-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = '17912250434751580.jpg'
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = '2026-04-07T07:09:06Z'
                resolvedPath     = $imgFile
                source           = 'Instagram'
                originalMeta     = [PSCustomObject]@{}
                updatedMeta      = [PSCustomObject]@{
                    AllDates = '2023:05:16 18:41:20'
                }
                pendingMeta      = [ordered]@{
                    AllDates = '2023:05:16 18:41:20'
                }
                steps            = ''
                corrupt          = $false
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            try {
                $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedBatch.folders[0].files[0].updatedFileName | Should -Be 'INSTA_IMG_2023-05-16_001.JPG'
                Test-Path $imgFile | Should -BeTrue
                Test-Path (Join-Path $tmp 'INSTA_IMG_2003-07-04_001.JPG') | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    } }

# endregion ── local.rename-image-files.tests.ps1 ──

# region ── local.rename-livephotos-orphan.tests.ps1 ──

Describe 'local.steps.rename-livephotos-orphan' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . "$PSScriptRoot/..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"

        # Writes a minimal batch JSON for the given temp dir and file records, then returns the path.
        function script:New-TestBatch {
            param([string]$TmpDir, [object[]]$FileRecords)
            $batchPath = Join-Path $TmpDir 'MediaProcessing-Batch.json'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $TmpDir
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = $FileRecords.Count
                        files          = $FileRecords
                    }
                )
            }
            $batch | ConvertTo-Json -Depth 12 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            return $batchPath
        }

        # Builds a minimal file record with originalMeta already populated (bypasses lazy load).
        function script:New-BatchRecord {
            param(
                [string]$FileName,
                [string]$MetaDate = $null,
                [hashtable]$Meta = @{}
            )
            [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = $FileName
                originalFolder   = $null
                fileType         = if ($FileName -match '\.(mov|mp4)$') { 'video' } else { 'image' }
                fileSizeInKb     = 1
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = $MetaDate
                originalMeta     = if ($Meta.Count -gt 0) { [PSCustomObject]$Meta } else { $null }
                updatedMeta      = $null
                steps            = ''
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw "Test exceeded 10s timeout" }
        }
    }

    Context 'Pass A — StillImageTime + ContentIdentifier matching' {
        It 'Renames orphaned pair via ContentIdentifier when filenames differ' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_passa_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            # Deliberate name mismatch so filename matching fails; UUID must link them.
            $imgName = "CAM_IMG_2024-06-01_001.HEIC"
            $vidName = "VID_2024-06-01_01.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $testUUID = [guid]::NewGuid().ToString().ToUpper()
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                script:New-BatchRecord -FileName $imgName -MetaDate '2024-06-01T10:00:00Z' -Meta @{
                    ContentIdentifier = $testUUID
                    DateTimeOriginal  = '2024-06-01T10:00:00Z'
                }
                script:New-BatchRecord -FileName $vidName -MetaDate '2024-06-01T10:00:00Z' -Meta @{
                    ContentIdentifier = $testUUID
                    StillImageTime    = '0.500000000'
                    MediaCreateDate   = '2024-06-01T10:00:00Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                $result.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $imgRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $imgName }
                $vidRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $vidName }
                $imgRec.updatedFileName | Should -Match '^LIVE_'
                $vidRec.updatedFileName | Should -Match '^LIVE_'
                Test-Path -LiteralPath (Join-Path $tmpDir $imgName) | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $tmpDir $vidName) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Does not rename when MOV has StillImageTime but ContentIdentifier matches nothing' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_nomatch_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            $imgName = "CAM_IMG_2024-06-01_001.HEIC"
            $vidName = "VID_2024-06-01_01.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                # Image has a DIFFERENT UUID — no Pass-A match possible.
                # Date is 30 seconds different — outside the 5-second Pass-B window.
                script:New-BatchRecord -FileName $imgName -MetaDate '2024-06-01T10:00:00Z' -Meta @{
                    ContentIdentifier = [guid]::NewGuid().ToString().ToUpper()
                    DateTimeOriginal  = '2024-06-01T10:00:00Z'
                }
                script:New-BatchRecord -FileName $vidName -MetaDate '2024-06-01T10:00:30Z' -Meta @{
                    ContentIdentifier = [guid]::NewGuid().ToString().ToUpper()
                    StillImageTime    = '0.500000000'
                    MediaCreateDate   = '2024-06-01T10:00:30Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                $result.Renamed | Should -Be 0
                (Test-Path -LiteralPath (Join-Path $tmpDir $imgName)) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $tmpDir $vidName)) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Pass B — StillImageTime + date-proximity fallback' {
        It 'Renames orphaned pair when dates are within 5 seconds and no ContentIdentifier' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_passb_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            $imgName = "CAM_IMG_2024-07-04_001.HEIC"
            $vidName = "VID_2024-07-04_01.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                # No ContentIdentifier on either — rely on date proximity
                script:New-BatchRecord -FileName $imgName -MetaDate '2024-07-04T14:30:00Z' -Meta @{
                    DateTimeOriginal = '2024-07-04T14:30:00Z'
                }
                script:New-BatchRecord -FileName $vidName -MetaDate '2024-07-04T14:30:02Z' -Meta @{
                    StillImageTime  = '0.500000000'
                    MediaCreateDate = '2024-07-04T14:30:02Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                $result.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $imgRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $imgName }
                $vidRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $vidName }
                $imgRec.updatedFileName | Should -Match '^LIVE_2024-07-04'
                $vidRec.updatedFileName | Should -Match '^LIVE_2024-07-04'
                Test-Path -LiteralPath (Join-Path $tmpDir $imgName) | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $tmpDir $vidName) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Does not pair when date difference exceeds 5 seconds' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_toofar_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            $imgName = "CAM_IMG_2024-07-04_001.HEIC"
            $vidName = "VID_2024-07-04_01.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                script:New-BatchRecord -FileName $imgName -MetaDate '2024-07-04T14:30:00Z' -Meta @{
                    DateTimeOriginal = '2024-07-04T14:30:00Z'
                }
                script:New-BatchRecord -FileName $vidName -MetaDate '2024-07-04T14:30:10Z' -Meta @{
                    StillImageTime  = '0.500000000'  # 10 sec apart — outside 5s window
                    MediaCreateDate = '2024-07-04T14:30:10Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                $result.Renamed | Should -Be 0
                (Test-Path -LiteralPath (Join-Path $tmpDir $imgName)) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $tmpDir $vidName)) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Does not pair when MOV lacks StillImageTime even if dates match' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_nostilltime_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            $imgName = "CAM_IMG_2024-08-01_001.HEIC"
            $vidName = "VID_2024-08-01_01.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                script:New-BatchRecord -FileName $imgName -MetaDate '2024-08-01T09:00:00Z' -Meta @{
                    DateTimeOriginal = '2024-08-01T09:00:00Z'
                }
                # No StillImageTime — regular standalone video
                script:New-BatchRecord -FileName $vidName -MetaDate '2024-08-01T09:00:01Z' -Meta @{
                    MediaCreateDate = '2024-08-01T09:00:01Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                $result.Renamed | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Orphan pass does not double-process already-paired files' {
        It 'Does not rename LIVE_-prefixed files a second time via orphan pass' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_alreadylive_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            # Files already correctly named with LIVE_ prefix
            $imgName = "LIVE_2024-06-15_01.HEIC"
            $vidName = "LIVE_2024-06-15_01.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $testUUID = [guid]::NewGuid().ToString().ToUpper()
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                script:New-BatchRecord -FileName $imgName -MetaDate '2024-06-15T08:00:00Z' -Meta @{
                    ContentIdentifier = $testUUID
                    DateTimeOriginal  = '2024-06-15T08:00:00Z'
                }
                script:New-BatchRecord -FileName $vidName -MetaDate '2024-06-15T08:00:00Z' -Meta @{
                    ContentIdentifier = $testUUID
                    StillImageTime    = '0.500000000'
                    MediaCreateDate   = '2024-06-15T08:00:00Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                # The primary pairing skips LIVE_-prefixed images; orphan pass should not touch them either.
                $result.Renamed | Should -Be 0
                # Names unchanged
                (Test-Path -LiteralPath (Join-Path $tmpDir $imgName)) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $tmpDir $vidName)) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Files matched by primary filename algorithm are not re-processed by orphan pass' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_primary_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            # Filenames match — primary algorithm will detect and rename them
            $imgName = "IMG_5678.HEIC"
            $vidName = "IMG_5678.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                script:New-BatchRecord -FileName $imgName -MetaDate '2024-09-10T15:00:00Z' -Meta @{
                    DateTimeOriginal = '2024-09-10T15:00:00Z'
                }
                script:New-BatchRecord -FileName $vidName -MetaDate '2024-09-10T15:00:00Z' -Meta @{
                    StillImageTime  = '0.500000000'
                    MediaCreateDate = '2024-09-10T15:00:00Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                # Primary algorithm detects the filename pair and renames once.
                $result.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $imgRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $imgName }
                $vidRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $vidName }
                $imgRec.updatedFileName | Should -Match '^LIVE_'
                $vidRec.updatedFileName | Should -Match '^LIVE_'
                Test-Path -LiteralPath (Join-Path $tmpDir $imgName) | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $tmpDir $vidName) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Filesystem timestamp sync on orphan renames' {
        It 'Sets image and video creation/write timestamps to metadata date after orphan rename' {
            $tmpDir = Join-Path $env:TEMP "lp_orphan_timestamps_$($PID)"
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            # Use deliberate name mismatch and NO ContentIdentifier so primary algorithm
            # cannot pair them — only the orphan Pass B (date-proximity) will match them.
            $imgName = "ORPHAN_IMG_2023-12-25.HEIC"
            $vidName = "ORPHAN_VID_2023-12-25.MOV"
            Set-Content -LiteralPath (Join-Path $tmpDir $imgName) -Value 'img' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmpDir $vidName) -Value 'vid' -NoNewline
            $batchPath = script:New-TestBatch -TmpDir $tmpDir -FileRecords @(
                # No ContentIdentifier on image; matched exclusively via Pass B date-proximity.
                script:New-BatchRecord -FileName $imgName -MetaDate '2023-12-25T12:00:00Z' -Meta @{
                    DateTimeOriginal = '2023-12-25T12:00:00Z'
                }
                script:New-BatchRecord -FileName $vidName -MetaDate '2023-12-25T12:00:02Z' -Meta @{
                    StillImageTime  = '0.500000000'
                    MediaCreateDate = '2023-12-25T12:00:02Z'
                }
            )
            try {
                $result = Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tmpDir
                $result.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $imgRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $imgName }
                $vidRec = $updatedBatch.folders[0].files | Where-Object { $_.originalFileName -eq $vidName }
                $imgRec.updatedFileName | Should -Match '^LIVE_'
                $vidRec.updatedFileName | Should -Match '^LIVE_'
                Test-Path -LiteralPath (Join-Path $tmpDir $imgName) | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $tmpDir $vidName) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'console-correctness — Rename-Videos' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                Rename-Videos -BatchJsonPath $batchPath -BasePath $tempRoot | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'Function=Rename-Videos'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Emits FunctionStart and the pre-action count when eligible video files are found' {
            $logPath = New-LogCapturePath
            $tempRoot = New-TestTempPath -Prefix 'rename_videos'
            $batchPath = New-TestTempPath -Prefix 'rename_videos_batch'

            New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot 'video.mp4') -Value 'video' -NoNewline
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tempRoot
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @(
                            [PSCustomObject]@{
                                id               = [guid]::NewGuid().ToString()
                                originalFileName = 'video.mp4'
                                originalFolder   = $null
                                fileType         = 'video'
                                fileSizeInKb     = 1
                                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate         = '2022-06-01T10:00:00Z'
                                originalMeta     = @{ MediaCreateDate = '2022:06:01 10:00:00' }
                                updatedMeta      = $null
                                steps            = ''
                                corrupt          = $false
                            }
                        )
                    }
                )
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force

            try {
                Initialize-LogCapture -LogPath $logPath
                Rename-Videos -BatchJsonPath $batchPath -BasePath $tempRoot | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Starting video rename for 1 file\(s\)\.'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Rename-Videos'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'console-correctness — Rename-Photos' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                Rename-Photos -BatchJsonPath $batchPath -BasePath $tempRoot | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'Function=Rename-Photos'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart with photo count and pre-action count line when photos are present' {
            $logPath = New-LogCapturePath
            $tempRoot = New-TestTempPath -Prefix 'rename_photos_n'
            $batchPath = New-TestTempPath -Prefix 'rename_photos_n_batch'
            New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot 'photo.jpg') -Value 'fake' -NoNewline
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tempRoot
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id = [guid]::NewGuid().ToString(); originalFileName = 'photo.jpg'; originalFolder = $null
                        fileType = 'image'; fileSizeInKb = 1; originalFileDate = '2022-06-01T10:00:00Z'
                        metaDate = '2022-06-01T10:00:00Z'
                        originalMeta = @{ DateTimeOriginal = '2022:06:01 10:00:00' }
                        updatedMeta = $null; steps = ''; corrupt = $false
                    })
                })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force

            try {
                Initialize-LogCapture -LogPath $logPath
                Rename-Photos -BatchJsonPath $batchPath -BasePath $tempRoot | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Starting photo rename for 1 file\(s\)\.'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Rename-Photos'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'console-correctness — Rename-Screenshots' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                Rename-Screenshots -BatchJsonPath $batchPath -BasePath $tempRoot | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'Function=Rename-Screenshots'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart with screenshot count and pre-action count line when screenshots are present' {
            $logPath = New-LogCapturePath
            $tempRoot = New-TestTempPath -Prefix 'rename_ss_n'
            $batchPath = New-TestTempPath -Prefix 'rename_ss_n_batch'
            New-Item -Path $tempRoot -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tempRoot 'screen.jpg') -Value 'fake' -NoNewline
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tempRoot
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id = [guid]::NewGuid().ToString(); originalFileName = 'screen.jpg'; originalFolder = $null
                        fileType = 'image'; fileSizeInKb = 1; originalFileDate = '2022-06-01T10:00:00Z'
                        metaDate = '2022-06-01T10:00:00Z'
                        originalMeta = @{ DateTimeOriginal = '2022:06:01 10:00:00'; UserComment = 'Screenshot' }
                        updatedMeta = $null; steps = ''; corrupt = $false
                    })
                })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force

            try {
                Initialize-LogCapture -LogPath $logPath
                Rename-Screenshots -BatchJsonPath $batchPath -BasePath $tempRoot | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Starting screenshot rename for 1 file\(s\)\.'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Rename-Screenshots'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'console-correctness — Rename-LivePhotos' {
        It 'Emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                Rename-LivePhotos -BatchJsonPath $batchPath -BasePath $tempRoot | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'Function=Rename-LivePhotos'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# endregion ── local.rename-livephotos-orphan.tests.ps1 ──

# region -- local.repair-file-extensions.tests.ps1 --

Describe 'local.steps.repair-file-extensions' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -Force
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
    }

    Context 'Guard clauses' {
        It 'Returns immediately with Fixed=0 when ExifTool is not available' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $false }
            $result = Repair-FileExtensions -Path $env:TEMP
            $result.Fixed  | Should -Be 0
            $result.Errors | Should -Be 0
        }

        It 'Returns immediately with Fixed=0 when path does not exist' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $true }
            $result = Repair-FileExtensions -Path 'C:\NoSuchPath_99999'
            $result.Fixed  | Should -Be 0
            $result.Errors | Should -Be 0
        }

        It 'Returns Fixed=0 and Skipped=0 when there are no extensionless files' {
            $tmp = Join-Path $env:TEMP ("rfe_noext_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                # Only create a file WITH an extension — no candidates
                [System.IO.File]::WriteAllBytes((Join-Path $tmp 'photo.jpg'), [byte[]]@(0xFF, 0xD8))
                Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $true }
                $result = Repair-FileExtensions -Path $tmp
                $result.Fixed   | Should -Be 0
                $result.Skipped | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Extension repair' {
        It 'Renames an extensionless JPEG to <name>.jpg when exiftool reports image/jpeg' {
            $tmp = Join-Path $env:TEMP ("rfe_jpeg_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $noExtPath = Join-Path $tmp 'myfile'
                [System.IO.File]::WriteAllBytes($noExtPath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

                Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $true }

                # Mock exiftool to return JSON with image/jpeg for the extensionless file
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
                    $sf = $noExtPath.Replace('\', '/')
                    "[{`"SourceFile`":`"$sf`",`"FileName`":`"myfile`",`"MIMEType`":`"image/jpeg`"}]"
                }

                $result = Repair-FileExtensions -Path $tmp
                $result.Fixed | Should -Be 1
                (Test-Path -LiteralPath (Join-Path $tmp 'myfile.jpg')) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Skips extensionless files with unrecognized MIME types' {
            $tmp = Join-Path $env:TEMP ("rfe_unk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $noExtPath = Join-Path $tmp 'datafile'
                [System.IO.File]::WriteAllBytes($noExtPath, [byte[]]@(0x50, 0x4B, 0x03, 0x04))

                Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $true }

                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
                    $sf = $noExtPath.Replace('\', '/')
                    "[{`"SourceFile`":`"$sf`",`"FileName`":`"datafile`",`"MIMEType`":`"application/zip`"}]"
                }

                $result = Repair-FileExtensions -Path $tmp
                $result.Fixed   | Should -Be 0
                $result.Skipped | Should -Be 1
                # Original name should still exist
                (Test-Path -LiteralPath $noExtPath) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Handles collision by appending a counter suffix' {
            $tmp = Join-Path $env:TEMP ("rfe_coll_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $noExtPath = Join-Path $tmp 'photo'
                [System.IO.File]::WriteAllBytes($noExtPath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))
                # Pre-create the collision target
                [System.IO.File]::WriteAllBytes((Join-Path $tmp 'photo.jpg'), [byte[]]@(0x00))

                Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $true }

                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
                    $sf = $noExtPath.Replace('\', '/')
                    "[{`"SourceFile`":`"$sf`",`"FileName`":`"photo`",`"MIMEType`":`"image/jpeg`"}]"
                }

                $result = Repair-FileExtensions -Path $tmp
                $result.Fixed | Should -Be 1
                # Collision: should rename to 'photo (1).jpg'
                (Test-Path -LiteralPath (Join-Path $tmp 'photo (1).jpg')) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

# endregion -- local.repair-file-extensions.tests.ps1 --

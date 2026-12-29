Describe "integration.steps.rename-video-files" {
    BeforeAll {
        try {
        $script:RvfTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:RvfOldTemp = $env:TEMP; $env:TEMP = $script:RvfTempWork
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        # Ensure BatchJson helpers and common utilities are available to integration tests
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
        function Test-ExifToolAvailable {
            return $null -ne (Get-Command exiftool -ErrorAction SilentlyContinue)
        }
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
        Reset-TestData | Out-Null
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}
    BeforeEach {
        Reset-TestData | Out-Null
    }
    Context "Integration Tests" {

        It "Should rename standalone videos" {
            $exifAvailable = Invoke-OptionalFunction -FunctionName 'Test-ExifToolAvailable'
            if (-not $exifAvailable) {
                if (Get-Command -Name Mock -ErrorAction SilentlyContinue) { Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $true } }
                Mock -CommandName Get-FileListBatch -MockWith {
                    param($Path)
                    $p = Join-Path $env:TEMP 'generated_exif_vid.json'
                    if (-not (Test-Path $p)) {
                        $mov = Get-ChildItem -Path $Path -Filter '*.mov' -File -Recurse | Select-Object -First 1
                        $folderEntries = @()
                        if ($mov) {
                            $relDir = [System.IO.Path]::GetRelativePath($Path, $mov.DirectoryName)
                            $relKey = if ($relDir -and $relDir -ne '.') { $relDir } else { '.' }
                            $rec = [PSCustomObject]@{
                                id               = [guid]::NewGuid().ToString()
                                originalFileName = $mov.Name
                                originalFolder   = if ($relKey -ne '.') { $relKey } else { $null }
                                fileType         = 'video'
                                fileSizeInKb     = ([math]::Round($mov.Length / 1KB))
                                originalFileDate = $mov.LastWriteTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                                metaDate         = '2020-01-01T01:00:00Z'
                                originalMeta     = $null
                                updatedMeta      = $null
                                steps            = ''
                                corrupt          = $false
                            }
                            $folderEntries = @([PSCustomObject]@{ relativePath = $relKey; mediaFileCount = 1; files = @($rec) })
                        }
                        $batch = [PSCustomObject]@{
                            schemaVersion = '2.0'
                            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            sourcePath    = $Path
                            folders       = $folderEntries
                        }
                        $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $p -Encoding UTF8 -Force
                    }
                    return $p
                }
            }
            $sourceData = Join-Path -Path $PSScriptRoot -ChildPath "..\test-data\media"
            if (Test-Path $sourceData) {
                $testPath = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'rename_vid'
                try {
                    $beforeVideos = @(Get-ChildItem -Path $testPath -File -Include *.mp4, *.mov -Recurse)
                    $beforeCount = $beforeVideos.Count
                    Write-Output "DEBUG: beforeCount = $beforeCount"
                    Write-Output "DEBUG: sample before videos: $(@($beforeVideos | Select-Object -First 3 | ForEach-Object { $_.Name }) -join ', ')"

                    $batch = Get-FileListBatch -Path $testPath; $res = Rename-Videos -BatchJsonPath $batch -BasePath $testPath -VideoSeqDigits 2; $res.BatchJsonPath | Should -Be $batch

                    $afterVideos = @(Get-ChildItem -Path $testPath -File -Include *.mp4, *.mov -Recurse)
                    $afterCount = $afterVideos.Count
                    Write-Output "DEBUG: afterCount = $afterCount"
                    Write-Output "DEBUG: sample after videos: $(@($afterVideos | Select-Object -First 3 | ForEach-Object { $_.Name }) -join ', ')"

                    $afterCount | Should -Be $beforeCount

                    $updatedBatch = Get-Content -LiteralPath $batch -Raw | ConvertFrom-Json
                    $renamedVideos = $updatedBatch.folders | ForEach-Object { $_.files } | ForEach-Object { $_ } | Where-Object { $_.PSObject.Properties.Name -contains 'updatedFileName' -and $_.updatedFileName -match '^VID_\d{4}-\d{2}-\d{2}_\d{2}' }
                    Write-Output "DEBUG: renamedVideos count = $($renamedVideos.Count)"

                    $renamedVideos.Count | Should -BeGreaterThan 0
                }
                finally { Remove-TestWorkingCopy -Path $testPath }
            }
        }

        It "Should generate a batch JSON when used with Get-FileListBatch + Rename-Videos (videos)" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_CSV_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path -Path $tmp -ChildPath "a.mov") -ItemType File -Force | Out-Null

            Mock -CommandName Get-FileListBatch -MockWith { $p = (Join-Path -Path $env:TEMP -ChildPath 'generated_exif_vid.json'); if (-not (Test-Path $p)) { $batch = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); sourcePath = $Path; folders = @() }; $batch | ConvertTo-Json -Depth 6 | Out-File -FilePath $p -Encoding UTF8 -Force }; return $p }

            try {
                $batch = Get-FileListBatch -Path $tmp; Rename-Videos -BatchJsonPath $batch -BasePath $tmp -VideoSeqDigits 2
                Assert-MockCalled -CommandName Get-FileListBatch -Times 1
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -Path (Join-Path -Path $env:TEMP -ChildPath 'generated_exif_vid.json') -ErrorAction SilentlyContinue
            }
        }

        It "Should rename a Snapchat video with SNAP_VID_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_Snap_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $vidFile = Join-Path $tmp 'IMG_000195.MP4'
            New-Item -Path $vidFile -ItemType File -Force | Out-Null

            $snapRaw = '/Snapchat/13.65.2.0 (iPhone17,2; iOS 26.1; gzip) '
            $snapB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($snapRaw))

            $batchPath = Join-Path $tmp 'snap-vid-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'IMG_000195.MP4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 1
                originalFileDate = '2022-10-31T10:00:00Z'
                resolvedPath     = $vidFile
                source           = 'Snapchat'
                originalMeta     = [PSCustomObject]@{
                    CreateDate  = '2022-10-31T10:00:00Z'
                    Description = $snapB64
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
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedName = $updatedBatch.folders[0].files[0].updatedFileName
                $updatedName | Should -Match '^SNAP_VID_\d{4}-\d{2}-\d{2}_\d{2}\.(MP4|mp4)$'
                Test-Path $vidFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Should rename an Instagram video with INSTA_VID_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_Insta_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $vidFile = Join-Path $tmp 'IMG_002434.mp4'
            New-Item -Path $vidFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'insta-vid-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'IMG_002434.mp4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 1
                originalFileDate = '2023-05-10T15:00:00Z'
                resolvedPath     = $vidFile
                source           = 'Instagram'
                originalMeta     = [PSCustomObject]@{
                    CreateDate = '2023-05-10T15:00:00Z'
                    VendorID   = 'FFmpeg'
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
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedName = $updatedBatch.folders[0].files[0].updatedFileName
                $updatedName | Should -Match '^INSTA_VID_\d{4}-\d{2}-\d{2}_\d{2}\.(MP4|mp4)$'
                Test-Path $vidFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Should rename an Instagram posts-batch video with INSTA_POSTS_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_InstaPosts_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $vidFile = Join-Path $tmp 'clip.mp4'
            New-Item -Path $vidFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'insta-posts-vid-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'clip.mp4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 1
                originalFileDate = '2023-05-10T15:00:00Z'
                resolvedPath     = $vidFile
                source           = 'Instagram'
                instagramBatch   = 'posts'
                originalMeta     = [PSCustomObject]@{
                    CreateDate = '2023-05-10T15:00:00Z'
                    VendorID   = 'FFmpeg'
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
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedName = $updatedBatch.folders[0].files[0].updatedFileName
                $updatedName | Should -Match '^INSTA_POSTS_VID_\d{4}-\d{2}-\d{2}_\d{2}\.(MP4|mp4)$'
                Test-Path $vidFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Should rename a video with CapCut Software metadata to TIKTOK_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_Exported_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $vidFile = Join-Path $tmp 'export_1667229079411.mov'
            New-Item -Path $vidFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'capcut-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'export_1667229079411.mov'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 1
                originalFileDate = '2022-10-31T22:11:18Z'
                resolvedPath     = $vidFile
                originalMeta     = [PSCustomObject]@{
                    CreateDate = '2022-10-31T22:11:19Z'
                    Software   = [PSCustomObject]@{ publicMode = '1'; TEEditor = '2'; isFastImport = '0'; transType = '2'; te_is_reencode = '1'; source = '1' }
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
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedName = $updatedBatch.folders[0].files[0].updatedFileName
                $updatedName | Should -Match '^TIKTOK_\d{4}-\d{2}-\d{2}_\d{2}\.(MOV|mov|MP4|mp4)$'
                Test-Path $vidFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedName) | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "Should rename a Ring camera video with RING_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_Ring_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $vidFile = Join-Path $tmp 'RingVideo_20231015_093000.mp4'
            New-Item -Path $vidFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'ring-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'RingVideo_20231015_093000.mp4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 1
                originalFileDate = '2023-10-15T09:30:00Z'
                resolvedPath     = $vidFile
                source           = 'Ring'
                originalMeta     = [PSCustomObject]@{
                    CreateDate = '2023-10-15T09:30:00Z'
                    Comment    = '-AMZN'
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
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedName = $updatedBatch.folders[0].files[0].updatedFileName
                $updatedName | Should -Match '^RING_\d{4}-\d{2}-\d{2}_\d{2}\.(MP4|mp4)$'
                Test-Path $vidFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Should rename a screen recording video with SCREEN_REC_ prefix" {
            $tmp = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_SR_$($PID)"
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $vidFile = Join-Path $tmp 'ScreenRecording_06-01-2023 12-00-00_1.mp4'
            New-Item -Path $vidFile -ItemType File -Force | Out-Null

            $batchPath = Join-Path $tmp 'screenrec-batch.json'
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'ScreenRecording_06-01-2023 12-00-00_1.mp4'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 1
                originalFileDate = '2023-06-01T12:00:00Z'
                resolvedPath     = $vidFile
                source           = 'ScreenRecording'
                originalMeta     = [PSCustomObject]@{
                    CreateDate = '2023-06-01T12:00:00Z'
                    Author     = 'ReplayKitRecording'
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
                $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
                $res.Renamed | Should -Be 1
                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedName = $updatedBatch.folders[0].files[0].updatedFileName
                $updatedName | Should -Match '^SCREEN_REC_\d{4}-\d{2}-\d{2}_\d{2}\.(MP4|mp4)$'
                Test-Path $vidFile | Should -BeTrue
                Test-Path (Join-Path $tmp $updatedName) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Should pass generated JSON batch to Rename-Videos when called with -Path" {
            $tmp2 = Join-Path -Path $env:TEMP -ChildPath "RenameVideo_CSV_Pass_$($PID)"
            if (Test-Path $tmp2) { Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp2 -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path -Path $tmp2 -ChildPath "b.mov") -ItemType File -Force | Out-Null

            $script:BatchPath = Join-Path -Path $env:TEMP -ChildPath 'generated_exif_vid_pass.json'
            Mock -CommandName Get-FileListBatch -MockWith { return $script:BatchPath }
            Mock -CommandName Rename-Videos -MockWith { return [pscustomobject]@{ Renamed = 1; Batch = $script:BatchPath } }

            try {
                $batch = Get-FileListBatch -Path $tmp2; Rename-Videos -BatchJsonPath $batch -BasePath $tmp2 -VideoSeqDigits 2
                Assert-MockCalled -CommandName Rename-Videos -Times 1 -ParameterFilter { $BatchJsonPath -eq $script:BatchPath }
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ErrorAction SilentlyContinue; Remove-Mock -CommandName Rename-Videos -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -Path $script:BatchPath -ErrorAction SilentlyContinue
            }
        }

    }

    Context 'Example script wrapper' {
        BeforeEach {
            Reset-TestData | Out-Null
            $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("ex_rename_vid_{0}" -f ([guid]::NewGuid().ToString()))
            New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
            $script:OldTemp = $env:TEMP
            $env:TEMP = $script:TempWork
            $destMedia = Join-Path $script:TempWork 'media'
            New-Item -Path $destMedia -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $PSScriptRoot '..\test-data\media\*') -Destination $destMedia -Recurse -Force

            $batchPath = Join-Path $script:TempWork 'exif-stub.json'
            $folderFiles = [System.Collections.ArrayList]::new()
            $files = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Select-Object -First 6
            foreach ($f in $files) {
                [void]$folderFiles.Add([PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = $f.Name
                    originalFolder   = $null
                    fileType         = if ($f.Extension -match '(?i)\.mov|\.mp4') { 'video' } else { 'image' }
                    fileSizeInKb     = ([math]::Round($f.Length/1KB))
                    originalFileDate = $f.LastWriteTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    metaDate         = '2020-10-07 01:48:19'
                    originalMeta     = $null
                    updatedMeta      = $null
                    steps            = ''
                    corrupt          = $false
                })
            }
            $folderObj = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = $folderFiles.Count; files = $folderFiles }
            $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $destMedia; folders = @($folderObj) }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'exiftool' } -MockWith { return [pscustomobject]@{ Name = 'exiftool' } }
            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return $batchPath }
            Mock -CommandName Rename-Videos -ModuleName MediaProcessing -MockWith { param($BatchJsonPath) return [PSCustomObject]@{ Renamed = 1; BatchJsonPath = $BatchJsonPath } }
            $script:Example = Join-Path $PSScriptRoot '..\examples\Rename-Videos_example.ps1'
        }

        AfterEach {
            if ($script:OldTemp -ne $null) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
            if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                Remove-Mock -CommandName Get-Command -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Rename-Videos -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            }
        }

        It "Should run the rename videos example and call Rename-Videos" {
            $out = & $script:Example -Path (Join-Path $script:TempWork 'media') 2>&1 | Out-String
            Assert-MockCalled -CommandName Rename-Videos -ModuleName MediaProcessing -Times 1
            ($out -match 'Rename result' -or $out -match 'Renamed') | Should -BeTrue -Because 'Example should emit a rename result (mocked)'
        }
    }

    AfterAll {
        if ($null -ne $script:RvfOldTemp) { $env:TEMP = $script:RvfOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}

Describe "integration.steps.rename-livephotos" {
    BeforeAll {
        try {
        $script:RlpTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:RlpOldTemp = $env:TEMP; $env:TEMP = $script:RlpTempWork
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        # Make internal helpers available to these integration tests
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
        Reset-TestData | Out-Null
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context "Rename Live Photo pairs" {
        It "Should identify and rename Live Photo pairs" {
            if (-not (Test-ExifToolAvailable)) { throw "ExifTool not available" }
            $sourceData = Join-Path $PSScriptRoot "..\test-data\media"
            if (-not (Test-Path $sourceData)) { throw "Test data not present" }

            $testPath = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'rename_live'

            $beforeFiles = @(Get-ChildItem -Path $testPath -File -Recurse | Where-Object { $_.Extension -ne '.json' })
            $beforeCount = $beforeFiles.Count

            $heicFiles = @(Get-ChildItem -Path $testPath -Filter "IMG_*.HEIC" -File -Recurse)
            $originalPair = $null

            foreach ($heic in $heicFiles) {
                $baseName = [System.IO.Path]::GetFileNameWithoutExtension($heic.Name)
                $movFile = Get-ChildItem -Path $testPath -Filter "$baseName.MOV" -File -Recurse
                if ($movFile) { $originalPair = @{ ImageName = $heic.Name; VideoName = $movFile.Name; BaseName = $baseName }; break }
            }

            if (-not $originalPair) { throw "No Live Photo pairs found in tests/test-data (use Reset-TestData/New-TestWorkingCopy)" }

            $res = Rename-LivePhotos -Path $testPath

            $afterFiles = @(Get-ChildItem -Path $testPath -File -Recurse | Where-Object { $_.Extension -ne '.json' })
            $afterCount = $afterFiles.Count
            $afterCount | Should -Be $beforeCount
            @(Get-ChildItem -Path $testPath -File -Recurse | Where-Object { $_.Extension -eq '.json' }).Count | Should -BeGreaterThan 0
            (Test-Path (Join-Path $testPath $originalPair.ImageName)) | Should -BeTrue
            (Test-Path (Join-Path $testPath $originalPair.VideoName)) | Should -BeTrue

            $updatedBatch = Get-Content -LiteralPath $res.BatchJsonPath -Raw | ConvertFrom-Json
            $renamedFiles = $updatedBatch.folders | ForEach-Object { $_.files } | ForEach-Object { $_ } | Where-Object { $_.PSObject.Properties.Name -contains 'updatedFileName' -and $_.updatedFileName -match '^LIVE_\d{4}-\d{2}-\d{2}_\d{2}\.' }
            $renamedFiles.Count | Should -BeGreaterThan 0

            $renamedPairs = $renamedFiles | Group-Object -Property updatedFileName | Where-Object { $_.Count -ge 1 }
            $renamedPairs.Count | Should -BeGreaterThan 0

            $renamedFiles | ForEach-Object {
                $_.updatedFileName | Should -Not -BeNullOrEmpty
            }

            Remove-TestWorkingCopy -Path $testPath
        }
    }

    Context "Batch JSON generation via -Path" {
        It "Should generate a batch JSON when called with -Path (Rename-LivePhotos)" {
            $tmp = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("RenameLive_Batch_$($PID)_{0}" -f ([guid]::NewGuid().ToString()))
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path -Path $tmp -ChildPath "a.mov") -ItemType File -Force | Out-Null

            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith {
                param($Path)
                $null = $Path
                $p = (Join-Path -Path $Path -ChildPath 'generated_exif_live.json')
                if (-not (Test-Path $p)) {
                    $fileRec = [PSCustomObject]@{
                        id               = [guid]::NewGuid().ToString()
                        originalFileName = 'a.mov'
                        originalFolder   = $null
                        fileType         = 'video'
                        fileSizeInKb     = 0
                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        metaDate         = '2020-10-07T01:48:19'
                        originalMeta     = @{ DateTimeOriginal = '2020-10-07 01:48:19' }
                        updatedMeta      = $null
                        steps            = ''
                        corrupt          = $false
                    }
                    $folderObj = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($fileRec) }
                    $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $tmp; folders = @($folderObj) }
                    $batchObj | ConvertTo-Json -Depth 8 | Out-File -FilePath $p -Encoding UTF8 -Force
                }
                return $p
            }

            try {
                Rename-LivePhotos -Path $tmp
                Assert-MockCalled -CommandName Get-FileListBatch -ModuleName MediaProcessing -Times 1
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -Path (Join-Path -Path $tmp -ChildPath 'generated_exif_live.json') -ErrorAction SilentlyContinue
            }
        }
    }

    Context "Process pre-built batch JSON via -BatchJsonPath" {
        It "Should accept -BatchJsonPath and process without calling Get-FileListBatch" {
            $tmp2 = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("RenameLive_CsvArg_$($PID)_{0}" -f ([guid]::NewGuid().ToString()))
            if (Test-Path $tmp2) { Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp2 -ItemType Directory -Force | Out-Null

            $base = 'LPC_1000'
            New-Item -Path (Join-Path -Path $tmp2 -ChildPath "$base.HEIC") -ItemType File -Force | Out-Null
            New-Item -Path (Join-Path -Path $tmp2 -ChildPath "$base.MOV") -ItemType File -Force | Out-Null

            $batch = Join-Path -Path $tmp2 -ChildPath 'live_stub.json'
            $file1 = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = "$base.HEIC"; originalFolder = $null; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2020-10-07T01:48:19Z'; originalMeta = @{ DateTimeOriginal = '2020-10-07 01:48:19' }; updatedMeta = $null; steps = ''; corrupt = $false }
            $file2 = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = "$base.MOV"; originalFolder = $null; fileType = 'video'; fileSizeInKb = 0; originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); metaDate = '2020-10-07T01:48:19Z'; originalMeta = @{ DateTimeOriginal = '2020-10-07 01:48:19' }; updatedMeta = $null; steps = ''; corrupt = $false }
            $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); sourcePath = $tmp2; folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 2; files = @($file1, $file2) }) }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { throw 'Get-FileListBatch should not be called when BatchJsonPath provided' }

            try {
                $res = Rename-LivePhotos -BatchJsonPath $batch -BasePath $tmp2
                $res.Renamed | Should -BeGreaterThan 0
            }
            finally {
                if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
                Remove-Item -LiteralPath $tmp2 -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context "Relative SourceFile path resolution" {
        It 'Resolves relative SourceFile paths in batch (works when CWD differs)' {
            $exifAvailable = Invoke-OptionalFunction -FunctionName 'Test-ExifToolAvailable'
            if (-not $exifAvailable) { throw 'ExifTool not available' }

            $testPath = Join-Path $PSScriptRoot '..\test-data\media'
            if (-not (Test-Path $testPath)) { throw 'Test data not present' }

            Reset-TestData -Quiet | Out-Null

            $tmpParent = Join-Path $PSScriptRoot '..\test-data\tmp'
            if (-not (Test-Path $tmpParent)) { New-Item -Path $tmpParent -ItemType Directory -Force | Out-Null }
            $tmp = Join-Path $tmpParent ("RenameLive_Cwd_$($PID)_{0}" -f ([guid]::NewGuid().ToString()))
            if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $tmp 'IMG_1234.HEIC') -ItemType File -Force | Out-Null
            New-Item -Path (Join-Path $tmp 'IMG_1234.MOV') -ItemType File -Force | Out-Null

            $batch = Join-Path $tmp 'rel_live.json'
            $file1 = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'IMG_1234.HEIC'
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = 0
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = '2020-10-07T01:48:19'
                originalMeta     = @{ DateTimeOriginal = '2020-10-07 01:48:19' }
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            }
            $file2 = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'IMG_1234.MOV'
                originalFolder   = $null
                fileType         = 'video'
                fileSizeInKb     = 0
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = '2020-10-07T01:48:19'
                originalMeta     = @{ DateTimeOriginal = '2020-10-07 01:48:19' }
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            }
            $folderObj = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = 2; files = @($file1, $file2) }
            $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $tmp; folders = @($folderObj) }
            $batchObj | ConvertTo-Json -Depth 8 | Out-File -FilePath $batch -Encoding UTF8 -Force

            $cwdTemp = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("cwd_{0}" -f ([guid]::NewGuid().ToString()))
            New-Item -Path $cwdTemp -ItemType Directory -Force | Out-Null
            Push-Location -Path $cwdTemp | Out-Null
            try { $result = Rename-LivePhotos -BatchJsonPath $batch -BasePath $tmp } finally { Pop-Location | Out-Null; Remove-Item -LiteralPath $cwdTemp -Recurse -Force -ErrorAction SilentlyContinue }

            $result.Renamed | Should -BeGreaterThan 0
        }
    }

    Context 'Example script wrapper' {
        BeforeEach {
            Reset-TestData | Out-Null
            $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("ex_rename_live_{0}" -f ([guid]::NewGuid().ToString()))
            New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
            $script:OldTemp = $env:TEMP
            $env:TEMP = $script:TempWork
            $destMedia = Join-Path $script:TempWork 'media'
            New-Item -Path $destMedia -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $PSScriptRoot '..\test-data\media\*') -Destination $destMedia -Recurse -Force

            $batchPath = Join-Path $script:TempWork 'exif-stub.json'
            $folderFiles = [System.Collections.ArrayList]::new()
            $files = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Select-Object -First 6
            foreach ($f in $files) {
                [void]$folderFiles.Add([PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = $f.Name
                    originalFolder   = $null
                    fileType         = if ($f.Extension -match '(?i)\.mov|\.mp4') { 'video' } else { 'image' }
                    fileSizeInKb     = ([math]::Round($f.Length/1KB))
                    originalFileDate = $f.LastWriteTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    metaDate         = '2020-10-07 01:48:19'
                    originalMeta     = $null
                    updatedMeta      = $null
                    steps            = ''
                    corrupt          = $false
                })
            }
            $folderObj = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = $folderFiles.Count; files = $folderFiles }
            $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $destMedia; folders = @($folderObj) }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'exiftool' } -MockWith { return [pscustomobject]@{ Name = 'exiftool' } }
            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return $batchPath }
            Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith { return [PSCustomObject]@{ Renamed = 1 } }

            $script:Example = Join-Path $PSScriptRoot '..\examples\Rename-LivePhotos_example.ps1'
        }

        AfterEach {
            if ($script:OldTemp -ne $null) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
            if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                Remove-Mock -CommandName Get-Command -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            }
        }

        It 'Should run the rename live photos example and call Rename-LivePhotos' {
            $out = & $script:Example -Path (Join-Path $script:TempWork 'media') 2>&1 | Out-String
            Assert-MockCalled -CommandName Rename-LivePhotos -ModuleName MediaProcessing -Times 1

            $debugFile = Join-Path (Join-Path $PSScriptRoot '..\test-data\tmp') 'rename_livephotos_example_debug.txt'
            (Test-Path -LiteralPath $debugFile) | Should -BeTrue -Because 'Example should create its debug output file'
            (Get-Content -Path $debugFile -Raw) | Should -Match 'Renamed' -Because 'Example debug file should include Rename-LivePhotos result'
        }
    }

    AfterAll {
        if ($null -ne $script:RlpOldTemp) { $env:TEMP = $script:RlpOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}
BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

Describe 'integration.steps.rename-screenshots' {
    BeforeAll {
        try {
        $script:RssTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:RssOldTemp = $env:TEMP; $env:TEMP = $script:RssTempWork
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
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

    It 'Renames a screenshot file to the SCREEN_SHOT_<date>_<seq>.<EXT> pattern' {
        $tmp = Join-Path $env:TEMP ("rename_screenshots_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $fileName = 'IMG_0042.JPG'
            $filePath = Join-Path $tmp $fileName
            [System.IO.File]::WriteAllBytes($filePath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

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
                        originalFileName = $fileName
                        originalFolder   = '.'
                        fileType         = 'image'
                        fileSizeInKb     = 1
                        originalFileDate = (Get-Date).ToString('o')
                        metaDate         = '2024:06:15 10:30:00'
                        originalMeta     = [PSCustomObject]@{
                            DateTimeOriginal = '2024:06:15 10:30:00'
                            UserComment      = 'Screenshot'
                        }
                        updatedMeta      = $null
                        steps            = $null
                        corrupt          = $false
                        duplicate        = $false
                        sourcePath       = $tmp
                        resolvedPath     = $filePath
                    })
                })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            # Skip lazy metadata load — batch already has originalMeta
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $false }

            $result = Rename-Screenshots -BatchJsonPath $batchPath
            $result.Renamed | Should -Be 1
            $result.Errors  | Should -Be 0

            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedName = $updatedBatch.folders[0].files[0].updatedFileName
            $updatedName | Should -Match '^SCREEN_SHOT_2024-06-15_\d{3}\.JPG$'
            Test-Path -LiteralPath $filePath | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $tmp $updatedName) | Should -BeFalse
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Skips files that are not screenshots (UserComment != Screenshot)' {
        $tmp = Join-Path $env:TEMP ("rename_screenshots_skip_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $fileName = 'photo.jpg'
            $filePath = Join-Path $tmp $fileName
            [System.IO.File]::WriteAllBytes($filePath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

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
                        originalFileName = $fileName
                        originalFolder   = '.'
                        fileType         = 'image'
                        fileSizeInKb     = 1
                        originalFileDate = (Get-Date).ToString('o')
                        metaDate         = '2024:06:15 10:30:00'
                        originalMeta     = [PSCustomObject]@{ DateTimeOriginal = '2024:06:15 10:30:00' }
                        updatedMeta      = $null
                        steps            = $null
                        corrupt          = $false
                        duplicate        = $false
                        sourcePath       = $tmp
                        resolvedPath     = $filePath
                    })
                })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $false }

            $result = Rename-Screenshots -BatchJsonPath $batchPath
            $result.Renamed | Should -Be 0

            # Original file should still exist unchanged
            Test-Path -LiteralPath $filePath | Should -BeTrue
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    Context 'Example script wrapper' {
        BeforeEach {
            Reset-TestData | Out-Null
            $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("ex_rename_ss_{0}" -f ([guid]::NewGuid().ToString()))
            New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
            $script:OldTemp = $env:TEMP
            $env:TEMP = $script:TempWork
            $destMedia = Join-Path $script:TempWork 'media'
            New-Item -Path $destMedia -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $PSScriptRoot '..\test-data\media\*') -Destination $destMedia -Recurse -Force

            $batchPath = Join-Path $script:TempWork 'exif-stub.json'
            $files = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Select-Object -First 6
            $batchObj = [PSCustomObject]@{ schemaVersion = '1.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $destMedia; files = @() }
            foreach ($f in $files) { $batchObj.files += [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); folder = $f.DirectoryName; fileType = if ($f.Extension -match '(?i)\.mov|\.mp4') { 'video' } else { 'image' }; fileSizeInKb = [math]::Round($f.Length/1KB); originalFileDate = $f.LastWriteTime; metaDate = '2020-10-07 01:48:19'; originalMeta = $null; updatedMeta = $null; status = 'pending' } }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

            Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'exiftool' } -MockWith { return [pscustomobject]@{ Name = 'exiftool' } }
            Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return $batchPath }
            Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith { param($BatchJsonPath, $BasePath, $ImageSeqDigits) $null = $BasePath; $null = $ImageSeqDigits; return [PSCustomObject]@{ Renamed = 2; BatchJsonPath = $BatchJsonPath; BasePath = $BasePath; ImageSeqDigits = $ImageSeqDigits } }

            $script:Example = Join-Path $PSScriptRoot '..\examples\Rename-Screenshots_example.ps1'
        }

        AfterEach {
            if ($script:OldTemp -ne $null) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
            if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
            if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) {
                Remove-Mock -CommandName Get-Command -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue
                Remove-Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -ErrorAction SilentlyContinue
            }
        }

        It "Should run the rename screenshots example and call Rename-Screenshots" {
            $out = & $script:Example -Path (Join-Path $script:TempWork 'media') 2>&1 | Out-String
            Assert-MockCalled -CommandName Rename-Screenshots -ModuleName MediaProcessing -Times 1
            ($out -match 'Rename result' -or $out -match 'Renamed') | Should -BeTrue -Because 'Example should emit a rename result (mocked)'
        }
    }

    AfterAll {
        if ($null -ne $script:RssOldTemp) { $env:TEMP = $script:RssOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}

Describe "example.Rename-Photos.ps1 example" {
    BeforeEach {
        Reset-TestData | Out-Null
        $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ("ex_rename_img_{0}" -f ([guid]::NewGuid().ToString()))
        New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
        $script:OldTemp = $env:TEMP
        $env:TEMP = $script:TempWork
        $destMedia = Join-Path $script:TempWork 'media'
        New-Item -Path $destMedia -ItemType Directory -Force | Out-Null
        Copy-Item -Path (Join-Path $PSScriptRoot "..\test-data\media\*") -Destination $destMedia -Recurse -Force

        $batchPath = Join-Path $script:TempWork 'exif-stub.json'
        $folderFiles = [System.Collections.ArrayList]::new()
        $files = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Select-Object -First 6
        foreach ($f in $files) {
            [void]$folderFiles.Add([PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = $f.Name
                originalFolder   = $null
                fileType         = if ($f.Extension -match '(?i)\.mov|\.mp4') { 'video' } else { 'image' }
                fileSizeInKb     = [math]::Round($f.Length/1KB)
                originalFileDate = $f.LastWriteTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = '2020-10-07 01:48:19'
                originalMeta     = $null
                updatedMeta      = $null
                steps            = ''
                corrupt          = $false
            })
        }
        $folderObj = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = $folderFiles.Count; files = $folderFiles }
        $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $destMedia; folders = @($folderObj) }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

        Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'exiftool' } -MockWith { return [pscustomobject]@{ Name = 'exiftool' } }
        Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { return $batchPath }
        Mock -CommandName Rename-Photos -ModuleName MediaProcessing -MockWith { param($BatchJsonPath, $BasePath, $ImageSeqDigits) $null = $BasePath; $null = $ImageSeqDigits; return [PSCustomObject]@{ Renamed = 2; BatchJsonPath = $BatchJsonPath; BasePath = $BasePath; ImageSeqDigits = $ImageSeqDigits } }

        $script:Example = Join-Path $PSScriptRoot '..\examples\Rename-Photos_example.ps1'
    }

    AfterEach {
        if ($script:OldTemp -ne $null) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
        if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
        if (Get-Command -Name Remove-Mock -ErrorAction SilentlyContinue) { Remove-Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -ErrorAction SilentlyContinue; Remove-Mock -CommandName Rename-Photos -ModuleName MediaProcessing -ErrorAction SilentlyContinue }
    }

    It "Should run the rename images example and call Rename-Photos" {
        $out = & $script:Example -Path (Join-Path $script:TempWork 'media') 2>&1 | Out-String
        Assert-MockCalled -CommandName Rename-Photos -ModuleName MediaProcessing -Times 1

        # Behavior-based assertion: the example prints the Rename result to stdout; prefer checking that the mock was invoked rather than fragile progress text
        ($out -match 'Rename result' -or $out -match 'Renamed') | Should -BeTrue -Because 'Example should emit a rename result (mocked)'
    }
}
BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

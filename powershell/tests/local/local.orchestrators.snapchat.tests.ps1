. "$PSScriptRoot/../helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30
$script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestTempRoot)) {
    New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null
}

Describe 'integration.pipeline.snapchat' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"

        $script:SnapRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\test-data\snap'))
        $script:SnapMemDir = Join-Path $script:SnapRoot 'memories'
        $script:SnapChatDir = Join-Path $script:SnapRoot 'chat_media'
        $script:SnapJsonDir = Join-Path $script:SnapRoot 'json'
        $script:SnapDlDir = Join-Path $script:SnapRoot 'downloads'
        $script:SnapZip = Join-Path $script:SnapRoot 'raw\snap.zip'

        if (Test-Path -LiteralPath $script:SnapZip) {
            foreach ($staleDir in @($script:SnapMemDir, $script:SnapChatDir, $script:SnapDlDir)) {
                if (Test-Path -LiteralPath $staleDir) {
                    Get-ChildItem -LiteralPath $staleDir -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -notmatch '^20\d\d-\d\d-\d\d_' } |
                    ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
                }
            }
            Expand-Archive -Path $script:SnapZip -DestinationPath $script:SnapRoot -Force
        }
        elseif ((-not (Test-Path -LiteralPath $script:SnapMemDir)) -or (-not (Test-Path -LiteralPath $script:SnapJsonDir))) {
            throw "Snap test-data zip not found at '$script:SnapZip' and directories are missing — cannot run tests."
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:TestTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
        if (-not (Test-Path -LiteralPath $script:TestTempRoot)) { New-Item -Path $script:TestTempRoot -ItemType Directory -Force | Out-Null }
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force

        Mock -CommandName Repair-FileExtensions -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Fixed = 0; Skipped = 0; Errors = 0 }
        }
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)
        Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
        Mock -CommandName Find-MediaDuplicates -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ TotalDuplicates = 0; BatchJsonPath = $null; Errors = 0 }
        }
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ TotalFiles = 0; CorruptFiles = 0; BatchJsonPath = $null; Details = @() }
        }
        Mock -CommandName Repair-ExifMetadata -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Fixed = 0; BatchJsonPath = $null; Errors = 0 }
        }
        Mock -CommandName Rename-Screenshots -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Renamed = 0; BatchJsonPath = $null; Errors = 0 }
        }
        Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Paired = 0; BatchJsonPath = $null; Errors = 0 }
        }
        Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Converted = 0; BatchJsonPath = $null; Errors = 0 }
        }
        Mock -CommandName Convert-StillMedia -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Converted = 0; BatchJsonPath = $null; Errors = 0 }
        }
        Mock -CommandName Convert-RawToDng -ModuleName MediaProcessing -MockWith { [PSCustomObject]@{ Converted = 0; Skipped = 0; Failed = 0; BytesSaved = 0; SpaceSaved = '0 B'; Failures = @(); BatchJsonPath = $null } }
        Mock -CommandName Sync-FileDates -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ UpdatedFiles = 0; Errors = 0 }
        }
        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; DriveLetter = $null; InPlace = $true; Error = $null; Diagnostics = @() }
        }
        Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; Error = $null; Diagnostics = @() }
        }
    }

    # ---------------------------------------------------------------------------
    # Export / discovery
    # ---------------------------------------------------------------------------
    It 'exports Repair-MediaFiles' {
        (Get-Command -Name Repair-MediaFiles -Module MediaProcessing -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
    }

    It 'does not export legacy Snapchat compatibility wrappers' {
        (Get-Command -Name Repair-SnapchatMetadata -Module MediaProcessing -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        (Get-Command -Name Clean-Media -Module MediaProcessing -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
    }

    It 'throws when neither SnapchatExportPath nor ICloudGalleryPath is provided' {
        { Repair-SnapchatMetadata -DestDir $script:TestTempRoot } | Should -Throw
    }

    It 'writes its log file under DestDir logs instead of the current working directory' {
        $tmp = Join-Path $script:TestTempRoot "snap_logdest_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $workDir = Join-Path $tmp 'cwd'
        $srcRoot = Join-Path $tmp 'src'
        $memDir = Join-Path $srcRoot 'memories'
        $jsonDir = Join-Path $srcRoot 'json'
        $destRoot = Join-Path $tmp 'dest'
        New-Item $workDir -ItemType Directory -Force | Out-Null
        New-Item $memDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null
        New-Item $destRoot -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
            -Destination $memDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'memories_history.json') `
            -Destination $jsonDir -Force

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            Push-Location $workDir
            $result = Repair-SnapchatMetadata -SourcePath $srcRoot -DestDir $destRoot
            Pop-Location

            $result.MemoriesProcessed | Should -Be 1

            $logsDir = Join-Path $destRoot 'logs'
            $logFiles = @(Get-ChildItem -LiteralPath $logsDir -File -Filter '*.txt' -ErrorAction SilentlyContinue)
            $logFiles.Count | Should -BeGreaterThan 0
            $normalizedLogsDir = [System.IO.Path]::GetFullPath($logsDir).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
            $normalizedLogFile = [System.IO.Path]::GetFullPath($logFiles[0].FullName)
            $normalizedLogFile | Should -Match ("^{0}([\\/]|$)" -f [regex]::Escape($normalizedLogsDir))

            $logContent = Get-Content -LiteralPath $logFiles[0].FullName -Raw
            $logContent | Should -Match 'function=Repair-SnapchatMetadata'

            Test-Path -LiteralPath (Join-Path $workDir 'MediaProcessing.log') | Should -BeFalse
        }
        finally {
            if ((Get-Location).Path -eq $workDir) { Pop-Location }
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    # Memories matching — UUID-based
    # ---------------------------------------------------------------------------
    It 'memories file matched by UUID embeds DateTimeOriginal and GPS' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $memDir = Join-Path $tmp 'memories'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $memDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
            -Destination $memDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'memories_history.json') `
            -Destination $jsonDir -Force

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.MemoriesProcessed | Should -Be 1
            $result.GPSEmbedded | Should -Be 1

            $memBatchPath = Join-Path $tmp 'batches\snapchat\memories.json'
            (Test-Path -LiteralPath $memBatchPath) | Should -BeTrue -Because 'memories batch should be persisted for pipeline state inspection'
            $memBatch = Get-Content -LiteralPath $memBatchPath -Raw | ConvertFrom-Json
            $records = @($memBatch.folders | ForEach-Object { @($_.files) })
            $records.Count | Should -BeGreaterThan 0 -Because 'memories batch should contain at least one file record'
            $record = $records | Select-Object -First 1

            $stagedMeta = if ($record.pendingMeta) { $record.pendingMeta } else { $record.updatedMeta }
            $stagedMeta | Should -Not -BeNullOrEmpty -Because 'memory record should contain staged metadata in pendingMeta or updatedMeta'
            "$($stagedMeta.DateTimeOriginal)" | Should -Not -BeNullOrEmpty -Because 'DateTimeOriginal should be present on the matched memory record'
            $gpsLatitude = if ($stagedMeta.PSObject.Properties.Name -contains 'GPS:GPSLatitude') { $stagedMeta.'GPS:GPSLatitude' } else { $stagedMeta.GPSLatitude }
            $gpsLongitude = if ($stagedMeta.PSObject.Properties.Name -contains 'GPS:GPSLongitude') { $stagedMeta.'GPS:GPSLongitude' } else { $stagedMeta.GPSLongitude }
            "$gpsLatitude" | Should -Not -BeNullOrEmpty -Because 'GPSLatitude should be present on the matched memory record'
            "$gpsLongitude" | Should -Not -BeNullOrEmpty -Because 'GPSLongitude should be present on the matched memory record'
            "$($stagedMeta.'XMP:Source')" | Should -Be 'Snapchat'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'overlay file increments OverlayFilesFound' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $memDir = Join-Path $tmp 'memories'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $memDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
            -Destination $memDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-overlay.png') `
            -Destination $memDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'memories_history.json') `
            -Destination $jsonDir -Force

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.MemoriesProcessed | Should -Be 2
            $result.OverlayFilesFound | Should -Be 1
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'null-island GPS coordinates are not embedded' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $memDir = Join-Path $tmp 'memories'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $memDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        $uuid = 'FFFFFFFF-0000-1111-2222-333333333333'
        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
            -Destination (Join-Path $memDir "2024-01-01_${uuid}-main.jpg") -Force

        [PSCustomObject]@{
            'Saved Media' = @([PSCustomObject]@{
                    Date                 = '2024-01-01 00:00:00 UTC'
                    'Media Type'         = 'Image'
                    Location             = 'Latitude, Longitude: 0.0, 0.0'
                    'Download Link'      = "https://app.snapchat.com/dmd/memories?mid=${uuid}&proxy=true"
                    'Media Download Url' = ''
                })
        } | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $jsonDir 'memories_history.json')

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.GPSEmbedded | Should -Be 0
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'memories file with no JSON match is counted as orphan' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $memDir = Join-Path $tmp 'memories'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $memDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        $uuid = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE'
        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
            -Destination (Join-Path $memDir "2024-01-01_${uuid}-main.jpg") -Force
        [PSCustomObject]@{ 'Saved Media' = @() } | ConvertTo-Json -Depth 3 |
        Set-Content (Join-Path $jsonDir 'memories_history.json')

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.OrphansRenamed | Should -Be 1
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'rights fields written to memories files' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $memDir = Join-Path $tmp 'memories'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $memDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
            -Destination $memDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'memories_history.json') `
            -Destination $jsonDir -Force

        try {
            Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp | Out-Null

            $memBatchPath = Join-Path $tmp 'batches\snapchat\memories.json'
            (Test-Path -LiteralPath $memBatchPath) | Should -BeTrue -Because 'memories batch should be persisted for rights-field inspection'
            $memBatch = Get-Content -LiteralPath $memBatchPath -Raw | ConvertFrom-Json
            $records = @($memBatch.folders | ForEach-Object { @($_.files) })
            $records.Count | Should -BeGreaterThan 0
            $record = $records | Select-Object -First 1
            $stagedMeta = if ($record.pendingMeta) { $record.pendingMeta } else { $record.updatedMeta }

            "$($stagedMeta.'XMP-plus:DataMining#')" | Should -Be 'DMI-PROHIBITED-GENAIMLTRAINING'
            "$($stagedMeta.'XMP-xmpRights:Marked')" | Should -Be 'True'
            "$($stagedMeta.'XMP-plus:ImageFileConstraints')" | Should -Be 'IF-MMD'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    # Chat media matching
    # ---------------------------------------------------------------------------
    It 'chat media file matched by Media ID embeds Description and Received keyword' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $chatDir = Join-Path $tmp 'chat_media'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $chatDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapChatDir '2024-06-14_b~EiQSFW1XN2tOWnByT2tuZVVUUGUwT3NWeBoAGgAyAQRIAlAEYAE.jpg') `
            -Destination $chatDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'chat_history.json') `
            -Destination $jsonDir -Force

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.ChatMediaProcessed | Should -Be 1

            $chatBatchPath = Join-Path $tmp 'batches\snapchat\chat_media.json'
            (Test-Path -LiteralPath $chatBatchPath) | Should -BeTrue
            $chatBatch = Get-Content -LiteralPath $chatBatchPath -Raw | ConvertFrom-Json
            $records = @($chatBatch.folders | ForEach-Object { @($_.files) })
            $records.Count | Should -BeGreaterThan 0
            $record = $records | Select-Object -First 1
            $stagedMeta = if ($record.pendingMeta) { $record.pendingMeta } else { $record.updatedMeta }
            @($record.updatedMeta.'_keywords') | Should -Contain 'Received'
            @($record.updatedMeta.'_keywords') | Should -Contain 'serenescarecrow'
            @($record.updatedMeta.'_keywords') | Should -Not -Contain 'Sent'
            "$($stagedMeta.'XMP-dc:Description')" | Should -Be 'Check this out!'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'chat media IsSender=true IsSaved=true writes Sent and Was Saved keywords' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $chatDir = Join-Path $tmp 'chat_media'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $chatDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapChatDir '2023-03-05_b~EiQSFU1KYnhpaVJDOWt5d2NUa05TTW9xQRoAGgAyAQFIAlAEYAE.jpg') `
            -Destination $chatDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'chat_history.json') `
            -Destination $jsonDir -Force

        try {
            Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp | Out-Null

            $chatBatchPath = Join-Path $tmp 'batches\snapchat\chat_media.json'
            (Test-Path -LiteralPath $chatBatchPath) | Should -BeTrue
            $chatBatch = Get-Content -LiteralPath $chatBatchPath -Raw | ConvertFrom-Json
            $records = @($chatBatch.folders | ForEach-Object { @($_.files) })
            $records.Count | Should -BeGreaterThan 0
            $record = $records | Select-Object -First 1

            @($record.updatedMeta.'_keywords') | Should -Contain 'Sent'
            @($record.updatedMeta.'_keywords') | Should -Contain 'Was Saved'
            @($record.updatedMeta.'_keywords') | Should -Not -Contain 'Received'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'pipe-separated Media IDs both files matched as zero orphans' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $chatDir = Join-Path $tmp 'chat_media'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $chatDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapChatDir '2023-03-05_b~EiQSFU1KYnhpaVJDOWt5d2NUa05TTW9xQRoAGgAyAQFIAlAEYAE.jpg') `
            -Destination $chatDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapChatDir '2022-07-06_b~EioSFTlXZHE2Y3I2elRJQnZseWI4Y1lyURoAGgAiBgie2beXBjIBAVAEYAE.jpg') `
            -Destination $chatDir -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'chat_history.json') `
            -Destination $jsonDir -Force

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.ChatMediaProcessed | Should -Be 2
            $result.OrphansRenamed | Should -Be 0
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'unmatched chat media file is counted as orphan' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $chatDir = Join-Path $tmp 'chat_media'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $chatDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        New-Item (Join-Path $chatDir '2024-01-01_b~UNKNOWNMEDIAIDTHATMATCHESNOTHING.jpg') -ItemType File -Force | Out-Null
        [PSCustomObject]@{} | ConvertTo-Json | Set-Content (Join-Path $jsonDir 'chat_history.json')

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.OrphansRenamed | Should -Be 1
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    # SnapchatExportPath: zip extraction
    # ---------------------------------------------------------------------------
    It 'SnapchatExportPath with zip folder extracts and processes memories' {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

        $tmpSrc = Join-Path $script:TestTempRoot "snap_src_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $zipDir = Join-Path $script:TestTempRoot "snap_zip_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $memSrc = Join-Path $tmpSrc 'memories'
        $jsonSrc = Join-Path $tmpSrc 'json'
        New-Item $memSrc -ItemType Directory -Force | Out-Null
        New-Item $jsonSrc -ItemType Directory -Force | Out-Null
        New-Item $zipDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
            -Destination $memSrc -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'memories_history.json') `
            -Destination $jsonSrc -Force

        $zipPath = Join-Path $zipDir 'export.zip'
        [System.IO.Compression.ZipFile]::CreateFromDirectory($tmpSrc, $zipPath)

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            $result = Repair-SnapchatMetadata -SourcePath $zipDir -DestDir $zipDir
            $result.MemoriesProcessed | Should -BeGreaterOrEqual 1
        }
        finally {
            foreach ($p in @($tmpSrc, $zipDir)) {
                if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    It 'collision-renamed file (UUID-main-1.jpg) is still matched, not orphaned' {
        $tmp = Join-Path $script:TestTempRoot "snap_test_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
        $memDir = Join-Path $tmp 'memories'
        $jsonDir = Join-Path $tmp 'json'
        New-Item $memDir -ItemType Directory -Force | Out-Null
        New-Item $jsonDir -ItemType Directory -Force | Out-Null

        $uuid = '485157EF-8646-4CBC-BCE9-7CE245A7D801'
        Copy-Item -LiteralPath (Join-Path $script:SnapMemDir "2021-10-18_${uuid}-main.jpg") `
            -Destination (Join-Path $memDir "2021-10-18_${uuid}-main-1.jpg") -Force
        Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'memories_history.json') `
            -Destination $jsonDir -Force

        Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }

        try {
            $result = Repair-SnapchatMetadata -SourcePath $tmp -DestDir $tmp
            $result.MemoriesProcessed | Should -Be 1 -Because 'collision-suffixed file must be matched by UUID'
            $result.OrphansRenamed | Should -Be 0 -Because 'no file should fall through to orphan handling'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    # Pipeline steps
    # ---------------------------------------------------------------------------
    Context 'Pipeline steps' {
        BeforeEach {
            $script:PipelineTmp = Join-Path $script:TestTempRoot "snap_pipeline_$($PID)_$([guid]::NewGuid().ToString('N').Substring(0,8))"
            $script:PipelineMemDir = Join-Path $script:PipelineTmp 'memories'
            $script:PipelineJsonDir = Join-Path $script:PipelineTmp 'json'
            New-Item $script:PipelineMemDir -ItemType Directory -Force | Out-Null
            New-Item $script:PipelineJsonDir -ItemType Directory -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $script:SnapMemDir '2021-10-18_485157EF-8646-4CBC-BCE9-7CE245A7D801-main.jpg') `
                -Destination $script:PipelineMemDir -Force
            Copy-Item -LiteralPath (Join-Path $script:SnapJsonDir 'memories_history.json') `
                -Destination $script:PipelineJsonDir -Force
            Mock -CommandName Invoke-ExifTool -ModuleName MediaProcessing -MockWith { return @('1 image files updated') }
        }
        AfterEach {
            if (Test-Path -LiteralPath $script:PipelineTmp) {
                Remove-Item -LiteralPath $script:PipelineTmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'calls Find-MediaDuplicates and Check-Integrity by default' {
            Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null
            Should -Invoke Find-MediaDuplicates -ModuleName MediaProcessing -Times 1 -Exactly
            Should -Invoke Check-Integrity -ModuleName MediaProcessing -Times 1 -Exactly
        }

        It 'announces a gap-free StepStart sequence for Repair-SnapchatMetadata' {
            Set-StepCountMocks -ModuleName MediaProcessing

            Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null

            $result = Get-StepCountResult
            $result.Totals.Count | Should -Be 1 -Because 'StepTotal must remain constant across all StepStart entries'
            $result.InvalidStepBounds | Should -BeNullOrEmpty -Because 'Step X of Y is invalid when X > Y; every StepStart must satisfy X <= Y'
            $stepCount = $result.Indices.Count
            $stepCount | Should -BeGreaterThan 0 -Because 'Repair-SnapchatMetadata should emit at least one StepStart entry'
            $result.Indices | Sort-Object | Should -Be (1..$stepCount) -Because 'StepIndex must be a gap-free sequence from 1 to the final step count'
            $result.AdvanceCount | Should -Be $stepCount -Because 'Advance-OrchestratorProgressBar should be called once per announced step'
            $stepStartMessages = @($result.Entries | ForEach-Object { $_.Message })
            (Get-StepMessagesZeroOrSkipMatch -Messages $stepStartMessages) | Should -BeNullOrEmpty -Because 'No StepStart message should claim zero files or indicate a skipped pipeline step'
            $result.StepStartsWithSkippedOutput | Should -BeNullOrEmpty `
                -Because 'no announced step should report zero files processed or disabled/skipped output in its FunctionSummary'
            $result.PipelineWarnings | Should -BeNullOrEmpty `
                -Because 'PipelineSkipped error means Invoke-MediaPipeline was called with cancellation already set — pipeline steps were silently dropped'
        }


        It 'invokes only applicable conversion steps for the matched fixture files' {
            Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null
            Should -Invoke Convert-MovToMp4 -ModuleName MediaProcessing -Times 1 -Exactly
            Should -Invoke Convert-StillMedia -ModuleName MediaProcessing -Times 1 -Exactly
        }

        It 'Rename-LivePhotos is invoked before Convert-MovToMp4' {
            $script:CallOrder = [System.Collections.ArrayList]::new()
            & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)
            Mock -CommandName Test-ImageMagickAvailable -ModuleName MediaProcessing -MockWith { return $false }
            Mock -CommandName Rename-LivePhotos -ModuleName MediaProcessing -MockWith {
                [void]$script:CallOrder.Add('Rename-LivePhotos')
                return [PSCustomObject]@{ Paired = 0; BatchJsonPath = $null; Errors = 0 }
            }
            Mock -CommandName Convert-MovToMp4 -ModuleName MediaProcessing -MockWith {
                [void]$script:CallOrder.Add('Convert-MovToMp4')
                return [PSCustomObject]@{ Converted = 0; BatchJsonPath = $null; Errors = 0 }
            }
            Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null
            $liveIdx = $script:CallOrder.IndexOf('Rename-LivePhotos')
            $convertIdx = $script:CallOrder.IndexOf('Convert-MovToMp4')
            $liveIdx | Should -Not -Be -1
            if ($convertIdx -ne -1) {
                $liveIdx | Should -BeLessThan $convertIdx
            }
        }

        It 'return object includes MemoriesProcessed, ChatMediaProcessed, OrphansRenamed, OverlayFilesFound and pipeline stat fields' {
            $result = Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp
            $result | Get-Member -Name MemoriesProcessed | Should -Not -BeNullOrEmpty
            $result.MemoriesProcessed | Should -BeGreaterThan 0 -Because 'the Snapchat fixture includes at least one memory file'
            $result | Get-Member -Name ChatMediaProcessed | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name OrphansRenamed | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name OverlayFilesFound | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name GPSEmbedded | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name DuplicatesFound | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name CorruptDetected | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name ExifRepaired | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name LivePhotosPaired | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name Converted | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name StillConverted | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name ScreenshotsRenamed | Should -Not -BeNullOrEmpty
            $result | Get-Member -Name DatesSynced | Should -Not -BeNullOrEmpty
        }

        It 'emits a trailing blank line after Repair-SnapchatMedia FunctionSummary' {
            $output = & {
                Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null
            } 6>&1

            $messages = @(
                $output |
                    Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                    ForEach-Object { [string]$_.MessageData }
            )

            $summaryIdx = [array]::FindLastIndex(
                $messages,
                [Predicate[string]]{ param($m) $m -match '\[INFO\].*Repair-SnapchatMedia complete\.' }
            )

            ($summaryIdx -ge 0) | Should -BeTrue -Because 'FunctionSummary line should be present in integration output.'
            $blankIdx = $summaryIdx + 1
            while ($blankIdx -lt $messages.Count -and -not [string]::IsNullOrWhiteSpace($messages[$blankIdx])) { $blankIdx++ }
            ($blankIdx -lt $messages.Count) | Should -BeTrue -Because 'A trailing blank line record should exist after FunctionSummary.'
            [string]::IsNullOrWhiteSpace($messages[$blankIdx]) | Should -BeTrue -Because 'Write-ProcessingLog should emit a trailing blank line after FunctionSummary.'
        }

        It 'emits BatchStart log with file count at the start of each section' {
            $logLines = [System.Collections.ArrayList]::new()
            Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing -MockWith {
                param($Level, $EventType, $Function, $Message)
                $null = $Level; $null = $Function
                if ($EventType -eq 'BatchStart') {
                    [void]$logLines.Add([PSCustomObject]@{ EventType = $EventType; Message = $Message })
                }
            }
            Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null

            $batchStartLines = @($logLines | Where-Object { $_.EventType -eq 'BatchStart' })
            $batchStartLines | Should -Not -BeNullOrEmpty -Because 'A BatchStart log must be emitted at the start of each section'
            $batchStartLines[0].Message | Should -Match '1 file\(s\)' -Because 'BatchStart must include the file count for the section'
        }

        It 'emits Step 1 pre-action count line with file count' {
            $output = & {
                Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null
            } 6>&1

            $infoMessages = @(
                $output |
                    Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                    ForEach-Object { [string]$_.MessageData }
            )

            $countLine = $infoMessages | Where-Object { $_ -match 'Starting match for \d+ file\(s\)' }
            $countLine | Should -Not -BeNullOrEmpty -Because 'Step 1 must emit a pre-action count line before matching files'
            $countLine | Should -Match 'Starting match for 1 file\(s\)' -Because 'Pre-action count must match the batch file count'
        }

        It 'emits Step 1 StepSummary with matched and orphan counts' {
            $logLines = [System.Collections.ArrayList]::new()
            Mock -CommandName Write-ProcessingLog -ModuleName MediaProcessing -MockWith {
                param($Level, $EventType, $Function, $Message, $Outcome)
                $null = $Level; $null = $Function
                if ($EventType -eq 'StepSummary') {
                    [void]$logLines.Add([PSCustomObject]@{ EventType = $EventType; Message = $Message; Outcome = $Outcome })
                }
            }
            Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp | Out-Null

            $step1Summary = @($logLines | Where-Object { $_.EventType -eq 'StepSummary' -and $_.Message -match 'Match-' })
            $step1Summary | Should -Not -BeNullOrEmpty -Because 'Step 1 must emit a StepSummary with match results'
            $step1Summary[0].Message | Should -Match '\d+ file\(s\) in' -Because 'StepSummary must include total file count in'
            $step1Summary[0].Outcome | Should -Be 'success'
        }

        It 'does not throw ToArray error when source is on outer RAM disk (srcOnRamDisk path)' {
            $fakeTempPath = Join-Path $script:TestTempRoot "snap_ramdisk_regression_$($PID)"
            New-Item -Path $fakeTempPath -ItemType Directory -Force | Out-Null
            try {
                Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
                    return [PSCustomObject]@{
                        Success        = $true
                        TempPath       = $using:fakeTempPath
                        RamDiskCreated = $false
                        DriveLetter    = $null
                        InPlace        = $false
                        Error          = $null
                        Diagnostics    = @()
                    }
                }
                { Repair-SnapchatMetadata -SourcePath $script:PipelineTmp -DestDir $script:PipelineTmp } | Should -Not -Throw
            }
            finally {
                Remove-Item -LiteralPath $fakeTempPath -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'integration.pipeline.snapchat.example' {
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        # Resolve snap test-data; restore from zip if missing
        $script:SnapRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\test-data\snap'))
        $script:SnapMemDir = Join-Path $script:SnapRoot 'memories'
        $script:SnapChatDir = Join-Path $script:SnapRoot 'chat_media'
        $script:SnapJsonDir = Join-Path $script:SnapRoot 'json'
        $script:SnapZip = Join-Path $script:SnapRoot 'raw\snap.zip'

        $missing = (-not (Test-Path -LiteralPath $script:SnapMemDir)) -or
        (-not (Test-Path -LiteralPath $script:SnapJsonDir))
        if ($missing -and (Test-Path -LiteralPath $script:SnapZip)) {
            Expand-Archive -Path $script:SnapZip -DestinationPath $script:SnapRoot -Force
        }

        if (-not (Test-Path -LiteralPath $script:SnapMemDir)) {
            throw "Snap test-data not found at '$script:SnapRoot'. Ensure tests/test-data/snap/raw/snap.zip exists."
        }

        . "$PSScriptRoot/../helpers/IntegrationTestPrerequisites.ps1"
        Assert-IntegrationPrerequisite -Name 'exiftool' `
            -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install exiftool and add it to PATH before running integration tests.'

        $script:ExampleScript = Join-Path $PSScriptRoot '..\examples\Repair-SnapchatMetadata_example.ps1'
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:TempWork = Join-Path (Join-Path $PSScriptRoot '..\test-data\tmp') `
        ('snap_example_{0}' -f [guid]::NewGuid().ToString())
        New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
        $script:OldTemp = $env:TEMP
        $env:TEMP = $script:TempWork

        $script:WorkSnapRoot = Join-Path $script:TempWork 'export'
        New-Item -Path $script:WorkSnapRoot -ItemType Directory -Force | Out-Null
        Copy-Item -LiteralPath $script:SnapMemDir -Destination (Join-Path $script:WorkSnapRoot 'memories') -Recurse -Force
        Copy-Item -LiteralPath $script:SnapChatDir -Destination (Join-Path $script:WorkSnapRoot 'chat_media') -Recurse -Force
        Copy-Item -LiteralPath $script:SnapJsonDir -Destination (Join-Path $script:WorkSnapRoot 'json') -Recurse -Force

        $script:WorkDest = Join-Path $script:TempWork 'dest'
        New-Item -Path $script:WorkDest -ItemType Directory -Force | Out-Null

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; TempPath = $null; InPlace = $true; RamDiskCreated = $false; DriveLetter = $null; Error = $null; Diagnostics = @() }
        }
        Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            return [PSCustomObject]@{ Success = $true; Error = $null; Diagnostics = @() }
        }
    }

    AfterEach {
        $env:TEMP = $script:OldTemp
        if ($script:TempWork -and (Test-Path -LiteralPath $script:TempWork)) {
            Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'example script runs without error against test-data export' {
        { & $script:ExampleScript -SnapchatExportPath $script:WorkSnapRoot -DestDir $script:WorkDest } |
        Should -Not -Throw
    }

    It 'memories files receive GPS coordinates from memories_history.json' {
        $exportPath = $script:WorkSnapRoot
        $destPath = $script:WorkDest
        $result = InModuleScope MediaProcessing -Parameters @{ ExportPath = $exportPath; DestPath = $destPath } {
            Repair-SnapchatMetadata -SourcePath $ExportPath -DestDir $DestPath
        }

        $result.GPSEmbedded | Should -BeGreaterOrEqual 1
    }

    It 'returns correct counts for memories and chat_media files' {
        $exportPath = $script:WorkSnapRoot
        $destPath = $script:WorkDest
        $result = InModuleScope MediaProcessing -Parameters @{ ExportPath = $exportPath; DestPath = $destPath } {
            Repair-SnapchatMetadata -SourcePath $ExportPath -DestDir $DestPath
        }

        $result.MemoriesProcessed | Should -Be 3 -Because 'memories folder has 3 files'
        $result.ChatMediaProcessed | Should -Be 3 -Because 'chat_media folder has 3 files'
        $result.Errors | Should -BeLessOrEqual 20 -Because 'PNG files reject certain EXIF tags and thumbnail embedding may report non-fatal errors for fixture files'
    }

    It 'processed files are written to DestDir/media/snapchat' {
        $exportPath = $script:WorkSnapRoot
        $destPath = $script:WorkDest
        InModuleScope MediaProcessing -Parameters @{ ExportPath = $exportPath; DestPath = $destPath } {
            Repair-SnapchatMetadata -SourcePath $ExportPath -DestDir $DestPath | Out-Null
        }

        $snapDest = Join-Path $script:WorkDest 'media\snapchat'
        (Test-Path -LiteralPath $snapDest) | Should -BeTrue -Because 'Repair-SnapchatMetadata should create DestDir/media/snapchat'
        $outputFiles = @(Get-ChildItem -LiteralPath $snapDest -File -Recurse -ErrorAction SilentlyContinue)
        $outputFiles.Count | Should -BeGreaterOrEqual 1 -Because 'processed files should appear under DestDir/media/snapchat'
    }
}

Describe 'integration.pipeline.snapchat.downloaded-data' {
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"

        $script:FixtureSource = Join-Path $PSScriptRoot '..\test-data\snap'
        $tempRoot = $script:TestTempRoot
        if (-not $tempRoot) {
            $tempRoot = Join-Path $PSScriptRoot '..\temp'
        }

        . "$PSScriptRoot/../helpers/IntegrationTestPrerequisites.ps1"
        Assert-IntegrationPrerequisite -Name 'exiftool' `
            -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install exiftool and add it to PATH before running integration tests.'
        Assert-IntegrationPrerequisite -Name 'snap test-data fixture' `
            -Check { Test-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\snap') } `
            -InstallHint 'Ensure tests/test-data/snap/ exists with fixture data.'

        $script:WorkSource = Join-Path $tempRoot ('snap_src_{0}' -f [guid]::NewGuid().ToString('N'))
        Copy-Item -LiteralPath $script:FixtureSource -Destination $script:WorkSource -Recurse -Force

        $script:WorkDest = Join-Path $tempRoot ('snap_dest_{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -Path $script:WorkDest -ItemType Directory -Force | Out-Null

        $exportPath = $script:WorkSource
        $destPath = $script:WorkDest
        try {
            $script:PipelineResult = InModuleScope MediaProcessing -Parameters @{ ExportPath = $exportPath; DestPath = $destPath } {
                Repair-SnapchatMetadata -SourcePath $ExportPath -DestDir $DestPath
            }
            $script:PipelineError = $null
        }
        catch {
            $script:PipelineResult = $null
            $script:PipelineError = $_
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        foreach ($p in @($script:WorkSource, $script:WorkDest)) {
            if ($p -and (Test-Path -LiteralPath $p)) {
                Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'fixture is present and contains media files' {
        $mediaDir = Join-Path $script:FixtureSource 'downloads'
        (Test-Path -LiteralPath $mediaDir) | Should -BeTrue
        @(Get-ChildItem -LiteralPath $mediaDir -File -ErrorAction SilentlyContinue).Count |
        Should -BeGreaterOrEqual 3 -Because 'fixture must contain at least 3 media files for Snapchat downloads'
    }

    It 'pipeline runs without error' {
        $script:PipelineError | Should -BeNullOrEmpty -Because 'Repair-SnapchatMetadata should not throw'
        $script:PipelineResult | Should -Not -BeNullOrEmpty
    }

    It 'returns at least one processed file' {
        ($script:PipelineResult.MemoriesProcessed + $script:PipelineResult.ChatMediaProcessed + $script:PipelineResult.GalleryProcessed) |
        Should -BeGreaterThan 0 -Because 'fixture should contain processable files'
    }

    It 'processed files are written to DestDir/media/snapchat' {
        $snapDest = Join-Path $script:WorkDest 'media\snapchat'
        (Test-Path -LiteralPath $snapDest) |
        Should -BeTrue -Because 'Repair-SnapchatMetadata should create DestDir/media/snapchat'
        @(Get-ChildItem -LiteralPath $snapDest -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike '*.json' }).Count |
        Should -BeGreaterOrEqual 1 -Because 'media files should appear under DestDir/media/snapchat'
    }

    It 'produces per-section batch JSONs in DestDir/batches/snapchat' {
        $batchDir = Join-Path $script:WorkDest 'batches'
        (Test-Path -LiteralPath $batchDir) | Should -BeTrue -Because 'Repair-SnapchatMetadata should create DestDir/batches'
        $snapBatchDir = Join-Path $batchDir 'snapchat'
        (Test-Path -LiteralPath $snapBatchDir) | Should -BeTrue -Because 'Repair-SnapchatMetadata should create DestDir/batches/snapchat'
        $batchFiles = @(Get-ChildItem -LiteralPath $snapBatchDir -Filter '*.json' -File -ErrorAction SilentlyContinue)
        $batchFiles.Count | Should -BeGreaterOrEqual 1 -Because 'at least one per-section batch JSON should be written'
    }

    It 'does not report cross-folder duplicates for the current exported fixture' {
        $script:PipelineResult.DuplicatesFound | Should -Be 0 -Because 'current fixture does not include matching duplicate content in the exported import set'
    }

    It 'does not detect corrupt files in the current export fixture' {
        $script:PipelineResult.CorruptDetected | Should -Be 0 -Because 'no corrupt JPEGs are present in the current exported fixture'
    }
}

Describe 'local.orchestrators.snapchat.logging-contract' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
            . "$PSScriptRoot/../helpers/TestDataHelpers.ps1"
        }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    Context 'Step logging contract — orchestrator-level output' {
        It 'FunctionSummary contains no uninterpolated {N} format placeholders' {
            $tmpRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
            $tmp = Join-Path $tmpRoot "snap_contract_$PID"
            New-Item -Path (Join-Path $tmp 'memories') -ItemType Directory -Force | Out-Null
            try {
                $output = & {
                    InModuleScope MediaProcessing -Parameters @{ p = $tmp } {
                        param($p)
                        Repair-SnapchatMetadata -SourcePath $p -DestDir $p | Out-Null
                    }
                } 6>&1
                $messages = @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
                $summaryLine = $messages | Where-Object { $_ -match '\[INFO\].*Repair-SnapchatMedia' } | Select-Object -Last 1
                ($summaryLine -match '\{\d+\}') | Should -BeFalse -Because 'FunctionSummary must not contain raw {N} format placeholders'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits no [ERROR] lines on the happy path (empty source)' {
            $tmpRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
            $tmp = Join-Path $tmpRoot "snap_noerr_$PID"
            New-Item -Path (Join-Path $tmp 'memories') -ItemType Directory -Force | Out-Null
            try {
                $output = & {
                    InModuleScope MediaProcessing -Parameters @{ p = $tmp } {
                        param($p)
                        Repair-SnapchatMetadata -SourcePath $p -DestDir $p | Out-Null
                    }
                } 6>&1
                $messages = @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
                @($messages | Where-Object { $_ -match '\[ERROR\]' }) | Should -BeNullOrEmpty -Because 'Happy path must produce no ERROR-level log lines'
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

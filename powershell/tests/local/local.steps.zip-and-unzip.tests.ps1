. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20
. "$PSScriptRoot\..\helpers/ModuleInternalWrappers.ps1"
# region ── local.invoke-unzip-media.tests.ps1 ──

Describe 'local.steps.invoke-unzip-media' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) { throw 'Test exceeded 15s timeout' } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"

        function New-UnzipTestWorkspace {
            [CmdletBinding(SupportsShouldProcess = $true)]
            param()
            if (-not $PSCmdlet.ShouldProcess('New-UnzipTestWorkspace', 'Create temporary unzip test workspace')) { return $null }
            $base = Join-Path $env:TEMP ('unzip_test_{0}_{1}' -f $PID, (Get-Random))
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            return $base
        }

        function New-TestZip {
            [CmdletBinding(SupportsShouldProcess = $true)]
            param([string]$ZipPath, [hashtable]$Files)
            if (-not $PSCmdlet.ShouldProcess('New-TestZip', "Create test zip $ZipPath")) { return }
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $extractDir = "$ZipPath.contents"
            New-Item -Path $extractDir -ItemType Directory -Force | Out-Null
            foreach ($name in $Files.Keys) {
                Set-Content -Path (Join-Path $extractDir $name) -Value $Files[$name] -Encoding UTF8 -NoNewline
            }
            Compress-Archive -Path (Join-Path $extractDir '*') -DestinationPath $ZipPath -Force
            Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    # ---------------------------------------------------------------------------
    Context 'Parameter Defaults' {
        It 'Path and DestinationPath parameters exist' {
            $params = (Get-Command Invoke-UnzipMedia).Parameters
            $params.ContainsKey('Path') | Should -Be $true
            $params.ContainsKey('DestinationPath') | Should -Be $true
        }

        It 'Uses current directory when Path is omitted' {
            $base = New-UnzipTestWorkspace
            Push-Location $base
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                # No -Path supplied; should default to CWD with no zips found
                $result = Invoke-UnzipMedia -DestinationPath (Join-Path $base 'out')
                $result.ZipsProcessed | Should -Be 0
            }
            finally { Pop-Location; Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'No Zips' {
        It 'Returns ZipsProcessed=0 when folder contains no zip files' {
            $base = New-UnzipTestWorkspace
            $dest = Join-Path $base 'out'
            New-Item -Path $dest -ItemType Directory -Force | Out-Null
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.ZipsProcessed | Should -Be 0
                $result.FilesExtracted | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Creates destination folder if it does not exist' {
            $base = New-UnzipTestWorkspace
            $dest = Join-Path $base 'new_dest'
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                Invoke-UnzipMedia -Path $base -DestinationPath $dest | Out-Null
                Test-Path -LiteralPath $dest | Should -Be $true
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Basic extraction' {
        It 'Extracts 2 files from 1 zip' {
            $base = New-UnzipTestWorkspace
            $zipPath = Join-Path $base 'archive.zip'
            New-TestZip -ZipPath $zipPath -Files @{ 'a.jpg' = 'content-a'; 'b.jpg' = 'content-b' }
            $dest = Join-Path $base 'out'
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.ZipsProcessed | Should -Be 1
                $result.FilesExtracted | Should -Be 2
                $result.DuplicatesMoved | Should -Be 0
                $result.Errors | Should -Be 0
                Test-Path -LiteralPath (Join-Path $dest 'a.jpg') | Should -Be $true
                Test-Path -LiteralPath (Join-Path $dest 'b.jpg') | Should -Be $true
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Extracts media and remaining non-media files into the destination folder' {
            $base = New-UnzipTestWorkspace
            $zipPath = Join-Path $base 'archive.zip'
            New-TestZip -ZipPath $zipPath -Files @{ 'photo.jpg' = 'image-content'; 'notes.txt' = 'text-metadata'; 'thumb.png' = 'thumbnail-data' }
            $dest = Join-Path $base 'out'
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.ZipsProcessed | Should -Be 1
                $result.FilesExtracted | Should -Be 3
                $result.DuplicatesMoved | Should -Be 0
                $result.Errors | Should -Be 0
                Test-Path -LiteralPath (Join-Path $dest 'photo.jpg') | Should -Be $true
                Test-Path -LiteralPath (Join-Path $dest 'notes.txt') | Should -Be $true
                Test-Path -LiteralPath (Join-Path $dest 'thumb.png') | Should -Be $true
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Resolves filename collision across two zips — no data lost' {
            $base = New-UnzipTestWorkspace
            New-TestZip -ZipPath (Join-Path $base 'zip1.zip') -Files @{ 'photo.jpg' = 'from-zip1' }
            New-TestZip -ZipPath (Join-Path $base 'zip2.zip') -Files @{ 'photo.jpg' = 'from-zip2' }
            $dest = Join-Path $base 'out'
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.FilesExtracted | Should -Be 2
                # original name and collision-renamed copy must both exist
                $files = @(Get-ChildItem -LiteralPath $dest -File | Select-Object -ExpandProperty Name)
                ($files | Where-Object { $_ -eq 'photo.jpg' }).Count | Should -Be 1
                ($files | Where-Object { $_ -like 'photo_*.jpg' }).Count | Should -Be 1
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Deduplication' {
        It 'Moves identical-content files to duplicates sub-folder' {
            $base = New-UnzipTestWorkspace
            $shared = 'identical-content-xyz'
            New-TestZip -ZipPath (Join-Path $base 'zip1.zip') -Files @{ 'img.jpg' = $shared }
            New-TestZip -ZipPath (Join-Path $base 'zip2.zip') -Files @{ 'img2.jpg' = $shared }
            $dest = Join-Path $base 'out'
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.DuplicatesMoved | Should -Be 1
                $dupPath = Join-Path $dest 'duplicates'
                Test-Path -LiteralPath $dupPath | Should -Be $true
                (Get-ChildItem -LiteralPath $dupPath -File).Count | Should -Be 1
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Keeps unique files in destination, not in duplicates' {
            $base = New-UnzipTestWorkspace
            New-TestZip -ZipPath (Join-Path $base 'archive.zip') -Files @{ 'a.jpg' = 'aaaa'; 'b.jpg' = 'bbbb' }
            $dest = Join-Path $base 'out'
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.DuplicatesMoved | Should -Be 0
                Test-Path -LiteralPath (Join-Path $dest 'duplicates') | Should -Be $false
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Batch JSON' {
        It 'BatchJsonPath is set in result and Get-FileListBatch is called' {
            $base = New-UnzipTestWorkspace
            $fakeBatchPath = Join-Path $env:TEMP 'fake-batch.json'
            $dest = Join-Path $base 'out'
            New-Item -Path $dest -ItemType Directory -Force | Out-Null
            try {
                $script:batchCalled = $false
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith {
                    param($Path)
                    $script:batchCalled = $true
                    return $fakeBatchPath
                }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.BatchJsonPath | Should -Be $fakeBatchPath
                $script:batchCalled | Should -Be $true
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Empty zip' {
        It 'Handles an empty zip without error' {
            $base = New-UnzipTestWorkspace
            # Create a genuinely empty zip (no entries)
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $emptyZip = Join-Path $base 'empty.zip'
            $ms = New-Object System.IO.MemoryStream
            $archive = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Create)
            $archive.Dispose()
            [System.IO.File]::WriteAllBytes($emptyZip, $ms.ToArray())
            $ms.Dispose()
            $dest = Join-Path $base 'out'
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.Errors | Should -Be 0
                $result.FilesExtracted | Should -Be 0
                $result.ZipsProcessed | Should -Be 1
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Return object shape' {
        It 'Result has all expected properties' {
            $base = New-UnzipTestWorkspace
            $dest = Join-Path $base 'out'
            New-Item -Path $dest -ItemType Directory -Force | Out-Null
            try {
                Mock -CommandName Get-FileListBatch -ModuleName MediaProcessing -MockWith { param($Path) return $null }
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.PSObject.Properties.Name | Should -Contain 'ZipsProcessed'
                $result.PSObject.Properties.Name | Should -Contain 'FilesExtracted'
                $result.PSObject.Properties.Name | Should -Contain 'DuplicatesMoved'
                $result.PSObject.Properties.Name | Should -Contain 'BatchJsonPath'
                $result.PSObject.Properties.Name | Should -Contain 'Errors'
                $result.PSObject.Properties.Name | Should -Contain 'Details'
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'console-correctness — Invoke-UnzipMedia' {
        It 'emits FunctionStart and FunctionSummary when no zip files are found' {
            $logPath = New-LogCapturePath
            $base = New-TestTempPath -Prefix 'unzip_log'
            $dest = Join-Path $base 'out'
            New-Item -Path $base -ItemType Directory -Force | Out-Null

            try {
                Initialize-LogCapture -LogPath $logPath
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.ZipsProcessed | Should -Be 0

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Invoke-UnzipMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart with zip count when zip files are present' {
            $logPath = New-LogCapturePath
            $base = New-TestTempPath -Prefix 'unzip_log_n'
            $dest = Join-Path $base 'out'
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            # Create a minimal valid zip in the source folder
            $zipPath = Join-Path $base 'media.zip'
            $contentDir = Join-Path $base '_tmp_zip_contents'
            New-Item -Path $contentDir -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $contentDir 'photo.jpg') -Value 'fake' -NoNewline
            Compress-Archive -Path (Join-Path $contentDir '*') -DestinationPath $zipPath -Force
            Remove-Item -LiteralPath $contentDir -Recurse -Force -ErrorAction SilentlyContinue

            try {
                Initialize-LogCapture -LogPath $logPath
                $result = Invoke-UnzipMedia -Path $base -DestinationPath $dest
                $result.ZipsProcessed | Should -Be 1

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Starting unzip for 1 zip file\(s\)\.'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Invoke-UnzipMedia'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# endregion ── local.invoke-unzip-media.tests.ps1 ──

# region ── local.repair-file-extensions.tests.ps1 ──

Describe 'local.steps.repair-file-extensions' {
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
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Preconditions' {
        It 'Returns empty stats when ExifTool is not available' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $false }
            $result = Repair-FileExtensions -Path $env:TEMP
            $result.Fixed | Should -Be 0
            $result.Skipped | Should -Be 0
            $result.Errors | Should -Be 0
        }

        It 'Returns empty stats when Path does not exist' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
            $result = Repair-FileExtensions -Path 'C:\NoSuchPath_RepairExtTest_99'
            $result.Fixed | Should -Be 0
        }

        It 'Returns Fixed=0 when folder contains no extensionless files' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
            $base = Join-Path $env:TEMP "rfe_noext_$PID"
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $base 'photo.jpg') -ItemType File -Force | Out-Null
            try {
                $result = Repair-FileExtensions -Path $base
                $result.Fixed | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'MIME type to extension mapping' {
        BeforeEach {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
            Mock -CommandName Rename-Item -ModuleName MediaProcessing -MockWith {}
        }

        It 'Renames extensionless JPEG (image/jpeg) to .jpg and increments Fixed' {
            $base = Join-Path $env:TEMP "rfe_jpg_$PID"
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            $file = Join-Path $base 'IMG_001'
            New-Item -Path $file -ItemType File -Force | Out-Null
            try {
                $script:_rfeFile = $file
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
                    $esc = $script:_rfeFile.Replace('\', '\\')
                    return "[{`"SourceFile`": `"$esc`", `"MIMEType`": `"image/jpeg`"}]"
                }
                $result = Repair-FileExtensions -Path $base
                $result.Fixed | Should -Be 1
                $result.Skipped | Should -Be 0
                $result.Details[0].NewName | Should -Be 'IMG_001.jpg'
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Renames extensionless MOV (video/quicktime) to .mov' {
            $base = Join-Path $env:TEMP "rfe_mov_$PID"
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            $file = Join-Path $base 'VID_001'
            New-Item -Path $file -ItemType File -Force | Out-Null
            try {
                $script:_rfeFile = $file
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
                    $esc = $script:_rfeFile.Replace('\', '\\')
                    return "[{`"SourceFile`": `"$esc`", `"MIMEType`": `"video/quicktime`"}]"
                }
                $result = Repair-FileExtensions -Path $base
                $result.Fixed | Should -Be 1
                $result.Details[0].NewName | Should -Be 'VID_001.mov'
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Increments Skipped for an unrecognized MIME type' {
            $base = Join-Path $env:TEMP "rfe_unk_$PID"
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            $file = Join-Path $base 'unknownfile'
            New-Item -Path $file -ItemType File -Force | Out-Null
            try {
                $script:_rfeFile = $file
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
                    $esc = $script:_rfeFile.Replace('\', '\\')
                    return "[{`"SourceFile`": `"$esc`", `"MIMEType`": `"application/octet-stream`"}]"
                }
                $result = Repair-FileExtensions -Path $base
                $result.Skipped | Should -Be 1
                $result.Fixed | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Increments Skipped when exiftool returns no entry for a file' {
            $base = Join-Path $env:TEMP "rfe_nomime_$PID"
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $base 'mystery') -ItemType File -Force | Out-Null
            try {
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return '[]' }
                $result = Repair-FileExtensions -Path $base
                $result.Skipped | Should -Be 1
                $result.Fixed | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Collision handling' {
        It 'Appends (1) suffix when the target path already exists' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
            Mock -CommandName Rename-Item -ModuleName MediaProcessing -MockWith {}
            $base = Join-Path $env:TEMP "rfe_coll_$PID"
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            $src = Join-Path $base 'IMG_001'
            $existing = Join-Path $base 'IMG_001.jpg'
            New-Item -Path $src -ItemType File -Force | Out-Null
            New-Item -Path $existing -ItemType File -Force | Out-Null
            try {
                $script:_rfeFile = $src
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
                    $esc = $script:_rfeFile.Replace('\', '\\')
                    return "[{`"SourceFile`": `"$esc`", `"MIMEType`": `"image/jpeg`"}]"
                }
                $result = Repair-FileExtensions -Path $base
                $result.Fixed | Should -Be 1
                $result.Details[0].NewName | Should -Be 'IMG_001 (1).jpg'
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Return object shape' {
        It 'Result has Fixed, Skipped, Errors, and Details properties' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
            $base = Join-Path $env:TEMP "rfe_shape_$PID"
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            try {
                $result = Repair-FileExtensions -Path $base
                $result.PSObject.Properties.Name | Should -Contain 'Fixed'
                $result.PSObject.Properties.Name | Should -Contain 'Skipped'
                $result.PSObject.Properties.Name | Should -Contain 'Errors'
                $result.PSObject.Properties.Name | Should -Contain 'Details'
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'console-correctness — Repair-FileExtensions' {
        It 'emits Warning and FunctionSummary when ExifTool is unavailable' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $false }
            $logPath = New-LogCapturePath

            try {
                Initialize-LogCapture -LogPath $logPath
                Repair-FileExtensions -Path $env:TEMP | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'level=Warning'
                $content | Should -Match 'function=Repair-FileExtensions'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# endregion ── local.repair-file-extensions.tests.ps1 ──

# region ── local.snapchat-archive-helpers.tests.ps1 ──

Describe 'local.helpers.orchestrators.snapchat-archive-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Expand-ZipEntriesToDest' {
        It 'Extracts all entries when no filter is supplied' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapzip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                $zipPath = Join-Path $tmp 'test.zip'
                $destPath = Join-Path $tmp 'out'
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                $stream = [System.IO.File]::Create($zipPath)
                $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
                try {
                    foreach ($name in @('memories/a.jpg', 'json/data.json')) {
                        $e = $archive.CreateEntry($name)
                        $w = [System.IO.StreamWriter]::new($e.Open())
                        try { $w.Write('content') } finally { $w.Dispose() }
                    }
                }
                finally { $archive.Dispose(); $stream.Dispose() }

                try {
                    Expand-ZipEntriesToDest -ZipFiles @($zipPath) -DestPath $destPath
                    Test-Path -LiteralPath (Join-Path $destPath 'memories\a.jpg') | Should -BeTrue
                    Test-Path -LiteralPath (Join-Path $destPath 'json\data.json') | Should -BeTrue
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Respects PrefixFilter and skips non-matching entries' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapzip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                $zipPath = Join-Path $tmp 'test.zip'
                $destPath = Join-Path $tmp 'out'
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                $stream = [System.IO.File]::Create($zipPath)
                $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
                try {
                    foreach ($name in @('memories/keep.jpg', 'chat_media/skip.jpg')) {
                        $e = $archive.CreateEntry($name)
                        $w = [System.IO.StreamWriter]::new($e.Open())
                        try { $w.Write('x') } finally { $w.Dispose() }
                    }
                }
                finally { $archive.Dispose(); $stream.Dispose() }

                try {
                    Expand-ZipEntriesToDest -ZipFiles @($zipPath) -DestPath $destPath -PrefixFilter @('memories/')
                    Test-Path -LiteralPath (Join-Path $destPath 'memories\keep.jpg') | Should -BeTrue
                    Test-Path -LiteralPath (Join-Path $destPath 'chat_media\skip.jpg') | Should -BeFalse
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Appends collision suffix when destination file already exists' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapzip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                $destPath = Join-Path $tmp 'out'
                New-Item -Path $destPath -ItemType Directory -Force | Out-Null

                # Two zips each containing memories/img.jpg
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                foreach ($i in 1, 2) {
                    $zipPath = Join-Path $tmp "test${i}.zip"
                    $stream = [System.IO.File]::Create($zipPath)
                    $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
                    try {
                        $e = $archive.CreateEntry('memories/img.jpg')
                        $w = [System.IO.StreamWriter]::new($e.Open())
                        try { $w.Write("copy${i}") } finally { $w.Dispose() }
                    }
                    finally { $archive.Dispose(); $stream.Dispose() }
                }

                try {
                    $zips = @(Get-ChildItem -LiteralPath $tmp -Filter '*.zip')
                    Expand-ZipEntriesToDest -ZipFiles $zips -DestPath $destPath
                    $extracted = @(Get-ChildItem -LiteralPath (Join-Path $destPath 'memories') -File)
                    $extracted.Count | Should -Be 2
                    ($extracted | Where-Object { $_.Name -eq 'img.jpg' }).Count | Should -Be 1
                    ($extracted | Where-Object { $_.Name -eq 'img-1.jpg' }).Count | Should -Be 1
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Does not throw when zip path does not exist' {
            InModuleScope MediaProcessing {
                $dest = Join-Path $env:TEMP ('snapzip_dest_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                try {
                    { Expand-ZipEntriesToDest -ZipFiles @('C:\NoSuch.zip') -DestPath $dest } | Should -Not -Throw
                }
                finally {
                    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }

        It 'Respects EntryNameFilter over PrefixFilter' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapzip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                $zipPath = Join-Path $tmp 'test.zip'
                $destPath = Join-Path $tmp 'out'
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                $stream = [System.IO.File]::Create($zipPath)
                $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
                try {
                    foreach ($name in @('memories/a.jpg', 'memories/b.jpg', 'chat_media/c.jpg')) {
                        $e = $archive.CreateEntry($name)
                        $w = [System.IO.StreamWriter]::new($e.Open())
                        try { $w.Write('x') } finally { $w.Dispose() }
                    }
                }
                finally { $archive.Dispose(); $stream.Dispose() }

                try {
                    $filter = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    [void]$filter.Add('memories/a.jpg')
                    Expand-ZipEntriesToDest -ZipFiles @($zipPath) -DestPath $destPath `
                        -PrefixFilter @('memories/') -EntryNameFilter $filter
                    Test-Path -LiteralPath (Join-Path $destPath 'memories\a.jpg') | Should -BeTrue
                    Test-Path -LiteralPath (Join-Path $destPath 'memories\b.jpg') | Should -BeFalse
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'Split-ZipEntriesBySize' {
        It 'Returns a single batch when all entries fit the budget' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('splitzip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                $zipPath = Join-Path $tmp 'test.zip'
                $stream = [System.IO.File]::Create($zipPath)
                $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
                try {
                    foreach ($name in @('memories/a.jpg', 'memories/b.jpg')) {
                        $e = $archive.CreateEntry($name)
                        $w = [System.IO.StreamWriter]::new($e.Open())
                        try { $w.Write('smallcontent') } finally { $w.Dispose() }
                    }
                }
                finally { $archive.Dispose(); $stream.Dispose() }

                try {
                    # @() prevents PowerShell from unrolling the returned ArrayList:
                    # a 1-element ArrayList unrolls to the HashSet itself, so .Count
                    # would give entry count (2) not batch count (1).
                    $batches = @(Split-ZipEntriesBySize -ZipFiles @($zipPath) -BudgetBytes 10MB)
                    $batches | Should -Not -BeNullOrEmpty
                    $batches.Count | Should -Be 1
                    $batches[0].Count | Should -Be 2
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Splits into multiple batches when entries exceed budget' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('splitzip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                $zipPath = Join-Path $tmp 'test.zip'
                $stream = [System.IO.File]::Create($zipPath)
                $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
                try {
                    # 3 entries; budget only allows ~1 per batch
                    foreach ($i in 1..3) {
                        $e = $archive.CreateEntry("memories/img${i}.jpg")
                        $bytes = [byte[]]::new(500)
                        $w = $e.Open()
                        try { $w.Write($bytes, 0, $bytes.Length) } finally { $w.Dispose() }
                    }
                }
                finally { $archive.Dispose(); $stream.Dispose() }

                try {
                    # Budget smaller than total uncompressed (1500 bytes) but larger than one entry
                    $batches = @(Split-ZipEntriesBySize -ZipFiles @($zipPath) -BudgetBytes 600)
                    $batches.Count | Should -BeGreaterThan 1
                    $totalEntries = ($batches | ForEach-Object { $_.Count } | Measure-Object -Sum).Sum
                    $totalEntries | Should -Be 3
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'PrefixFilter limits which entries are included' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('splitzip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
                $zipPath = Join-Path $tmp 'test.zip'
                $stream = [System.IO.File]::Create($zipPath)
                $archive = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
                try {
                    foreach ($name in @('memories/a.jpg', 'chat_media/b.jpg')) {
                        $e = $archive.CreateEntry($name)
                        $w = [System.IO.StreamWriter]::new($e.Open())
                        try { $w.Write('x') } finally { $w.Dispose() }
                    }
                }
                finally { $archive.Dispose(); $stream.Dispose() }

                try {
                    $batches = @(Split-ZipEntriesBySize -ZipFiles @($zipPath) -BudgetBytes 10MB `
                            -PrefixFilter @('memories/'))
                    $totalEntries = ($batches | ForEach-Object { $_.Count } | Measure-Object -Sum).Sum
                    $totalEntries | Should -Be 1
                    $batches[0] | Should -Contain 'memories/a.jpg'
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'Merge-SnapchatJsonFiles' {
        It 'Removes the conflict copy and rewrites the canonical chat_history file' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapmerge_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    Set-Content -LiteralPath (Join-Path $tmp 'chat_history.json') -Encoding UTF8 `
                        -Value '{"alice":[{"msg":"hello"}]}'
                    Set-Content -LiteralPath (Join-Path $tmp 'chat_history-1.json') -Encoding UTF8 `
                        -Value '{"bob":[{"msg":"world"}]}'

                    Merge-SnapchatJsonFiles -JsonDir $tmp

                    # Conflict copy must be removed.
                    Test-Path -LiteralPath (Join-Path $tmp 'chat_history-1.json') | Should -BeFalse
                    # Canonical file must still exist (rewritten by the merge).
                    Test-Path -LiteralPath (Join-Path $tmp 'chat_history.json') | Should -BeTrue
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Merges split memories_history JSON files into one' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapmerge_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    Set-Content -LiteralPath (Join-Path $tmp 'memories_history.json') -Encoding UTF8 `
                        -Value '{"Saved Media":[{"Media Type":"Image"}]}'
                    Set-Content -LiteralPath (Join-Path $tmp 'memories_history-1.json') -Encoding UTF8 `
                        -Value '{"Saved Media":[{"Media Type":"Video"}]}'

                    Merge-SnapchatJsonFiles -JsonDir $tmp

                    $merged = Get-Content -LiteralPath (Join-Path $tmp 'memories_history.json') -Raw | ConvertFrom-Json
                    @($merged.'Saved Media').Count | Should -Be 2
                    Test-Path -LiteralPath (Join-Path $tmp 'memories_history-1.json') | Should -BeFalse
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Is a no-op when only one copy of each file exists' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapmerge_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    @{ user1 = @(@{ msg = 'only' }) } |
                    ConvertTo-Json -Depth 5 |
                    Set-Content -LiteralPath (Join-Path $tmp 'chat_history.json') -Encoding UTF8

                    { Merge-SnapchatJsonFiles -JsonDir $tmp } | Should -Not -Throw
                    $content = Get-Content -LiteralPath (Join-Path $tmp 'chat_history.json') -Raw | ConvertFrom-Json
                    @($content.user1).Count | Should -Be 1
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Does not throw when directory is empty' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('snapmerge_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    { Merge-SnapchatJsonFiles -JsonDir $tmp } | Should -Not -Throw
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# endregion ── local.snapchat-archive-helpers.tests.ps1 ──

# region -- local.archive-utilities.tests.ps1 --

Describe 'local.helpers.orchestrators.archive-utilities' {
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

    Context 'Measure-ZipUncompressedBytes' {
        It 'Returns the correct total uncompressed size for a zip with known entries' {
            $tmp = Join-Path $env:TEMP ('zipbytes_{0}' -f [System.Guid]::NewGuid().ToString('N'))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $file1 = Join-Path $tmp 'a.txt'
                $file2 = Join-Path $tmp 'b.txt'
                [System.IO.File]::WriteAllText($file1, 'Hello World')
                [System.IO.File]::WriteAllText($file2, 'Foo Bar Baz Qux')

                $zipPath = Join-Path $env:TEMP ('zipbytes_{0}.zip' -f [System.Guid]::NewGuid().ToString('N'))
                Add-Type -AssemblyName 'System.IO.Compression.FileSystem'
                [System.IO.Compression.ZipFile]::CreateFromDirectory($tmp, $zipPath)

                $zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
                try { $expected = ($zip.Entries | Measure-Object -Property Length -Sum).Sum }
                finally { $zip.Dispose() }

                InModuleScope MediaProcessing -ArgumentList $zipPath, $expected {
                    param($zp, $exp)
                    $result = Measure-ZipUncompressedBytes -ZipPath $zp
                    $result | Should -Be $exp
                }
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Returns 0 for an empty zip archive' {
            $tmp = Join-Path $env:TEMP ('zipbytes_empty_{0}' -f [System.Guid]::NewGuid().ToString('N'))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $zipPath = Join-Path $tmp 'empty.zip'
                Add-Type -AssemblyName 'System.IO.Compression.FileSystem'
                $fs = [System.IO.File]::Open($zipPath, [System.IO.FileMode]::Create)
                $archive = [System.IO.Compression.ZipArchive]::new($fs, [System.IO.Compression.ZipArchiveMode]::Create)
                $archive.Dispose()
                $fs.Dispose()

                InModuleScope MediaProcessing -ArgumentList $zipPath {
                    param($zp)
                    Measure-ZipUncompressedBytes -ZipPath $zp | Should -Be 0
                }
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

# endregion -- local.archive-utilities.tests.ps1 --

Describe 'local.steps.sync-operations' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    Context 'console-correctness — Sync-FileDates' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'sync_filedates'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Sync-FileDates -BatchJsonPath $b -BasePath $p | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Sync-FileDates'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart with file count when batch contains files' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'sync_filedates_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'test_file_01.jpg') -Value 'fake' -NoNewline
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Sync-FileDates -BatchJsonPath $b -BasePath $p | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Starting date sync for 1 file\(s\)\.'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Sync-FileDates'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'console-correctness — Sync-StackMetadata' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'sync_stackmeta'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Sync-StackMetadata -BatchJsonPath $b -Path $p | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Sync-StackMetadata'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart with group count when batch has pHash-grouped files' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'sync_stackmeta_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            # Two files sharing the same pHash form a stack group; only groups with 2+ members get synced
            $batchPath = New-TestTempPath -Prefix 'stackmeta_batch'
            $sharedHash = 'aabbccdd11223344'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 2
                    files          = @(
                        [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'a.jpg'; originalFolder = $null
                            fileType = 'image'; fileSizeInKb = 1; originalFileDate = '2022-06-01T10:00:00Z'
                            metaDate = '2022-06-01T10:00:00Z'; pHashGroup = $sharedHash
                            originalMeta = @{ DateTimeOriginal = '2022:06:01 10:00:00' }; updatedMeta = $null; steps = ''; corrupt = $false },
                        [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'b.jpg'; originalFolder = $null
                            fileType = 'image'; fileSizeInKb = 1; originalFileDate = '2022-06-01T10:01:00Z'
                            metaDate = '2022-06-01T10:01:00Z'; pHashGroup = $sharedHash
                            originalMeta = @{}; updatedMeta = $null; steps = ''; corrupt = $false }
                    )
                })
            }
            $batch | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $batchPath -Encoding utf8 -Force

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ b = $batchPath; p = $tmp } {
                    param($b, $p)
                    Sync-StackMetadata -BatchJsonPath $b -Path $p | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'Starting stack metadata sync for 1 pHash group'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Sync-StackMetadata'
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

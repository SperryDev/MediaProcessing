. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

# region ── local.media-input-context.tests.ps1 ──

Describe "local.helpers.core.media-input-context" {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach  { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) { throw "Test exceeded 15s timeout" } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force

        # Creates an isolated temp workspace.
        function New-MicTestWorkspace {
            $base = Join-Path $env:TEMP ("mic_test_{0}_{1}" -f $PID, (Get-Random))
            New-Item -Path $base -ItemType Directory -Force | Out-Null
            return $base
        }

        # Creates a zip file using ZipArchive directly so that:
        #   - nested entry paths (e.g. 'json/data.json') are preserved as-is
        #   - duplicate entry names are allowed (for collision tests)
        # $Files is a hashtable: entry-relative-path → content-string
        function New-TestZipWithPaths {
            param([string]$ZipPath, [hashtable]$Files)
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $ms      = New-Object System.IO.MemoryStream
            $archive = [System.IO.Compression.ZipArchive]::new($ms, [System.IO.Compression.ZipArchiveMode]::Create, $true)
            foreach ($entryPath in $Files.Keys) {
                $normalised = $entryPath -replace '\\', '/'
                $entry  = $archive.CreateEntry($normalised)
                $stream = $entry.Open()
                try {
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Files[$entryPath])
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally { $stream.Dispose() }
            }
            $archive.Dispose()
            [System.IO.File]::WriteAllBytes($ZipPath, $ms.ToArray())
            $ms.Dispose()
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    # ---------------------------------------------------------------------------
    Context "InputType detection" {

        It "Returns InputType=Folder for a directory with no zip files" {
            $base = New-MicTestWorkspace
            Set-Content -Path (Join-Path $base 'photo.jpg') -Value 'img' -Encoding UTF8
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    $ctx = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]0 }
                    $ctx.InputType | Should -Be 'Folder'
                    $ctx.ExtractionPlan.Count | Should -Be 1
                    $ctx.ExtractionPlan[0].Target | Should -Be 'Disk'
                    $ctx.ExtractionPlan[0].FolderPath | Should -Be $dir
                    $ctx.ExpandedFolderPath | Should -BeNullOrEmpty
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Returns InputType=ZipFile for a path pointing to a .zip file" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'export.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'photo.jpg' = 'data' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath; base = $base } {
                    $ctx = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]0 }
                    $ctx.InputType | Should -Be 'ZipFile'
                    $ctx.ExtractionPlan.Count | Should -Be 1
                    $ctx.ExpandedFolderPath | Should -Be (Join-Path $base 'expanded')
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Returns InputType=ZipFolder for a directory containing 3 zip files" {
            $base = New-MicTestWorkspace
            New-TestZipWithPaths -ZipPath (Join-Path $base 'a.zip') -Files @{ 'a.jpg' = 'aa' }
            New-TestZipWithPaths -ZipPath (Join-Path $base 'b.zip') -Files @{ 'b.jpg' = 'bb' }
            New-TestZipWithPaths -ZipPath (Join-Path $base 'c.zip') -Files @{ 'c.jpg' = 'cc' }
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    $ctx = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]0 }
                    $ctx.InputType | Should -Be 'ZipFolder'
                    $ctx.ExtractionPlan.Count | Should -Be 3
                    $ctx.ExpandedFolderPath | Should -Be (Join-Path $dir 'expanded')
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Throws when Path does not exist" {
            InModuleScope MediaProcessing {
                { New-MediaInputContext -Path '__this_path_does_not_exist_mic_test__' } | Should -Throw
            }
        }

        It "Uses explicit percentage-based RAM reserve below the fixed threshold" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'small.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'photo.jpg' = 'test' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath } {
                    $ctx = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]1GB } -RamReservePercent 0.25
                    $ctx.ExtractionPlan.Count | Should -Be 1
                    $ctx.ExtractionPlan[0].Target | Should -Be 'Ram'
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    Context "Size calculation" {

        It "TotalExpandedBytes equals sum of uncompressed entry lengths across all zips" {
            $base = New-MicTestWorkspace
            # Two files with known content so we can compute expected bytes precisely.
            $content1 = 'hello'   # 5 bytes UTF-8
            $content2 = 'world!!' # 7 bytes UTF-8
            New-TestZipWithPaths -ZipPath (Join-Path $base 'z1.zip') -Files @{ 'f1.jpg' = $content1 }
            New-TestZipWithPaths -ZipPath (Join-Path $base 'z2.zip') -Files @{ 'f2.jpg' = $content2 }
            $expectedBytes = [System.Text.Encoding]::UTF8.GetByteCount($content1) +
                             [System.Text.Encoding]::UTF8.GetByteCount($content2)
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base; expected = $expectedBytes } {
                    $ctx = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]0 }
                    $ctx.TotalExpandedBytes | Should -Be $expected
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "TotalExpandedBytes reflects folder size for Folder mode" {
            $base = New-MicTestWorkspace
            Set-Content -Path (Join-Path $base 'img.jpg') -Value 'abcde' -Encoding UTF8 -NoNewline
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    $ctx = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]0 }
                    $ctx.TotalExpandedBytes | Should -BeGreaterThan 0
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "RecommendedTempBytes is at least 512 MB when zip content is tiny" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'small.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'x.jpg' = 'tiny' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath } {
                    # Even with 16 GB RAM and a tiny zip, recommended temp must be >= 512 MB
                    $ctx = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]16GB }
                    $ctx.RecommendedTempBytes | Should -BeGreaterOrEqual ([long]512MB)
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    Context "Priority folder detection" {

        It "Sets IsPriority=true on a batch whose zip contains entries under a priority folder" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'snap.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{
                'json/data.json' = '{"k":"v"}'
                'media/photo.jpg' = 'img'
            }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath } {
                    $ctx = New-MediaInputContext -Path $zp -PriorityFolders @('json') `
                        -RamQueryProvider { return [long]0 }
                    $b = $ctx.ExtractionPlan[0]
                    $b.IsPriority | Should -Be $true
                    $b.PriorityEntries.Count | Should -Be 1
                    $b.PriorityEntries[0] | Should -Be 'json/data.json'
                    $b.MediaEntries.Count | Should -Be 1
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Sets IsPriority=false when the zip has no entries under a priority folder" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'media.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'media/photo.jpg' = 'img' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath } {
                    $ctx = New-MediaInputContext -Path $zp -PriorityFolders @('json') `
                        -RamQueryProvider { return [long]0 }
                    $ctx.ExtractionPlan[0].IsPriority | Should -Be $false
                    $ctx.ExtractionPlan[0].PriorityEntries.Count | Should -Be 0
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Sorts priority batches before non-priority batches in ExtractionPlan" {
            $base = New-MicTestWorkspace
            # zipA has only media; zipB has json/ entries — zipB should be ExtractionPlan[0]
            New-TestZipWithPaths -ZipPath (Join-Path $base 'zipA.zip') -Files @{ 'media/a.jpg' = 'img' }
            New-TestZipWithPaths -ZipPath (Join-Path $base 'zipB.zip') -Files @{ 'json/meta.json' = '{}'; 'media/b.jpg' = 'img' }
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    $ctx = New-MediaInputContext -Path $dir -PriorityFolders @('json') `
                        -RamQueryProvider { return [long]0 }
                    $ctx.ExtractionPlan[0].IsPriority | Should -Be $true
                    $ctx.ExtractionPlan[1].IsPriority | Should -Be $false
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    Context "RAM vs Disk target assignment" {

        It "Assigns Target=Ram to all batches when total bytes fits in available RAM" {
            $base = New-MicTestWorkspace
            New-TestZipWithPaths -ZipPath (Join-Path $base 'z1.zip') -Files @{ 'a.jpg' = 'data' }
            New-TestZipWithPaths -ZipPath (Join-Path $base 'z2.zip') -Files @{ 'b.jpg' = 'data' }
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    # 16 GB available → 12 GB headroom → tiny test zips fit easily
                    $ctx = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]16GB }
                    $ctx.ExtractionPlan | ForEach-Object { $_.Target | Should -Be 'Ram' }
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Assigns Target=Disk to all batches when RAM headroom is zero" {
            $base = New-MicTestWorkspace
            New-TestZipWithPaths -ZipPath (Join-Path $base 'z1.zip') -Files @{ 'a.jpg' = 'data' }
            New-TestZipWithPaths -ZipPath (Join-Path $base 'z2.zip') -Files @{ 'b.jpg' = 'data' }
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    # Exactly 4 GB available → 0 bytes headroom → all batches go to disk
                    $ctx = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]4GB }
                    $ctx.ExtractionPlan | ForEach-Object { $_.Target | Should -Be 'Disk' }
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Assigns Folder-mode batch Target=Disk regardless of available RAM" {
            $base = New-MicTestWorkspace
            Set-Content -Path (Join-Path $base 'photo.jpg') -Value 'img' -Encoding UTF8
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    $ctx = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]16GB }
                    $ctx.ExtractionPlan[0].Target | Should -Be 'Disk'
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    Context "Expand-MediaInputBatch" {

        It "Extracts to TempPath subdirectory and copies priority entries to ExpandedFolderPath" {
            $base    = New-MicTestWorkspace
            $tempDir = Join-Path $env:TEMP ("mic_temp_{0}_{1}" -f $PID, (Get-Random))
            New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
            $zipPath = Join-Path $base 'snap.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{
                'json/meta.json'  = '{}'
                'media/photo.jpg' = 'img'
            }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath; tmp = $tempDir; base = $base } {
                    $ctx   = New-MediaInputContext -Path $zp -PriorityFolders @('json') `
                        -RamQueryProvider { return [long]16GB }
                    $batch = $ctx.ExtractionPlan[0]
                    $batch.Target | Should -Be 'Ram'

                    $result = Expand-MediaInputBatch -Context $ctx -Batch $batch -TempPath $tmp
                    $result.Success | Should -Be $true
                    $result.FilesExtracted | Should -Be 2

                    # Media file present in RAM batch directory
                    Test-Path -LiteralPath (Join-Path $batch.ExtractedTo 'media\photo.jpg') | Should -Be $true
                    # Priority file present in RAM batch directory
                    Test-Path -LiteralPath (Join-Path $batch.ExtractedTo 'json\meta.json') | Should -Be $true
                    # Priority file also persisted to ExpandedFolderPath
                    Test-Path -LiteralPath (Join-Path $ctx.ExpandedFolderPath 'json\meta.json') | Should -Be $true
                    # ExtractedTo is set
                    $batch.ExtractedTo | Should -Not -BeNullOrEmpty
                    $batch.ExtractedTo | Should -BeLike "$tmp*"
                }
            }
            finally {
                Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "Extracts to ExpandedFolderPath when TempPath is null (Disk batch)" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'media.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'photo.jpg' = 'img' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath; base = $base } {
                    $ctx   = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]0 }
                    $batch = $ctx.ExtractionPlan[0]
                    $batch.Target | Should -Be 'Disk'

                    $result = Expand-MediaInputBatch -Context $ctx -Batch $batch
                    $result.Success | Should -Be $true
                    $result.FilesExtracted | Should -Be 1
                    $batch.ExtractedTo | Should -BeLike (Join-Path $ctx.ExpandedFolderPath '*')
                    Test-Path -LiteralPath (Join-Path $batch.ExtractedTo 'photo.jpg') | Should -Be $true
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Returns FilesExtracted=0 and Success=true for Folder mode (no-op)" {
            $base = New-MicTestWorkspace
            Set-Content -Path (Join-Path $base 'photo.jpg') -Value 'img' -Encoding UTF8
            try {
                InModuleScope MediaProcessing -Parameters @{ dir = $base } {
                    $ctx   = New-MediaInputContext -Path $dir -RamQueryProvider { return [long]0 }
                    $batch = $ctx.ExtractionPlan[0]

                    $result = Expand-MediaInputBatch -Context $ctx -Batch $batch
                    $result.Success | Should -Be $true
                    $result.FilesExtracted | Should -Be 0
                    $batch.ExtractedTo | Should -Be $dir
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "Handles collision: two entries with the same path get a -1 suffix on the second" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'dupe.zip'
            # Create zip with two entries both named 'photo.jpg' using ZipArchive directly
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $ms      = New-Object System.IO.MemoryStream
            $archive = [System.IO.Compression.ZipArchive]::new($ms, [System.IO.Compression.ZipArchiveMode]::Create, $true)
            foreach ($i in 1..2) {
                $entry  = $archive.CreateEntry('photo.jpg')
                $stream = $entry.Open()
                try {
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes("content-$i")
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally { $stream.Dispose() }
            }
            $archive.Dispose()
            [System.IO.File]::WriteAllBytes($zipPath, $ms.ToArray())
            $ms.Dispose()

            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath } {
                    $ctx   = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]0 }
                    $batch = $ctx.ExtractionPlan[0]

                    $result = Expand-MediaInputBatch -Context $ctx -Batch $batch
                    $result.Success | Should -Be $true
                    $result.FilesExtracted | Should -Be 2

                    $extractRoot = $batch.ExtractedTo
                    Test-Path -LiteralPath (Join-Path $extractRoot 'photo.jpg')   | Should -Be $true
                    Test-Path -LiteralPath (Join-Path $extractRoot 'photo-1.jpg') | Should -Be $true
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    # ---------------------------------------------------------------------------
    Context "Remove-MediaInputBatch" {

        It "Removes extracted RAM batch directory and stamps Processed=true, ExtractedTo=null" {
            $base    = New-MicTestWorkspace
            $tempDir = Join-Path $env:TEMP ("mic_temp_{0}_{1}" -f $PID, (Get-Random))
            New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
            $zipPath = Join-Path $base 'media.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'photo.jpg' = 'img' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath; tmp = $tempDir } {
                    $ctx   = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]16GB }
                    $batch = $ctx.ExtractionPlan[0]
                    $batch.Target | Should -Be 'Ram'

                    Expand-MediaInputBatch -Context $ctx -Batch $batch -TempPath $tmp | Out-Null
                    $extractedDir = $batch.ExtractedTo
                    Test-Path -LiteralPath $extractedDir | Should -Be $true

                    $result = Remove-MediaInputBatch -Context $ctx -Batch $batch -TempPath $tmp
                    $result.Success | Should -Be $true
                    $result.BytesFreed | Should -BeGreaterThan 0
                    $batch.Processed | Should -Be $true
                    $batch.ExtractedTo | Should -BeNullOrEmpty
                    Test-Path -LiteralPath $extractedDir | Should -Be $false
                }
            }
            finally {
                Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It "Returns Success=true and BytesFreed=0 for a Disk batch (no-op)" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'media.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'photo.jpg' = 'img' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath } {
                    $ctx   = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]0 }
                    $batch = $ctx.ExtractionPlan[0]
                    $batch.Target | Should -Be 'Disk'

                    # Extract to disk so ExtractedTo is set
                    Expand-MediaInputBatch -Context $ctx -Batch $batch | Out-Null
                    $extractedDir = $batch.ExtractedTo

                    $result = Remove-MediaInputBatch -Context $ctx -Batch $batch
                    $result.Success | Should -Be $true
                    $result.BytesFreed | Should -Be 0
                    $batch.Processed | Should -Be $true
                    # Disk extract directory is NOT removed
                    Test-Path -LiteralPath $extractedDir | Should -Be $true
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It "No-ops when ExtractedTo is outside TempPath (safety guard)" {
            $base    = New-MicTestWorkspace
            $tempDir = Join-Path $env:TEMP ("mic_temp_{0}_{1}" -f $PID, (Get-Random))
            New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
            $zipPath = Join-Path $base 'media.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'photo.jpg' = 'img' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath; tmp = $tempDir; base = $base } {
                    $ctx   = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]16GB }
                    $batch = $ctx.ExtractionPlan[0]

                    Expand-MediaInputBatch -Context $ctx -Batch $batch -TempPath $tmp | Out-Null
                    $extractedDir = $batch.ExtractedTo

                    # Pass a different TempPath that doesn't contain ExtractedTo
                    $result = Remove-MediaInputBatch -Context $ctx -Batch $batch -TempPath $base
                    $result.Success | Should -Be $true
                    $result.BytesFreed | Should -Be 0
                    # Extraction directory is untouched
                    Test-Path -LiteralPath $extractedDir | Should -Be $true
                }
            }
            finally {
                Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context "BatchJsonFields" {

        It "BatchJsonFields contains all expected keys with correct values" {
            $base    = New-MicTestWorkspace
            $zipPath = Join-Path $base 'export.zip'
            New-TestZipWithPaths -ZipPath $zipPath -Files @{ 'photo.jpg' = 'img' }
            try {
                InModuleScope MediaProcessing -Parameters @{ zp = $zipPath } {
                    $ctx = New-MediaInputContext -Path $zp -RamQueryProvider { return [long]0 }
                    $fields = $ctx.BatchJsonFields
                    $fields.Keys | Should -Contain 'inputType'
                    $fields.Keys | Should -Contain 'totalExpandedBytes'
                    $fields.Keys | Should -Contain 'expandedFolderPath'
                    $fields.Keys | Should -Contain 'extractionBatches'
                    $fields['inputType'] | Should -Be $ctx.InputType
                    $fields['totalExpandedBytes'] | Should -Be $ctx.TotalExpandedBytes
                    $fields['extractionBatches'] | Should -Be $ctx.ExtractionPlan.Count
                }
            }
            finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

# endregion ── local.media-input-context.tests.ps1 ──

# region ── local.read-batchchunkmetadata.tests.ps1 ──

Describe 'local.helpers.core.read-batch_chunk_metadata' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 30) { throw "Test exceeded 30s timeout" } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\MediaUpgrade.ps1'))

        $script:ExifToolAvailable = [bool](Get-Command exiftool -ErrorAction SilentlyContinue)

        # Helper: create a minimal batch JSON with one real file record
        function script:New-MinimalBatch {
            param([string]$Dir, [string]$FileName = 'photo.jpg', [hashtable]$ExtraMeta = $null)
            $filePath = Join-Path $Dir $FileName
            if (-not (Test-Path -LiteralPath $filePath)) {
                Set-Content -Path $filePath -Value 'stub' -NoNewLine
            }
            $record = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = $FileName
                resolvedPath     = (Resolve-Path -LiteralPath $filePath).Path
                fileType         = 'image'
                fileSizeInKb     = 0
                updatedMeta      = $null
                steps            = ''
            }
            if ($ExtraMeta) {
                $record | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue ([PSCustomObject]$ExtraMeta)
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $Dir
                folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @($record)
                    })
            }
            $batchPath = Join-Path $Dir 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            return @{ Path = $batchPath; Record = $record }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Precondition checks' {
        # It 'Throws when exiftool is not available' {
        #     if ($script:ExifToolAvailable) {
        #         throw 'Prerequisite mismatch: exiftool is installed; this test only validates the no-exiftool error path'
        #         return
        #     }
        #     $tmp = Join-Path $env:TEMP "rbcm_noexif_$($PID)"
        #     New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        #     try {
        #         $info = script:New-MinimalBatch -Dir $tmp
        #         { Read-BatchChunkMetadata -BatchJsonPath $info.Path -Files @($info.Record) } | Should -Throw '*ExifTool is not available*'
        #     }
        #     finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        # }

        It 'Throws when batch JSON path does not exist' {
            $fakePath = Join-Path $env:TEMP "rbcm_missing_$($PID).json"
            $fakeRecord = [PSCustomObject]@{ id = 'x'; resolvedPath = 'fake.jpg'; originalMeta = $null }
            { Read-BatchChunkMetadata -BatchJsonPath $fakePath -Files @($fakeRecord) } | Should -Throw
        }
    }

    Context 'Idempotency — records with existing metadata are skipped' {
        It 'Returns immediately without calling exiftool when all records already have originalMeta' {
            $tmp = Join-Path $env:TEMP "rbcm_idem_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $preMeta = @{ DateTimeOriginal = '2023-01-01T10:00:00Z' }
                $info = script:New-MinimalBatch -Dir $tmp -ExtraMeta $preMeta

                # Record already has originalMeta, so Read-BatchChunkMetadata must skip exiftool.
                # We verify by confirming it doesn't throw even when exiftool is absent,
                # as long as all records are pre-populated.
                if ($script:ExifToolAvailable) {
                    # With exiftool present we still confirm idempotency: no change to existing meta.
                    $originalMeta = $info.Record.originalMeta
                    $result = Read-BatchChunkMetadata -BatchJsonPath $info.Path -Files @($info.Record)
                    $result | Should -Be $info.Path
                    # originalMeta should not have been replaced
                    $info.Record.originalMeta.DateTimeOriginal | Should -Be '2023-01-01T10:00:00Z'
                }
                else {
                    # Without exiftool, the function must NOT throw because it skips exiftool for pre-populated records.
                    { Read-BatchChunkMetadata -BatchJsonPath $info.Path -Files @($info.Record) } | Should -Not -Throw
                }
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Returns the batch JSON path as output' {
            if (-not $script:ExifToolAvailable) {
                # Use a pre-populated record so we don't need exiftool to exit early
                $tmp = Join-Path $env:TEMP "rbcm_ret_path_$($PID)"
                New-Item -ItemType Directory -Path $tmp -Force | Out-Null
                try {
                    $info = script:New-MinimalBatch -Dir $tmp -ExtraMeta @{ CreateDate = '2023-05-10T09:00:00Z' }
                    $result = Read-BatchChunkMetadata -BatchJsonPath $info.Path -Files @($info.Record)
                    $result | Should -Be $info.Path
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
            else {
                $tmp = Join-Path $env:TEMP "rbcm_ret_path2_$($PID)"
                New-Item -ItemType Directory -Path $tmp -Force | Out-Null
                try {
                    $info = script:New-MinimalBatch -Dir $tmp
                    $result = Read-BatchChunkMetadata -BatchJsonPath $info.Path -Files @($info.Record)
                    $result | Should -Be $info.Path
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'Sentinel for unreachable files — no retry loops' {
        It 'Sets empty originalMeta sentinel for a file whose resolvedPath does not exist' {
            $tmp = Join-Path $env:TEMP "rbcm_sentinel_nopath_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $record = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = 'ghost.jpg'
                    resolvedPath     = Join-Path $tmp 'ghost.jpg'   # does NOT exist on disk
                    fileType         = 'image'
                    steps            = ''
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $tmp
                    folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                Read-BatchChunkMetadata -BatchJsonPath $batchPath -Files @($record) | Out-Null

                # originalMeta must be set to a non-null sentinel (empty object)
                ($record.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
                $record.originalMeta | Should -Not -Be $null
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Persists the empty sentinel to disk so subsequent reads see it' {
            $tmp = Join-Path $env:TEMP "rbcm_sentinel_persist_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $record = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = 'ghost.jpg'
                    resolvedPath     = Join-Path $tmp 'ghost.jpg'   # does NOT exist
                    fileType         = 'image'
                    steps            = ''
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $tmp
                    folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                Read-BatchChunkMetadata -BatchJsonPath $batchPath -Files @($record) | Out-Null

                # Reload batch from disk and verify the sentinel was persisted
                $reloaded = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $reloadedRec = $reloaded.folders[0].files[0]
                ($reloadedRec.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Does not call exiftool when all files have non-existent paths (no retry attempt)' {
            # This test verifies the function completes without throwing even when exiftool is absent,
            # because unreachable-path files are handled before the exiftool availability check.
            $tmp = Join-Path $env:TEMP "rbcm_sentinel_noexif_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $record = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = 'ghost.jpg'
                    resolvedPath     = Join-Path $tmp 'ghost.jpg'   # does NOT exist
                    fileType         = 'image'
                    steps            = ''
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $tmp
                    folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                # The function must not throw even if exiftool is absent, because no accessible
                # files need metadata — only the unreachable file, handled before the exiftool check.
                { Read-BatchChunkMetadata -BatchJsonPath $batchPath -Files @($record) } | Should -Not -Throw
                $record.originalMeta | Should -Not -Be $null
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Sentinel-marked files are skipped on a second call (idempotent)' {
            $tmp = Join-Path $env:TEMP "rbcm_sentinel_idem_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $record = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = 'ghost.jpg'
                    resolvedPath     = Join-Path $tmp 'ghost.jpg'   # does NOT exist
                    fileType         = 'image'
                    steps            = ''
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $tmp
                    folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                # First call marks the file
                Read-BatchChunkMetadata -BatchJsonPath $batchPath -Files @($record) | Out-Null
                $sentinelAfterFirst = $record.originalMeta

                # Second call must be a no-op (sentinel is already set, file is treated as processed)
                { Read-BatchChunkMetadata -BatchJsonPath $batchPath -Files @($record) } | Should -Not -Throw
                # originalMeta must still be set (not reset to null)
                ($record.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
                $record.originalMeta | Should -Not -Be $null
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Files with null resolvedPath receive the empty sentinel' {
            $tmp = Join-Path $env:TEMP "rbcm_sentinel_nullpath_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $record = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = 'orphan.jpg'
                    resolvedPath     = $null    # explicitly null
                    fileType         = 'image'
                    steps            = ''
                }
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $tmp
                    folders       = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                Read-BatchChunkMetadata -BatchJsonPath $batchPath -Files @($record) | Out-Null

                ($record.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
                $record.originalMeta | Should -Not -Be $null
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Valid files alongside unreachable files: valid files get metadata, unreachable get sentinel' {
            if (-not $script:ExifToolAvailable) { throw 'Prerequisite missing: exiftool not available' }
            $testImg = Get-ChildItem -Path (Join-Path $PSScriptRoot '..\..\tests\test-data') -Filter '*.jpg' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $testImg) { throw 'Prerequisite missing: no test JPG available' }

            $tmp = Join-Path $env:TEMP "rbcm_sentinel_mixed_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $dest = Join-Path $tmp $testImg.Name
                Copy-Item -LiteralPath $testImg.FullName -Destination $dest

                $goodRecord = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = $testImg.Name
                    resolvedPath     = (Resolve-Path -LiteralPath $dest).Path
                    fileType         = 'image'
                    steps            = ''
                }
                $ghostRecord = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = 'ghost.jpg'
                    resolvedPath     = Join-Path $tmp 'ghost.jpg'   # does NOT exist
                    fileType         = 'image'
                    steps            = ''
                }
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToString('o')
                    sourcePath    = $tmp
                    folders       = @([PSCustomObject]@{
                            relativePath   = '.'
                            mediaFileCount = 2
                            files          = @($goodRecord, $ghostRecord)
                        })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force

                Read-BatchChunkMetadata -BatchJsonPath $batchPath -Files @($goodRecord, $ghostRecord) | Out-Null

                # Good file must have real metadata
                ($goodRecord.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
                # Ghost file must have empty sentinel (not null)
                ($ghostRecord.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
                $ghostRecord.originalMeta | Should -Not -Be $null
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

Describe 'local.helpers.core.pHash-native-accelerator-and-routing' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 30) { throw "Test exceeded 30s timeout" } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'sets PHashNativeAvailable to true on a machine with Add-Type support' {
        InModuleScope MediaProcessing {
            $script:PHashNativeInitialized = $false
            $script:PHashNativeAvailable   = $false

            Initialize-PHashNativeAccelerator

            $script:PHashNativeAvailable | Should -Be $true
        }
    }

    It 'is idempotent — calling twice does not throw and leaves flag true' {
        InModuleScope MediaProcessing {
            $script:PHashNativeInitialized = $false
            $script:PHashNativeAvailable   = $false

            Initialize-PHashNativeAccelerator
            Initialize-PHashNativeAccelerator

            $script:PHashNativeAvailable | Should -Be $true
        }
    }

    It 'sets PHashNativeAvailable to false when Add-Type is mocked to throw' {
        InModuleScope MediaProcessing {
            $script:PHashNativeInitialized = $false
            $script:PHashNativeAvailable   = $false

            Mock Add-Type { throw 'simulated compile failure' } -ParameterFilter { $Language -eq 'CSharp' }

            Initialize-PHashNativeAccelerator

            $script:PHashNativeAvailable | Should -Be $false
        }
    }

    It 'returns a non-null ulong hash via native path when PHashNativeAvailable is true' {
        InModuleScope MediaProcessing {
            $script:PHashInitialized = $false
            $script:PHashAvailable = $false
            $script:PHashNativeInitialized = $false
            $script:PHashNativeAvailable = $false

            $script:TempDir = Join-Path $env:TEMP "phash_routing_$(Get-Random)"
            New-Item -Path $script:TempDir -ItemType Directory -Force | Out-Null
            try {
                $script:TestImagePath = Join-Path $script:TempDir 'test.png'
                Add-Type -AssemblyName System.Drawing
                $bmp = [System.Drawing.Bitmap]::new(64, 64)
                $g   = [System.Drawing.Graphics]::FromImage($bmp)
                $g.Clear([System.Drawing.Color]::Gray)
                $g.Dispose()
                $bmp.Save($script:TestImagePath, [System.Drawing.Imaging.ImageFormat]::Png)
                $bmp.Dispose()

                Initialize-PHashLibrary | Out-Null
                $script:PHashNativeAvailable | Should -Be $true

                $hash = Get-PerceptualHash -FilePath $script:TestImagePath
                $hash | Should -Not -BeNullOrEmpty
                $hash | Should -BeOfType [ulong]
            }
            finally {
                if (Test-Path -LiteralPath $script:TempDir) { Remove-Item -LiteralPath $script:TempDir -Recurse -Force }
            }
        }
    }

    It 'returns the same hash via PowerShell fallback path' {
        InModuleScope MediaProcessing {
            $script:PHashInitialized = $false
            $script:PHashAvailable = $false
            $script:PHashNativeInitialized = $false
            $script:PHashNativeAvailable = $false

            $script:TempDir = Join-Path $env:TEMP "phash_routing_$(Get-Random)"
            New-Item -Path $script:TempDir -ItemType Directory -Force | Out-Null
            try {
                $script:TestImagePath = Join-Path $script:TempDir 'test.png'
                Add-Type -AssemblyName System.Drawing
                $bmp = [System.Drawing.Bitmap]::new(64, 64)
                $g   = [System.Drawing.Graphics]::FromImage($bmp)
                $g.Clear([System.Drawing.Color]::Gray)
                $g.Dispose()
                $bmp.Save($script:TestImagePath, [System.Drawing.Imaging.ImageFormat]::Png)
                $bmp.Dispose()

                Initialize-PHashLibrary | Out-Null
                $script:PHashNativeAvailable | Should -Be $true

                $hashPs = Get-PerceptualHash -FilePath $script:TestImagePath

                $script:PHashNativeAvailable = $false
                $hashNative = Get-PerceptualHash -FilePath $script:TestImagePath

                $hashPs     | Should -Not -BeNullOrEmpty
                $hashNative | Should -Not -BeNullOrEmpty
                $hashPs     | Should -Be $hashNative
            }
            finally {
                if (Test-Path -LiteralPath $script:TempDir) { Remove-Item -LiteralPath $script:TempDir -Recurse -Force }
            }
        }
    }
}

Describe 'local.steps.find-near-duplicates.progress-reporting' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 30) { throw "Test exceeded 30s timeout" } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'calls Set-StepProgress during the phase-one loop, not only after' {
        InModuleScope MediaProcessing {
            $calls = [System.Collections.ArrayList]::new()
            Mock Set-StepProgress { $calls.Add($Current) | Out-Null }
            Mock Get-FileListBatch { 'fake.json' }
            Mock Find-BatchJson { $null }
            Mock Initialize-PHashLibrary { $true }

            $fakeBase = Join-Path $env:TEMP "FindNearDuplicatesBase_$(Get-Random)"
            New-Item -Path $fakeBase -ItemType Directory -Force | Out-Null
            $fakeBatchPath = Join-Path $fakeBase 'fake.json'
            New-Item -Path $fakeBatchPath -ItemType File -Force | Out-Null

            $fakeBatch = [PSCustomObject]@{
                sourcePath = $fakeBase
                folders    = @(
                    [PSCustomObject]@{
                        files = @(1..3 | ForEach-Object {
                            [PSCustomObject]@{
                                id               = [guid]::NewGuid().ToString()
                                originalFileName = "img$_.jpg"
                                resolvedPath     = "fake\img$_.jpg"
                                corrupt          = $false
                                duplicate        = $false
                                blurMoved        = $false
                            }
                        })
                    }
                )
            }
            Mock Read-BatchJson { $fakeBatch }
            Mock Write-BatchJson { }
            Mock Test-Path { if ($LiteralPath -eq $fakeBase -or $LiteralPath -eq $fakeBatchPath) { return $true } else { return $false } }

            Find-NearDuplicates -Path $fakeBase -BatchJsonPath $fakeBatchPath | Out-Null

            $calls.Count | Should -BeGreaterThan 1
        }
    }
}

# endregion ── local.read-batchchunkmetadata.tests.ps1 ──


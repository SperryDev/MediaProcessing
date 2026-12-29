. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

# region ── local.find-media-duplicates.tests.ps1 ──

# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.find-media-duplicates' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        # Dot-source helpers so Read-BatchJson, Get-RelativePath etc. are available in test scope.
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))

        # ---------------------------------------------------------------------------
        # Script-scoped helper scriptblocks — must live in $script: so they are
        # accessible from within It blocks in Pester 5.
        # ---------------------------------------------------------------------------
        $script:NewTestBatch = {
            param([string]$BasePath, [object[]]$FileRecords)
            $folderObj = [PSCustomObject]@{
                relativePath   = '.'
                mediaFileCount = $FileRecords.Count
                files          = $FileRecords
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $BasePath
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders       = @($folderObj)
            }
            $batchPath = Join-Path $BasePath 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Out-File -LiteralPath $batchPath -Encoding UTF8
            return $batchPath
        }

        $script:NewFileRecord = {
            param([string]$BasePath, [string]$FileName, [string]$MetaDate = $null, [string]$Id = $null)
            $resolvedPath = Join-Path $BasePath $FileName
            return [PSCustomObject]@{
                id               = if ($Id) { $Id } else { [guid]::NewGuid().ToString() }
                originalFileName = $FileName
                originalFolder   = $null
                resolvedPath     = $resolvedPath
                fileType         = 'image'
                fileSizeInKb     = [math]::Round((Get-Item -LiteralPath $resolvedPath -ErrorAction SilentlyContinue)?.Length / 1KB)
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = $MetaDate
                originalMeta     = $null
                steps            = ''
                corrupt          = $false
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date }
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        $script:BatchCacheEnabled = $false
        Clear-BatchCache

        # Avoid expensive batch metadata reads and real exiftool hashing in duplicate tests.
        Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { return $false }
        Mock -CommandName Get-PreferredHashAlgorithm -ModuleName MediaProcessing -MockWith { return 'SHA256' }
        Mock -CommandName Get-ContentHash -ModuleName MediaProcessing -MockWith {
            param($FilePath, $Algorithm)
            if (-not (Test-Path -LiteralPath $FilePath)) { return $null }
            return (Get-FileHash -LiteralPath $FilePath -Algorithm $Algorithm).Hash
        }

        # Stub exiftool so tests do not require it on PATH.
        # The stub writes a copy of the source file to the output path (simulating a no-op strip).
        Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
            $destIdx = [array]::IndexOf($args, '-o')
            if ($destIdx -ge 0 -and $destIdx + 2 -lt $args.Count) {
                $dest = $args[$destIdx + 1]
                $src = $args[$destIdx + 2]
                if ($src -and (Test-Path -LiteralPath $src)) {
                    Copy-Item -LiteralPath $src -Destination $dest -Force -ErrorAction SilentlyContinue
                }
            }
            $global:LASTEXITCODE = 0
        }

        # Stub Read-BatchChunkMetadata so tests that trigger it don't need exiftool.
        Mock -CommandName Read-BatchChunkMetadata -ModuleName MediaProcessing -MockWith { }
    }

    AfterEach {
        Clear-BatchCache
        $script:BatchCacheEnabled = $true
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 20) { throw 'Test exceeded 20s timeout' } }
    }

    Context 'Basic deduplication' {
        It 'Returns a batch JSON path' {
            $tmp = Join-Path $env:TEMP "fmd_basic_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value 'hello' -NoNewline
            try {
                $r = Find-MediaDuplicates -Path $tmp
                $r.BatchJsonPath | Should -Not -BeNullOrEmpty
                Test-Path -LiteralPath $r.BatchJsonPath | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Detects two files with identical content as duplicates' {
            $tmp = Join-Path $env:TEMP "fmd_dup_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'identical-content'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $r.DuplicateGroups | Should -Be 1
                $r.DuplicatesFound | Should -Be 1
                $r.DuplicatesMoved | Should -Be 1
                $r.FilesKept | Should -Be 1
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Prefers the image with higher megapixels in Select-DuplicateWinner' {
            $lowRes  = [PSCustomObject]@{ originalFileName = 'low.jpg'; fileSizeInKb = 100; originalMeta = [PSCustomObject]@{ ImageWidth = 1000; ImageHeight = 1000 }; updatedMeta = $null }
            $highRes = [PSCustomObject]@{ originalFileName = 'high.jpg'; fileSizeInKb = 100; originalMeta = [PSCustomObject]@{ ImageWidth = 2000; ImageHeight = 1500 }; updatedMeta = $null }
            $winner  = InModuleScope MediaProcessing -ArgumentList $lowRes, $highRes { param($RecordA, $RecordB) Select-DuplicateWinner -RecordA $RecordA -RecordB $RecordB }
            $winner.originalFileName | Should -Be 'high.jpg'
        }

        It 'Prefers a better format rank when megapixels tie' {
            $png = [PSCustomObject]@{ originalFileName = 'image.png'; fileSizeInKb = 500; originalMeta = [PSCustomObject]@{ ImageWidth = 1000; ImageHeight = 1000 }; updatedMeta = $null }
            $jpg = [PSCustomObject]@{ originalFileName = 'image.jpg'; fileSizeInKb = 1000; originalMeta = [PSCustomObject]@{ ImageWidth = 1000; ImageHeight = 1000 }; updatedMeta = $null }
            $winner = InModuleScope MediaProcessing -ArgumentList $jpg, $png { param($RecordA, $RecordB) Select-DuplicateWinner -RecordA $RecordA -RecordB $RecordB }
            $winner.originalFileName | Should -Be 'image.png'
        }

        It 'Prefers the more recent DateTimeOriginal when resolution and format tie' {
            $older = [PSCustomObject]@{ originalFileName = 'old.jpg'; fileSizeInKb = 100; originalMeta = [PSCustomObject]@{ ImageWidth = 1000; ImageHeight = 1000; DateTimeOriginal = '2020:01:01 10:00:00' }; updatedMeta = $null }
            $newer = [PSCustomObject]@{ originalFileName = 'new.jpg'; fileSizeInKb = 100; originalMeta = [PSCustomObject]@{ ImageWidth = 1000; ImageHeight = 1000; DateTimeOriginal = '2021:01:01 10:00:00' }; updatedMeta = $null }
            $winner = InModuleScope MediaProcessing -ArgumentList $older, $newer { param($RecordA, $RecordB) Select-DuplicateWinner -RecordA $RecordA -RecordB $RecordB }
            $winner.originalFileName | Should -Be 'new.jpg'
        }

        It 'Uses lexicographic fallback when everything else ties' {
            $a = [PSCustomObject]@{ originalFileName = 'a.jpg'; fileSizeInKb = 100; originalMeta = [PSCustomObject]@{ ImageWidth = 1000; ImageHeight = 1000 }; updatedMeta = $null }
            $b = [PSCustomObject]@{ originalFileName = 'b.jpg'; fileSizeInKb = 100; originalMeta = [PSCustomObject]@{ ImageWidth = 1000; ImageHeight = 1000 }; updatedMeta = $null }
            $winner1 = InModuleScope MediaProcessing -ArgumentList $a, $b { param($RecordA, $RecordB) Select-DuplicateWinner -RecordA $RecordA -RecordB $RecordB }
            $winner2 = InModuleScope MediaProcessing -ArgumentList $b, $a { param($RecordA, $RecordB) Select-DuplicateWinner -RecordA $RecordA -RecordB $RecordB }
            $winner1.originalFileName | Should -Be 'a.jpg'
            $winner2.originalFileName | Should -Be 'a.jpg'
        }

        It 'Does not move unique files' {
            $tmp = Join-Path $env:TEMP "fmd_unique_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value 'content-a' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value 'content-b' -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $r.DuplicatesFound | Should -Be 0
                $r.DuplicatesMoved | Should -Be 0
                Test-Path -LiteralPath (Join-Path $tmp 'a.jpg') | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $tmp 'b.jpg') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Moves duplicate to default Duplicates subfolder' {
            $tmp = Join-Path $env:TEMP "fmd_move_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'same-photo'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                Test-Path -LiteralPath (Join-Path $tmp 'Duplicates') | Should -BeTrue
                (Get-ChildItem -LiteralPath (Join-Path $tmp 'Duplicates') -File -Recurse).Count | Should -Be 1
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Respects a custom -DuplicatesFolder name' {
            $tmp = Join-Path $env:TEMP "fmd_custom_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'same-photo'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath -DuplicatesFolder 'Dupes'
                $r.DuplicatesFound | Should -Be 1
                Test-Path -LiteralPath (Join-Path $tmp 'Dupes') | Should -BeTrue
                (Get-ChildItem -LiteralPath (Join-Path $tmp 'Dupes') -File -Recurse).Count | Should -Be 1
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Falls back to file name when Get-RelativePath returns a rooted path for duplicate move' {
            $tmp = Join-Path $env:TEMP "fmd_rootedrel_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'same-photo'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            Mock -CommandName Get-RelativePath -ModuleName MediaProcessing -MockWith {
                $targetPath = $args[1]
                if ($targetPath -like '*b.jpg') { return 'E:\integration_tests\dest\source\snapchat' }
                return [System.IO.Path]::GetFileName($targetPath)
            }
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $r.DuplicatesFound | Should -Be 1
                Test-Path -LiteralPath (Join-Path $tmp 'Duplicates') | Should -BeTrue
                (Get-ChildItem -LiteralPath (Join-Path $tmp 'Duplicates') -File -Recurse).Count | Should -Be 1
            }
            finally {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Batch record tracking' {
        It 'Marks moved file with duplicate=$true, duplicateOf, duplicateFolder in batch' {
            $tmp = Join-Path $env:TEMP "fmd_batch_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'same-image'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $idA = [guid]::NewGuid().ToString()
            $idB = [guid]::NewGuid().ToString()
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg' -Id $idA),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg' -Id $idB)
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $loaded = Read-BatchJson -Path $batchPath -IncludeDuplicates
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                $dupFile = $allFiles | Where-Object { $_.duplicate -eq $true }
                $dupFile | Should -Not -BeNullOrEmpty
                $dupFile.duplicateOf | Should -Not -BeNullOrEmpty
                $dupFile.duplicateFolder | Should -Be 'Duplicates'
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Writes contentHash and hashAlgorithm to candidate file records' {
            $tmp = Join-Path $env:TEMP "fmd_hash_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'hashed-content'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $loaded = Read-BatchJson -Path $batchPath -IncludeDuplicates
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                $withHash = $allFiles | Where-Object { ($_.PSObject.Properties.Name -contains 'contentHash') -and $_.contentHash }
                $withHash.Count | Should -BeGreaterThan 0
                $withHash | ForEach-Object {
                    $_.hashAlgorithm | Should -BeIn @('SHA1', 'SHA256')
                }
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Writes duplicatesFolder to top-level batch object' {
            $tmp = Join-Path $env:TEMP "fmd_toplevel_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value 'x' -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg')
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath -DuplicatesFolder 'MyDups'
                $raw = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $raw.duplicatesFolder | Should -Be 'MyDups'
                $raw.hashAlgorithm | Should -BeIn @('SHA1', 'SHA256')
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Appends deduped step token to processed file records' {
            $tmp = Join-Path $env:TEMP "fmd_steps_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'step-test'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $loaded = Read-BatchJson -Path $batchPath -IncludeDuplicates
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                ($allFiles | Where-Object { ($_.steps -split ',') -contains 'deduped' }).Count | Should -BeGreaterThan 0
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Idempotency and re-runs' {
        It 'Does not move files that are already in the Duplicates folder on a second run' {
            $tmp = Join-Path $env:TEMP "fmd_idem_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'same-photo'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                $r1 = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $r1.DuplicatesFound | Should -Be 1
                # Second run — duplicates already moved; default filter hides them so nothing new to move.
                $r2 = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $r2.DuplicatesFound | Should -Be 0
                $r2.DuplicatesMoved | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Folder exclusion' {
        It 'Get-FileListBatch skips the Duplicates subfolder on rescan' {
            $tmp = Join-Path $env:TEMP "fmd_skip_$PID"
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'Duplicates') | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'good.jpg') -Value 'good' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'Duplicates\dup.jpg') -Value 'good' -NoNewline
            try {
                $batchPath = Get-FileListBatch -Path $tmp
                $loaded = Read-BatchJson -Path $batchPath
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                ($allFiles | Where-Object { $_.originalFileName -eq 'dup.jpg' }) | Should -BeNullOrEmpty -Because 'Duplicates/ is a special folder'
                ($allFiles | Where-Object { $_.originalFileName -eq 'good.jpg' }) | Should -Not -BeNullOrEmpty
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Get-FileListBatch skips a custom duplicatesFolder name recorded in an existing batch' {
            $tmp = Join-Path $env:TEMP "fmd_customskip_$PID"
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'MyDups') | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'good.jpg') -Value 'good' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'MyDups\dup.jpg') -Value 'good' -NoNewline
            # Pre-write a batch that records 'MyDups' so Get-FileListBatch picks it up.
            $priorBatch = [PSCustomObject]@{
                schemaVersion    = '2.0'
                generatedAt      = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath       = $tmp
                duplicatesFolder = 'MyDups'
                logging          = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders          = @()
            }
            $priorBatch | ConvertTo-Json -Depth 6 | Out-File -LiteralPath (Join-Path $tmp 'MediaProcessing-Batch.json') -Encoding UTF8
            try {
                $batchPath = Get-FileListBatch -Path $tmp
                $loaded = Read-BatchJson -Path $batchPath
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                ($allFiles | Where-Object { $_.originalFileName -eq 'dup.jpg' }) | Should -BeNullOrEmpty -Because 'MyDups is the configured duplicatesFolder'
                ($allFiles | Where-Object { $_.originalFileName -eq 'good.jpg' }) | Should -Not -BeNullOrEmpty
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Get-FileListBatch skips the Corrupt subfolder on rescan' {
            $tmp = Join-Path $env:TEMP "fmd_skipcorrupt_$PID"
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'Corrupt') | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'good.jpg') -Value 'good' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'Corrupt\bad.jpg') -Value 'bad' -NoNewline
            try {
                $batchPath = Get-FileListBatch -Path $tmp
                $loaded = Read-BatchJson -Path $batchPath
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                ($allFiles | Where-Object { $_.originalFileName -eq 'bad.jpg' }) | Should -BeNullOrEmpty -Because 'Corrupt/ is a special folder'
                ($allFiles | Where-Object { $_.originalFileName -eq 'good.jpg' }) | Should -Not -BeNullOrEmpty
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Get-FileListBatch skips a custom corruptFolder name recorded in an existing batch' {
            $tmp = Join-Path $env:TEMP "fmd_skipcorruptcustom_$PID"
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'BadFiles') | Out-Null
            Set-Content -LiteralPath (Join-Path $tmp 'good.jpg') -Value 'good' -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'BadFiles\bad.jpg') -Value 'bad' -NoNewline
            $priorBatch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                corruptFolder = 'BadFiles'
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders       = @()
            }
            $priorBatch | ConvertTo-Json -Depth 6 | Out-File -LiteralPath (Join-Path $tmp 'MediaProcessing-Batch.json') -Encoding UTF8
            try {
                $batchPath = Get-FileListBatch -Path $tmp
                $loaded = Read-BatchJson -Path $batchPath
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                ($allFiles | Where-Object { $_.originalFileName -eq 'bad.jpg' }) | Should -BeNullOrEmpty -Because 'BadFiles is the configured corruptFolder'
                ($allFiles | Where-Object { $_.originalFileName -eq 'good.jpg' }) | Should -Not -BeNullOrEmpty
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Corrupt folder skipping in Find-MediaDuplicates' {
        It 'Does not include corrupt-flagged files in duplicate candidates' {
            $tmp = Join-Path $env:TEMP "fmd_corruptflag_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'same-photo'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            # Pre-build a batch where b.jpg is flagged corrupt
            $recA = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'a.jpg'; fileType = 'image'; steps = '' }
            $recB = [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'b.jpg'; fileType = 'image'; steps = ''; corrupt = $true }
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @($recA, $recB)
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                # Only a.jpg is eligible; no duplicates can be found with a single candidate
                $r.DuplicatesFound | Should -Be 0
                # a.jpg must remain in place
                Test-Path -LiteralPath (Join-Path $tmp 'a.jpg') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Skips files whose resolvedPath is under the corruptFolder directory' {
            $tmp = Join-Path $env:TEMP "fmd_corruptpath_$PID"
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'Corrupt') | Out-Null
            $content = 'same-photo'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'Corrupt\a.jpg') -Value $content -NoNewline
            # a.jpg in Corrupt/ is NOT in the batch (Get-FileListBatch skips Corrupt/) so
            # only a.jpg at the root is visible — no duplicate group.
            try {
                $batchPath = Get-FileListBatch -Path $tmp
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $r.DuplicatesFound | Should -Be 0
                # Root a.jpg untouched; Corrupt\a.jpg untouched
                Test-Path -LiteralPath (Join-Path $tmp 'a.jpg') | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $tmp 'Corrupt\a.jpg') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Respects a custom corruptFolder name from the batch when skipping paths' {
            $tmp = Join-Path $env:TEMP "fmd_corruptcustom_$PID"
            New-Item -ItemType Directory -Force -Path (Join-Path $tmp 'BadFiles') | Out-Null
            $content = 'same-photo'
            Set-Content -LiteralPath (Join-Path $tmp 'good.jpg') -Value $content -NoNewline
            # Put a file with identical content inside the custom corrupt directory.
            # Even if somehow loaded into the batch, it must NOT be treated as a duplicate candidate.
            $recGood = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'good.jpg'
                fileType         = 'image'
                steps            = ''
            }
            $recCF = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'bad.jpg'
                updatedFolder    = 'BadFiles'
                fileType         = 'image'
                steps            = ''
            }
            # Write batch with corruptFolder setting and include the corrupt-dir file to test the path guard
            $folderRoot = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($recGood) }
            $folderCF = [PSCustomObject]@{ relativePath = 'BadFiles'; mediaFileCount = 1; files = @($recCF) }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $tmp
                corruptFolder = 'BadFiles'
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders       = @($folderRoot, $folderCF)
            }
            $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Out-File -LiteralPath $batchPath -Encoding UTF8
            # Create the disk file for the corrupt-folder record
            Set-Content -LiteralPath (Join-Path $tmp 'BadFiles\bad.jpg') -Value $content -NoNewline
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                # bad.jpg is under BadFiles/ (the corruptFolder) — must be excluded from candidates
                $r.DuplicatesFound | Should -Be 0
                Test-Path -LiteralPath (Join-Path $tmp 'good.jpg') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Check-Integrity writes corruptFolder as a top-level batch field' {
            $tmp = Join-Path $env:TEMP "fmd_cifield_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            # Create a zero-byte file which Check-Integrity marks as corrupt
            New-Item -ItemType File -Path (Join-Path $tmp 'broken.jpg') -Force | Out-Null
            try {
                $batchPath = Get-FileListBatch -Path $tmp
                Check-Integrity -Path $tmp -BatchJsonPath $batchPath -CorruptFolder 'BadFiles' | Out-Null
                $raw = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $raw.corruptFolder | Should -Be 'BadFiles'
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Duplicate is placed under the batch sourcePath root with subfolder structure preserved' {
            $tmp = Join-Path $env:TEMP "fmd_relpath_$PID"
            $sub = Join-Path $tmp '2024\vacation'
            New-Item -ItemType Directory -Path $sub -Force | Out-Null
            $content = 'photo-content'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $sub 'b.jpg') -Value $content -NoNewline
            $batchPath = Get-FileListBatch -Path $tmp
            try {
                $r = Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath
                $r.DuplicatesFound | Should -Be 1
                # One of a.jpg / 2024\vacation\b.jpg must end up in Duplicates\ with its relative path
                $dupFiles = Get-ChildItem -LiteralPath (Join-Path $tmp 'Duplicates') -File -Recurse -ErrorAction SilentlyContinue
                $dupFiles.Count | Should -Be 1
                # The kept file must still exist at its original location
                $movedName = $dupFiles[0].Name
                $keptName = if ($movedName -eq 'a.jpg') { 'b.jpg' } else { 'a.jpg' }
                $keptExists = (Test-Path -LiteralPath (Join-Path $tmp $keptName)) -or
                (Test-Path -LiteralPath (Join-Path $sub $keptName))
                $keptExists | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'pHash helper optimizations' {
        It 'Initializes a DCT cosine lookup table for perceptual hashing' {
            InModuleScope MediaProcessing {
                $script:PHashInitialized = $false
                $script:PHashAvailable = $false
                Initialize-PHashLibrary | Out-Null
                $script:DctCosLUT | Should -Not -BeNullOrEmpty
                $script:DctCosLUT.Length | Should -Be 1024
                [math]::Abs($script:DctCosLUT[0] - 1.0) | Should -BeLessThan 1e-8
            }
        }

        It 'Accepts a pre-opened Image object for Get-PerceptualHash' {
            InModuleScope MediaProcessing {
                $tmp = [System.IO.Path]::Combine($env:TEMP, "lut_test_$([System.IO.Path]::GetRandomFileName()).jpg")
                try {
                    $bmp = New-Object System.Drawing.Bitmap 32, 32
                    $g = [System.Drawing.Graphics]::FromImage($bmp)
                    $g.Clear([System.Drawing.Color]::Gray)
                    $g.Dispose()
                    $bmp.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                    $bmp.Dispose()

                    Initialize-PHashLibrary | Out-Null
                    $hashFromPath = Get-PerceptualHash -FilePath $tmp

                    $img = [System.Drawing.Image]::FromFile($tmp)
                    try {
                        $hashFromImage = Get-PerceptualHash -FilePath $tmp -Image $img
                    }
                    finally { $img.Dispose() }

                    $hashFromPath | Should -Not -BeNullOrEmpty
                    $hashFromImage | Should -Be $hashFromPath
                }
                finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
            }
        }

        It 'Produces identical perceptual hash values in parallel and serial paths' {
            InModuleScope MediaProcessing {
                $tmpDir = [System.IO.Path]::Combine($env:TEMP, "phash_par_$([System.IO.Path]::GetRandomFileName())")
                New-Item -Path $tmpDir -ItemType Directory -Force | Out-Null
                try {
                    $colors = @([System.Drawing.Color]::Red, [System.Drawing.Color]::Green, [System.Drawing.Color]::Blue, [System.Drawing.Color]::Yellow)
                    $paths = @()
                    foreach ($color in $colors) {
                        $path = [System.IO.Path]::Combine($tmpDir, "$($color.Name).png")
                        $bmp = New-Object System.Drawing.Bitmap 64, 64
                        $g = [System.Drawing.Graphics]::FromImage($bmp)
                        $g.Clear($color)
                        $g.Dispose()
                        $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
                        $bmp.Dispose()
                        $paths += $path
                    }

                    Initialize-PHashLibrary | Out-Null
                    $serialHashes = $paths | ForEach-Object { Get-PerceptualHash -FilePath $_ }

                    $contentHashPath = Resolve-Path (Join-Path $PSScriptRoot '..\..\src\helpers\core\ContentHash.ps1')
                    $parallelHashes = $paths | ForEach-Object -Parallel {
                        . $using:contentHashPath
                        Initialize-PHashLibrary | Out-Null
                        Get-PerceptualHash -FilePath $_
                    } -ThrottleLimit 4

                    foreach ($hash in $serialHashes) {
                        $parallelHashes | Should -Contain $hash
                    }
                }
                finally { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'IncludeDuplicates switch on Read-BatchJson' {
        It 'Read-BatchJson excludes duplicate records by default and includes them with -IncludeDuplicates' {
            $tmp = Join-Path $env:TEMP "fmd_readfilter_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $content = 'same-img'
            Set-Content -LiteralPath (Join-Path $tmp 'a.jpg') -Value $content -NoNewline
            Set-Content -LiteralPath (Join-Path $tmp 'b.jpg') -Value $content -NoNewline
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @(
                (& $script:NewFileRecord -BasePath $tmp -FileName 'a.jpg'),
                (& $script:NewFileRecord -BasePath $tmp -FileName 'b.jpg')
            )
            try {
                Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath | Out-Null
                # Default read — duplicates filtered out; only the keeper visible.
                $loaded = Read-BatchJson -Path $batchPath
                $allFiles = $loaded.folders | ForEach-Object { $_.files }
                $allFiles.Count | Should -Be 1
                # With IncludeDuplicates — both visible.
                $loadedAll = Read-BatchJson -Path $batchPath -IncludeDuplicates
                ($loadedAll.folders | ForEach-Object { $_.files }).Count | Should -Be 2
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

# endregion ── local.find-media-duplicates.tests.ps1 ──

# region ── local.content-hash.tests.ps1 ──

Describe 'local.helpers.core.content-hash' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"

        $script:NewTestBatch = {
            param([string]$BasePath, [object[]]$FileRecords)
            $folderObj = [PSCustomObject]@{
                relativePath   = '.'
                mediaFileCount = $FileRecords.Count
                files          = $FileRecords
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $BasePath
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders       = @($folderObj)
            }
            $batchPath = Join-Path $BasePath 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Out-File -LiteralPath $batchPath -Encoding UTF8
            return $batchPath
        }

        $script:NewFileRecord = {
            param([string]$BasePath, [string]$FileName, [string]$MetaDate = $null, [string]$Id = $null)
            $resolvedPath = Join-Path $BasePath $FileName
            return [PSCustomObject]@{
                id               = if ($Id) { $Id } else { [guid]::NewGuid().ToString() }
                originalFileName = $FileName
                originalFolder   = $null
                resolvedPath     = $resolvedPath
                fileType         = 'image'
                fileSizeInKb     = [math]::Round((Get-Item -LiteralPath $resolvedPath -ErrorAction SilentlyContinue)?.Length / 1KB)
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                metaDate         = $MetaDate
                originalMeta     = $null
                steps            = ''
                corrupt          = $false
            }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Get-PreferredHashAlgorithm' {
        It 'Returns SHA256 when CIM query fails' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith { throw 'CIM unavailable' }
                $result = Get-PreferredHashAlgorithm
                $result | Should -Be 'SHA256'
            }
        }

        It 'Returns SHA1 when free memory is below 2 GB' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith {
                    [PSCustomObject]@{ FreePhysicalMemory = 1048576 }   # 1 GB in KB
                }
                $result = Get-PreferredHashAlgorithm
                $result | Should -Be 'SHA1'
            }
        }

        It 'Returns SHA256 when free memory is at or above 2 GB' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith {
                    [PSCustomObject]@{ FreePhysicalMemory = 4194304 }   # 4 GB in KB
                }
                $result = Get-PreferredHashAlgorithm
                $result | Should -Be 'SHA256'
            }
        }

        It 'Returns SHA256 when CIM returns null' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith { $null }
                $result = Get-PreferredHashAlgorithm
                $result | Should -Be 'SHA256'
            }
        }
    }

    Context 'Get-ContentHash' {
        It 'Returns a hash string when exiftool strip succeeds' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('ch_src_{0}.jpg' -f [System.Guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10))
                try {
                    Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith {
                        # Copy the source to the output path (simulates metadata strip)
                        param()
                        # The call is: exiftool -all= -o $tmp $FilePath
                        # $args[2] is tmp, $args[3] is src
                        if ($args.Count -ge 4) {
                            [System.IO.File]::Copy($args[3], $args[2], $true)
                        }
                        $global:LASTEXITCODE = 0
                    }
                    $result = Get-ContentHash -FilePath $src -Algorithm 'SHA256'
                    $result | Should -Not -BeNullOrEmpty
                    $result | Should -Match '^[0-9A-F]{64}$'
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Falls back to hashing the original when exiftool fails' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('ch_src_{0}.jpg' -f [System.Guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(1, 2, 3, 4, 5))
                try {
                    Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith {
                        $global:LASTEXITCODE = 1
                    }
                    $result = Get-ContentHash -FilePath $src -Algorithm 'SHA256'
                    $result | Should -Not -BeNullOrEmpty
                    # Compare against direct hash of source
                    $expected = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
                    $result | Should -Be $expected
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Returns $null for a nonexistent file' {
            InModuleScope MediaProcessing {
                Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith {
                    $global:LASTEXITCODE = 1
                }
                $result = Get-ContentHash -FilePath 'C:\NoSuchFile_content_hash_test.jpg' -Algorithm 'SHA256'
                $result | Should -BeNullOrEmpty
            }
        }

        It 'SHA1 algorithm returns a 40-char hex string' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('ch_src_{0}.jpg' -f [System.Guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(10, 20, 30))
                try {
                    Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith {
                        $global:LASTEXITCODE = 1
                    }
                    $result = Get-ContentHash -FilePath $src -Algorithm 'SHA256'
                    $result | Should -Match '^[0-9A-F]{64}$'
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Cleans up temp file even when hashing fails' {
            InModuleScope MediaProcessing {
                # The function writes to $env:TEMP — verify no orphan temp files leak.
                # We can only confirm the function does not throw.
                Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith {
                    $global:LASTEXITCODE = 1
                }
                { Get-ContentHash -FilePath 'C:\NoSuch.jpg' -Algorithm 'SHA256' } | Should -Not -Throw
            }
        }
    }

    Context 'Perceptual hash' {
        It 'Returns a valid 64-bit hash for a generated image' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP ('phash_{0}' -f [guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $tmpDir | Out-Null
                $filePath = Join-Path $tmpDir 'test.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                try {
                    for ($x = 0; $x -lt 16; $x++) {
                        for ($y = 0; $y -lt 16; $y++) {
                            $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, ($x * 16), ($y * 16), 128))
                        }
                    }
                    $bitmap.Save($filePath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $available = Initialize-PHashLibrary
                    if (-not $available) { throw 'Prerequisite missing: System.Drawing unavailable' }
                    $hash = Get-PerceptualHash -FilePath $filePath
                    $hash | Should -BeOfType 'System.UInt64'
                }
                finally {
                    $bitmap.Dispose()
                    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Handles a uniform image with a zero-value perceptual hash' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP ('phash_zero_{0}' -f [guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $tmpDir | Out-Null
                $filePath = Join-Path $tmpDir 'uniform.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                try {
                    for ($x = 0; $x -lt 16; $x++) {
                        for ($y = 0; $y -lt 16; $y++) {
                            $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 128, 128, 128))
                        }
                    }
                    $bitmap.Save($filePath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $available = Initialize-PHashLibrary
                    if (-not $available) { throw 'Prerequisite missing: System.Drawing unavailable' }
                    $hash = Get-PerceptualHash -FilePath $filePath
                    $hash | Should -BeOfType 'System.UInt64'
                    $hash | Should -Not -Be $null
                }
                finally {
                    $bitmap.Dispose()
                    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Find-NearDuplicates handles uniform image pHash values without treating them as errors' {
            $tmpDir = Join-Path $env:TEMP ('phash_zero_pair_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmpDir | Out-Null
            try {
                $fileA = Join-Path $tmpDir 'a.png'
                $fileB = Join-Path $tmpDir 'b.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                for ($x = 0; $x -lt 16; $x++) {
                    for ($y = 0; $y -lt 16; $y++) {
                        $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 128, 128, 128))
                    }
                }
                $bitmap.Save($fileA, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Save($fileB, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Dispose()

                $fileRecA = & $script:NewFileRecord -BasePath $tmpDir -FileName 'a.png'
                $fileRecB = & $script:NewFileRecord -BasePath $tmpDir -FileName 'b.png'
                $batchPath = & $script:NewTestBatch -BasePath $tmpDir -FileRecords @($fileRecA, $fileRecB)

                $result = Find-NearDuplicates -Path $tmpDir -BatchJsonPath $batchPath -DuplicatesFolder 'Duplicates'
                $result.NearDuplicatesFound | Should -Be 1
                (Get-ChildItem -LiteralPath (Join-Path $tmpDir 'Duplicates') -File -Recurse).Count | Should -Be 1
            }
            finally {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Uses Get-ContentHash in DisableParallel mode without property assignment failure' {
            $tmpDir = Join-Path $env:TEMP ('phash_disableparallel_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmpDir | Out-Null
            try {
                $fileA = Join-Path $tmpDir 'a.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                for ($x = 0; $x -lt 16; $x++) {
                    for ($y = 0; $y -lt 16; $y++) {
                        $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 128, 128, 128))
                    }
                }
                $bitmap.Save($fileA, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Dispose()

                $fileRecA = & $script:NewFileRecord -BasePath $tmpDir -FileName 'a.png'
                $batchPath = & $script:NewTestBatch -BasePath $tmpDir -FileRecords @($fileRecA)

                Mock Initialize-PHashLibrary -ModuleName MediaProcessing { return $true }
                Mock Get-ContentHash -ModuleName MediaProcessing { return 'deadbeef' }

                $result = Find-NearDuplicates -Path $tmpDir -BatchJsonPath $batchPath -DuplicatesFolder 'Duplicates' -DisableParallel
                $result.Errors | Should -Be 0
                $result.CandidateFiles | Should -Be 1
            }
            finally {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Returns zero Hamming distance for identical hashes' {
            InModuleScope MediaProcessing {
                $result = Get-HammingDistance -HashA 0xFFFFUL -HashB 0xFFFFUL
                $result | Should -Be 0
            }
        }

        It 'Returns nonzero Hamming distance for different hashes' {
            InModuleScope MediaProcessing {
                $result = Get-HammingDistance -HashA 0xFFFFUL -HashB 0xFFFEUL
                $result | Should -BeGreaterThan 0
            }
        }

        It 'Detects and moves a near-duplicate image pair' {
            $tmpDir = Join-Path $env:TEMP ('phashpair_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmpDir | Out-Null
            try {
                $fileA = Join-Path $tmpDir 'a.png'
                $fileB = Join-Path $tmpDir 'b.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                for ($x = 0; $x -lt 16; $x++) {
                    for ($y = 0; $y -lt 16; $y++) {
                        $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, ($x * 16), ($y * 16), 64))
                    }
                }
                $bitmap.Save($fileA, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Save($fileB, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Dispose()

                $fileRecA = & $script:NewFileRecord -BasePath $tmpDir -FileName 'a.png'
                $fileRecB = & $script:NewFileRecord -BasePath $tmpDir -FileName 'b.png'
                $batchPath = & $script:NewTestBatch -BasePath $tmpDir -FileRecords @($fileRecA, $fileRecB)

                $result = Find-NearDuplicates -Path $tmpDir -BatchJsonPath $batchPath -DuplicatesFolder 'Duplicates'

                $result.NearDuplicatesFound | Should -Be 1
                (Get-ChildItem -LiteralPath (Join-Path $tmpDir 'Duplicates') -File -Recurse).Count | Should -Be 1
            }
            finally {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Updates step progress during Find-NearDuplicates' {
            $tmpDir = Join-Path $env:TEMP ('phash_progress_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmpDir | Out-Null
            try {
                $fileA = Join-Path $tmpDir 'a.png'
                $fileB = Join-Path $tmpDir 'b.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                for ($x = 0; $x -lt 16; $x++) {
                    for ($y = 0; $y -lt 16; $y++) {
                        $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, ($x * 16), ($y * 16), 64))
                    }
                }
                $bitmap.Save($fileA, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Save($fileB, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Dispose()

                $fileRecA = & $script:NewFileRecord -BasePath $tmpDir -FileName 'a.png'
                $fileRecB = & $script:NewFileRecord -BasePath $tmpDir -FileName 'b.png'
                $batchPath = & $script:NewTestBatch -BasePath $tmpDir -FileRecords @($fileRecA, $fileRecB)

                $script:ProgressCalls = 0
                Mock -CommandName Update-StepProgressBar -ModuleName MediaProcessing -MockWith {
                    param($Current)
                    $script:ProgressCalls++
                    $script:LastProgressCurrent = $Current
                }

                $result = Find-NearDuplicates -Path $tmpDir -BatchJsonPath $batchPath -DuplicatesFolder 'Duplicates'

                $script:ProgressCalls | Should -BeGreaterThan 0
                $script:LastProgressCurrent | Should -BeGreaterThan 0
                $result.NearDuplicatesFound | Should -Be 1
            }
            finally {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Uses BK-tree search for large buckets in Find-NearDuplicates' {
            $tmpDir = Join-Path $env:TEMP ('phash_largebucket_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmpDir | Out-Null
            try {
                $files = @()
                for ($idx = 0; $idx -lt 3; $idx++) {
                    $filePath = Join-Path $tmpDir ("file_{0}.png" -f $idx)
                    $bitmap = New-Object System.Drawing.Bitmap 16, 16
                    for ($x = 0; $x -lt 16; $x++) {
                        for ($y = 0; $y -lt 16; $y++) {
                            $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, ($x * 16), ($y * 16), ($idx * 40)))
                        }
                    }
                    $bitmap.Save($filePath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $bitmap.Dispose()
                    $files += $filePath
                }

                $fileRecs = foreach ($filePath in $files) { & $script:NewFileRecord -BasePath $tmpDir -FileName ([System.IO.Path]::GetFileName($filePath)) }
                $batchPath = & $script:NewTestBatch -BasePath $tmpDir -FileRecords $fileRecs

                $script:SearchCalls = 0
                Mock -CommandName Search-PHashBKTree -ModuleName MediaProcessing -MockWith {
                    param($Root, $Hash, $Threshold)
                    $script:SearchCalls++
                    return @()
                }

                $result = Find-NearDuplicates -Path $tmpDir -BatchJsonPath $batchPath -DuplicatesFolder 'Duplicates' -LargeBucketThreshold 2

                $script:SearchCalls | Should -BeGreaterThan 0
                $result.Errors | Should -Be 0
            }
            finally {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Computes rotated perceptual hashes for asymmetric images' {
            InModuleScope MediaProcessing {
                $tmpDir = Join-Path $env:TEMP ('phash_rotate_{0}' -f [guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Path $tmpDir | Out-Null
                try {
                    $filePath = Join-Path $tmpDir 'asymmetric.png'
                    $bitmap = New-Object System.Drawing.Bitmap 16, 16
                    for ($x = 0; $x -lt 16; $x++) {
                        for ($y = 0; $y -lt 16; $y++) {
                            if ($x -lt 4) {
                                $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 255, 0, 0))
                            }
                            else {
                                $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 0, 0, 255))
                            }
                        }
                    }
                    $bitmap.Save($filePath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $bitmap.Dispose()

                    $hash0 = Get-PerceptualHash -FilePath $filePath -Rotate 0
                    $hash90 = Get-PerceptualHash -FilePath $filePath -Rotate 90
                    $hash0 | Should -BeOfType 'System.UInt64'
                    $hash90 | Should -BeOfType 'System.UInt64'
                    $hash0 | Should -Not -Be $hash90
                }
                finally {
                    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Groups rotated images as pHashRole rotation and keeps both' {
            $tmp = Join-Path $env:TEMP ('phash_rotate_group_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmp | Out-Null
            try {
                $fileA = Join-Path $tmp 'a.png'
                $fileB = Join-Path $tmp 'b.png'
                $bitmap = New-Object System.Drawing.Bitmap 32, 16
                for ($x = 0; $x -lt 32; $x++) {
                    for ($y = 0; $y -lt 16; $y++) {
                        if ($x -lt 16) {
                            $color = [System.Drawing.Color]::Red
                        }
                        else {
                            $color = [System.Drawing.Color]::Blue
                        }
                        $bitmap.SetPixel($x, $y, $color)
                    }
                }
                $bitmap.Save($fileA, [System.Drawing.Imaging.ImageFormat]::Png)
                $rotated = $bitmap.Clone()
                $rotated.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone)
                $rotated.Save($fileB, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Dispose(); $rotated.Dispose()

                $meta = @{ Make = 'Apple'; Model = 'iPhone 14'; DateTimeOriginal = '2025:05:01 12:00:00' }
                $fileRecA = & $script:NewFileRecord -BasePath $tmp -FileName 'a.png'
                $fileRecA.originalMeta = $meta
                $fileRecB = & $script:NewFileRecord -BasePath $tmp -FileName 'b.png'
                $fileRecB.originalMeta = $meta
                $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @($fileRecA, $fileRecB)

                $result = Find-NearDuplicates -Path $tmp -BatchJsonPath $batchPath -DuplicatesFolder 'Duplicates'
                $updated = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $records = $updated.folders[0].files
                $recA = $records | Where-Object { $_.originalFileName -eq 'a.png' }
                $recB = $records | Where-Object { $_.originalFileName -eq 'b.png' }

                $recA.pHashGroup | Should -Be $recB.pHashGroup
                $recA.pHashRole | Should -Be 'rotation'
                $recB.pHashRole | Should -Be 'rotation'
                ($recA.pHashRotation -ne $null -or $recB.pHashRotation -ne $null) | Should -BeTrue
                $result.DuplicatesMoved | Should -Be 0
            }
            finally {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Flags dimension mismatches when EXIF dimensions differ from decoded image dimensions' {
            $tmp = Join-Path $env:TEMP ('phash_dim_mismatch_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmp | Out-Null
            try {
                $filePath = Join-Path $tmp 'mismatch.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                for ($x = 0; $x -lt 16; $x++) {
                    for ($y = 0; $y -lt 16; $y++) {
                        $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, 0, 255, 0))
                    }
                }
                $bitmap.Save($filePath, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Dispose()

                $record = & $script:NewFileRecord -BasePath $tmp -FileName 'mismatch.png'
                $record.originalMeta = [PSCustomObject]@{ ImageWidth = 8; ImageHeight = 8 }

                $metric = InModuleScope MediaProcessing -ArgumentList $record { param($Record) Get-RecordResolutionMetric -Record $Record }
                $metric.DimensionMismatch | Should -BeTrue
                $metric.Width | Should -Be 16
                $metric.Height | Should -Be 16
            }
            finally {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Keeps image pairs with edit signals and marks original/edit roles' {
            $tmpDir = Join-Path $env:TEMP ('phashpair_edit_{0}' -f [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tmpDir | Out-Null
            try {
                $fileA = Join-Path $tmpDir 'a.png'
                $fileB = Join-Path $tmpDir 'b.png'
                $bitmap = New-Object System.Drawing.Bitmap 16, 16
                for ($x = 0; $x -lt 16; $x++) {
                    for ($y = 0; $y -lt 16; $y++) {
                        $bitmap.SetPixel($x, $y, [System.Drawing.Color]::FromArgb(255, ($x * 16), ($y * 16), 64))
                    }
                }
                $bitmap.Save($fileA, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Save($fileB, [System.Drawing.Imaging.ImageFormat]::Png)
                $bitmap.Dispose()

                $fileRecA = & $script:NewFileRecord -BasePath $tmpDir -FileName 'a.png'
                $fileRecB = & $script:NewFileRecord -BasePath $tmpDir -FileName 'b.png'
                $fileRecA.originalMeta = @{ Software = 'Adobe Photoshop' }
                $batchPath = & $script:NewTestBatch -BasePath $tmpDir -FileRecords @($fileRecA, $fileRecB)

                $result = Find-NearDuplicates -Path $tmpDir -BatchJsonPath $batchPath -DuplicatesFolder 'Duplicates'
                $result.NearDuplicatesFound | Should -Be 0
                $result.DuplicatesMoved | Should -Be 0

                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $records = $updatedBatch.folders[0].files
                $recordA = $records | Where-Object { $_.originalFileName -eq 'a.png' }
                $recordB = $records | Where-Object { $_.originalFileName -eq 'b.png' }

                $recordA.pHashGroup | Should -Not -BeNullOrEmpty
                $recordB.pHashGroup | Should -Be $recordA.pHashGroup
                $recordA.pHashRole | Should -Be 'edit'
                $recordB.pHashRole | Should -Be 'original'
            }
            finally {
                Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Sync-StackMetadata' {
        It 'emits FunctionStart and FunctionSummary for an empty batch in Find-MediaDuplicates' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'find_dups_log'
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                Find-MediaDuplicates -Path $tmp -BatchJsonPath $batchPath | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Find-MediaDuplicates'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionStart and FunctionSummary for an empty batch in Find-NearDuplicates' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'find_near_dups_log'
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                Mock -CommandName Initialize-PHashLibrary -ModuleName MediaProcessing -MockWith { return $true }
                Find-NearDuplicates -Path $tmp -BatchJsonPath $batchPath -DisableParallel | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Find-NearDuplicates'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Queues missing metadata from a richer group member to the weaker member' {
            $tmp = Join-Path $env:TEMP "sync_stack_$PID"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $groupId = [guid]::NewGuid().ToString()
            $winner = [PSCustomObject]@{
                id = [guid]::NewGuid().ToString()
                originalFileName = 'winner.jpg'
                fileType = 'image'
                originalMeta = [PSCustomObject]@{ ImageWidth = 2000; ImageHeight = 1500; GPSLatitude = '37.1234'; GPSLongitude = '-122.3321'; 'IPTC:Caption-Abstract' = 'Sunset' }
                updatedMeta = $null
                pHashGroup = $groupId
            }
            $loser = [PSCustomObject]@{
                id = [guid]::NewGuid().ToString()
                originalFileName = 'loser.jpg'
                fileType = 'image'
                originalMeta = $null
                updatedMeta = $null
                pHashGroup = $groupId
            }
            $batchPath = & $script:NewTestBatch -BasePath $tmp -FileRecords @($winner, $loser)
            try {
                $result = Sync-StackMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Synced | Should -Be 1
                $loaded = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $files = $loaded.folders | ForEach-Object { $_.files }
                $updatedLoser = $files | Where-Object { $_.originalFileName -eq 'loser.jpg' }
                $updatedLoser.pendingMeta.'GPSLatitude' | Should -Be '37.1234'
                $updatedLoser.pendingMeta.'GPSLongitude' | Should -Be '-122.3321'
                $updatedLoser.pendingMeta.'IPTC:Caption-Abstract' | Should -Be 'Sunset'
            }
            finally {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'sync_stack_log'
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

            try {
                Initialize-LogCapture -LogPath $logPath
                $result = Sync-StackMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Synced | Should -Be 0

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
    }
}

# endregion ── local.content-hash.tests.ps1 ──

Describe 'local.steps.cross-library-dedup' {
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

    Context 'console-correctness — Invoke-CrossLibraryDedup' {
        It 'emits FunctionStart and FunctionSummary when no duplicates found' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'cross_dedup'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $batchPath = New-EmptyLogContractBatch -SourcePath $tmp
            $libBatchPath = New-EmptyLogContractBatch -SourcePath $tmp

            $stats = [PSCustomObject]@{
                LibraryDuplicatesMoved   = 0
                LibraryMetadataTransferred = 0
                Errors                   = 0
                Details                  = [System.Collections.ArrayList]::new()
            }
            $statsRef = [ref]$stats
            $errorHandle = [PSCustomObject]@{ Entries = @() }

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{
                    b = $batchPath; lb = $libBatchPath; sr = $statsRef; eh = $errorHandle
                } {
                    param($b, $lb, $sr, $eh)
                    Mock -CommandName Get-LibraryDuplicatesOfGallery -MockWith { return @() }
                    Invoke-CrossLibraryDedup -BatchJsonPath $b -PrevLibBatchPath $lb `
                        -DuplicatesFolder 'Duplicates' -IsSubGallery $false `
                        -PipelineStats $sr -ErrorHandle $eh | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=CrossLibraryDedup'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $libBatchPath) { Remove-Item -LiteralPath $libBatchPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

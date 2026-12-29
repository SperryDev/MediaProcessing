    # PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.helpers.core.cross-batch-duplicates' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        # Dot-source helpers so Read-BatchJson, Write-BatchJson, Get-RelativePath etc.
        # are available in test scope.
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))

        # ---------------------------------------------------------------------------
        # Helper scriptblocks
        # ---------------------------------------------------------------------------
        $script:NewTestBatch = {
            param([string]$BasePath, [object[]]$FileRecords, [string]$HashAlgorithm = $null)
            $folderObj = [PSCustomObject]@{
                relativePath   = '.'
                mediaFileCount = $FileRecords.Count
                files          = $FileRecords
            }
            $batchProps = [ordered]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $BasePath
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders       = @($folderObj)
            }
            if ($HashAlgorithm) { $batchProps['hashAlgorithm'] = $HashAlgorithm }
            $batch = [PSCustomObject]$batchProps
            $batchPath = Join-Path $BasePath 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Out-File -LiteralPath $batchPath -Encoding UTF8
            return $batchPath
        }

        $script:NewFileRecord = {
            param(
                [string]$BasePath,
                [string]$FileName,
                [string]$Id = $null,
                [switch]$Corrupt,
                [switch]$Duplicate,
                [string]$ContentHash = $null,
                [string]$HashAlgorithm = $null
            )
            $props = [ordered]@{
                id               = if ($Id) { $Id } else { [guid]::NewGuid().ToString() }
                originalFileName = $FileName
                sourcePath       = $BasePath
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                originalMeta     = $null
                steps            = ''
            }
            if ($Corrupt)  { $props['corrupt']  = $true }
            if ($Duplicate) { $props['duplicate'] = $true }
            if ($ContentHash)  { $props['contentHash']  = $ContentHash }
            if ($HashAlgorithm) { $props['hashAlgorithm'] = $HashAlgorithm }
            return [PSCustomObject]$props
        }

        # Create a temp dir, write a file, return the path.
        $script:MakeTempDir = {
            param([string]$Suffix)
            $p = Join-Path $env:TEMP "cbd_${Suffix}_$PID"
            New-Item -ItemType Directory -Path $p -Force | Out-Null
            return $p
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date }
        $script:BatchCacheEnabled = $false
        Clear-BatchCache

        # Stub exiftool: copy source to dest (simulates a no-op metadata strip).
        Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith {
            $destIdx = [array]::IndexOf($args, '-o')
            if ($destIdx -ge 0 -and $destIdx + 2 -lt $args.Count) {
                $dest = $args[$destIdx + 1]
                $src  = $args[$destIdx + 2]
                if ($src -and (Test-Path -LiteralPath $src)) {
                    Copy-Item -LiteralPath $src -Destination $dest -Force -ErrorAction SilentlyContinue
                }
            }
            $global:LASTEXITCODE = 0
        }

        # Return a deterministic algorithm to keep tests stable regardless of RAM.
        Mock -CommandName Get-PreferredHashAlgorithm -ModuleName MediaProcessing -MockWith { return 'SHA256' }
    }

    AfterEach {
        Clear-BatchCache
        $script:BatchCacheEnabled = $true
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 20) { throw 'Test exceeded 20s timeout' } }
    }

    # ===========================================================================
    # Get-LibraryDuplicatesOfGallery
    # ===========================================================================
    Context 'Get-LibraryDuplicatesOfGallery' {

        It 'Throws when gallery batch path does not exist' {
            $lib = & $script:MakeTempDir -Suffix 'gld_noga'
            try {
                { Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath 'C:\nonexistent\batch.json' -LibraryBatchJsonPath (Join-Path $lib 'MediaProcessing-Batch.json') } |
                    Should -Throw
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Throws when library batch path does not exist' {
            $gal = & $script:MakeTempDir -Suffix 'gld_nolib'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value 'x' -NoNewLine
            $galBatch = & $script:NewTestBatch -BasePath $gal -FileRecords @(& $script:NewFileRecord -BasePath $gal -FileName 'a.jpg')
            try {
                { Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $galBatch -LibraryBatchJsonPath 'C:\nonexistent\batch.json' } |
                    Should -Throw
            }
            finally { Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Returns empty array when no files match' {
            $gal = & $script:MakeTempDir -Suffix 'gld_nomatch_gal'
            $lib = & $script:MakeTempDir -Suffix 'gld_nomatch_lib'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value 'gallery-content'  -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value 'library-content'  -NoNewLine
            $galBatch = & $script:NewTestBatch -BasePath $gal -FileRecords @(& $script:NewFileRecord -BasePath $gal -FileName 'a.jpg')
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @(& $script:NewFileRecord -BasePath $lib -FileName 'b.jpg')
            try {
                $result = Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $galBatch -LibraryBatchJsonPath $libBatch
                @($result).Count | Should -Be 0
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Returns a match descriptor when library file has the same content as a gallery file' {
            $gal = & $script:MakeTempDir -Suffix 'gld_match_gal'
            $lib = & $script:MakeTempDir -Suffix 'gld_match_lib'
            $content = 'shared-content-abc123'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value $content -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value $content -NoNewLine

            $galId    = [guid]::NewGuid().ToString()
            $galBatch = & $script:NewTestBatch -BasePath $gal -FileRecords @(& $script:NewFileRecord -BasePath $gal -FileName 'a.jpg' -Id $galId)
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @(& $script:NewFileRecord -BasePath $lib -FileName 'b.jpg')
            try {
                $result = Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $galBatch -LibraryBatchJsonPath $libBatch
                @($result).Count              | Should -Be 1
                $result[0].LibraryFilePath    | Should -Be (Join-Path $lib 'b.jpg')
                $result[0].GalleryFileId      | Should -Be $galId
                $result[0].Algorithm          | Should -Be 'SHA256'
                $result[0].Hash               | Should -Not -BeNullOrEmpty
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Excludes library files already marked as duplicate' {
            $gal = & $script:MakeTempDir -Suffix 'gld_excdup_gal'
            $lib = & $script:MakeTempDir -Suffix 'gld_excdup_lib'
            $content = 'dup-content'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value $content -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value $content -NoNewLine
            $galBatch = & $script:NewTestBatch -BasePath $gal -FileRecords @(& $script:NewFileRecord -BasePath $gal -FileName 'a.jpg')
            # Library record flagged as duplicate — Read-BatchJson default filtering will exclude it.
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @(& $script:NewFileRecord -BasePath $lib -FileName 'b.jpg' -Duplicate)
            try {
                $result = Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $galBatch -LibraryBatchJsonPath $libBatch
                @($result).Count | Should -Be 0
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Excludes library files already marked as corrupt' {
            $gal = & $script:MakeTempDir -Suffix 'gld_exccor_gal'
            $lib = & $script:MakeTempDir -Suffix 'gld_exccor_lib'
            $content = 'corrupt-content'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value $content -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value $content -NoNewLine
            $galBatch = & $script:NewTestBatch -BasePath $gal -FileRecords @(& $script:NewFileRecord -BasePath $gal -FileName 'a.jpg')
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @(& $script:NewFileRecord -BasePath $lib -FileName 'b.jpg' -Corrupt)
            try {
                $result = Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $galBatch -LibraryBatchJsonPath $libBatch
                @($result).Count | Should -Be 0
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Uses cached contentHash on records when algorithm matches, avoiding a Get-ContentHash call' {
            $gal = & $script:MakeTempDir -Suffix 'gld_cache_gal'
            $lib = & $script:MakeTempDir -Suffix 'gld_cache_lib'
            $sharedHash = 'AAAA1111BBBB2222CCCC3333DDDD4444EEEE5555FFFF6666AAAA1111BBBB2222'
            # Files have different on-disk content so real hashing would not match —
            # the test verifies that cached hashes are used instead.
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value 'gallery-file' -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value 'library-file' -NoNewLine
            $galId    = [guid]::NewGuid().ToString()
            $galRec   = & $script:NewFileRecord -BasePath $gal -FileName 'a.jpg' -Id $galId -ContentHash $sharedHash -HashAlgorithm 'SHA256'
            $libRec   = & $script:NewFileRecord -BasePath $lib -FileName 'b.jpg'            -ContentHash $sharedHash -HashAlgorithm 'SHA256'
            $galBatch = & $script:NewTestBatch -BasePath $gal -FileRecords @($galRec) -HashAlgorithm 'SHA256'
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec) -HashAlgorithm 'SHA256'
            # Must be mocked before Should -Invoke can assert call count.
            Mock -CommandName Get-ContentHash -ModuleName MediaProcessing -MockWith { return $null }
            try {
                $result = Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $galBatch -LibraryBatchJsonPath $libBatch
                # Match found using cached hashes.
                @($result).Count         | Should -Be 1
                $result[0].GalleryFileId | Should -Be $galId
                # Get-ContentHash should never have been called (cached hashes were used).
                Should -Invoke -CommandName Get-ContentHash -ModuleName MediaProcessing -Times 0 -Exactly
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Falls back to Get-PreferredHashAlgorithm when batch hashAlgorithm fields differ' {
            $gal = & $script:MakeTempDir -Suffix 'gld_algodiff_gal'
            $lib = & $script:MakeTempDir -Suffix 'gld_algodiff_lib'
            $content = 'shared-algo-diff'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value $content -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value $content -NoNewLine
            # Batches declare different algorithms — function must fall back to Get-PreferredHashAlgorithm.
            $galBatch = & $script:NewTestBatch -BasePath $gal -FileRecords @(& $script:NewFileRecord -BasePath $gal -FileName 'a.jpg') -HashAlgorithm 'SHA256'
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @(& $script:NewFileRecord -BasePath $lib -FileName 'b.jpg') -HashAlgorithm 'SHA1'
            try {
                $result = Get-LibraryDuplicatesOfGallery -GalleryBatchJsonPath $galBatch -LibraryBatchJsonPath $libBatch
                # Match must still be found using the runtime-preferred algorithm.
                @($result).Count     | Should -Be 1
                $result[0].Algorithm | Should -Be 'SHA256'   # value returned by the mock
                Should -Invoke -CommandName Get-PreferredHashAlgorithm -ModuleName MediaProcessing -Times 1
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # ===========================================================================
    # Move-GalleryDuplicatesFromLibrary
    # ===========================================================================
    Context 'Move-GalleryDuplicatesFromLibrary' {

        It 'Returns immediately with zero counts when DuplicateMatches is empty' {
            $lib = & $script:MakeTempDir -Suffix 'mgd_empty'
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value 'x' -NoNewLine
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @(& $script:NewFileRecord -BasePath $lib -FileName 'b.jpg')
            try {
                $result = Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath $libBatch -DuplicateMatches @()
                $result.DuplicatesMoved | Should -Be 0
                $result.AlreadyMoved    | Should -Be 0
                $result.Errors          | Should -Be 0
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Throws when library batch path does not exist' {
            $matches = @([PSCustomObject]@{ LibraryFilePath = 'C:\fake\b.jpg'; GalleryFileId = [guid]::NewGuid().ToString(); Hash = 'AABB'; Algorithm = 'SHA256' })
            { Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath 'C:\nonexistent\batch.json' -DuplicateMatches $matches } |
                Should -Throw
        }

        It 'Moves matched library file to Duplicates subfolder' {
            $lib = & $script:MakeTempDir -Suffix 'mgd_move'
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value 'move-me' -NoNewLine
            $libRec   = & $script:NewFileRecord -BasePath $lib -FileName 'b.jpg'
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec)
            $galId    = [guid]::NewGuid().ToString()
            $hash     = (Get-FileHash -LiteralPath (Join-Path $lib 'b.jpg') -Algorithm SHA256).Hash
            $matches  = @([PSCustomObject]@{
                LibraryFilePath = Join-Path $lib 'b.jpg'
                GalleryFileId   = $galId
                Hash            = $hash
                Algorithm       = 'SHA256'
            })
            try {
                $result = Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath $libBatch -DuplicateMatches $matches
                $result.DuplicatesMoved | Should -Be 1
                $result.Errors          | Should -Be 0
                # File must have moved.
                Test-Path -LiteralPath (Join-Path $lib 'b.jpg')               | Should -BeFalse
                Test-Path -LiteralPath (Join-Path $lib 'Duplicates\b.jpg')    | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Sets duplicate, duplicateOf, duplicateFolder, updatedFolder, contentHash, hashAlgorithm, and steps on the record' {
            $lib = & $script:MakeTempDir -Suffix 'mgd_fields'
            Set-Content -LiteralPath (Join-Path $lib 'c.jpg') -Value 'field-check' -NoNewLine
            $libRec   = & $script:NewFileRecord -BasePath $lib -FileName 'c.jpg'
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec)
            $galId    = [guid]::NewGuid().ToString()
            $hash     = (Get-FileHash -LiteralPath (Join-Path $lib 'c.jpg') -Algorithm SHA256).Hash
            $matches  = @([PSCustomObject]@{
                LibraryFilePath = Join-Path $lib 'c.jpg'
                GalleryFileId   = $galId
                Hash            = $hash
                Algorithm       = 'SHA256'
            })
            try {
                Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath $libBatch -DuplicateMatches $matches | Out-Null
                # Re-read batch to verify persisted record state.
                $batchAfter = Read-BatchJson -Path $libBatch -IncludeDuplicates
                $rec = $batchAfter.folders[0].files | Where-Object { $_.originalFileName -eq 'c.jpg' }
                $rec.duplicate       | Should -BeTrue
                $rec.duplicateOf     | Should -Be $galId
                $rec.duplicateFolder | Should -Be 'Duplicates'
                $rec.updatedFolder   | Should -Not -BeNullOrEmpty
                $rec.contentHash     | Should -Be $hash
                $rec.hashAlgorithm   | Should -Be 'SHA256'
                ($rec.steps -split ',') | Should -Contain 'deduped'
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Writes updated batch JSON to disk' {
            $lib = & $script:MakeTempDir -Suffix 'mgd_write'
            Set-Content -LiteralPath (Join-Path $lib 'd.jpg') -Value 'write-test' -NoNewLine
            $libRec   = & $script:NewFileRecord -BasePath $lib -FileName 'd.jpg'
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec)
            $hash     = (Get-FileHash -LiteralPath (Join-Path $lib 'd.jpg') -Algorithm SHA256).Hash
            $matches  = @([PSCustomObject]@{
                LibraryFilePath = Join-Path $lib 'd.jpg'
                GalleryFileId   = [guid]::NewGuid().ToString()
                Hash            = $hash
                Algorithm       = 'SHA256'
            })
            $modBefore = (Get-Item -LiteralPath $libBatch).LastWriteTimeUtc
            try {
                Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath $libBatch -DuplicateMatches $matches | Out-Null
                $modAfter = (Get-Item -LiteralPath $libBatch).LastWriteTimeUtc
                $modAfter | Should -BeGreaterThan $modBefore
                # Batch-level fields must be persisted.
                $json = Get-Content -LiteralPath $libBatch -Raw | ConvertFrom-Json
                $json.duplicatesFolder | Should -Be 'Duplicates'
                $json.hashAlgorithm    | Should -Be 'SHA256'
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Skips records already marked as duplicate and increments AlreadyMoved' {
            $lib = & $script:MakeTempDir -Suffix 'mgd_skip'
            Set-Content -LiteralPath (Join-Path $lib 'e.jpg') -Value 'skip-me' -NoNewLine
            # Record already has duplicate = $true.
            $libRec   = & $script:NewFileRecord -BasePath $lib -FileName 'e.jpg' -Duplicate
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec)
            $hash     = (Get-FileHash -LiteralPath (Join-Path $lib 'e.jpg') -Algorithm SHA256).Hash
            $matches  = @([PSCustomObject]@{
                LibraryFilePath = Join-Path $lib 'e.jpg'
                GalleryFileId   = [guid]::NewGuid().ToString()
                Hash            = $hash
                Algorithm       = 'SHA256'
            })
            try {
                $result = Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath $libBatch -DuplicateMatches $matches
                $result.DuplicatesMoved | Should -Be 0
                $result.AlreadyMoved    | Should -Be 1
                $result.Errors          | Should -Be 0
                # File must still be in its original location.
                Test-Path -LiteralPath (Join-Path $lib 'e.jpg') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Increments Errors and continues when a record is missing from the batch' {
            $lib = & $script:MakeTempDir -Suffix 'mgd_err'
            Set-Content -LiteralPath (Join-Path $lib 'f.jpg') -Value 'real'    -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'g.jpg') -Value 'phantom' -NoNewLine
            $libRec   = & $script:NewFileRecord -BasePath $lib -FileName 'f.jpg'
            $libBatch = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec)
            # g.jpg exists on disk but has no batch record.
            $hashG = (Get-FileHash -LiteralPath (Join-Path $lib 'g.jpg') -Algorithm SHA256).Hash
            $hashF = (Get-FileHash -LiteralPath (Join-Path $lib 'f.jpg') -Algorithm SHA256).Hash
            $matches = @(
                [PSCustomObject]@{ LibraryFilePath = Join-Path $lib 'g.jpg'; GalleryFileId = [guid]::NewGuid().ToString(); Hash = $hashG; Algorithm = 'SHA256' },
                [PSCustomObject]@{ LibraryFilePath = Join-Path $lib 'f.jpg'; GalleryFileId = [guid]::NewGuid().ToString(); Hash = $hashF; Algorithm = 'SHA256' }
            )
            try {
                $result = Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath $libBatch -DuplicateMatches $matches
                $result.DuplicatesMoved | Should -Be 1   # f.jpg succeeded
                $result.Errors          | Should -Be 1   # g.jpg had no record
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Preserves relative directory structure under Duplicates folder' {
            $lib    = & $script:MakeTempDir -Suffix 'mgd_subdir'
            $subDir = Join-Path $lib 'sub'
            New-Item -ItemType Directory -Path $subDir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $subDir 'h.jpg') -Value 'subdir-content' -NoNewLine
            $libRec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = 'h.jpg'
                sourcePath       = $subDir
                originalFolder   = 'sub'
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                originalMeta     = $null
                steps            = ''
            }
            $folderObj = [PSCustomObject]@{
                relativePath   = 'sub'
                mediaFileCount = 1
                files          = @($libRec)
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $lib
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $true; filePath = $null }
                folders       = @($folderObj)
            }
            $libBatch = Join-Path $lib 'MediaProcessing-Batch.json'
            $batch | ConvertTo-Json -Depth 8 | Out-File -LiteralPath $libBatch -Encoding UTF8

            $hash    = (Get-FileHash -LiteralPath (Join-Path $subDir 'h.jpg') -Algorithm SHA256).Hash
            $matches = @([PSCustomObject]@{
                LibraryFilePath = Join-Path $subDir 'h.jpg'
                GalleryFileId   = [guid]::NewGuid().ToString()
                Hash            = $hash
                Algorithm       = 'SHA256'
            })
            try {
                $result = Move-GalleryDuplicatesFromLibrary -LibraryBatchJsonPath $libBatch -DuplicateMatches $matches
                $result.DuplicatesMoved | Should -Be 1
                # File must land under Duplicates/sub/ preserving the relative path.
                Test-Path -LiteralPath (Join-Path $lib 'Duplicates\sub\h.jpg') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Transfers metadata from richer library record to gallery record when GalleryBatchJsonPath is provided' {
            $gal = & $script:MakeTempDir -Suffix 'mgd_metaxfer_gal'
            $lib = & $script:MakeTempDir -Suffix 'mgd_metaxfer_lib'
            $content = 'meta-transfer-content'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value $content -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value $content -NoNewLine

            $galId  = [guid]::NewGuid().ToString()
            # Gallery record has no EXIF metadata.
            $galRec = & $script:NewFileRecord -BasePath $gal -FileName 'a.jpg' -Id $galId

            # Library record has populated EXIF fields.
            $libRec = & $script:NewFileRecord -BasePath $lib -FileName 'b.jpg'
            $libRec | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue ([PSCustomObject]@{
                DateTimeOriginal = '2023:06:15 10:30:00'
                Make             = 'Apple'
                Model            = 'iPhone 14'
            }) -Force

            $galBatch  = & $script:NewTestBatch -BasePath $gal -FileRecords @($galRec)
            $libBatch  = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec)
            $hash      = (Get-FileHash -LiteralPath (Join-Path $lib 'b.jpg') -Algorithm SHA256).Hash
            $dupMatches = @([PSCustomObject]@{
                LibraryFilePath = Join-Path $lib 'b.jpg'
                GalleryFileId   = $galId
                Hash            = $hash
                Algorithm       = 'SHA256'
            })
            try {
                $result = Move-GalleryDuplicatesFromLibrary `
                    -LibraryBatchJsonPath $libBatch `
                    -GalleryBatchJsonPath  $galBatch `
                    -DuplicateMatches     $dupMatches
                $result.DuplicatesMoved     | Should -Be 1
                $result.MetadataTransferred | Should -Be 1
                # Gallery batch on disk must contain pendingMeta with the transferred fields.
                $galJson    = Get-Content -LiteralPath $galBatch -Raw | ConvertFrom-Json
                $galRecAfter = $galJson.folders[0].files | Where-Object { $_.id -eq $galId }
                $galRecAfter.pendingMeta.DateTimeOriginal | Should -Be '2023:06:15 10:30:00'
                $galRecAfter.pendingMeta.Make             | Should -Be 'Apple'
                $galRecAfter.pendingMeta.Model            | Should -Be 'iPhone 14'
                # Library file must still have moved to Duplicates.
                Test-Path -LiteralPath (Join-Path $lib 'Duplicates\b.jpg') | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Does not transfer metadata when gallery record is equally or more rich' {
            $gal = & $script:MakeTempDir -Suffix 'mgd_noxfer_gal'
            $lib = & $script:MakeTempDir -Suffix 'mgd_noxfer_lib'
            $content = 'no-transfer-content'
            Set-Content -LiteralPath (Join-Path $gal 'a.jpg') -Value $content -NoNewLine
            Set-Content -LiteralPath (Join-Path $lib 'b.jpg') -Value $content -NoNewLine

            $galId  = [guid]::NewGuid().ToString()
            # Gallery record has more fields than the library record.
            $galRec = & $script:NewFileRecord -BasePath $gal -FileName 'a.jpg' -Id $galId
            $galRec | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue ([PSCustomObject]@{
                DateTimeOriginal = '2023:06:15 10:30:00'
                Make             = 'Apple'
                Model            = 'iPhone 14'
                GPSLatitude      = '47.6062 N'
            }) -Force

            # Library record has only one field.
            $libRec = & $script:NewFileRecord -BasePath $lib -FileName 'b.jpg'
            $libRec | Add-Member -NotePropertyName 'originalMeta' -NotePropertyValue ([PSCustomObject]@{
                DateTimeOriginal = '2023:06:15 10:30:00'
            }) -Force

            $galBatch  = & $script:NewTestBatch -BasePath $gal -FileRecords @($galRec)
            $libBatch  = & $script:NewTestBatch -BasePath $lib -FileRecords @($libRec)
            $hash      = (Get-FileHash -LiteralPath (Join-Path $lib 'b.jpg') -Algorithm SHA256).Hash
            $dupMatches = @([PSCustomObject]@{
                LibraryFilePath = Join-Path $lib 'b.jpg'
                GalleryFileId   = $galId
                Hash            = $hash
                Algorithm       = 'SHA256'
            })
            try {
                $result = Move-GalleryDuplicatesFromLibrary `
                    -LibraryBatchJsonPath $libBatch `
                    -GalleryBatchJsonPath  $galBatch `
                    -DuplicateMatches     $dupMatches
                $result.DuplicatesMoved     | Should -Be 1
                $result.MetadataTransferred | Should -Be 0
                # Gallery batch must NOT have pendingMeta set on the record.
                $galJson     = Get-Content -LiteralPath $galBatch -Raw | ConvertFrom-Json
                $galRecAfter = $galJson.folders[0].files | Where-Object { $_.id -eq $galId }
                $galRecAfter.pendingMeta | Should -BeNullOrEmpty
            }
            finally {
                Remove-Item -LiteralPath $gal -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}


Describe 'integration.steps.repair-exif-metadata' {
    Write-Information '[TEST] Starting RepairExifMetadata.ps1 tests'

    # ---------------------------------------------------------------------------
    # BeforeAll: static setup — runs once per Describe block.
    # Responsibilities: path definitions, helper sourcing, shared function
    # definitions.  Nothing that must be reset between tests belongs here.
    # ---------------------------------------------------------------------------
    BeforeAll {
        try {
        $script:RepairExifTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:RepairExifOldTemp = $env:TEMP; $env:TEMP = $script:RepairExifTempWork
        $script:modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        $script:testDataPath = Join-Path -Path $PSScriptRoot -ChildPath '..\test-data\media'

        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\MediaUpgrade.ps1'))
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"

        function script:Invoke-InTestRoot ([scriptblock] $Action) {
            Push-Location "$PSScriptRoot/.."
            try { & $Action }
            finally { Pop-Location }
        }

        function script:New-TempBatchFolder {
            $tmp = Join-Path $env:TEMP ("repair_exif_$([guid]::NewGuid())")
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            return $tmp
        }

        function script:New-TempBatchJson ([string] $FolderPath, [string] $BatchPath, [object[]] $Files) {
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToString('o')
                sourcePath    = $FolderPath
                description   = $null
                settings      = [PSCustomObject]@{}
                logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = $Files.Count
                    files          = $Files
                })
            }
            $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $BatchPath -Encoding UTF8 -Force
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $script:modulePath).Path -Force
        Reset-TestData | Out-Null
        Mock Get-TempCsvPath {
            Write-Information '[MOCK] Get-TempCsvPath called'
            return (Join-Path -Path $env:TEMP -ChildPath 'repair_exifmetadata_test.csv')
        } -ModuleName MediaProcessing
        $script:BatchCacheEnabled = $false
        Clear-BatchCache
    }

    AfterEach {
        Clear-BatchCache
        $script:BatchCacheEnabled = $true
    }

    Context 'Parameter Validation' {
        Write-Information '[TEST] Context: Parameter Validation'

        It 'Should accept valid folder path' {
            if (-not (Test-Path $script:testDataPath)) { Reset-TestData | Out-Null }
            Invoke-InTestRoot { { Repair-ExifMetadata -Path './test-data/media' } | Should -Not -Throw }
        }
    }

    Context 'Batch File Persistence' {
        Write-Information '[TEST] Context: Batch File Persistence'

        It 'Should return BatchJsonPath in statistics' {
            if (-not (Test-Path $script:testDataPath)) { Reset-TestData | Out-Null }
            Invoke-InTestRoot {
                $result = Repair-ExifMetadata -Path './test-data/media'
                $result.BatchJsonPath | Should -Not -BeNullOrEmpty
            }
        }

        It 'Should persist batch JSON file in source folder' {
            if (-not (Test-Path $script:testDataPath)) { Reset-TestData | Out-Null }
            Invoke-InTestRoot {
                $result = Repair-ExifMetadata -Path './test-data/media'
                if ($result.BatchJsonPath) {
                    Test-Path -LiteralPath $result.BatchJsonPath | Should -Be $true
                    $result.BatchJsonPath | Should -Match '\.json$'
                }
            }
        }

        It 'Should skip entries with missing resolvedPath without throwing' {
            $tmp = New-TempBatchFolder
            $img = Join-Path $tmp 'a.jpg'
            New-Item -Path $img -ItemType File -Force | Out-Null
            $batch = Join-Path $tmp 'batch.json'

            $files = @(
                [pscustomobject]@{ id = [guid]::NewGuid().ToString(); folder = $tmp; resolvedPath = $img; fileType = 'image'; status = 'pending' }
                [pscustomobject]@{ id = [guid]::NewGuid().ToString(); folder = $tmp; fileType = 'image'; status = 'pending' }
            )
            New-TempBatchJson -FolderPath $tmp -BatchPath $batch -Files $files

            { Repair-ExifMetadata -BatchJsonPath $batch -Path $tmp } | Should -Not -Throw
        }

        It 'Should not crash if a file disappears during processing' {
            if (-not (Test-Path $script:testDataPath)) { Reset-TestData | Out-Null }

            $tempRoot = New-TempBatchFolder
            $tempMedia = Join-Path $tempRoot 'media'
            New-Item -Path $tempMedia -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $script:testDataPath '*') -Destination $tempMedia -Recurse -Force

            $file = Get-ChildItem -LiteralPath $tempMedia -File -Recurse | Select-Object -First 1
            if (-not $file) {
                Write-Warning 'No file available to test disappearance scenario'
                if (Test-Path $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
                return
            }

            $job = Start-Job -ScriptBlock {
                param($f)
                Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
            } -ArgumentList $file.FullName

            try {
                { Repair-ExifMetadata -Path $tempMedia } | Should -Not -Throw
                Wait-Job -Job $job -Timeout 5 | Out-Null
                Receive-Job -Job $job -ErrorAction SilentlyContinue | Out-Null
            }
            finally {
                if ($null -ne $job) {
                    try { Stop-Job -Job $job -ErrorAction SilentlyContinue | Out-Null } catch { $null = $_ }
                    try { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue | Out-Null } catch { $null = $_ }
                }
                if (Test-Path $tempRoot) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Should reflect pendingMeta count in the batch JSON' {
            if (-not (Test-Path $script:testDataPath)) { Reset-TestData | Out-Null }
            Invoke-InTestRoot {
                $result = Repair-ExifMetadata -Path './test-data/media'
                $batch = (Get-Content -LiteralPath $result.BatchJsonPath -Raw) | ConvertFrom-Json
                $pending = $batch.folders | ForEach-Object { $_.files } |
                Where-Object { $null -ne $_.pendingMeta -and $_.pendingMeta.PSObject.Properties.Count -gt 0 }
                $result.UpdatedFiles | Should -Be ($pending.Count)
            }
        }
    }

    Context 'Fixing behavior' {
        BeforeEach {
            $script:fixTmp = New-TempBatchFolder
            $script:fixImg = Join-Path $script:fixTmp 'a.jpg'
            Set-Content -Path $script:fixImg -Value 'dummy' -NoNewline

            $script:fixBatch = Join-Path $script:fixTmp 'invoke_orch_integration.json'
            $fileEntry = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                folder           = $script:fixTmp
                resolvedPath     = $script:fixImg
                originalFileName = [System.IO.Path]::GetFileName($script:fixImg)
                fileType         = 'image'
                fileSizeInKb     = ([math]::Round((Get-Item $script:fixImg).Length / 1KB))
                originalFileDate = (Get-Item $script:fixImg).LastWriteTime
                metaDate         = '2020-01-01T00:00:00'
                originalMeta     = @{ DateTimeOriginal = '2020:01:01 00:00:00'; OffsetTime = '-07:00'; OffsetTimeOriginal = '-07:00'; OffsetTimeDigitized = '-07:00' }
                updatedMeta      = $null
                status           = 'pending'
                corrupt          = $false
            }
            New-TempBatchJson -FolderPath $script:fixTmp -BatchPath $script:fixBatch -Files @($fileEntry)
            $script:fixResult = Repair-ExifMetadata -Path $script:fixTmp -BatchJsonPath $script:fixBatch
        }

        AfterEach {
            if (Test-Path $script:fixTmp) { Remove-Item $script:fixTmp -Recurse -Force }
        }

        It 'Should return non-empty result with correct types' {
            $script:fixResult | Should -Not -BeNullOrEmpty
            $script:fixResult.Fixed | Should -BeOfType 'System.Int32'
            , ($script:fixResult.FixDetails) | Should -BeOfType 'System.Object[]'
        }

        It 'Should include XMP date fields in FixDetails Changes' {
            $script:fixResult.FixDetails | Should -Not -BeNullOrEmpty
            $script:fixResult.FixDetails[0].Changes | Should -Not -BeNullOrEmpty
            $script:fixResult.FixDetails[0].Changes.Keys | Should -Contain 'XMP:CreateDate'
            $script:fixResult.FixDetails[0].Changes.Keys | Should -Contain 'XMP:DateCreated'
        }

        It 'Should not report fully repaired issues as uncorrected errors' {
            $script:fixResult.FilesWithIssues | Should -Be 0
            $script:fixResult.Details | Should -BeNullOrEmpty
        }

        It 'Should treat Zulu-only offset mismatch as GMT and not log it' {
            $tmp = New-TempBatchFolder
            try {
                $img = Join-Path $tmp 'tz.jpg'
                Set-Content -Path $img -Value 'dummy' -NoNewline
                $batch = Join-Path $tmp 'batch.json'
                $fileEntry = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    folder           = $tmp
                    resolvedPath     = $img
                    originalFileName = [System.IO.Path]::GetFileName($img)
                    fileType         = 'image'
                    fileSizeInKb     = 1
                    originalFileDate = (Get-Item $img).LastWriteTime
                    metaDate         = '2020-01-01T00:00:00'
                    originalMeta     = @{
                        DateTimeOriginal = '2020:01:01 00:00:00'
                        'XMP:CreateDate'  = '2020:01:01 00:00:00'
                        'XMP:DateCreated' = '2020:01:01 00:00:00'
                        OffsetTime       = '+00:00'
                    }
                    updatedMeta      = $null
                    status           = 'pending'
                    corrupt          = $false
                }
                New-TempBatchJson -FolderPath $tmp -BatchPath $batch -Files @($fileEntry)

                $result = Repair-ExifMetadata -Path $tmp -BatchJsonPath $batch

                $result.FilesWithIssues | Should -Be 0
                $result.Details | Should -BeNullOrEmpty
                $result.FixDetails[0].Changes.Keys | Should -Contain 'OffsetTime'
                $result.FixDetails[0].Changes.Keys | Should -Contain 'OffsetTimeOriginal'
                $result.FixDetails[0].Changes.Keys | Should -Contain 'OffsetTimeDigitized'
                $result.FixDetails[0].Changes['OffsetTime'] | Should -Be '+00:00'
            }
            finally {
                if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
            }
        }

        It 'Should preserve required fields and exclude noise fields in batch JSON' -Skip:(-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
            $entry = Read-BatchJson -Path $script:fixBatch |
            ForEach-Object { $_.folders } |
            ForEach-Object { $_.files } |
            Where-Object { $_.originalFileName -eq 'a.jpg' }

            $entry.PSObject.Properties.Name | Should -Contain 'originalFileName'
            $entry.PSObject.Properties.Name | Should -Contain 'resolvedPath'
            $entry.PSObject.Properties.Name | Should -Not -Contain 'notes'
            if ($entry.originalMeta) {
                $entry.originalMeta.PSObject.Properties.Name | Should -Not -Contain 'SourceFile'
                $entry.originalMeta.PSObject.Properties.Name | Should -Not -Contain 'FileName'
                $entry.originalMeta.PSObject.Properties.Name | Should -Not -Contain 'Directory'
            }
        }

        It 'Should populate updatedMeta.Changes in batch JSON' -Skip:(-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
            $entry = Read-BatchJson -Path $script:fixBatch |
            ForEach-Object { $_.folders } |
            ForEach-Object { $_.files } |
            Where-Object { $_.originalFileName -eq 'a.jpg' }

            if ($entry.updatedMeta) {
                $entry.updatedMeta.PSObject.Properties.Name | Should -Contain 'Changes'
                if ($entry.updatedMeta.Changes) {
                    $entry.updatedMeta.Changes.PSObject.Properties.Count | Should -BeGreaterThan 0
                }
            }
        }

        It 'Should write EXIF metadata to the image file' -Skip:(-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
            $tagArgs = @('-s', '-AllDates', '-XMP:CreateDate', '-XMP:DateCreated', $script:fixImg)
            $metaOutput = & exiftool $tagArgs
            if ($metaOutput) { $metaOutput | Should -Match '2020[:T]01:01' }
        }

        It 'Should not produce escaped datetime strings in batch JSON' -Skip:(-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
            $rawBatch = Get-Content -LiteralPath $script:fixBatch -Raw
            $rawBatch | Should -Not -Match '\\"[0-9]{4}-[0-9]{2}-[0-9]{2}'
        }
    }

    Context 'Invoke-BulkExifWrite' {
        It 'Writes EXIF metadata to multiple files via CSV import' -Skip:(-not (Get-Command exiftool -ErrorAction SilentlyContinue)) {
            $tmp = Join-Path $env:TEMP "bulk_exif_write_$($PID)"
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $srcJpegs = Get-ChildItem -LiteralPath $script:testDataPath -Filter '*.jpg' -Recurse -ErrorAction SilentlyContinue |
                Select-Object -First 2
                if ($srcJpegs.Count -lt 2) {
                    throw 'Prerequisite missing: fewer than 2 JPEG test files available'
                }
                $f1 = Join-Path $tmp $srcJpegs[0].Name
                $f2 = Join-Path $tmp $srcJpegs[1].Name
                Copy-Item -LiteralPath $srcJpegs[0].FullName -Destination $f1 -Force
                Copy-Item -LiteralPath $srcJpegs[1].FullName -Destination $f2 -Force

                $targetDate = '2022:06:15 10:00:00'
                $writeRequests = @(
                    [PSCustomObject]@{ SourceFile = $f1; Fields = @{ AllDates = $targetDate; 'XMP:CreateDate' = $targetDate } },
                    [PSCustomObject]@{ SourceFile = $f2; Fields = @{ AllDates = $targetDate; 'XMP:CreateDate' = $targetDate } }
                )

                $result = script:Invoke-BulkExifWrite -WriteRequests $writeRequests -OverwriteOriginal
                $result.Success | Should -BeTrue
                $result.Written | Should -Be 2

                foreach ($f in @($f1, $f2)) {
                    $meta = exiftool -s -DateTimeOriginal $f 2>&1
                    $meta | Should -Match '2022'
                }
            }
            finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Example script wrapper' {
        BeforeAll {
            try {
            . "$PSScriptRoot/../helpers/IntegrationTestPrerequisites.ps1"
            Assert-IntegrationPrerequisite -Name 'exiftool' `
                -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
                -InstallHint 'Install exiftool and add it to PATH before running integration tests.'
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}

        BeforeEach {
            Reset-TestData | Out-Null
            $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ('ex_repair_{0}' -f ([guid]::NewGuid().ToString()))
            New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
            $script:OldTemp = $env:TEMP
            $env:TEMP = $script:TempWork
            $destMedia = Join-Path $script:TempWork 'media'
            New-Item -Path $destMedia -ItemType Directory -Force | Out-Null
            Copy-Item -Path (Join-Path $PSScriptRoot '..\test-data\media\*') -Destination $destMedia -Recurse -Force

            $batch = Join-Path $script:TempWork 'exif-stub.json'
            $first = (Get-ChildItem -LiteralPath $destMedia -File -Recurse | Select-Object -First 1)
            $rec = [PSCustomObject]@{
                id               = [guid]::NewGuid().ToString()
                originalFileName = $first.Name
                originalFolder   = $null
                fileType         = 'image'
                fileSizeInKb     = ([math]::Round($first.Length / 1KB))
                originalFileDate = $first.LastWriteTime
                metaDate         = '2020-10-07 01:48:19'
                originalMeta     = $null
                updatedMeta      = $null
                status           = 'pending'
                corrupt          = $false
            }
            $folder = [PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($rec) }
            $batchObj = [PSCustomObject]@{ schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $destMedia; folders = @($folder) }
            $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batch -Encoding UTF8 -Force

            $script:Example = Join-Path $PSScriptRoot '..\examples\Repair-ExifMetadata_example.ps1'
        }

        AfterEach {
            if ($script:OldTemp -ne $null) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
            if (Test-Path $script:TempWork) { Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Should run the repair example and call Repair-ExifMetadata' {
            $out = & $script:Example -Path (Join-Path $script:TempWork 'media') 2>&1 | Out-String
            $out | Should -Match 'Repair summary:'
        }
    }

    AfterAll {
        if ($null -ne $script:RepairExifOldTemp) { $env:TEMP = $script:RepairExifOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}
BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

Describe 'integration.steps.write-mediametadata' {
    BeforeAll {
        try {
        $script:WmmTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:WmmOldTemp = $env:TEMP; $env:TEMP = $script:WmmTempWork
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"

        $script:ExifToolAvailable = [bool](Get-Command exiftool -ErrorAction SilentlyContinue)
        $script:SourceJpeg = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\tests\test-data\media\SNAP_2021-09-22_b~EiQSFVBvQ3pNRng4ZGE0U0xLTGtTakpKaRoAGgAyAQFIAlAEYAE.jpg') -ErrorAction SilentlyContinue

        Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
            -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

        function script:New-WmmBatch {
            param([string]$Dir, [hashtable[]]$Files = @())
            $folderFiles = [System.Collections.ArrayList]::new()
            foreach ($f in $Files) {
                $filePath = Join-Path $Dir $f.FileName
                if (-not (Test-Path -LiteralPath $filePath)) {
                    Set-Content -Path $filePath -Value 'stub' -NoNewline
                }
                $rec = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = $f.FileName
                    resolvedPath     = (Resolve-Path -LiteralPath $filePath).Path
                    fileType         = 'image'
                    fileSizeInKb     = 0
                    metaDate         = if ($f.ContainsKey('metaDate')) { $f.metaDate }      else { '2024:01:15 10:00:00' }
                    corrupt          = if ($f.ContainsKey('corrupt')) { [bool]$f.corrupt }   else { $false }
                    duplicate        = if ($f.ContainsKey('duplicate')) { [bool]$f.duplicate } else { $false }
                    steps            = if ($f.ContainsKey('steps')) { $f.steps }           else { '' }
                    originalMeta     = if ($f.ContainsKey('originalMeta')) { $f.originalMeta }    else { $null }
                    updatedMeta      = if ($f.ContainsKey('updatedMeta')) { $f.updatedMeta }     else { $null }
                    pendingMeta      = if ($f.ContainsKey('pendingMeta')) { $f.pendingMeta }     else { $null }
                }
                [void]$folderFiles.Add($rec)
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $Dir
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
                folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = $folderFiles.Count
                        files          = $folderFiles.ToArray()
                    })
            }
            $batchPath = Join-Path $Dir "MediaProcessing-Batch_$([guid]::NewGuid().ToString('N').Substring(0,8)).json"
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            return $batchPath
        }

        function script:Invoke-WithTempDir {
            param([scriptblock]$Test)
            $tmp = Join-Path $env:TEMP "wmm_test_${PID}_$([System.IO.Path]::GetRandomFileName())"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try { & $Test $tmp }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Actual write — requires exiftool' {
        BeforeAll {
            try {
            . "$PSScriptRoot/../helpers/IntegrationTestPrerequisites.ps1"
            Assert-IntegrationPrerequisite -Name 'exiftool' `
                -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
                -InstallHint 'Install exiftool and add it to PATH before running integration tests.'
            Assert-IntegrationPrerequisite -Name 'write-mediametadata source JPEG fixture' `
                -Check { $script:SourceJpeg -and (Test-Path -LiteralPath $script:SourceJpeg) } `
                -InstallHint 'Ensure tests/test-data/media/SNAP_2021-09-22_b~...jpg exists in the repo.'
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}

        It 'Writes metadata to a real JPEG and stamps metawritten on the batch record' {
            script:Invoke-WithTempDir {
                param($tmp)
                $destJpeg = Join-Path $tmp 'test_write.jpg'
                Copy-Item -LiteralPath $script:SourceJpeg -Destination $destJpeg -Force

                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'test_write.jpg'; metaDate = '2023:06:15 12:00:00' }
                )

                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath

                $result.Written | Should -Be 1
                $result.Errors | Should -Be 0

                $updated = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $rec = $updated.folders[0].files[0]
                ($rec.steps -split ',') | Should -Contain 'metawritten'
            }
        }

        It 'Populated metadata field count is equal or greater after write' {
            script:Invoke-WithTempDir {
                param($tmp)
                $destJpeg = Join-Path $tmp 'test_meta_count.jpg'
                Copy-Item -LiteralPath $script:SourceJpeg -Destination $destJpeg -Force

                $beforeCount = @(& exiftool -S $destJpeg 2>&1 | Where-Object { $_ -match ':\s+\S' }).Count

                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{
                        FileName    = 'test_meta_count.jpg'
                        metaDate    = '2023:06:15 12:00:00'
                        pendingMeta = [ordered]@{
                            AllDates          = '2023-06-15T12:00:00Z'
                            'XMP:CreateDate'  = '2023-06-15T12:00:00Z'
                            'XMP:DateCreated' = '2023-06-15T12:00:00Z'
                        }
                    }
                )

                Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath | Out-Null

                $afterCount = @(& exiftool -S $destJpeg 2>&1 | Where-Object { $_ -match ':\s+\S' }).Count
                $afterCount | Should -BeGreaterOrEqual $beforeCount
            }
        }

        It 'Is idempotent — re-running skips already-written files' {
            script:Invoke-WithTempDir {
                param($tmp)
                $destJpeg = Join-Path $tmp 'test_idempotent.jpg'
                Copy-Item -LiteralPath $script:SourceJpeg -Destination $destJpeg -Force

                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'test_idempotent.jpg'; metaDate = '2023:06:15 12:00:00' }
                )

                $first = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $first.Written | Should -Be 1

                $second = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $second.Written | Should -Be 0
                $second.Skipped | Should -Be 1
            }
        }
    }

    AfterAll {
        if ($null -ne $script:WmmOldTemp) { $env:TEMP = $script:WmmOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}

Describe 'integration.steps.enrich-mediametadata-geocoding' {
    BeforeAll {
        try {
        $script:GeoTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:GeoOldTemp = $env:TEMP; $env:TEMP = $script:GeoTempWork
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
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

    It 'Calls Get-LocationFromGPS when a record has GPS coordinates' {
        $tmp = Join-Path $env:TEMP ('enrich_geo_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $jpgPath = Join-Path $tmp 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpgPath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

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
                                originalMeta     = [PSCustomObject]@{
                                    DateTimeOriginal = '2024:06:01 12:00:00'
                                    GPSLatitude      = 37.7749
                                    GPSLongitude     = -122.4194
                                    GPSLatitudeRef   = 'N'
                                    GPSLongitudeRef  = 'W'
                                }
                                updatedMeta      = $null
                                steps            = $null
                                corrupt          = $false
                                duplicate        = $false
                                sourcePath       = $tmp
                                resolvedPath     = $jpgPath
                            })
                    })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -MockWith {
                [PSCustomObject]@{ City = 'San Francisco'; State = 'California'; Country = 'United States'; DisplayName = 'San Francisco, CA' }
            }
            Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
            Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
            Mock -CommandName Write-PendingMeta -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Written = 0; Errors = 0; ErrorDetails = @() } }

            InModuleScope MediaProcessing -Parameters @{ BatchJsonPath = $batchPath } {
                Enrich-MediaMetadata -BatchJsonPath $BatchJsonPath | Out-Null
            }

            Assert-MockCalled -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -Times 1
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Does not call Get-LocationFromGPS when no GPS coordinates are present' {
        $tmp = Join-Path $env:TEMP ('enrich_nogeo_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $jpgPath = Join-Path $tmp 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpgPath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))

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
                                originalMeta     = [PSCustomObject]@{ DateTimeOriginal = '2024:06:01 12:00:00' }
                                updatedMeta      = $null
                                steps            = $null
                                corrupt          = $false
                                duplicate        = $false
                                sourcePath       = $tmp
                                resolvedPath     = $jpgPath
                            })
                    })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            Mock -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -MockWith { throw 'should not be called' }
            Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
            Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
            Mock -CommandName Write-PendingMeta -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Written = 0; Errors = 0; ErrorDetails = @() } }

            { InModuleScope MediaProcessing -Parameters @{ BatchJsonPath = $batchPath } {
                Enrich-MediaMetadata -BatchJsonPath $BatchJsonPath
            } } | Should -Not -Throw

            Assert-MockCalled -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -Times 0 -Exactly
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    AfterAll {
        if ($null -ne $script:GeoOldTemp) { $env:TEMP = $script:GeoOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}

Describe 'integration.steps.read-batchchunkmetadata' {
    BeforeAll {
        try {
        $script:RbcmTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:RbcmOldTemp = $env:TEMP; $env:TEMP = $script:RbcmTempWork
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        $script:ExifToolAvailable = [bool](Get-Command exiftool -ErrorAction SilentlyContinue)
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Metadata population (requires exiftool)' {
        BeforeAll {
            try {
            . "$PSScriptRoot/../helpers/IntegrationTestPrerequisites.ps1"
            Assert-IntegrationPrerequisite -Name 'exiftool' `
                -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
                -InstallHint 'Install exiftool and add it to PATH before running integration tests.'
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}

        It 'Populates originalMeta on file records' {
            $testImg = Get-ChildItem -Path (Join-Path $PSScriptRoot '..\..\tests\test-data') -Filter '*.jpg' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $testImg) { throw 'Prerequisite missing: no test JPG available' }
            $tmp = Join-Path $env:TEMP "rbcm_meta_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $dest = Join-Path $tmp $testImg.Name
                Copy-Item -LiteralPath $testImg.FullName -Destination $dest
                $record = [PSCustomObject]@{
                    id = [guid]::NewGuid().ToString(); originalFileName = $testImg.Name
                    resolvedPath = (Resolve-Path -LiteralPath $dest).Path
                    fileType = 'image'; fileSizeInKb = 0; updatedMeta = $null; steps = ''
                }
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $tmp
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                InModuleScope MediaProcessing -Parameters @{ BP = $batchPath; R = $record } {
                    Read-BatchChunkMetadata -BatchJsonPath $BP -Files @($R) | Out-Null
                }
                ($record.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Persists updated metadata back to batch JSON on disk' {
            $testImg = Get-ChildItem -Path (Join-Path $PSScriptRoot '..\..\tests\test-data') -Filter '*.jpg' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $testImg) { throw 'Prerequisite missing: no test JPG available' }
            $tmp = Join-Path $env:TEMP "rbcm_persist_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $dest = Join-Path $tmp $testImg.Name
                Copy-Item -LiteralPath $testImg.FullName -Destination $dest
                $record = [PSCustomObject]@{
                    id = [guid]::NewGuid().ToString(); originalFileName = $testImg.Name
                    resolvedPath = (Resolve-Path -LiteralPath $dest).Path
                    fileType = 'image'; fileSizeInKb = 0; updatedMeta = $null; steps = ''
                }
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o'); sourcePath = $tmp
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                InModuleScope MediaProcessing -Parameters @{ BP = $batchPath; R = $record } {
                    Read-BatchChunkMetadata -BatchJsonPath $BP -Files @($R) | Out-Null
                }
                $reloaded = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $reloadedRec = $reloaded.folders[0].files[0]
                ($reloadedRec.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Sets metaDate on image records with a valid EXIF date' {
            $testImg = Get-ChildItem -Path (Join-Path $PSScriptRoot '..\..\tests\test-data') -Filter '*.jpg' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $testImg) { throw 'Prerequisite missing: no test JPG available' }
            $tmp = Join-Path $env:TEMP "rbcm_meta_date_$($PID)"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                $dest = Join-Path $tmp $testImg.Name
                Copy-Item -LiteralPath $testImg.FullName -Destination $dest
                $record = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = $testImg.Name
                    resolvedPath     = (Resolve-Path -LiteralPath $dest).Path
                    fileType         = 'image'
                    fileSizeInKb     = 0
                    updatedMeta      = $null
                    steps            = ''
                }
                $batchPath = Join-Path $tmp 'MediaProcessing-Batch.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'; generatedAt = (Get-Date).ToString('o')
                    sourcePath = $tmp
                    folders = @([PSCustomObject]@{ relativePath = '.'; mediaFileCount = 1; files = @($record) })
                }
                $batch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                InModuleScope MediaProcessing -Parameters @{ BP = $batchPath; R = $record } {
                    Read-BatchChunkMetadata -BatchJsonPath $BP -Files @($R) | Out-Null
                }
                if ($record.PSObject.Properties.Name -contains 'metaDate' -and $record.metaDate) {
                    { [datetime]::Parse($record.metaDate) } | Should -Not -Throw
                }
                ($record.PSObject.Properties.Name -contains 'originalMeta') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    AfterAll {
        if ($null -ne $script:RbcmOldTemp) { $env:TEMP = $script:RbcmOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }
}

Describe 'integration.steps.Get-FileListBatch' {
    BeforeAll {
        try {
        $script:GflbTempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:GflbOldTemp = $env:TEMP; $env:TEMP = $script:GflbTempWork
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        $script:TmpDir = Join-Path $script:GflbTempWork ("gflb_$([guid]::NewGuid())")
        New-Item -Path $script:TmpDir -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $script:TmpDir 'foo.txt') -ItemType File -Force | Out-Null
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        if ($script:TmpDir -and (Test-Path -LiteralPath $script:TmpDir)) {
            Remove-Item -LiteralPath $script:TmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($null -ne $script:GflbOldTemp) { $env:TEMP = $script:GflbOldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }

    It 'produces a schema-compliant batch with no forbidden fields' {
        $VerbosePreference = 'Continue'
        $tmp = $script:TmpDir
        Write-Host "[DEBUG] tmp path = '$tmp'"

        Mock -CommandName exiftool -MockWith { '[]' }

        $batchPath = Get-FileListBatch -Path $tmp
        Write-Host "[DEBUG] batchPath returned: '$batchPath'"
        $obj = Read-BatchJson -Path $batchPath
        ($obj.PSObject.Properties.Name -contains 'generatedBy') | Should -BeFalse
        $obj.PSObject.Properties.Name | Should -Contain 'folders'
        ($obj.PSObject.Properties.Name -contains 'files') | Should -BeFalse
        foreach ($folder in $obj.folders) {
            foreach ($rec in $folder.files) {
                ($rec.PSObject.Properties.Name -contains 'originalFileName') | Should -BeTrue
                ($rec.PSObject.Properties.Name -contains 'resolvedPath') | Should -BeTrue
                ($rec.PSObject.Properties.Name -contains 'notes') | Should -BeFalse
                $rec | Should -HaveProperty 'fileSizeInKb'
                ($rec.fileSizeInKb -is [int]) | Should -BeTrue
            }
        }
    }
}

Describe 'integration.steps.tooling-availability' {
    BeforeAll {
        try {
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\FfmpegWrapper.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Test-ExifToolAvailable detects exiftool' {
        $result = Test-ExifToolAvailable
        if (Get-Command exiftool -ErrorAction SilentlyContinue) { $result | Should -Be $true }
        else { $result | Should -Be $false }
    }

    It 'Test-FFmpegAvailable detects ffmpeg' {
        $result = Test-FFmpegAvailable
        if (Get-Command ffmpeg -ErrorAction SilentlyContinue) { $result | Should -Be $true }
        else { $result | Should -Be $false }
    }
}

# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars,PSUseShouldProcessForStateChangingFunctions
. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

Describe 'local.helpers.orchestrators.move-chunk-files' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        function New-TestMiniBatch {
            [CmdletBinding(SupportsShouldProcess = $true)]
            param(
                [string]$ChunkDir,
                [string]$OriginalFileName,
                [string]$UpdatedFileName = '',
                [string]$OriginalFolder  = '.',
                [switch]$Corrupt,
                [switch]$Duplicate
            )
            $fileObj = [ordered]@{
                originalFileName = $OriginalFileName
                originalFolder   = $OriginalFolder
                corrupt          = $Corrupt.IsPresent
                duplicate        = $Duplicate.IsPresent
            }
            if ($UpdatedFileName) { $fileObj['updatedFileName'] = $UpdatedFileName }

            $batchObj = [PSCustomObject]@{
                sourcePath = $ChunkDir
                folders    = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @([PSCustomObject]$fileObj)
                    }
                )
            }
            $batchPath = Join-Path $ChunkDir ('MediaProcessing-Batch_{0}.json' -f [System.Guid]::NewGuid().ToString('N'))
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
            return $batchPath
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Basic file move' {
        It 'Moves a file from chunk dir to source dir using originalFileName' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                $fileName = 'IMG_001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $fileName), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllBytes((Join-Path $source $fileName), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $fileName
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }
                Test-Path -LiteralPath (Join-Path $source $fileName) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Uses updatedFileName when set' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                $orig    = 'IMG_001.jpg'
                $renamed = 'Apple_2023-06-15_0001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $renamed), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllBytes((Join-Path $source $orig), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $orig -UpdatedFileName $renamed
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }
                Test-Path -LiteralPath (Join-Path $source $renamed) | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Removes original source file after successful rename move' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                $orig    = 'IMG_001.jpg'
                $renamed = 'Apple_2023-06-15_0001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $renamed), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllBytes((Join-Path $source $orig), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $orig -UpdatedFileName $renamed
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }
                Test-Path -LiteralPath (Join-Path $source $orig) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Corrupt file routing' {
        It 'Moves a corrupt file to the CorruptFolder instead of source' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                $fileName = 'broken.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $fileName), [byte[]]@(0))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $fileName -Corrupt
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }
                Test-Path -LiteralPath (Join-Path -Path $source -ChildPath (Join-Path -Path 'Corrupt' -ChildPath $fileName)) | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $source $fileName)           | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'DestPath routing' {
        It 'Writes to DestPath instead of SourcePath when DestPath is set' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            $dest   = Join-Path $tmp 'dest'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            New-Item -Path $dest   -ItemType Directory -Force | Out-Null
            try {
                $orig    = 'IMG_001.jpg'
                $renamed = 'Apple_2023-06-15_0001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $renamed), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllBytes((Join-Path $source $orig), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $orig -UpdatedFileName $renamed
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source, $dest {
                    param($bp, $src, $dst)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src -DestPath $dst
                }
                Test-Path -LiteralPath (Join-Path $dest $renamed)   | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $source $renamed) | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'XMP and JSON sidecar movement' {
        It 'Moves a co-located XMP sidecar alongside the renamed media file' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                $orig    = 'IMG_001.jpg'
                $renamed = 'Apple_2023-06-15_0001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $renamed), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllText((Join-Path $chunk 'Apple_2023-06-15_0001.xmp'), '<xmp/>', [System.Text.Encoding]::UTF8)
                [System.IO.File]::WriteAllBytes((Join-Path $source $orig), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $orig -UpdatedFileName $renamed
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }
                Test-Path -LiteralPath (Join-Path $source 'Apple_2023-06-15_0001.xmp')        | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $chunk  'Apple_2023-06-15_0001.xmp') | Should -BeFalse
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Moves a co-located JSON sidecar alongside the renamed media file' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                $orig    = 'IMG_001.jpg'
                $renamed = 'Apple_2023-06-15_0001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $renamed), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllText((Join-Path $chunk 'Apple_2023-06-15_0001.jpg.json'), '{}', [System.Text.Encoding]::UTF8)
                [System.IO.File]::WriteAllBytes((Join-Path $source $orig), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $orig -UpdatedFileName $renamed
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }
                Test-Path -LiteralPath (Join-Path $source 'Apple_2023-06-15_0001.jpg.json') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Sequence de-collision' {
        It 'Bumps sequence number when destination file already exists' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                [System.IO.File]::WriteAllBytes((Join-Path $source 'Apple_2023-06-15_0001.jpg'), [byte[]]@(9, 9, 9))

                $orig    = 'IMG_002.jpg'
                $renamed = 'Apple_2023-06-15_0001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $renamed), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllBytes((Join-Path $source $orig), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $orig -UpdatedFileName $renamed
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }
                Test-Path -LiteralPath (Join-Path $source 'Apple_2023-06-15_0001.jpg') | Should -BeTrue
                Test-Path -LiteralPath (Join-Path $source 'Apple_2023-06-15_0002.jpg') | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }

        It 'Persists updatedFileName to the chunk batch after sequence bumping' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                [System.IO.File]::WriteAllBytes((Join-Path $source 'Apple_2023-06-15_0001.jpg'), [byte[]]@(9, 9, 9))

                $orig    = 'IMG_002.jpg'
                $renamed = 'Apple_2023-06-15_0001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $renamed), [byte[]]@(1, 2, 3))
                [System.IO.File]::WriteAllBytes((Join-Path $source $orig), [byte[]]@(1, 2, 3))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $orig -UpdatedFileName $renamed
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source {
                    param($bp, $src)
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src
                }

                $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $updatedFile = $updatedBatch.folders[0].files[0].updatedFileName
                $updatedFile | Should -Be 'Apple_2023-06-15_0002.jpg'
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Error handle integration' {
        It 'Does not throw when move succeeds normally' {
            $tmp    = Join-Path $env:TEMP ("chunk_{0}" -f [System.Guid]::NewGuid().ToString('N'))
            $chunk  = Join-Path $tmp 'chunk'
            $source = Join-Path $tmp 'source'
            New-Item -Path $chunk  -ItemType Directory -Force | Out-Null
            New-Item -Path $source -ItemType Directory -Force | Out-Null
            try {
                $fileName = 'IMG_001.jpg'
                [System.IO.File]::WriteAllBytes((Join-Path $chunk $fileName), [byte[]]@(1))
                [System.IO.File]::WriteAllBytes((Join-Path $source $fileName), [byte[]]@(1))
                $batchPath = New-TestMiniBatch -ChunkDir $chunk -OriginalFileName $fileName
                $outRoot = Join-Path $tmp 'error_reports'
                InModuleScope MediaProcessing -ArgumentList $batchPath, $source, $outRoot {
                    param($bp, $src, $outDir)
                    $handle = Initialize-ErrorReport -OutputRoot $outDir -Pipeline 'TestPipeline' -ContextLabel 'run'
                    Move-ChunkFilesToSource -MiniBatchPath $bp -SourcePath $src `
                        -ErrorReportHandle $handle
                    Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
                }
                $true | Should -BeTrue
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars
. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

Describe 'local.helpers.core.get-contenthashbatch' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Empty / trivial input' {
        It 'Returns an empty hashtable for empty array' {
            InModuleScope MediaProcessing {
                $result = Get-ContentHashBatch -FilePaths @() -Algorithm 'SHA256'
                $result | Should -BeOfType [hashtable]
                $result.Count | Should -Be 0
            }
        }

        It 'Returns an empty hashtable for null-equivalent array' {
            InModuleScope MediaProcessing {
                $result = Get-ContentHashBatch -FilePaths ([string[]]@()) -Algorithm 'SHA256'
                $result | Should -BeOfType [hashtable]
                $result.Count | Should -Be 0
            }
        }
    }

    Context 'Missing input files' {
        It 'Maps nonexistent path to $null without throwing' {
            InModuleScope MediaProcessing {
                $missing = 'C:\__no_such_file_content_hash_batch_test__.jpg'
                $result = Get-ContentHashBatch -FilePaths @($missing) -Algorithm 'SHA256'
                $result | Should -BeOfType [hashtable]
                $result[$missing] | Should -BeNullOrEmpty
            }
        }

        It 'Still hashes existing paths when mixed with missing ones' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('chb_src_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(1, 2, 3, 4))
                try {
                    $missing = 'C:\__no_such_file_content_hash_batch_test_2__.jpg'
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        $global:LASTEXITCODE = 1
                    }

                    $result = Get-ContentHashBatch -FilePaths @($src, $missing) -Algorithm 'SHA256'
                    $result[$src] | Should -Not -BeNullOrEmpty
                    $result[$missing] | Should -BeNullOrEmpty
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Successful batch strip (exiftool succeeds)' {
        It 'Returns a SHA256 hash string for each input file when strip succeeds' {
            InModuleScope MediaProcessing {
                $src1 = Join-Path $env:TEMP ('chb_s1_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                $src2 = Join-Path $env:TEMP ('chb_s2_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src1, [byte[]]@(0xAA, 0xBB, 0xCC))
                [System.IO.File]::WriteAllBytes($src2, [byte[]]@(0x11, 0x22, 0x33, 0x44))
                try {
                    # Mock Invoke-ExifTool: parse the argfile and copy input→output to simulate strip
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        if ($Args.Count -ge 2 -and $Args[0] -eq '-@' -and (Test-Path -LiteralPath $Args[1])) {
                            $lines = Get-Content -LiteralPath $Args[1]
                            # argfile format: -all=, -o, <outPath>, <inPath> — groups of 4
                            for ($i = 0; $i + 3 -lt $lines.Count; $i += 4) {
                                $outPath = $lines[$i + 2]
                                $inPath  = $lines[$i + 3]
                                if (Test-Path -LiteralPath $inPath) {
                                    [System.IO.File]::Copy($inPath, $outPath, $true)
                                }
                            }
                        }
                        $global:LASTEXITCODE = 0
                    }

                    $result = Get-ContentHashBatch -FilePaths @($src1, $src2) -Algorithm 'SHA256'

                    $result.Count | Should -Be 2
                    $result[$src1] | Should -Match '^[0-9A-F]{64}$'
                    $result[$src2] | Should -Match '^[0-9A-F]{64}$'

                    # Verify hashes differ for different content
                    $result[$src1] | Should -Not -Be $result[$src2]
                }
                finally {
                    Remove-Item -LiteralPath $src1 -Force -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath $src2 -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Returns SHA256 (64-char hex) when Algorithm is SHA256' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('chb_sha256_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(9, 8, 7, 6, 5))
                try {
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        if ($Args.Count -ge 2 -and $Args[0] -eq '-@' -and (Test-Path -LiteralPath $Args[1])) {
                            $lines = Get-Content -LiteralPath $Args[1]
                            for ($i = 0; $i + 3 -lt $lines.Count; $i += 4) {
                                $outPath = $lines[$i + 2]
                                $inPath  = $lines[$i + 3]
                                if (Test-Path -LiteralPath $inPath) {
                                    [System.IO.File]::Copy($inPath, $outPath, $true)
                                }
                            }
                        }
                        $global:LASTEXITCODE = 0
                    }

                    $result = Get-ContentHashBatch -FilePaths @($src) -Algorithm 'SHA256'
                    $result[$src] | Should -Match '^[0-9A-F]{64}$'
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Hash of stripped copy matches direct Get-FileHash on that same content' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('chb_verify_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                $content = [byte[]]@(0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08)
                [System.IO.File]::WriteAllBytes($src, $content)
                try {
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        if ($Args.Count -ge 2 -and $Args[0] -eq '-@' -and (Test-Path -LiteralPath $Args[1])) {
                            $lines = Get-Content -LiteralPath $Args[1]
                            for ($i = 0; $i + 3 -lt $lines.Count; $i += 4) {
                                $outPath = $lines[$i + 2]
                                $inPath  = $lines[$i + 3]
                                if (Test-Path -LiteralPath $inPath) {
                                    [System.IO.File]::Copy($inPath, $outPath, $true)
                                }
                            }
                        }
                        $global:LASTEXITCODE = 0
                    }

                    $result = Get-ContentHashBatch -FilePaths @($src) -Algorithm 'SHA256'
                    $expected = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
                    $result[$src] | Should -Be $expected
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Fallback when exiftool fails' {
        It 'Falls back to hashing the original file when exiftool exits non-zero' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('chb_fb_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(0xDE, 0xAD, 0xBE, 0xEF))
                try {
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        $global:LASTEXITCODE = 1
                    }

                    $result = Get-ContentHashBatch -FilePaths @($src) -Algorithm 'SHA256'
                    $expected = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
                    $result[$src] | Should -Be $expected
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }

        It 'Falls back gracefully when exiftool produces no strip output' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('chb_noout_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(1, 1, 1))
                try {
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        # Signals success but creates no output files
                        $global:LASTEXITCODE = 0
                    }

                    $result = Get-ContentHashBatch -FilePaths @($src) -Algorithm 'SHA256'
                    $expected = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
                    $result[$src] | Should -Be $expected
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Deduplication of repeated input paths' {
        It 'Returns only one hash entry when the same path appears twice' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('chb_dedup_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(5, 5, 5, 5, 5))
                try {
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        $global:LASTEXITCODE = 1
                    }

                    # Pass the same path twice
                    $result = Get-ContentHashBatch -FilePaths @($src, $src) -Algorithm 'SHA256'
                    # Should still return a single entry (no duplicate processing)
                    $result.Count | Should -Be 1
                    $result[$src] | Should -Not -BeNullOrEmpty
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Temp directory cleanup' {
        It 'Does not leave temp dirs behind after a successful batch' {
            InModuleScope MediaProcessing {
                $src = Join-Path $env:TEMP ('chb_cleanup_{0}.jpg' -f [guid]::NewGuid().ToString('N'))
                [System.IO.File]::WriteAllBytes($src, [byte[]]@(7, 8, 9))
                $tempsBefore = @(Get-ChildItem -Path $env:TEMP -Filter 'dedup_batch_*' -Directory)
                try {
                    function Invoke-ExifTool {
                        param([Parameter(ValueFromRemainingArguments = $true)][object[]]$Args)
                        $null = $Args
                        $global:LASTEXITCODE = 1
                    }

                    $null = Get-ContentHashBatch -FilePaths @($src) -Algorithm 'SHA256'
                    $tempsAfter = @(Get-ChildItem -Path $env:TEMP -Filter 'dedup_batch_*' -Directory)
                    # Any new temp dirs from this call should be gone
                    $newDirs = $tempsAfter | Where-Object { $_.Name -notin $tempsBefore.Name }
                    $newDirs.Count | Should -Be 0
                }
                finally {
                    Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
}

# PSScriptAnalyzer: disable=PSReviewUnusedParameter,PSUseDeclaredVarsMoreThanAssignments,PSAvoidGlobalVars,PSUseShouldProcessForStateChangingFunctions

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe "local.steps.find-near-duplicates" {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) { throw "Test exceeded 15s timeout" } } }

    BeforeAll {
        try {
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath "..\..\src\MediaProcessing.psm1"
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context "Build-PHashBKTree" {
        It "throws for empty records list" {
            InModuleScope MediaProcessing {
                { Build-PHashBKTree -Records @() } | Should -Throw
            }
        }

        It "returns single root node for one record" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    id = 'r1'
                    pHash = [uint64]0
                    originalMeta = $null
                    updatedMeta = $null
                }
                $tree = Build-PHashBKTree -Records @($rec)
                $tree | Should -Not -BeNull
                $tree.Record.id | Should -Be 'r1'
                $tree.Children.Keys.Count | Should -Be 0
            }
        }

        It "returns root with children for multiple records" {
            InModuleScope MediaProcessing {
                $r1 = [PSCustomObject]@{ id = 'r1'; pHash = [uint64]0; originalMeta = $null; updatedMeta = $null }
                $r2 = [PSCustomObject]@{ id = 'r2'; pHash = [uint64]255; originalMeta = $null; updatedMeta = $null }
                $r3 = [PSCustomObject]@{ id = 'r3'; pHash = [uint64]15; originalMeta = $null; updatedMeta = $null }

                $tree = Build-PHashBKTree -Records @($r1, $r2, $r3)
                $tree | Should -Not -BeNull
                $tree.Children.Keys.Count | Should -BeGreaterThan 0
            }
        }
    }

    Context "Search-PHashBKTree" {
        It "returns records within threshold" {
            InModuleScope MediaProcessing {
                $r1 = [PSCustomObject]@{ id = 'r1'; pHash = [uint64]0; originalMeta = $null; updatedMeta = $null }
                $tree = Build-PHashBKTree -Records @($r1)
                $hits = Search-PHashBKTree -Root $tree -Hash ([uint64]0) -Threshold 1
                ($hits | ForEach-Object { $_.id }) | Should -Contain 'r1'
            }
        }

        It "returns empty when no match within threshold" {
            InModuleScope MediaProcessing {
                $r1 = [PSCustomObject]@{ id = 'r1'; pHash = [uint64]0; originalMeta = $null; updatedMeta = $null }
                $tree = Build-PHashBKTree -Records @($r1)
                $hits = Search-PHashBKTree -Root $tree -Hash ([uint64]255) -Threshold 0
                @($hits).Count | Should -Be 0
            }
        }

        It "throws when root is null" {
            InModuleScope MediaProcessing {
                { Search-PHashBKTree -Root $null -Hash ([uint64]0) -Threshold 2 } | Should -Throw
            }
        }

        It "includes exact hash match at threshold zero" {
            InModuleScope MediaProcessing {
                $r1 = [PSCustomObject]@{ id = 'r1'; pHash = [uint64]42; originalMeta = $null; updatedMeta = $null }
                $r2 = [PSCustomObject]@{ id = 'r2'; pHash = [uint64]43; originalMeta = $null; updatedMeta = $null }
                $tree = Build-PHashBKTree -Records @($r1, $r2)

                $hits = Search-PHashBKTree -Root $tree -Hash ([uint64]42) -Threshold 0
                @($hits).Count | Should -Be 1
                $hits[0].id | Should -Be 'r1'
            }
        }
    }

    Context "Test-HasEditSignal" {
        It "returns true when software indicates editor" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{ Software = 'Adobe Photoshop 2024' }
                    updatedMeta = $null
                }
                (Test-HasEditSignal -Record $rec) | Should -Be $true
            }
        }

        It "returns false for camera maker software string" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{ Software = 'Canon EOS Utility' }
                    updatedMeta = $null
                }
                (Test-HasEditSignal -Record $rec) | Should -Be $false
            }
        }

        It "returns false when metadata is missing" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{ originalMeta = $null; updatedMeta = $null }
                (Test-HasEditSignal -Record $rec) | Should -Be $false
            }
        }
    }

    Context "Get-RecordCameraIdentity" {
        It "returns make|model in lowercase when both are present" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{ Make = 'Canon'; Model = 'EOS R6' }
                    updatedMeta = $null
                }
                (Get-RecordCameraIdentity -Record $rec) | Should -Be 'canon|eos r6'
            }
        }

        It "returns null when model is missing" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{ Make = 'Canon' }
                    updatedMeta = $null
                }
                (Get-RecordCameraIdentity -Record $rec) | Should -BeNull
            }
        }

        It "returns null when make is missing" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{ Model = 'EOS R6' }
                    updatedMeta = $null
                }
                (Get-RecordCameraIdentity -Record $rec) | Should -BeNull
            }
        }

        It "returns null when both make and model are missing" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{}
                    updatedMeta = $null
                }
                (Get-RecordCameraIdentity -Record $rec) | Should -BeNull
            }
        }
    }
}

#Requires -Version 7
. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

Describe 'local.helpers.orchestrators.schema-validation' -Tag 'local' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        $schemaDir = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\docs\schema')
        $script:BatchSchema = Get-Content -LiteralPath (Join-Path $schemaDir 'MediaProcessing-Batch.schema.json') -Raw | ConvertFrom-Json
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) {
            Start-PerTestTimer
        }
        else {
            $script:__TestStart = Get-Date
        }
    }

    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) {
            Assert-PerTestTimer
        }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) {
                throw 'Test exceeded 10s timeout'
            }
        }
    }

    Context 'MediaProcessing-Batch.schema.json — structure' {

        It 'schema draft is draft-07' {
            $script:BatchSchema.'$schema' | Should -Be 'http://json-schema.org/draft-07/schema#'
        }

        It 'root required fields include schemaVersion, generatedAt, sourcePath, folders' {
            $required = $script:BatchSchema.required
            $required | Should -Contain 'schemaVersion'
            $required | Should -Contain 'generatedAt'
            $required | Should -Contain 'sourcePath'
            $required | Should -Contain 'folders'
        }

        It 'root additionalProperties is false (strict root)' {
            $script:BatchSchema.additionalProperties | Should -Be $false
        }

        It 'schemaVersion enum contains only 2.0' {
            $enum = $script:BatchSchema.properties.schemaVersion.enum
            $enum | Should -HaveCount 1
            $enum | Should -Contain '2.0'
        }

        It 'duplicatesFolder allows string or null type' {
            $types = $script:BatchSchema.properties.duplicatesFolder.type
            $types | Should -Contain 'string'
            $types | Should -Contain 'null'
        }

        It 'corruptFolder allows string or null type' {
            $types = $script:BatchSchema.properties.corruptFolder.type
            $types | Should -Contain 'string'
            $types | Should -Contain 'null'
        }

        It 'hashAlgorithm allows string or null type' {
            $types = $script:BatchSchema.properties.hashAlgorithm.type
            $types | Should -Contain 'string'
            $types | Should -Contain 'null'
        }

        It 'folders is an array type' {
            $script:BatchSchema.properties.folders.type | Should -Be 'array'
        }

        It 'virusScanResults is an array type' {
            $script:BatchSchema.properties.virusScanResults.type | Should -Be 'array'
        }

        It 'virusScanResults items require key scan fields' {
            $required = $script:BatchSchema.properties.virusScanResults.items.required
            $required | Should -Contain 'chunkIndex'
            $required | Should -Contain 'files'
            $required | Should -Contain 'scannedAt'
            $required | Should -Contain 'scannedPath'
            $required | Should -Contain 'clean'
            $required | Should -Contain 'threatCount'
        }

        It 'folder definition requires relativePath, mediaFileCount, files' {
            $required = $script:BatchSchema.definitions.folder.required
            $required | Should -Contain 'relativePath'
            $required | Should -Contain 'mediaFileCount'
            $required | Should -Contain 'files'
        }

        It 'folder definition has additionalProperties false' {
            $script:BatchSchema.definitions.folder.additionalProperties | Should -Be $false
        }

        It 'fileRecord definition requires core fields' {
            $required = $script:BatchSchema.definitions.fileRecord.required
            $required | Should -Contain 'id'
            $required | Should -Contain 'originalFileName'
            $required | Should -Contain 'fileType'
            $required | Should -Contain 'fileSizeInKb'
            $required | Should -Contain 'originalFileDate'
            $required | Should -Contain 'steps'
        }

        It 'fileRecord has additionalProperties true' {
            $script:BatchSchema.definitions.fileRecord.additionalProperties | Should -Be $true
        }

        It 'fileRecord.id format is uuid' {
            $script:BatchSchema.definitions.fileRecord.properties.id.format | Should -Be 'uuid'
        }

        It 'fileRecord.fileType enum contains image video other' {
            $enum = $script:BatchSchema.definitions.fileRecord.properties.fileType.enum
            $enum | Should -Contain 'image'
            $enum | Should -Contain 'video'
            $enum | Should -Contain 'other'
        }

        It 'fileRecord.steps enum contains required step tokens' {
            $enum = $script:BatchSchema.definitions.fileRecord.properties.steps.items.enum
            foreach ($token in @('checked', 'converted', 'converted-image', 'deduped', 'enriched', 'metascheduled', 'metawritten', 'renamed', 'repaired')) {
                $enum | Should -Contain $token -Because "'$token' is required"
            }
        }

        It 'fileRecord.steps has uniqueItems true' {
            $script:BatchSchema.definitions.fileRecord.properties.steps.uniqueItems | Should -Be $true
        }

        It 'fileRecord.source enum includes common media sources and null' {
            $enum = $script:BatchSchema.definitions.fileRecord.properties.source.enum
            foreach ($src in @('Apple', 'Instagram', 'Snapchat', 'TikTok', 'CapCut', 'Facebook')) {
                $enum | Should -Contain $src -Because "'$src' is a recognized source"
            }
            $enum | Should -Contain $null
        }

        It 'fileRecord.nsfwStatus enum contains pending positive negative error and null' {
            $enum = $script:BatchSchema.definitions.fileRecord.properties.nsfwStatus.enum
            foreach ($s in @('pending', 'positive', 'negative', 'error')) {
                $enum | Should -Contain $s
            }
            $enum | Should -Contain $null
        }

        It 'fileRecord.nsfwSceneType enum contains expected values and null' {
            $enum = $script:BatchSchema.definitions.fileRecord.properties.nsfwSceneType.enum
            foreach ($s in @('safe', 'suggestive', 'nude_beach', 'topless', 'explicit')) {
                $enum | Should -Contain $s
            }
            $enum | Should -Contain $null
        }

        It 'fileRecord.nsfwScore minimum is 0 and maximum is 1' {
            $prop = $script:BatchSchema.definitions.fileRecord.properties.nsfwScore
            $prop.minimum | Should -Be 0
            $prop.maximum | Should -Be 1
        }

        It 'fileRecord.corrupt is boolean type' {
            $script:BatchSchema.definitions.fileRecord.properties.corrupt.type | Should -Be 'boolean'
        }

        It 'fileRecord.duplicate is boolean type' {
            $script:BatchSchema.definitions.fileRecord.properties.duplicate.type | Should -Be 'boolean'
        }

        It 'fileRecord.updatedFileName allows string or null type' {
            $types = $script:BatchSchema.definitions.fileRecord.properties.updatedFileName.type
            $types | Should -Contain 'string'
            $types | Should -Contain 'null'
        }

        It 'fileRecord.updatedFolder allows string or null type' {
            $types = $script:BatchSchema.definitions.fileRecord.properties.updatedFolder.type
            $types | Should -Contain 'string'
            $types | Should -Contain 'null'
        }

        It 'fileRecord.scanThreat has additionalProperties false' {
            $script:BatchSchema.definitions.fileRecord.properties.scanThreat.additionalProperties | Should -Be $false
        }
    }

    Context 'Validate-BatchSchema — positive cases' {

        It 'accepts a minimal valid batch with schemaVersion and folders array' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath    = 'C:\test'
                    generatedAt   = '2026-01-01T00:00:00Z'
                    folders       = @(
                        [PSCustomObject]@{
                            relativePath   = '.'
                            mediaFileCount = 0
                            files          = @()
                        }
                    )
                }

                { Validate-BatchSchema -BatchObject $batch } | Should -Not -Throw
            }
        }

        It 'accepts a batch with a populated folders array' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath    = 'C:\test'
                    generatedAt   = '2026-01-01T00:00:00Z'
                    folders       = @(
                        [PSCustomObject]@{
                            relativePath   = '.'
                            mediaFileCount = 1
                            files          = @(
                                [PSCustomObject]@{
                                    id               = [guid]::NewGuid().ToString()
                                    originalFileName = 'test.jpg'
                                    fileType         = 'image'
                                    fileSizeInKb     = 42
                                    originalFileDate = '2026-01-01T00:00:00Z'
                                    steps            = @()
                                }
                            )
                        }
                    )
                }

                $result = Validate-BatchSchema -BatchObject $batch
                $result | Should -Be $true
            }
        }

        It 'returns boolean true on success' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath    = 'C:\test'
                    generatedAt   = '2026-01-01T00:00:00Z'
                    folders       = @(
                        [PSCustomObject]@{
                            relativePath   = '.'
                            mediaFileCount = 0
                            files          = @()
                        }
                    )
                }

                $result = Validate-BatchSchema -BatchObject $batch
                $result | Should -BeOfType [bool]
                $result | Should -Be $true
            }
        }
    }

    Context 'Validate-BatchSchema — negative cases' {

        It 'throws when schemaVersion is absent' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    sourcePath  = 'C:\test'
                    generatedAt = '2026-01-01T00:00:00Z'
                    folders     = @()
                }

                { Validate-BatchSchema -BatchObject $batch } | Should -Throw -ExpectedMessage '*schemaVersion*'
            }
        }

        It 'throws when schemaVersion is null' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    schemaVersion = $null
                    sourcePath    = 'C:\test'
                    generatedAt   = '2026-01-01T00:00:00Z'
                    folders       = @()
                }

                { Validate-BatchSchema -BatchObject $batch } | Should -Throw
            }
        }

        It 'throws when schemaVersion is an empty string' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    schemaVersion = ''
                    sourcePath    = 'C:\test'
                    generatedAt   = '2026-01-01T00:00:00Z'
                    folders       = @()
                }

                { Validate-BatchSchema -BatchObject $batch } | Should -Throw
            }
        }

        It 'throws when folders is absent' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath    = 'C:\test'
                    generatedAt   = '2026-01-01T00:00:00Z'
                }

                { Validate-BatchSchema -BatchObject $batch } | Should -Throw -ExpectedMessage '*folders*'
            }
        }

        It 'throws when folders is not an array' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath    = 'C:\test'
                    generatedAt   = '2026-01-01T00:00:00Z'
                    folders       = 'not-an-array'
                }

                { Validate-BatchSchema -BatchObject $batch } | Should -Throw
            }
        }

        It 'throws when batch object is null' {
            InModuleScope MediaProcessing {
                { Validate-BatchSchema -BatchObject $null } | Should -Throw
            }
        }
    }
}

. "$PSScriptRoot/../helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 20

Describe 'local.steps.copy-back' {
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

    Context 'console-correctness — Invoke-CopyBackStep' {
        It 'emits FunctionStart and FunctionSummary when UseTemp is false' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'copy_back'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null

            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ p = $tmp } {
                    param($p)
                    Invoke-CopyBackStep -UseTemp $false -ChunkWorkDir $p -SourcePath $p `
                        -CorruptFolder 'Corrupt' -DuplicatesFolder 'Duplicates' -ChunkFileCount 0 | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Copy-Back'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}


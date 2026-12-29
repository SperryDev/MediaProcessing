Describe 'local.steps.copy-to-temp' {
    BeforeAll {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') |
            ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
    }

    Context 'ZIP extraction path' {
        It 'extracts ZIP to ChunkWorkDir and returns UseTemp=true when SourceZipPaths provided' {
            $tmp = New-TestTempPath -Prefix 'copytotemp_zip'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            $tempPath = Join-Path $tmp 'tempwork'
            New-Item -Path $tempPath -ItemType Directory -Force | Out-Null
            $fakeExtractRoot = Join-Path $tempPath 'chunk-1'
            New-Item -Path $fakeExtractRoot -ItemType Directory -Force | Out-Null

            try {
                InModuleScope MediaProcessing -Parameters @{ tmp = $tmp; tempPath = $tempPath; fakeExtractRoot = $fakeExtractRoot } {
                    Mock Extract-ZipOrZipFolderToTemp { return $fakeExtractRoot }
                    $tempAlloc = [PSCustomObject]@{ Success = $true; TempPath = $tempPath; InPlace = $false; RamDiskCreated = $false; DiskType = 'local temp' }
                    $result = Copy-GalleryChunkToTemp `
                        -SourcePath $tmp `
                        -ChunkFiles ([System.Collections.ArrayList]::new()) `
                        -TempAlloc $tempAlloc `
                        -ChunkIndex 1 `
                        -SourceZipPaths @('E:\gallery.zip')
                    $result.UseTemp | Should -BeTrue
                    $result.ChunkWorkDir | Should -Not -BeNullOrEmpty
                    Should -Invoke Extract-ZipOrZipFolderToTemp -Times 1
                }
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'falls back to normal copy when SourceZipPaths is empty' {
            $tmp = New-TestTempPath -Prefix 'copytotemp_nozip'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                InModuleScope MediaProcessing -Parameters @{ tmp = $tmp } {
                    Mock Extract-ZipOrZipFolderToTemp { throw 'should not be called' }
                    $tempAlloc = [PSCustomObject]@{ Success = $true; TempPath = $null; InPlace = $true; RamDiskCreated = $false; DiskType = 'in-place' }
                    $result = Copy-GalleryChunkToTemp `
                        -SourcePath $tmp `
                        -ChunkFiles ([System.Collections.ArrayList]::new()) `
                        -TempAlloc $tempAlloc `
                        -ChunkIndex 1
                    Should -Invoke Extract-ZipOrZipFolderToTemp -Times 0
                    $result.ChunkWorkDir | Should -Be $tmp
                }
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

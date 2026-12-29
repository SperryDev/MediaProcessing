. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

# region -- local.rename-files-phash-suffix.tests.ps1 --

Describe 'local.steps.rename-photos.phashrole-suffix (spec test 14)' {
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

    It 'appends -original suffix when pHashRole is original' {
        $tmp = Join-Path $env:TEMP ("phash_orig_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'photo_a.jpg') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("phash_orig_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'photo_a.jpg'
                            originalFolder   = $null
                            fileType         = 'image'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ DateTimeOriginal = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'original'
                            pHashGroup       = 'grp-test1'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
            $res.Renamed | Should -Be 1
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedBatch.folders[0].files[0].updatedFileName | Should -Match '\-original\.jpg$'
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }

    It 'appends -edit for single edit in a pHashGroup' {
        $tmp = Join-Path $env:TEMP ("phash_edit1_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'photo_orig.jpg') -ItemType File -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'photo_edit.jpg') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("phash_edit1_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 2
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'photo_orig.jpg'
                            originalFolder   = $null
                            fileType         = 'image'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ DateTimeOriginal = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'original'
                            pHashGroup       = 'grp-abc'
                        },
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'photo_edit.jpg'
                            originalFolder   = $null
                            fileType         = 'image'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:01Z'
                            originalMeta     = @{ DateTimeOriginal = '2023-06-15 10:00:01' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'edit'
                            pHashGroup       = 'grp-abc'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
            $res.Renamed | Should -Be 2
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedFiles = $updatedBatch.folders[0].files | ForEach-Object { $_.updatedFileName }
            ($updatedFiles | Where-Object { $_ -match '\-original\.jpg$' }).Count | Should -Be 1
            ($updatedFiles | Where-Object { $_ -match '\-edit\.jpg$' }).Count     | Should -Be 1
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }

    It 'appends -edit-1 and -edit-2 when multiple edits share a pHashGroup' {
        $tmp = Join-Path $env:TEMP ("phash_edit2_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'photo_orig.jpg') -ItemType File -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'photo_edit1.jpg') -ItemType File -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'photo_edit2.jpg') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("phash_edit2_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 3
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'photo_orig.jpg'
                            originalFolder   = $null
                            fileType         = 'image'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ DateTimeOriginal = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'original'
                            pHashGroup       = 'grp-xyz'
                        },
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'photo_edit1.jpg'
                            originalFolder   = $null
                            fileType         = 'image'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:01Z'
                            originalMeta     = @{ DateTimeOriginal = '2023-06-15 10:00:01' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'edit'
                            pHashGroup       = 'grp-xyz'
                        },
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'photo_edit2.jpg'
                            originalFolder   = $null
                            fileType         = 'image'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:02Z'
                            originalMeta     = @{ DateTimeOriginal = '2023-06-15 10:00:02' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'edit'
                            pHashGroup       = 'grp-xyz'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
            $res.Renamed | Should -Be 3
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedFiles = $updatedBatch.folders[0].files | ForEach-Object { $_.updatedFileName }
            ($updatedFiles | Where-Object { $_ -match '\-original\.jpg$' }).Count  | Should -Be 1
            ($updatedFiles | Where-Object { $_ -match '\-edit-\d+\.jpg$' }).Count  | Should -Be 2
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }

    It 'applies no suffix when pHashRole is crop or absent' {
        $tmp = Join-Path $env:TEMP ("phash_crop_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'photo_crop.jpg') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("phash_crop_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'photo_crop.jpg'
                            originalFolder   = $null
                            fileType         = 'image'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ DateTimeOriginal = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'crop'
                            pHashGroup       = 'grp-test2'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Photos -BatchJsonPath $batchPath -BasePath $tmp -ImageSeqDigits 3
            $res.Renamed | Should -Be 1
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedBatch.folders[0].files[0].updatedFileName | Should -Not -Match '\-(original|edit)\.jpg$'
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }
}

# endregion -- local.rename-files-phash-suffix.tests.ps1 --

# region -- local.rename-videos-phash-suffix.tests.ps1 --

Describe 'local.steps.rename-videos.phashrole-suffix (spec test 15)' {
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

    It 'appends -original suffix when pHashRole is original' {
        $tmp = Join-Path $env:TEMP ("vphash_orig_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'video_a.mp4') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("vphash_orig_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'video_a.mp4'
                            originalFolder   = $null
                            fileType         = 'video'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ MediaCreateDate = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'original'
                            pHashGroup       = 'vgrp-test1'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
            $res.Renamed | Should -Be 1
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedBatch.folders[0].files[0].updatedFileName | Should -Match '\-original\.mp4$'
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }

    It 'appends -edit for single edit in a pHashGroup' {
        $tmp = Join-Path $env:TEMP ("vphash_edit1_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'video_orig.mp4') -ItemType File -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'video_edit.mp4') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("vphash_edit1_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 2
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'video_orig.mp4'
                            originalFolder   = $null
                            fileType         = 'video'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ MediaCreateDate = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'original'
                            pHashGroup       = 'vgrp-abc'
                        },
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'video_edit.mp4'
                            originalFolder   = $null
                            fileType         = 'video'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:01Z'
                            originalMeta     = @{ MediaCreateDate = '2023-06-15 10:00:01' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'edit'
                            pHashGroup       = 'vgrp-abc'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
            $res.Renamed | Should -Be 2
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedFiles = $updatedBatch.folders[0].files | ForEach-Object { $_.updatedFileName }
            ($updatedFiles | Where-Object { $_ -match '\-original\.mp4$' }).Count | Should -Be 1
            ($updatedFiles | Where-Object { $_ -match '\-edit\.mp4$' }).Count     | Should -Be 1
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }

    It 'appends -edit-1 and -edit-2 when multiple edits share a pHashGroup' {
        $tmp = Join-Path $env:TEMP ("vphash_edit2_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'video_orig.mp4') -ItemType File -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'video_edit1.mp4') -ItemType File -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'video_edit2.mp4') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("vphash_edit2_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 3
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'video_orig.mp4'
                            originalFolder   = $null
                            fileType         = 'video'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ MediaCreateDate = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'original'
                            pHashGroup       = 'vgrp-xyz'
                        },
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'video_edit1.mp4'
                            originalFolder   = $null
                            fileType         = 'video'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:01Z'
                            originalMeta     = @{ MediaCreateDate = '2023-06-15 10:00:01' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'edit'
                            pHashGroup       = 'vgrp-xyz'
                        },
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'video_edit2.mp4'
                            originalFolder   = $null
                            fileType         = 'video'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:02Z'
                            originalMeta     = @{ MediaCreateDate = '2023-06-15 10:00:02' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'edit'
                            pHashGroup       = 'vgrp-xyz'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
            $res.Renamed | Should -Be 3
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedFiles = $updatedBatch.folders[0].files | ForEach-Object { $_.updatedFileName }
            ($updatedFiles | Where-Object { $_ -match '\-original\.mp4$' }).Count  | Should -Be 1
            ($updatedFiles | Where-Object { $_ -match '\-edit-\d+\.mp4$' }).Count  | Should -Be 2
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }

    It 'applies no suffix when pHashRole is crop or absent' {
        $tmp = Join-Path $env:TEMP ("vphash_crop_{0}" -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $tmp 'video_crop.mp4') -ItemType File -Force | Out-Null
        $batchPath = Join-Path $env:TEMP ("vphash_crop_batch_{0}.json" -f $PID)
        $batchObj = [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $tmp
            folders       = @(
                [PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @(
                        [PSCustomObject]@{
                            id               = [guid]::NewGuid().ToString()
                            originalFileName = 'video_crop.mp4'
                            originalFolder   = $null
                            fileType         = 'video'
                            fileSizeInKb     = 0
                            originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                            metaDate         = '2023-06-15T10:00:00Z'
                            originalMeta     = @{ MediaCreateDate = '2023-06-15 10:00:00' }
                            updatedMeta      = $null
                            steps            = ''
                            corrupt          = $false
                            pHashRole        = 'crop'
                            pHashGroup       = 'vgrp-test2'
                        }
                    )
                }
            )
        }
        $batchObj | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
        try {
            $res = Rename-Videos -BatchJsonPath $batchPath -BasePath $tmp -VideoSeqDigits 2
            $res.Renamed | Should -Be 1
            $updatedBatch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $updatedBatch.folders[0].files[0].updatedFileName | Should -Not -Match '\-(original|edit)\.mp4$'
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue
        }
    }
}

# endregion -- local.rename-videos-phash-suffix.tests.ps1 --

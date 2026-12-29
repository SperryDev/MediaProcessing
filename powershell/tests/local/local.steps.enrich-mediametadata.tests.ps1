. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

Describe 'local.steps.enrich-media-metadata' {
    Initialize-PesterTestHeader
    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
        else { $script:__TestStart = Get-Date }
    }
    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) {
                throw 'Test exceeded 15s timeout'
            }
        }
    }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"

        function Enrich-MediaMetadata {
            [CmdletBinding()]
            param(
                [string]$Path = '.',
                [string]$BatchJsonPath,
                [switch]$SkipGeocoding
            )
            InModuleScope MediaProcessing -ArgumentList $Path, $BatchJsonPath, $SkipGeocoding {
                param($wrapperPath, $wrapperBatchJsonPath, $wrapperSkipGeocoding)
                Enrich-MediaMetadata -Path $wrapperPath -BatchJsonPath $wrapperBatchJsonPath -SkipGeocoding:$wrapperSkipGeocoding
            }
        }

        # Helper: build a minimal batch object with one file record
        function New-MinimalBatch {
            [CmdletBinding(SupportsShouldProcess = $true)]
            param(
                [string]$FilePath,
                [hashtable]$Meta = @{},
                [hashtable]$FileProps = @{}
            )
            if (-not $PSCmdlet.ShouldProcess('New-MinimalBatch', "Create in-memory minimal batch for $FilePath")) { return $null }
            $metaObj = [PSCustomObject]$Meta
            $fileRec = [PSCustomObject]([ordered]@{
                    resolvedPath     = $FilePath
                    originalMeta     = $metaObj
                    originalFileName = [System.IO.Path]::GetFileName($FilePath)
                    corrupt          = $false
                    duplicate        = $false
                } + $FileProps)
            $folder = [PSCustomObject]@{ files = @($fileRec) }
            return [PSCustomObject]@{
                sourcePath    = [System.IO.Path]::GetDirectoryName($FilePath)
                schemaVersion = 1
                folders       = @($folder)
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
            }
        }

        # Helper: create a real temp file for test (needed because Test-Path check runs)
        function New-TempMediaFile {
            [CmdletBinding(SupportsShouldProcess = $true)]
            param([string]$Extension = '.jpg')
            if (-not $PSCmdlet.ShouldProcess('New-TempMediaFile', "Create temp media file with extension $Extension")) { return $null }
            $path = [System.IO.Path]::Combine($env:TEMP, "enrich_test_${PID}_$([System.IO.Path]::GetRandomFileName())$Extension")
            [System.IO.File]::WriteAllBytes($path, @())
            return $path
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    # ---------------------------------------------------------------------------
    Context 'Parameter validation' {
        It 'Path, BatchJsonPath, and SkipGeocoding parameters exist' {
            $params = InModuleScope MediaProcessing { (Get-Command Enrich-MediaMetadata).Parameters }
            $params.ContainsKey('Path') | Should -Be $true
            $params.ContainsKey('BatchJsonPath') | Should -Be $true
            $params.ContainsKey('SkipGeocoding') | Should -Be $true
        }

        It 'throws when Path does not exist' {
            { Enrich-MediaMetadata -Path 'C:\NonExistent_00000_MediaTest' } | Should -Throw
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Empty batch' {
        It 'returns TotalFiles=0 when batch has no files' {
            $emptyBatch = [PSCustomObject]@{
                sourcePath = $env:TEMP; schemaVersion = 1; folders = @()
                logging = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
            }
            $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_empty_$PID.json")
            $emptyBatch | ConvertTo-Json -Depth 8 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            try {
                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $emptyBatch }

                $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                $result.TotalFiles | Should -Be 0
            }
            finally {
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Idempotency' {
        It 'skips files that already have enrichedMeta' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Software = 'Instagram' }
                # Pre-mark as enriched
                $batch.folders[0].files[0] | Add-Member -NotePropertyName 'enrichedMeta' -NotePropertyValue ([PSCustomObject]@{ ProcessedAt = '2024-01-01T00:00:00Z' }) -Force

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_idempotent_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }

                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.Enriched | Should -Be 0
                    $result.TotalFiles | Should -Be 1
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Source tagging' {
        It 'tags Snapchat source' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ UserComment = '' } -FileProps @{}
                # Simulate a SNAP_ filename
                $batch.folders[0].files[0].originalFileName = 'SNAP_test.jpg'

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_snap_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.SourceTagged | Should -BeGreaterThan 0
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It "maps CapCut source to 'CapCut' label (no source field)" {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $capCutSoftware = [PSCustomObject]@{ TEEditor = '5.0.0'; publicMode = $true }
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Software = $capCutSoftware }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_capcut_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.SourceTagged | Should -BeGreaterThan 0
                    $batch.folders[0].files[0].pendingMeta | Should -Not -BeNullOrEmpty
                    $batch.folders[0].files[0].pendingMeta['XMP:Source'] | Should -Be 'CapCut'
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'extracts Instagram metadata from a matched Instagram UserComment and counts added pending data' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $instagramMeta = [PSCustomObject]@{
                    Software    = 'Instagram'
                    UserComment = '{"eId":"ABC123","caption":"Sunset at the beach","username":"insta_user","tagged_users":["alice","bob"]}'
                }
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Software = 'Instagram'; UserComment = $instagramMeta.UserComment }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_instagram_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding

                    $result.Enriched | Should -Be 1
                    $file = $batch.folders[0].files[0]
                    $file.pendingMeta.Count | Should -Be 13
                    $file.pendingMeta['XMP:Description'] | Should -Be 'Sunset at the beach'
                    $file.pendingMeta['XMP:Creator'] | Should -Be 'insta_user'
                    $file.pendingPeopleInImage.Count | Should -Be 2
                    $file.pendingPeopleInImage | Should -Contain 'alice'
                    $file.pendingPeopleInImage | Should -Contain 'bob'
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It "maps TikTok source to 'TikTok' label (source='1')" {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $tikTokSoftware = [PSCustomObject]@{ TEEditor = '5.0.0'; publicMode = $true; source = '1' }
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Software = $tikTokSoftware }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_tiktok_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.SourceTagged | Should -BeGreaterThan 0
                    $batch.folders[0].files[0].pendingMeta | Should -Not -BeNullOrEmpty
                    $batch.folders[0].files[0].pendingMeta['XMP:Source'] | Should -Be 'TikTok'
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'does not tag Apple source' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; Model = 'iPhone 15' }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_apple_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.SourceTagged | Should -Be 0
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        Context 'Apple iPhone color profile inference' {
            It 'Infers Display P3 for Apple iPhone images without profile metadata' {
                $filePath = New-TempMediaFile -Extension '.jpg'
                try {
                    $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; Model = 'iPhone 15'; Software = '18.0' }

                    Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                    $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_apple_infer_$PID.json")
                    $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                    try {
                        $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                        $batch.folders[0].files[0].pendingMeta['XMP-photoshop:ICCProfile'] | Should -Be 'Display P3'
                        $batch.folders[0].files[0].enrichedMeta.ColorProfileInferred | Should -Be $true
                        $batch.folders[0].files[0].enrichedMeta.ColorProfileInference | Should -Match 'Display P3'
                    }
                    finally {
                        if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    }
                }
                finally {
                    if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
                }
            }

            It 'Does not infer when a usable profile already exists' {
                $filePath = New-TempMediaFile -Extension '.jpg'
                try {
                    $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; Model = 'iPhone 15'; ProfileID = 'ca1a9582257f104d389913d5d1ea1582' }

                    Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                    $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_apple_existingprofile_$PID.json")
                    $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                    try {
                        $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                        $batch.folders[0].files[0].enrichedMeta.PSObject.Properties.Name | Should -Not -Contain 'ColorProfileInferred'
                    }
                    finally {
                        if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    }
                }
                finally {
                    if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
                }
            }

            It 'Does not infer for non-Apple social sources' {
                $filePath = New-TempMediaFile -Extension '.jpg'
                try {
                    $manualSoftware = [PSCustomObject]@{ TEEditor = '5.0.0'; publicMode = $true; source = '1' }
                    $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; Model = 'iPhone 15'; Software = $manualSoftware }

                    Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                    $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_apple_social_$PID.json")
                    $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                    try {
                        $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                        $batch.folders[0].files[0].enrichedMeta.PSObject.Properties.Name | Should -Not -Contain 'ColorProfileInferred'
                    }
                    finally {
                        if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    }
                }
                finally {
                    if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
                }
            }

            It 'Infers Display P3 for unknown iPhone model based on post-2018 date' {
                $filePath = New-TempMediaFile -Extension '.jpg'
                try {
                    $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; DateTimeOriginal = '2019:01:01 12:00:00' }

                    Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                    $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_apple_datefallback_$PID.json")
                    $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                    try {
                        $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                        $batch.folders[0].files[0].pendingMeta['XMP-photoshop:ICCProfile'] | Should -Be 'Display P3'
                        $batch.folders[0].files[0].enrichedMeta.ColorProfileInferred | Should -Be $true
                    }
                    finally {
                        if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    }
                }
                finally {
                    if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
                }
            }

            It 'Does not infer for unknown iPhone model before the Sept 12 2018 cutoff' {
                $filePath = New-TempMediaFile -Extension '.jpg'
                try {
                    $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; DateTimeOriginal = '2017:08:01 12:00:00' }

                    Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                    Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                    Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                    $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_apple_datecutoff_$PID.json")
                    $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                    try {
                        $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                        $batch.folders[0].files[0].enrichedMeta.PSObject.Properties.Name | Should -Not -Contain 'ColorProfileInferred'
                    }
                    finally {
                        if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    }
                }
                finally {
                    if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
                }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Selfie detection' {
        It 'marks SelfieTagged for CameraType=1 image' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; CameraType = 1 }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_selfie_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.SelfieTagged | Should -BeGreaterThan 0
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'does not mark SelfieTagged for CameraType=0' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple'; CameraType = 0 }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_no_selfie_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.SelfieTagged | Should -Be 0
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Date backfill' {
        It 'writes IPTC:DateCreated for an image with metaDate' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Apple' } -FileProps @{ metaDate = '2023:06:15 14:30:00' }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_date_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.Enriched | Should -BeGreaterThan 0
                    $batch.folders[0].files[0].enrichedMeta | Should -Not -BeNullOrEmpty
                    $batch.folders[0].files[0].enrichedMeta.DateBackfilled | Should -Be $true
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'writes XMP:DateCreated for a video with MediaCreateDate in originalMeta' {
            $filePath = New-TempMediaFile -Extension '.mp4'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ MediaCreateDate = '2023:07:20 09:00:00' }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_vid_date_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.Enriched | Should -BeGreaterThan 0
                    $batch.folders[0].files[0].enrichedMeta | Should -Not -BeNullOrEmpty
                    $batch.folders[0].files[0].enrichedMeta.DateBackfilled | Should -Be $true
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context '-SkipGeocoding switch' {
        It 'does not call Invoke-GeoPreCluster when -SkipGeocoding is set' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ GPSLatitude = 40.7128; GPSLongitude = -74.006 }

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName Invoke-GeoPreCluster -ModuleName MediaProcessing -MockWith {
                    throw 'Invoke-GeoPreCluster must not be called when -SkipGeocoding'
                }
                Mock -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -MockWith {
                    throw 'Get-LocationFromGPS must not be called when -SkipGeocoding'
                }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_skip_geo_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    { Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding } | Should -Not -Throw
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Return object shape' {
        It 'returns the expected properties' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_shape_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $props = $result.PSObject.Properties.Name
                    $props | Should -Contain 'TotalFiles'
                    $props | Should -Contain 'Enriched'
                    $props | Should -Contain 'GPSGeocoded'
                    $props | Should -Contain 'SourceTagged'
                    $props | Should -Contain 'SelfieTagged'
                    $props | Should -Contain 'CameraModeTagged'
                    $props | Should -Contain 'LivePhotoSynced'
                    $props | Should -Contain 'Errors'
                    $props | Should -Contain 'BatchJsonPath'
                    $result.TotalFiles | Should -Be 1
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'script:Get-CameraMode detection' {
        It 'returns null for null meta' {
            InModuleScope MediaProcessing {
                script:Get-CameraMode -Meta $null | Should -BeNullOrEmpty
            }
        }

        It 'detects burst from BurstUUID' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ BurstUUID = 'A1B2-C3D4-E5F6' }
                script:Get-CameraMode -Meta $meta | Should -Be 'burst'
            }
        }

        It 'ignores empty BurstUUID string' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ BurstUUID = '' }
                script:Get-CameraMode -Meta $meta | Should -Be 'standard'
            }
        }

        It 'detects night from NightModeAutoExposure non-zero' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ NightModeAutoExposure = '1.2' }
                script:Get-CameraMode -Meta $meta | Should -Be 'night'
            }
        }

        It 'ignores NightModeAutoExposure = 0' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ NightModeAutoExposure = '0' }
                script:Get-CameraMode -Meta $meta | Should -Be 'standard'
            }
        }

        It 'detects night from NightModeActiveTime non-zero' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ NightModeActiveTime = '3' }
                script:Get-CameraMode -Meta $meta | Should -Be 'night'
            }
        }

        It 'detects night from NightMode non-zero' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ NightMode = '1' }
                script:Get-CameraMode -Meta $meta | Should -Be 'night'
            }
        }

        It 'detects portrait from PortraitVersion' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ PortraitVersion = '16.1.0' }
                script:Get-CameraMode -Meta $meta | Should -Be 'portrait'
            }
        }

        It "detects macro from FocusMode containing 'macro'" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ FocusMode = 'Macro' }
                script:Get-CameraMode -Meta $meta | Should -Be 'macro'
            }
        }

        It 'detects macro from SubjectDistanceRange = 1' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ SubjectDistanceRange = 1 }
                script:Get-CameraMode -Meta $meta | Should -Be 'macro'
            }
        }

        It "detects macro from SubjectDistanceRange = 'Macro'" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ SubjectDistanceRange = 'Macro' }
                script:Get-CameraMode -Meta $meta | Should -Be 'macro'
            }
        }

        It 'detects panorama from ProjectionType' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ProjectionType = 'equirectangular' }
                script:Get-CameraMode -Meta $meta | Should -Be 'panorama'
            }
        }

        It 'detects panorama from FullPanoWidthPixels' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ FullPanoWidthPixels = 8192 }
                script:Get-CameraMode -Meta $meta | Should -Be 'panorama'
            }
        }

        It 'detects hdr from HDRHeadroom' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ HDRHeadroom = 3.7 }
                script:Get-CameraMode -Meta $meta | Should -Be 'hdr'
            }
        }

        It "detects hdr from CustomRendered starting with 'HDR'" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ CustomRendered = 'HDR (no original saved)' }
                script:Get-CameraMode -Meta $meta | Should -Be 'hdr'
            }
        }

        It 'returns standard when no signals match' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Make = 'Nikon'; Model = 'D850' }
                script:Get-CameraMode -Meta $meta | Should -Be 'standard'
            }
        }

        It 'burst takes priority over night when both signals present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ BurstUUID = 'X1'; NightModeAutoExposure = '1' }
                script:Get-CameraMode -Meta $meta | Should -Be 'burst'
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Camera mode tagging (integration)' {
        It 'sets CameraModeTagged stat and enrichedMeta.CameraMode for a night photo' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ NightModeAutoExposure = '2.5' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_night_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.CameraModeTagged | Should -BeGreaterThan 0
                    $rec.enrichedMeta.CameraMode | Should -Be 'night'
                    $rec.enrichedMeta.CameraModeTagged | Should -Be $true
                    $rec.pendingKeywords | Should -Contain 'Night'
                    $rec.pendingHierarchicalSubjects | Should -Contain 'Camera Mode|Night'
                    $rec.pendingMeta.Contains('EXIF:SceneCaptureType') | Should -Be $true
                    $rec.pendingMeta['EXIF:SceneCaptureType'] | Should -Be 3
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'sets CameraMode=portrait and SceneCaptureType=2 for a portrait photo' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ PortraitVersion = '16.0' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_portrait_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.CameraModeTagged | Should -BeGreaterThan 0
                    $rec.enrichedMeta.CameraMode | Should -Be 'portrait'
                    $rec.pendingKeywords | Should -Contain 'Portrait'
                    $rec.pendingHierarchicalSubjects | Should -Contain 'Camera Mode|Portrait'
                    $rec.pendingMeta['EXIF:SceneCaptureType'] | Should -Be 2
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'sets CameraMode=macro and SubjectDistanceRange=1 when absent' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ FocusMode = 'Macro' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_macro_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $rec.enrichedMeta.CameraMode | Should -Be 'macro'
                    $rec.pendingKeywords | Should -Contain 'Macro'
                    $rec.pendingMeta['EXIF:SubjectDistanceRange'] | Should -Be 1
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'does not overwrite SceneCaptureType already set in originalMeta' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                # Camera wrote SceneCaptureType=2 (Portrait) and PortraitVersion is present
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ PortraitVersion = '14.0'; SceneCaptureType = 2 }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_sct_present_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding | Out-Null
                    # pendingMeta should NOT contain SceneCaptureType (already camera-written)
                    $hasSct = $null -ne $rec.pendingMeta -and
                    $rec.pendingMeta -is [System.Collections.IDictionary] -and
                    $rec.pendingMeta.Contains('EXIF:SceneCaptureType')
                    $hasSct | Should -Be $false
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'sets CameraMode=standard and CameraModeTagged=false when no signals' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Nikon'; Model = 'D850' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_standard_mode_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.CameraModeTagged | Should -Be 0
                    $rec.enrichedMeta.CameraMode | Should -Be 'standard'
                    $rec.enrichedMeta.CameraModeTagged | Should -Be $false
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'script:Get-LightSource detection' {
        It 'returns null for null meta' {
            InModuleScope MediaProcessing {
                script:Get-LightSource -Meta $null | Should -BeNullOrEmpty
            }
        }

        It "detects 'daylight' from LightSource = 1 (numeric)" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '1' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'daylight'
                $r.Source | Should -Be 'exif'
                $r.WriteBack | Should -Be $false
            }
        }

        It "detects 'tungsten' from LightSource = 3 (numeric)" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '3' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'tungsten'
                $r.Source | Should -Be 'exif'
            }
        }

        It "detects 'fluorescent' from LightSource = 2 (numeric)" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '2' }
                script:Get-LightSource -Meta $meta |
                Select-Object -ExpandProperty Name | Should -Be 'fluorescent'
            }
        }

        It "detects 'flash' from LightSource = 4 (numeric)" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '4' }
                script:Get-LightSource -Meta $meta |
                Select-Object -ExpandProperty Name | Should -Be 'flash'
            }
        }

        It "detects 'cloudy' from LightSource = 10 (numeric)" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '10' }
                script:Get-LightSource -Meta $meta |
                Select-Object -ExpandProperty Name | Should -Be 'cloudy'
            }
        }

        It "detects 'shade' from LightSource = 11 (numeric)" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '11' }
                script:Get-LightSource -Meta $meta |
                Select-Object -ExpandProperty Name | Should -Be 'shade'
            }
        }

        It "detects 'daylight' from exiftool string 'Daylight'" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = 'Daylight' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'daylight'
                $r.Source | Should -Be 'exif'
            }
        }

        It "detects 'tungsten' from exiftool string 'Tungsten (Incandescent Light)'" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = 'Tungsten (Incandescent Light)' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'tungsten'
                $r.Source | Should -Be 'exif'
            }
        }

        It 'falls through Unknown (0) LightSource to daylight via ColorTemperature inference' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '0'; ColorTemperature = '5000' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'daylight'
                $r.Source | Should -Be 'colorTemp'
                $r.WriteBack | Should -Be $true
            }
        }

        It 'falls through LightSource=255 to ColorTemperature inference' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '255'; ColorTemperature = '3000' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'tungsten'
                $r.Source | Should -Be 'colorTemp'
                $r.WriteBack | Should -Be $true
            }
        }

        It "infers 'tungsten' from ColorTemperature <= 3700" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ColorTemperature = '2800' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'tungsten'
                $r.ExifValue | Should -Be 3
                $r.WriteBack | Should -Be $true
                $r.Source | Should -Be 'colorTemp'
            }
        }

        It "infers 'fluorescent' from ColorTemperature 3701-4500" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ColorTemperature = '4200' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'fluorescent'
                $r.ExifValue | Should -Be 2
            }
        }

        It "infers 'daylight' from ColorTemperature 4501-6500" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ColorTemperature = '5500' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'daylight'
                $r.ExifValue | Should -Be 1
            }
        }

        It "infers 'cloudy' from ColorTemperature 6501-8000" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ColorTemperature = '7000' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'cloudy'
                $r.ExifValue | Should -Be 10
            }
        }

        It "infers 'shade' from ColorTemperature > 8000" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ ColorTemperature = '9000' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'shade'
                $r.ExifValue | Should -Be 11
            }
        }

        It 'returns WriteBack=false when LightSource already valid in EXIF' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ LightSource = '1'; ColorTemperature = '5500' }
                $r = script:Get-LightSource -Meta $meta
                $r.WriteBack | Should -Be $false
            }
        }

        It "detects 'auto' from WhiteBalance=Auto when no other signal" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ WhiteBalance = 'Auto' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'auto'
                $r.Source | Should -Be 'whiteBalance'
                $r.WriteBack | Should -Be $false
            }
        }

        It "detects 'auto' from WhiteBalance=0 when no other signal" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ WhiteBalance = '0' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'auto'
            }
        }

        It "returns 'unknown' when no signals present" {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Make = 'Canon'; Model = 'EOS R5' }
                $r = script:Get-LightSource -Meta $meta
                $r.Name | Should -Be 'unknown'
                $r.WriteBack | Should -Be $false
                $r.ExifValue | Should -BeNullOrEmpty
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context 'Light source tagging (integration)' {
        It 'writes EXIF:LightSource and XMP-crs:WhiteBalance when ColorTemp available and LightSource absent' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ ColorTemperature = '5200' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_ls_infer_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.LightSourceTagged | Should -BeGreaterThan 0
                    $rec.enrichedMeta.LightSource | Should -Be 'daylight'
                    $rec.enrichedMeta.LightSourceTagged | Should -Be $true
                    $rec.pendingMeta['EXIF:LightSource'] | Should -Be 1
                    $rec.pendingMeta['XMP-crs:WhiteBalance'] | Should -Be 'Daylight'
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'does not write EXIF:LightSource when LightSource already valid in meta' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ LightSource = '1'; ColorTemperature = '5200' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_ls_present_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.LightSourceTagged | Should -Be 0
                    $rec.enrichedMeta.LightSourceTagged | Should -Be $false
                    $hasLsField = $null -ne $rec.pendingMeta -and
                    $rec.pendingMeta -is [System.Collections.IDictionary] -and
                    $rec.pendingMeta.Contains('EXIF:LightSource')
                    $hasLsField | Should -Be $false
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'writes EXIF:LightSource=3 (tungsten) when LightSource=0 and ColorTemp=3000' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ LightSource = '0'; ColorTemperature = '3000' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_ls_unknown_ct_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding | Out-Null
                    $rec.enrichedMeta.LightSource | Should -Be 'tungsten'
                    $rec.enrichedMeta.LightSourceTagged | Should -Be $true
                    $rec.pendingMeta['EXIF:LightSource'] | Should -Be 3
                    $rec.pendingMeta['XMP-crs:WhiteBalance'] | Should -Be 'Tungsten'
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'writes XMP-crs:WhiteBalance=Auto when WhiteBalance=Auto and no other signal' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ WhiteBalance = 'Auto' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }
                Mock -CommandName exiftool -ModuleName MediaProcessing -MockWith { return @() }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_ls_wb_auto_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.LightSourceTagged | Should -Be 0
                    $rec.enrichedMeta.LightSource | Should -Be 'auto'
                    $rec.enrichedMeta.LightSourceTagged | Should -Be $false
                    $rec.pendingMeta['XMP-crs:WhiteBalance'] | Should -Be 'Auto'
                    $hasLsField = $null -ne $rec.pendingMeta -and
                    $rec.pendingMeta -is [System.Collections.IDictionary] -and
                    $rec.pendingMeta.Contains('EXIF:LightSource')
                    $hasLsField | Should -Be $false
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'sets LightSource=unknown and LightSourceTagged=false when no signals' {
            $filePath = New-TempMediaFile -Extension '.jpg'
            try {
                $batch = New-MinimalBatch -FilePath $filePath -Meta @{ Make = 'Sony'; Model = 'A7 IV' }
                $rec = $batch.folders[0].files[0]

                Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Export-GeoCaches -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-BatchJson -ModuleName MediaProcessing -MockWith { return $Path }
                Mock -CommandName Read-BatchJson -ModuleName MediaProcessing -MockWith { return $batch }

                $batchPath = [System.IO.Path]::Combine($env:TEMP, "enrich_ls_none_$PID.json")
                $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
                try {
                    $result = Enrich-MediaMetadata -BatchJsonPath $batchPath -SkipGeocoding
                    $result.LightSourceTagged | Should -Be 0
                    $rec.enrichedMeta.LightSource | Should -Be 'unknown'
                    $rec.enrichedMeta.LightSourceTagged | Should -Be $false
                }
                finally {
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                }
            }
            finally {
                if (Test-Path -LiteralPath $filePath) { Remove-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'console-correctness — Enrich-MediaMetadata' {
        It 'emits FunctionStart and FunctionSummary for an empty batch' {
            $logPath = New-LogCapturePath
            $tempRoot = Get-TestTempRoot
            $batchPath = New-EmptyLogContractBatch -SourcePath $tempRoot

            try {
                Initialize-LogCapture -LogPath $logPath
                Enrich-MediaMetadata -Path $tempRoot -BatchJsonPath $batchPath -SkipGeocoding | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Enrich-MediaMetadata'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'processes a real JPEG and emits FunctionSummary with enriched file count' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'enrich_meta_n'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Write-TestJpeg -DestinationPath (Join-Path -Path $tmp -ChildPath 'test_file_01.jpg') | Out-Null
            $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

            try {
                Initialize-LogCapture -LogPath $logPath
                Enrich-MediaMetadata -Path $tmp -BatchJsonPath $batchPath -SkipGeocoding | Out-Null

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Enrich-MediaMetadata'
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

# region ── local.metadata-enrichment-helpers.tests.ps1 ──

Describe 'local.helpers.core.metadata-enrichment-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'ConvertTo-IptcDateParts' {
        It 'Parses EXIF-format date string (colon separators)' {
            InModuleScope MediaProcessing {
                $result = ConvertTo-IptcDateParts -DateStr '2023:06:15 14:30:00'
                $result | Should -Not -BeNullOrEmpty
                $result.Date | Should -Be '2023:06:15'
                $result.Time | Should -Be '14:30:00'
            }
        }

        It 'Parses ISO 8601 date string (dash separators)' {
            InModuleScope MediaProcessing {
                $result = ConvertTo-IptcDateParts -DateStr '2022-01-31 09:05:59'
                $result.Date | Should -Be '2022:01:31'
                $result.Time | Should -Be '09:05:59'
            }
        }

        It 'Returns $null for null input' {
            InModuleScope MediaProcessing {
                ConvertTo-IptcDateParts -DateStr $null | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null for whitespace input' {
            InModuleScope MediaProcessing {
                ConvertTo-IptcDateParts -DateStr '   ' | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null for an unrecognised format' {
            InModuleScope MediaProcessing {
                ConvertTo-IptcDateParts -DateStr 'June 15 2023' | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Get-CapCutContentHash' {
        It 'Returns the hash when Copyright is a 32-char lowercase hex string' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Copyright = 'a1b2c3d4e5f6789012345678901234ab' }
                Get-CapCutContentHash -Meta $meta | Should -Be 'a1b2c3d4e5f6789012345678901234ab'
            }
        }

        It 'Returns $null when Copyright does not match 32-char hex' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Copyright = '(c) 2023 CapCut' }
                Get-CapCutContentHash -Meta $meta | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null when Copyright field is absent' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Software = 'CapCut' }
                Get-CapCutContentHash -Meta $meta | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null for null meta' {
            InModuleScope MediaProcessing {
                Get-CapCutContentHash -Meta $null | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Get-InstagramUserCommentMeta' {
        It 'Returns $null when meta is null' {
            InModuleScope MediaProcessing {
                Get-InstagramUserCommentMeta -Meta $null | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null when no UserComment or Description field is present' {
            InModuleScope MediaProcessing {
                $meta = [PSCustomObject]@{ Software = 'Instagram' }
                Get-InstagramUserCommentMeta -Meta $meta | Should -BeNullOrEmpty
            }
        }

        It 'Parses inline JSON with eId and returns caption/creator' {
            InModuleScope MediaProcessing {
                $json = '{"eId":"abc123","caption":"Sunset photo","username":"alice"}'
                $meta = [PSCustomObject]@{ UserComment = $json }
                $result = Get-InstagramUserCommentMeta -Meta $meta
                $result | Should -Not -BeNullOrEmpty
                $result.Description | Should -Be 'Sunset photo'
                $result.Creator | Should -Be 'alice'
            }
        }

        It 'Parses base64-encoded Instagram JSON' {
            InModuleScope MediaProcessing {
                $json = '{"eId":"xyz","caption":"Beach day","username":"bob"}'
                $b64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($json))
                $meta = [PSCustomObject]@{ UserComment = $b64 }
                $result = Get-InstagramUserCommentMeta -Meta $meta
                $result.Description | Should -Be 'Beach day'
                $result.Creator | Should -Be 'bob'
            }
        }

        It 'Extracts tagged people from tagged_users array' {
            InModuleScope MediaProcessing {
                $json = '{"eId":"e1","caption":"Party","tagged_users":[{"username":"carol"},{"username":"dave"}]}'
                $meta = [PSCustomObject]@{ UserComment = $json }
                $result = Get-InstagramUserCommentMeta -Meta $meta
                $result.People | Should -Contain 'carol'
                $result.People | Should -Contain 'dave'
            }
        }

        It 'Returns $null when JSON has eId but no caption, creator, or people' {
            InModuleScope MediaProcessing {
                $json = '{"eId":"only"}'
                $meta = [PSCustomObject]@{ UserComment = $json }
                Get-InstagramUserCommentMeta -Meta $meta | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Get-RecordGps' {
        It 'Returns $null for null record' {
            InModuleScope MediaProcessing {
                Get-RecordGps -Rec $null | Should -BeNullOrEmpty
            }
        }

        It 'Returns $null when no GPS fields are present' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2023:01:01 00:00:00' }
                }
                Get-RecordGps -Rec $rec | Should -BeNullOrEmpty
            }
        }

        It 'Reads GPS from originalMeta' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{
                        GPSLatitude     = 51.5074
                        GPSLongitude    = 0.1278
                        GPSLatitudeRef  = 'N'
                        GPSLongitudeRef = 'E'
                    }
                }
                $result = Get-RecordGps -Rec $rec
                $result | Should -Not -BeNullOrEmpty
                $result.Lat | Should -Be 51.5074
                $result.Lon | Should -Be 0.1278
            }
        }

        It 'Applies South ref to negate latitude' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{
                        GPSLatitude     = 33.8688
                        GPSLongitude    = 151.2093
                        GPSLatitudeRef  = 'S'
                        GPSLongitudeRef = 'E'
                    }
                }
                $result = Get-RecordGps -Rec $rec
                $result.Lat | Should -BeLessThan 0
                [Math]::Abs($result.Lat) | Should -Be 33.8688
            }
        }

        It 'pendingMeta (IDictionary) overrides originalMeta' {
            InModuleScope MediaProcessing {
                $pm = [ordered]@{
                    'GPS:GPSLatitude'     = 40.7128
                    'GPS:GPSLongitude'    = 74.006
                    'GPS:GPSLatitudeRef'  = 'N'
                    'GPS:GPSLongitudeRef' = 'W'
                }
                $rec = [PSCustomObject]@{
                    originalMeta = [PSCustomObject]@{
                        GPSLatitude  = 0.0
                        GPSLongitude = 0.0
                    }
                    pendingMeta  = $pm
                }
                $result = Get-RecordGps -Rec $rec
                $result.Lat | Should -Be 40.7128
                # West ref makes lon negative
                $result.Lon | Should -BeLessThan 0
            }
        }
    }

    Context 'Get-OrCreateWriteRequest' {
        It 'Creates a new request when path is not in the lookup' {
            InModuleScope MediaProcessing {
                $list = [System.Collections.ArrayList]::new()
                $lookup = @{}
                $rec = [PSCustomObject]@{ originalFileName = 'img.jpg' }
                $req = Get-OrCreateWriteRequest -FilePath 'C:\test\img.jpg' -Record $rec `
                    -RequestList $list -RequestByPath $lookup
                $req | Should -Not -BeNullOrEmpty
                $req.SourceFile | Should -Be 'C:\test\img.jpg'
                $list.Count | Should -Be 1
                $lookup.ContainsKey('C:\test\img.jpg') | Should -BeTrue
            }
        }

        It 'Returns the existing request on a second call for the same path' {
            InModuleScope MediaProcessing {
                $list = [System.Collections.ArrayList]::new()
                $lookup = @{}
                $rec = [PSCustomObject]@{ originalFileName = 'img.jpg' }
                $first = Get-OrCreateWriteRequest -FilePath 'C:\test\img.jpg' -Record $rec `
                    -RequestList $list -RequestByPath $lookup
                $second = Get-OrCreateWriteRequest -FilePath 'C:\test\img.jpg' -Record $rec `
                    -RequestList $list -RequestByPath $lookup
                $list.Count | Should -Be 1
                [object]::ReferenceEquals($first, $second) | Should -BeTrue
            }
        }

        It 'New request has EnrichInfo flags all false' {
            InModuleScope MediaProcessing {
                $list = [System.Collections.ArrayList]::new()
                $lookup = @{}
                $rec = [PSCustomObject]@{ originalFileName = 'img.jpg' }
                $req = Get-OrCreateWriteRequest -FilePath 'C:\a.jpg' -Record $rec `
                    -RequestList $list -RequestByPath $lookup
                $req.EnrichInfo.SourceTagged | Should -BeFalse
                $req.EnrichInfo.GPSGeocoded | Should -BeFalse
                $req.EnrichInfo.SelfieTagged | Should -BeFalse
            }
        }
    }
}

# endregion ── local.metadata-enrichment-helpers.tests.ps1 ──

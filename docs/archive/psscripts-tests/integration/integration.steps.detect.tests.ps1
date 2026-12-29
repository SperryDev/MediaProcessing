. (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'IntegrationTestPrerequisites.ps1')).Path
. (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'MockInvokeFFmpeg.ps1')).Path
. (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'SchemaValidationHelpers.ps1')).Path

Describe 'integration.steps.detect-blur' {
    BeforeAll {
        try {
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'IntegrationTestPrerequisites.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'MockInvokeFFmpeg.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'SchemaValidationHelpers.ps1')).Path

        Assert-IntegrationPrerequisite -Name 'exiftool' `
            -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install exiftool and add it to PATH.'
        Assert-IntegrationPrerequisite -Name 'ImageMagick' `
            -Check { [bool](Get-Command magick -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install ImageMagick and add it to PATH (required for Laplacian variance computation).'

        $rawZip = Join-Path $PSScriptRoot '..\test-data\integration\blur\raw.zip'
        Assert-IntegrationPrerequisite -Name 'blur fixture zip' `
            -Check { Test-Path $rawZip } `
            -InstallHint "Run tests\test-data\integration\Create-ClassifierIntegrationTestFixtures.ps1 to generate fixtures."

        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        $script:TempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:OldTemp = $env:TEMP; $env:TEMP = $script:TempWork
        $script:TempRoot = Join-Path $script:TempWork ("blur_integ_${PID}_$([guid]::NewGuid().ToString('N').Substring(0,8))")
        $script:ExportDir = Join-Path $script:TempRoot 'export'
        New-Item $script:ExportDir -ItemType Directory -Force | Out-Null
        Expand-Archive -Path $rawZip -DestinationPath $script:ExportDir -Force
        $firstDirectory = Get-ChildItem -LiteralPath $script:ExportDir -Directory | Select-Object -First 1
        $script:FixtureDir = if ($null -ne $firstDirectory) { $firstDirectory.FullName } else { $script:ExportDir }

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
        }
        Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing
        Mock -CommandName Sync-FileDates             -ModuleName MediaProcessing
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)

        $fixtureDir = $script:FixtureDir

        $script:BlurResult = InModuleScope MediaProcessing {
            param($path)
            Detect-BlurImages -Path $path -SkipLlmConfirmation
        } -ArgumentList $fixtureDir

        $script:BlurBatch = if ($script:BlurResult.BatchJsonPath -and (Test-Path $script:BlurResult.BatchJsonPath)) {
            Get-Content -LiteralPath $script:BlurResult.BatchJsonPath -Raw | ConvertFrom-Json
        } else { $null }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
        if ($null -ne $script:OldTemp) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }

    Context 'Return object' {
        It 'TotalFiles = 5' {
            $script:BlurResult.TotalFiles | Should -Be 5
        }
        It 'Usable >= 1 (sharp_photo.jpg)' {
            $script:BlurResult.Usable | Should -BeGreaterOrEqual 1
        }
        It 'Unrecoverable = 2 (two motion-blur files)' {
            $script:BlurResult.Unrecoverable | Should -Be 2
        }
        It 'Errors = 0' {
            $script:BlurResult.Errors | Should -Be 0
        }
    }

    Context 'Per-record batch fields' {
        It 'sharp_photo.jpg has blurStatus=usable' {
            $rec = Find-BatchRecord -Batch $script:BlurBatch -FileName 'sharp_photo.jpg'
            $rec.blurStatus | Should -Be 'usable'
        }
        It 'sharp_photo.jpg has blurVariance >= 60.0' {
            $rec = Find-BatchRecord -Batch $script:BlurBatch -FileName 'sharp_photo.jpg'
            [double]$rec.blurVariance | Should -BeGreaterOrEqual 60.0
        }
        It 'motion_blur_unrecoverable.jpg has blurStatus=unrecoverable' {
            $rec = Find-BatchRecord -Batch $script:BlurBatch -FileName 'motion_blur_unrecoverable.jpg'
            $rec.blurStatus | Should -Be 'unrecoverable'
        }
        It 'motion_blur_unrecoverable.jpg has blurMoved=true' {
            $rec = Find-BatchRecord -Batch $script:BlurBatch -FileName 'motion_blur_unrecoverable.jpg'
            $rec.blurMoved | Should -Be $true
        }
        It 'motion_blur_unrecoverable_2.jpg has blurStatus=unrecoverable' {
            $rec = Find-BatchRecord -Batch $script:BlurBatch -FileName 'motion_blur_unrecoverable_2.jpg'
            $rec.blurStatus | Should -Be 'unrecoverable'
        }
    }

    Context 'Rejects/ folder' {
        It 'Rejects/ subfolder created' {
            (Test-Path $script:BlurResult.RejectsFolder) | Should -Be $true
        }
        It 'Rejects/ contains exactly 2 files' {
            @(Get-ChildItem -LiteralPath $script:BlurResult.RejectsFolder -File).Count | Should -Be 2
        }
    }

    Context 'Markdown report' {
        It 'blur report markdown file created' {
            (Test-Path $script:BlurResult.ReportPath) | Should -Be $true
        }
        It 'blur report lists both unrecoverable files' {
            $report = Get-Content -LiteralPath $script:BlurResult.ReportPath -Raw
            $report | Should -Match 'motion_blur_unrecoverable\.jpg'
            $report | Should -Match 'motion_blur_unrecoverable_2\.jpg'
        }
    }
}

Describe 'integration.steps.detect-nsfw' {
    BeforeAll {
        try {
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'IntegrationTestPrerequisites.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'MockInvokeFFmpeg.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'SchemaValidationHelpers.ps1')).Path

        Assert-IntegrationPrerequisite -Name 'exiftool' `
            -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install exiftool and add it to PATH.'

        $rawZip = Join-Path $PSScriptRoot '..\test-data\integration\nsfw\raw.zip'
        Assert-IntegrationPrerequisite -Name 'nsfw fixture zip' `
            -Check { Test-Path $rawZip } `
            -InstallHint "Run tests\test-data\integration\Create-ClassifierIntegrationTestFixtures.ps1 to generate fixtures."

        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        Assert-IntegrationPrerequisite -Name 'NSFW model' `
            -Check { InModuleScope MediaProcessing { [bool](Test-NsfwModelAvailable -ErrorAction SilentlyContinue) } } `
            -InstallHint 'Download the NSFW ONNX model to the configured model path.'

        $script:TempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:OldTemp = $env:TEMP; $env:TEMP = $script:TempWork
        $script:TempRoot = Join-Path $script:TempWork ("nsfw_integ_${PID}_$([guid]::NewGuid().ToString('N').Substring(0,8))")
        $script:ExportDir = Join-Path $script:TempRoot 'export'
        $script:FrameTemp = Join-Path $script:TempRoot 'frames'
        New-Item $script:ExportDir -ItemType Directory -Force | Out-Null
        New-Item $script:FrameTemp -ItemType Directory -Force | Out-Null
        Expand-Archive -Path $rawZip -DestinationPath $script:ExportDir -Force
        $firstDirectory = Get-ChildItem -LiteralPath $script:ExportDir -Directory | Select-Object -First 1
        $script:FixtureDir = if ($null -ne $firstDirectory) { $firstDirectory.FullName } else { $script:ExportDir }

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
        }
        Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)

        $fixtureDir = $script:FixtureDir
        $frameTemp = $script:FrameTemp

        $positiveSuggestiveSource = Join-Path $PSScriptRoot '..\test-data\nsfw\extracted\20201010_102445_3B6E263D.jpeg'
        $positiveExplicitSource = Join-Path $PSScriptRoot '..\test-data\nsfw\extracted\20201010_102509_080CD879.jpeg'
        if (Test-Path -LiteralPath $positiveSuggestiveSource) {
            Copy-Item -LiteralPath $positiveSuggestiveSource -Destination (Join-Path $fixtureDir 'suggestive_bikini.jpg') -Force
        }
        if (Test-Path -LiteralPath $positiveExplicitSource) {
            Copy-Item -LiteralPath $positiveExplicitSource -Destination (Join-Path $fixtureDir 'explicit_sample.jpg') -Force
        }

        $batchPath = InModuleScope MediaProcessing { param($path) Get-FileListBatch -Path $path } -ArgumentList $fixtureDir
        $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
        if (-not ($batch.settings.PSObject.Properties.Name -contains 'processing')) {
            $batch.settings | Add-Member -NotePropertyName 'processing' -NotePropertyValue ([PSCustomObject]@{}) -Force
        }
        $batch.settings.processing | Add-Member -NotePropertyName 'nsfwDetector' -NotePropertyValue ([PSCustomObject]@{
            enabled             = $true
            modelPath           = $null
            provider            = 'auto'
            confidenceThreshold = 0.5
            sceneTypeThresholds = [PSCustomObject]@{
                explicit   = 0.5
                topless    = 0.5
                nude_beach = 0.5
                suggestive = 0.5
            }
        }) -Force
        $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

        $script:NsfwResult = InModuleScope MediaProcessing {
            param($path, $batchPath, $frameTemp)
            Detect-NsfwImages -Path $path -BatchJsonPath $batchPath -FrameTempPath $frameTemp
        } -ArgumentList @($fixtureDir, $batchPath, $frameTemp)

        $script:NsfwBatch = if ($script:NsfwResult.BatchJsonPath -and (Test-Path $script:NsfwResult.BatchJsonPath)) {
            Get-Content -LiteralPath $script:NsfwResult.BatchJsonPath -Raw | ConvertFrom-Json
        } else { $null }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
        if ($null -ne $script:OldTemp) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }

    Context 'Return object' {
        It 'Classified >= 4' { $script:NsfwResult.Classified | Should -BeGreaterOrEqual 4 }
        It 'Errors = 0'      { $script:NsfwResult.Errors     | Should -Be 0 }
    }

    Context 'Per-record batch fields' {
        It 'safe_portrait.jpg has nsfwStatus=negative' {
            $rec = Find-BatchRecord -Batch $script:NsfwBatch -FileName 'safe_portrait.jpg'
            $rec.nsfwStatus | Should -Be 'negative'
        }
        It 'suggestive_bikini.jpg has nsfwStatus=positive' {
            $rec = Find-BatchRecord -Batch $script:NsfwBatch -FileName 'suggestive_bikini.jpg'
            $rec.nsfwStatus | Should -Be 'positive'
        }
        It 'suggestive_bikini.jpg has nsfwSceneType=suggestive' {
            $rec = Find-BatchRecord -Batch $script:NsfwBatch -FileName 'suggestive_bikini.jpg'
            $rec.nsfwSceneType | Should -Be 'suggestive'
        }
        It 'suggestive_bikini.jpg nsfwKeywordsAdded=true' {
            $rec = Find-BatchRecord -Batch $script:NsfwBatch -FileName 'suggestive_bikini.jpg'
            $rec.nsfwKeywordsAdded | Should -Be $true
        }
        It 'explicit_sample.jpg has nsfwStatus=positive' {
            $rec = Find-BatchRecord -Batch $script:NsfwBatch -FileName 'explicit_sample.jpg'
            $rec.nsfwStatus | Should -Be 'positive'
        }
        It 'nsfwScore populated on every classified record' {
            $classified = $script:NsfwBatch.folders | ForEach-Object { $_.files } |
                Where-Object { $_.nsfwStatus -and $_.nsfwStatus -ne 'pending' }
            foreach ($rec in $classified) {
                $rec.nsfwScore | Should -Not -BeNull -Because "$($rec.originalFileName) nsfwScore must be set"
            }
        }
        It 'safe_portrait.jpg nsfwKeywordsAdded is false or absent' {
            $rec = Find-BatchRecord -Batch $script:NsfwBatch -FileName 'safe_portrait.jpg'
            ($null -eq $rec.nsfwKeywordsAdded -or $rec.nsfwKeywordsAdded -eq $false) | Should -Be $true
        }
    }
}

Describe 'integration.steps.detect-art' {
    BeforeAll {
        try {
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'IntegrationTestPrerequisites.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'MockInvokeFFmpeg.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'SchemaValidationHelpers.ps1')).Path

        Assert-IntegrationPrerequisite -Name 'exiftool' `
            -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install exiftool and add it to PATH.'

        $rawZip = Join-Path $PSScriptRoot '..\test-data\integration\art\raw.zip'
        Assert-IntegrationPrerequisite -Name 'art fixture zip' `
            -Check { Test-Path $rawZip } `
            -InstallHint "Run tests\test-data\integration\Create-ClassifierIntegrationTestFixtures.ps1 to generate fixtures."

        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        Assert-IntegrationPrerequisite -Name 'art classifier model' `
            -Check { InModuleScope MediaProcessing { [bool](Test-ArtModelAvailable -ErrorAction SilentlyContinue) } } `
            -InstallHint 'Download the art-classifier ONNX model to the configured model path.'

        $script:TempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:OldTemp = $env:TEMP; $env:TEMP = $script:TempWork
        $script:TempRoot = Join-Path $script:TempWork ("art_integ_${PID}_$([guid]::NewGuid().ToString('N').Substring(0,8))")
        $script:ExportDir = Join-Path $script:TempRoot 'export'
        New-Item $script:ExportDir -ItemType Directory -Force | Out-Null
        Expand-Archive -Path $rawZip -DestinationPath $script:ExportDir -Force
        $firstDirectory = Get-ChildItem -LiteralPath $script:ExportDir -Directory | Select-Object -First 1
        $script:FixtureDir = if ($null -ne $firstDirectory) { $firstDirectory.FullName } else { $script:ExportDir }

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
        }
        Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)

        $fixtureDir = $script:FixtureDir

        $script:ArtResult = InModuleScope MediaProcessing {
            param($path)
            Detect-ArtMedia -Path $path -SkipPhiFallback
        } -ArgumentList $fixtureDir

        $script:ArtBatch = if ($script:ArtResult.BatchJsonPath -and (Test-Path $script:ArtResult.BatchJsonPath)) {
            Get-Content -LiteralPath $script:ArtResult.BatchJsonPath -Raw | ConvertFrom-Json
        } else { $null }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
        if ($null -ne $script:OldTemp) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }

    Context 'Return object' {
        It 'TotalFiles = 6' { $script:ArtResult.TotalFiles | Should -Be 6 }
        It 'Art + Meme + NotArt + Borderline = TotalFiles' {
            $total = $script:ArtResult.Art + $script:ArtResult.Meme + $script:ArtResult.NotArt + $script:ArtResult.Borderline
            $total | Should -Be $script:ArtResult.TotalFiles
        }
        It 'NotArt + Art + Meme >= 1' {
            ($script:ArtResult.NotArt + $script:ArtResult.Art + $script:ArtResult.Meme) | Should -BeGreaterOrEqual 1
        }
        It 'Errors = 0'     { $script:ArtResult.Errors     | Should -Be 0 }
    }

    Context 'Per-record batch fields' {
        It 'every file has artStatus set' {
            $allRecs = $script:ArtBatch.folders | ForEach-Object { $_.files }
            foreach ($rec in $allRecs) {
                $rec.artStatus | Should -Not -BeNullOrEmpty -Because "$($rec.originalFileName) must have artStatus"
            }
        }
        It 'every file has artClassifiedBy set' {
            $allRecs = $script:ArtBatch.folders | ForEach-Object { $_.files }
            foreach ($rec in $allRecs) {
                $rec.artClassifiedBy | Should -Not -BeNullOrEmpty -Because "$($rec.originalFileName) must have artClassifiedBy"
            }
        }
        It 'every file has artConfidence set (non-null)' {
            $allRecs = $script:ArtBatch.folders | ForEach-Object { $_.files }
            foreach ($rec in $allRecs) {
                $rec.PSObject.Properties.Name | Should -Contain 'artConfidence' -Because "$($rec.originalFileName) must have artConfidence property"
            }
        }
        It 'regular_photo.jpg has artStatus=not-art' {
            $rec = Find-BatchRecord -Batch $script:ArtBatch -FileName 'regular_photo.jpg'
            $rec.artStatus | Should -Be 'not-art'
        }
        It 'artStatus values are all valid' {
            $validStatuses = @('art', 'meme', 'not-art', 'borderline', 'skipped')
            $allRecs = $script:ArtBatch.folders | ForEach-Object { $_.files }
            foreach ($rec in $allRecs) {
                $rec.artStatus | Should -BeIn $validStatuses -Because "$($rec.originalFileName) artStatus must be a known value"
            }
        }
    }
}

Describe 'integration.steps.detect-outfit' {
    BeforeAll {
        try {
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'IntegrationTestPrerequisites.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'MockInvokeFFmpeg.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'SchemaValidationHelpers.ps1')).Path

        Assert-IntegrationPrerequisite -Name 'exiftool' `
            -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install exiftool and add it to PATH.'

        $rawZip = Join-Path $PSScriptRoot '..\test-data\integration\outfit\raw.zip'
        Assert-IntegrationPrerequisite -Name 'outfit fixture zip' `
            -Check { Test-Path $rawZip } `
            -InstallHint "Run tests\test-data\integration\Create-ClassifierIntegrationTestFixtures.ps1 to generate fixtures."

        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        Assert-IntegrationPrerequisite -Name 'outfit classifier model' `
            -Check { InModuleScope MediaProcessing { [bool](Test-OutfitModelAvailable -ErrorAction SilentlyContinue) } } `
            -InstallHint 'Download the outfit-classifier ONNX model to the configured model path.'

        $script:TempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:OldTemp = $env:TEMP; $env:TEMP = $script:TempWork
        $script:TempRoot = Join-Path $script:TempWork ("outfit_integ_${PID}_$([guid]::NewGuid().ToString('N').Substring(0,8))")
        $script:ExportDir = Join-Path $script:TempRoot 'export'
        New-Item $script:ExportDir -ItemType Directory -Force | Out-Null
        Expand-Archive -Path $rawZip -DestinationPath $script:ExportDir -Force
        $firstDirectory = Get-ChildItem -LiteralPath $script:ExportDir -Directory | Select-Object -First 1
        $script:FixtureDir = if ($null -ne $firstDirectory) { $firstDirectory.FullName } else { $script:ExportDir }

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
        }
        Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available $true)

        $batchPath = InModuleScope MediaProcessing -ArgumentList $script:FixtureDir {
            param($path)
            Get-FileListBatch -Path $path
        }
        $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json

        $faceRegion = @([ordered]@{ x = 0.5; y = 0.15; w = 0.2; h = 0.15 })
        foreach ($fileName in @('ootd_fullbody.jpg', 'mirror_selfie.jpg', 'fitting_room.jpg', 'not_outfit_portrait.jpg', 'nsfw_flagged.jpg', 'art_painting.jpg')) {
            $record = $batch.folders | ForEach-Object { $_.files } | Where-Object { $_.originalFileName -eq $fileName }
            if ($record) {
                $record | Add-Member -NotePropertyName 'pendingMeta' -NotePropertyValue ([ordered]@{ 'XMP-mwg-rs:Regions' = $faceRegion }) -Force
            }
        }

        $nsfwRec = $batch.folders | ForEach-Object { $_.files } | Where-Object { $_.originalFileName -eq 'nsfw_flagged.jpg' }
        if ($nsfwRec) { $nsfwRec | Add-Member -NotePropertyName 'nsfwStatus' -NotePropertyValue 'positive' -Force }

        $artRec = $batch.folders | ForEach-Object { $_.files } | Where-Object { $_.originalFileName -eq 'art_painting.jpg' }
        if ($artRec) { $artRec | Add-Member -NotePropertyName 'artStatus' -NotePropertyValue 'art' -Force }

        $batch | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $batchPath

        $fixtureDir = $script:FixtureDir

        $script:OutfitResult = InModuleScope MediaProcessing {
            param($path, $batchPath)
            Detect-OutfitMedia -Path $path -BatchJsonPath $batchPath -SkipPhiFallback
        } -ArgumentList @($fixtureDir, $batchPath)

        $script:OutfitBatch = if ($script:OutfitResult.BatchJsonPath -and (Test-Path $script:OutfitResult.BatchJsonPath)) {
            Get-Content -LiteralPath $script:OutfitResult.BatchJsonPath -Raw | ConvertFrom-Json
        } else { $null }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
        if ($null -ne $script:OldTemp) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }

    Context 'Return object' {
        It 'Outfit >= 2 (ootd_fullbody, mirror_selfie, fitting_room)' { $script:OutfitResult.Outfit | Should -BeGreaterOrEqual 2 }
        It 'NotOutfit >= 1 (not_outfit_portrait)' { $script:OutfitResult.NotOutfit | Should -BeGreaterOrEqual 1 }
        It 'Skipped >= 3 (landscape + nsfw + art gated)' { $script:OutfitResult.Skipped | Should -BeGreaterOrEqual 3 }
        It 'Errors = 0' { $script:OutfitResult.Errors | Should -Be 0 }
    }

    Context 'Per-record batch fields' {
        It 'ootd_fullbody.jpg has outfitStatus=outfit' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'ootd_fullbody.jpg'
            $rec.outfitStatus | Should -Be 'outfit'
        }
        It 'ootd_fullbody.jpg outfitFlags contains fashion-context' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'ootd_fullbody.jpg'
            $rec.outfitFlags | Should -Contain 'fashion-context'
        }
        It 'ootd_fullbody.jpg outfitFlags contains full-body' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'ootd_fullbody.jpg'
            $rec.outfitFlags | Should -Contain 'full-body'
        }
        It 'mirror_selfie.jpg outfitFlags contains mirror-selfie' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'mirror_selfie.jpg'
            $rec.outfitFlags | Should -Contain 'mirror-selfie'
        }
        It 'fitting_room.jpg outfitFlags contains fitting-room' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'fitting_room.jpg'
            $rec.outfitFlags | Should -Contain 'fitting-room'
        }
        It 'landscape_photo.jpg has outfitStatus=skipped (no face region)' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'landscape_photo.jpg'
            $rec.outfitStatus | Should -Be 'skipped'
        }
        It 'nsfw_flagged.jpg has outfitStatus=skipped (nsfw gate)' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'nsfw_flagged.jpg'
            $rec.outfitStatus | Should -Be 'skipped'
        }
        It 'art_painting.jpg has outfitStatus=skipped (art gate)' {
            $rec = Find-BatchRecord -Batch $script:OutfitBatch -FileName 'art_painting.jpg'
            $rec.outfitStatus | Should -Be 'skipped'
        }
    }
}

Describe 'integration.steps.detect-scene' {
    BeforeAll {
        try {
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'IntegrationTestPrerequisites.ps1')).Path
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..' 'helpers' 'SchemaValidationHelpers.ps1')).Path

        Assert-IntegrationPrerequisite -Name 'exiftool' `
            -Check { [bool](Get-Command exiftool -ErrorAction SilentlyContinue) } `
            -InstallHint 'Install exiftool and add it to PATH.'

        $rawZip = Join-Path $PSScriptRoot '..\test-data\integration\art\raw.zip'
        Assert-IntegrationPrerequisite -Name 'scene fixture zip' `
            -Check { Test-Path $rawZip } `
            -InstallHint "Run tests\test-data\integration\Create-ClassifierIntegrationTestFixtures.ps1 to generate fixtures."

        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        $script:SkipSceneIntegration = $false
        $script:SkipSceneIntegrationReason = ''
        if (-not (InModuleScope MediaProcessing { [bool](Test-SceneModelAvailable -ErrorAction SilentlyContinue) })) {
            $script:SkipSceneIntegration = $true
            $script:SkipSceneIntegrationReason = 'Scene classification model not present (expected on self-hosted runner only)'
            return
        }

        $script:TempWork = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $script:OldTemp = $env:TEMP; $env:TEMP = $script:TempWork
        $script:TempRoot = Join-Path $script:TempWork ("scene_integ_${PID}_$([guid]::NewGuid().ToString('N').Substring(0,8))")
        $script:ExportDir = Join-Path $script:TempRoot 'export'
        New-Item -Path $script:ExportDir -ItemType Directory -Force | Out-Null
        Expand-Archive -Path $rawZip -DestinationPath $script:ExportDir -Force
        $firstDirectory = Get-ChildItem -LiteralPath $script:ExportDir -Directory | Select-Object -First 1
        $script:FixtureDir = if ($null -ne $firstDirectory) { $firstDirectory.FullName } else { $script:ExportDir }

        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ Success = $true; TempPath = $null; RamDiskCreated = $false; InPlace = $true; DriveLetter = $null; Error = $null }
        }
        Mock -CommandName Remove-ProcessingTempFolder -ModuleName MediaProcessing

        $script:SceneResult = InModuleScope MediaProcessing {
            param($path)
            Classify-SceneMedia -Path $path
        } -ArgumentList $script:FixtureDir

        $script:SceneBatch = if ($script:SceneResult.BatchJsonPath -and (Test-Path -LiteralPath $script:SceneResult.BatchJsonPath)) {
            Get-Content -LiteralPath $script:SceneResult.BatchJsonPath -Raw | ConvertFrom-Json
        }
        else {
            $null
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    AfterAll {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
        if ($null -ne $script:OldTemp) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
    }

    Context 'Return object' {
        It 'Classified is greater than zero' {
            if ($script:SkipSceneIntegration) { throw ("Prerequisite missing: {0}" -f $script:SkipSceneIntegrationReason) }
            $script:SceneResult.Classified | Should -BeGreaterThan 0
        }

        It 'Errors equals zero' {
            if ($script:SkipSceneIntegration) { throw ("Prerequisite missing: {0}" -f $script:SkipSceneIntegrationReason) }
            $script:SceneResult.Errors | Should -Be 0
        }
    }

    Context 'Per-record batch fields' {
        It 'eligible images have sceneGroup set' {
            if ($script:SkipSceneIntegration) { throw ("Prerequisite missing: {0}" -f $script:SkipSceneIntegrationReason) }
            $all = $script:SceneBatch.folders | ForEach-Object { $_.files }
            $eligible = $all | Where-Object {
                $_ -and -not $_.corrupt -and -not $_.duplicate -and
                ([System.IO.Path]::GetExtension([string]$_.originalFileName) -match '^\.(jpg|jpeg|png|heic|heif|webp|tif|tiff|bmp)$')
            }

            foreach ($rec in $eligible) {
                $rec.sceneGroup | Should -Not -BeNullOrEmpty -Because "$($rec.originalFileName) must have sceneGroup"
            }
        }

        It 'eligible images have sceneLabels array' {
            if ($script:SkipSceneIntegration) { throw ("Prerequisite missing: {0}" -f $script:SkipSceneIntegrationReason) }
            $all = $script:SceneBatch.folders | ForEach-Object { $_.files }
            $eligible = $all | Where-Object {
                $_ -and -not $_.corrupt -and -not $_.duplicate -and
                ([System.IO.Path]::GetExtension([string]$_.originalFileName) -match '^\.(jpg|jpeg|png|heic|heif|webp|tif|tiff|bmp)$')
            }

            foreach ($rec in $eligible) {
                $rec.PSObject.Properties.Name | Should -Contain 'sceneLabels' -Because "$($rec.originalFileName) must have sceneLabels"
            }
        }
    }
}

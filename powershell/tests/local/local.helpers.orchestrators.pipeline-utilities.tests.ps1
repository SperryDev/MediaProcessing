. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
Describe 'local.helpers.orchestrators.pipeline-utilities' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force

        . (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\helpers\orchestrators\PipelineUtilities.ps1')
        . (Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\helpers\system\ErrorReports.ps1')
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'copies only known non-media files and reports the expected copied count' {
        $tmp = Join-Path -Path $env:TEMP -ChildPath "pipeline_utils_test_$($PID)_$([guid]::NewGuid().ToString('N'))"
        $src = Join-Path -Path $tmp -ChildPath 'source'
        $dest = Join-Path -Path $tmp -ChildPath 'dest'

        New-Item -Path $src -ItemType Directory -Force | Out-Null
        New-Item -Path $dest -ItemType Directory -Force | Out-Null

        $mediaFiles = @(
            'photo.jpg',
            'video.mov',
            'image.png',
            'clip.MP4'
        )
        $nonMediaFiles = @(
            'notes.txt',
            'metadata.json',
            'sidecar.xmp',
            'readme.md'
        )

        foreach ($file in $mediaFiles + $nonMediaFiles) {
            $path = Join-Path -Path $src -ChildPath $file
            Set-Content -Path $path -Value "content-$file" -Encoding UTF8
        }

        try {
            $result = InModuleScope MediaProcessing -ArgumentList $src, $dest {
                param($srcArg, $destArg)
                Copy-PipelineSourceFiles -SourcePath $srcArg -DestRoot $destArg -CallerName 'PipelineUtilitiesTest'
            }

            $result.Copied | Should -Be $nonMediaFiles.Count
            $result.Errors | Should -Be 0

            $copiedFiles = @(Get-ChildItem -LiteralPath $dest -File -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
            $copiedFiles.Count | Should -Be $nonMediaFiles.Count
            foreach ($file in $nonMediaFiles) {
                $copiedFiles | Should -Contain $file
            }
            foreach ($file in $mediaFiles) {
                $copiedFiles | Should -Not -Contain $file
            }
        }
        finally {
            if (Test-Path -LiteralPath $tmp) {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'does not preserve generated media sidecars when copying source files' {
        $tmp = Join-Path -Path $env:TEMP -ChildPath "pipeline_sidecar_test_$($PID)_$([guid]::NewGuid().ToString('N'))"
        $src = Join-Path -Path $tmp -ChildPath 'source'
        $dest = Join-Path -Path $tmp -ChildPath 'dest'

        New-Item -Path $src -ItemType Directory -Force | Out-Null
        New-Item -Path $dest -ItemType Directory -Force | Out-Null

        $mediaFile = Join-Path -Path $src -ChildPath 'photo.jpg'
        Set-Content -Path $mediaFile -Value 'image-content' -Encoding UTF8
        Set-Content -Path (Join-Path -Path $src -ChildPath 'photo.json') -Value '{}' -Encoding UTF8
        Set-Content -Path (Join-Path -Path $src -ChildPath 'photo.jpg.json') -Value '{}' -Encoding UTF8
        Set-Content -Path (Join-Path -Path $src -ChildPath 'photo.xmp') -Value '<xmp></xmp>' -Encoding UTF8
        $sourceMeta = Join-Path -Path $src -ChildPath 'your_instagram_activity\metadata.json'
        New-Item -Path (Split-Path $sourceMeta) -ItemType Directory -Force | Out-Null
        Set-Content -Path $sourceMeta -Value '{}' -Encoding UTF8

        try {
            $result = InModuleScope MediaProcessing -ArgumentList $src, $dest {
                param($srcArg, $destArg)
                Copy-PipelineSourceFiles -SourcePath $srcArg -DestRoot $destArg -CallerName 'PipelineUtilitiesTest'
            }

            $result.Copied | Should -Be 1
            $result.Errors | Should -Be 0
            $copiedFiles = @(Get-ChildItem -LiteralPath $dest -File -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
            $copiedFiles | Should -Contain 'metadata.json'
            $copiedFiles | Should -Not -Contain 'photo.json'
            $copiedFiles | Should -Not -Contain 'photo.jpg.json'
            $copiedFiles | Should -Not -Contain 'photo.xmp'
        }
        finally {
            if (Test-Path -LiteralPath $tmp) {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'writes a well-formed error JSON report with the expected error count' {
        $tmp = Join-Path -Path $env:TEMP -ChildPath "pipeline_error_report_test_$($PID)_$([guid]::NewGuid().ToString('N'))"
        $outputRoot = Join-Path -Path $tmp -ChildPath 'error_reports'
        $srcRoot = Join-Path -Path $tmp -ChildPath 'src'
        $destRoot = Join-Path -Path $tmp -ChildPath 'dest'
        New-Item -Path $outputRoot -ItemType Directory -Force | Out-Null
        New-Item -Path $srcRoot -ItemType Directory -Force | Out-Null
        New-Item -Path $destRoot -ItemType Directory -Force | Out-Null

        try {
            $expectedErrors = 3
            $handle = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Test Pipeline' -ContextLabel 'run'

            for ($i = 1; $i -le $expectedErrors; $i++) {
                Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber $i -StepDescription "Step $i" `
                    -SourcePath (Join-Path $srcRoot "file$i.jpg") `
                    -ErrorDescription "Error #$i"
            }

            $reportPath = Complete-ErrorReport -ErrorReportHandle $handle
            Test-Path -LiteralPath $reportPath | Should -BeTrue

            $json = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
            $json.schemaVersion  | Should -Be '2.0'
            $json.pipeline       | Should -Be 'Test Pipeline'
            $json.status         | Should -Be 'complete'
            $json.hardErrorCount | Should -Be $expectedErrors
            $json.hardErrors.Count | Should -Be $expectedErrors

            for ($i = 0; $i -lt $expectedErrors; $i++) {
                $json.hardErrors[$i].errorDescription | Should -Be "Error #$([int]($i + 1))"
                $json.hardErrors[$i].stepNumber       | Should -Be ($i + 1)
            }
        }
        finally {
            if (Test-Path -LiteralPath $tmp) {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'does not treat successful rename/skipped details as error report entries' {
        $outRoot = Join-Path $env:TEMP ("pu_err_test_{0}" -f [guid]::NewGuid().ToString('N'))
        try {
            InModuleScope MediaProcessing -ArgumentList $outRoot {
                param($OutRoot)
                $result = [PSCustomObject]@{
                    Details = @(
                        [PSCustomObject]@{ Old = 'a.jpg'; New = 'b.jpg'; Action = 'Renamed'; Reason = $null },
                        [PSCustomObject]@{ Old = 'c.jpg'; New = 'c.jpg'; Action = 'Skipped'; Reason = 'AlreadyNamed' },
                        [PSCustomObject]@{ Old = 'd.jpg'; New = $null; Action = 'Error'; Reason = 'Rename failed' }
                    )
                }
                $handle = Initialize-ErrorReport -OutputRoot $OutRoot -Pipeline 'Test Pipeline' -ContextLabel 'run'
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 1 -StepDescription 'Rename-Photos' -Result $result
                $path = Complete-ErrorReport -ErrorReportHandle $handle
                $doc  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $doc.hardErrorCount | Should -Be 1
                $doc.hardErrors[0].errorDescription | Should -Be 'Rename failed'
                $doc.hardErrors[0].sourceFileName   | Should -Be 'd.jpg'
                $doc.hardErrors[0].sourcePath       | Should -Be 'd.jpg'
                $doc.hardErrors[0].PSObject.Properties.Name | Should -Not -Contain 'destinationPath'
            }
        }
        finally { if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue } }
    }

    It 'expands ErrorDetails into error report entries instead of a summary' {
        $outRoot = Join-Path $env:TEMP ("pu_err_test_{0}" -f [guid]::NewGuid().ToString('N'))
        try {
            InModuleScope MediaProcessing -ArgumentList $outRoot {
                param($OutRoot)
                $result = [PSCustomObject]@{
                    ErrorDetails = @(
                        'File1.jpg: exiftool failed to write',
                        'File2.jpg: exiftool failed to write'
                    )
                }
                $handle = Initialize-ErrorReport -OutputRoot $OutRoot -Pipeline 'Test Pipeline' -ContextLabel 'run'
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 1 -StepDescription 'Write-MediaMetadata' -Result $result
                $path = Complete-ErrorReport -ErrorReportHandle $handle
                $doc  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $doc.hardErrorCount | Should -Be 2
                $doc.hardErrors[0].errorDescription | Should -Be 'File1.jpg: exiftool failed to write'
                $doc.hardErrors[1].errorDescription | Should -Be 'File2.jpg: exiftool failed to write'
            }
        }
        finally { if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue } }
    }

    It 'expands enumerable Errors collections into error report entries instead of a summary' {
        $outRoot = Join-Path $env:TEMP ("pu_err_test_{0}" -f [guid]::NewGuid().ToString('N'))
        try {
            InModuleScope MediaProcessing -ArgumentList $outRoot {
                param($OutRoot)
                $result = [PSCustomObject]@{
                    Errors = @(
                        'FileA.jpg: write failure',
                        'FileB.jpg: write failure'
                    )
                }
                $handle = Initialize-ErrorReport -OutputRoot $OutRoot -Pipeline 'Test Pipeline' -ContextLabel 'run'
                Add-ErrorReportEntriesFromResult -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 2 -StepDescription 'Write-MediaMetadata' -Result $result
                $path = Complete-ErrorReport -ErrorReportHandle $handle
                $doc  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $doc.hardErrorCount | Should -Be 2
                $doc.hardErrors[0].errorDescription | Should -Be 'FileA.jpg: write failure'
                $doc.hardErrors[1].errorDescription | Should -Be 'FileB.jpg: write failure'
            }
        }
        finally { if (Test-Path -LiteralPath $outRoot) { Remove-Item -LiteralPath $outRoot -Recurse -Force -ErrorAction SilentlyContinue } }
    }

    Describe 'Resolve-PipelineParameters' {
        It 'returns all defaults when no bound params and no global settings' {
            InModuleScope MediaProcessing {
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null
                $result.SkipGeocoding          | Should -Be $false
                $result.SkipDedup              | Should -Be $false
                $result.SkipIntegrity          | Should -Be $false
                $result.SkipJpegReencode       | Should -Be $false
                $result.SkipWebPReencode       | Should -Be $false
                $result.SkipPngReencode        | Should -Be $false
                $result.SkipThumbnails         | Should -Be $false
                $result.SkipNsfwDetection      | Should -Be $false
                $result.DeleteOriginal         | Should -Be $false
                $result.VideoEncoderPreference | Should -Be @()
            }
        }

        It 'prefers explicit bound param over global setting' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{ skipGeocoding = $false }
                $bound  = @{ SkipGeocoding = [switch]$true }
                $result = Resolve-PipelineParameters -BoundParameters $bound -GlobalProcessing $global
                $result.SkipGeocoding | Should -Be $true
            }
        }

        It 'falls back to global setting when param not in bound' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{ skipDedup = $true }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $global
                $result.SkipDedup | Should -Be $true
            }
        }

        It 'resolves VideoEncoderPreference from global when not bound' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{ videoEncoderPreference = @('nvenc', 'qsv') }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $global
                $result.VideoEncoderPreference | Should -Be @('nvenc', 'qsv')
            }
        }

        It 'returns empty array for VideoEncoderPreference when not set anywhere' {
            InModuleScope MediaProcessing {
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null
                $result.VideoEncoderPreference | Should -Be @()
            }
        }

        It 'resolves ThrottleLimit from explicit bound params' {
            InModuleScope MediaProcessing {
                $result = Resolve-PipelineParameters -BoundParameters @{ ThrottleLimit = 8 } -GlobalProcessing $null
                $result.ThrottleLimit | Should -Be 8
            }
        }

        It 'falls back to global ThrottleLimit when not bound' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{ throttleLimit = 4 }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $global
                $result.ThrottleLimit | Should -Be 4
            }
        }

        It 'returns a positive default ThrottleLimit when not configured' {
            InModuleScope MediaProcessing {
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null
                $result.ThrottleLimit | Should -BeGreaterThan 0
                $result.ThrottleLimit.GetType().Name | Should -Be 'Int32'
            }
        }

        It 'enables NSFW detection by default when nsfwDetector is missing' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{ skipDedup = $false }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $global
                $result.SkipNsfwDetection | Should -Be $false
            }
        }

        It 'skips NSFW detection when global nsfwDetector.enabled is false' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    nsfwDetector = [PSCustomObject]@{ enabled = $false }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $global
                $result.SkipNsfwDetection | Should -Be $true
            }
        }

        It 'prefers explicit SkipNsfwDetection bound param over global nsfwDetector setting' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    nsfwDetector = [PSCustomObject]@{ enabled = $false }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{ SkipNsfwDetection = [switch]$false } -GlobalProcessing $global
                $result.SkipNsfwDetection | Should -Be $false
            }
        }

        It 'resolves CanDetectOutfits from global outfitClassification.enabled' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    outfitClassification = [PSCustomObject]@{ enabled = $true }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $global
                $result.CanDetectOutfits | Should -Be $true
            }
        }

        It 'prefers explicit CanDetectOutfits bound param over global outfitClassification setting' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    outfitClassification = [PSCustomObject]@{ enabled = $true }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{ CanDetectOutfits = [switch]$false } -GlobalProcessing $global
                $result.CanDetectOutfits | Should -Be $false
            }
        }

        It 'defaults DeleteOriginal to false when not configured' {
            InModuleScope MediaProcessing {
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null
                $result.DeleteOriginal | Should -Be $false
            }
        }

        It 'reads DeleteOriginal from global processing settings' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{ deleteOriginal = $true }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $global
                $result.DeleteOriginal | Should -Be $true
            }
        }
    }

    Describe 'Resolve-PipelineParameters GlobalSettings schema' {
        It 'reads SkipGeocoding from steps.geocoding=disabled' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    steps = [PSCustomObject]@{ geocoding='disabled'; dedup='enabled' }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $global
                $result.SkipGeocoding | Should -Be $true
                $result.SkipDedup     | Should -Be $false
            }
        }

        It 'reads SkipDedup=false from steps.dedup=enabled' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    steps = [PSCustomObject]@{ geocoding='enabled'; dedup='enabled' }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $global
                $result.SkipGeocoding | Should -Be $false
                $result.SkipDedup     | Should -Be $false
            }
        }

        It 'reads VideoEncoderPreference from software.ffmpegSettings.videoEncoderArgs' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    software = [PSCustomObject]@{
                        ffmpegSettings = [PSCustomObject]@{ videoEncoderArgs = @('-c:v','h264_nvenc') }
                    }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $global
                $result.VideoEncoderPreference | Should -Be @('-c:v','h264_nvenc')
            }
        }

        It 'reads SkipNsfwDetection from steps.detections.nsfwDetection=disabled' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    steps = [PSCustomObject]@{ detections = [PSCustomObject]@{ nsfwDetection='disabled' } }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $global
                $result.SkipNsfwDetection | Should -Be $true
            }
        }

        It 'reads CanDetectOutfits from steps.detections.outfitClassification=enabled' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    steps = [PSCustomObject]@{ detections = [PSCustomObject]@{ outfitClassification='enabled' } }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $global
                $result.CanDetectOutfits | Should -Be $true
            }
        }

        It 'defaults all skip flags to false when GlobalSettings has no steps block' {
            InModuleScope MediaProcessing {
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $null
                $result.SkipGeocoding     | Should -Be $false
                $result.SkipDedup         | Should -Be $false
                $result.SkipNsfwDetection | Should -Be $false
                $result.CanDetectOutfits  | Should -Be $false
            }
        }

        It 'bound param takes priority over GlobalSettings steps block' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    steps = [PSCustomObject]@{ geocoding='disabled' }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{ SkipGeocoding = [switch]$false } -GlobalProcessing $null -GlobalSettings $global
                $result.SkipGeocoding | Should -Be $false
            }
        }

        It 'reads SkipJpegReencode from steps.reencode.jpegReencode=disabled' {
            InModuleScope MediaProcessing {
                $global = [PSCustomObject]@{
                    steps = [PSCustomObject]@{
                        reencode = [PSCustomObject]@{ jpegReencode='disabled'; webPReencode='enabled'; pngReencode='enabled' }
                    }
                }
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $global
                $result.SkipJpegReencode | Should -Be $true
                $result.SkipWebPReencode | Should -Be $false
                $result.SkipPngReencode  | Should -Be $false
            }
        }

        It 'result does not contain TempPath key' {
            InModuleScope MediaProcessing {
                $result = Resolve-PipelineParameters -BoundParameters @{} -GlobalProcessing $null -GlobalSettings $null
                $result.Contains('TempPath') | Should -Be $false
            }
        }
    }

    Describe 'Get-EligibleBatchRecords' {
        It 'returns only non-corrupt, non-duplicate, path-valid records' {
            InModuleScope MediaProcessing {
                $tmp = [System.IO.Path]::GetTempFileName()
                try {
                    $good    = [PSCustomObject]@{ corrupt = $false; duplicate = $false; resolvedPath = $tmp }
                    $corrupt = [PSCustomObject]@{ corrupt = $true;  duplicate = $false; resolvedPath = $tmp }
                    $dup     = [PSCustomObject]@{ corrupt = $false; duplicate = $true;  resolvedPath = $tmp }
                    $missing = [PSCustomObject]@{ corrupt = $false; duplicate = $false; resolvedPath = 'Z:\nonexistent\file.jpg' }
                    $batch   = [PSCustomObject]@{ folders = @([PSCustomObject]@{ files = @($good, $corrupt, $dup, $missing) }) }

                    $result = Get-EligibleBatchRecords -Batch $batch
                    $result.Count | Should -Be 1
                    $result[0]    | Should -Be $good
                }
                finally { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue }
            }
        }

        It 'skips extensionless files when -RequireExtension is set' {
            InModuleScope MediaProcessing {
                $tmpNoExt  = Join-Path $env:TEMP ([System.IO.Path]::GetRandomFileName().Replace('.',''))
                $tmpWithExt = [System.IO.Path]::GetTempFileName()
                [System.IO.File]::WriteAllText($tmpNoExt, '')
                try {
                    $noExt  = [PSCustomObject]@{ corrupt = $false; duplicate = $false; resolvedPath = $tmpNoExt }
                    $withExt = [PSCustomObject]@{ corrupt = $false; duplicate = $false; resolvedPath = $tmpWithExt }
                    $batch  = [PSCustomObject]@{ folders = @([PSCustomObject]@{ files = @($noExt, $withExt) }) }

                    $result = Get-EligibleBatchRecords -Batch $batch -RequireExtension
                    $result.Count | Should -Be 1
                    $result[0]    | Should -Be $withExt
                }
                finally {
                    Remove-Item -LiteralPath $tmpNoExt  -ErrorAction SilentlyContinue
                    Remove-Item -LiteralPath $tmpWithExt -ErrorAction SilentlyContinue
                }
            }
        }

        It 'handles null folder entries gracefully' {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{ folders = @($null, [PSCustomObject]@{ files = $null }) }
                $result = Get-EligibleBatchRecords -Batch $batch
                $result.Count | Should -Be 0
            }
        }

        It 'returns an ArrayList' {
            InModuleScope MediaProcessing {
                $batch  = [PSCustomObject]@{ folders = @() }
                $result = Get-EligibleBatchRecords -Batch $batch
                ($result -is [System.Collections.ArrayList]) | Should -Be $true
            }
        }
    }

    Describe 'Resolve-FileCollision' {
        BeforeAll {
            try {
            $__tempBase = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            $script:TmpDir = Join-Path $__tempBase ('rfc_test_' + [guid]::NewGuid())
            New-Item -Path $script:TmpDir -ItemType Directory -Force | Out-Null
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}

        AfterAll {
            Remove-Item -LiteralPath $script:TmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'returns original path when no collision exists' {
            InModuleScope MediaProcessing -Parameters @{ TmpDir = $script:TmpDir } {
                $result = Resolve-FileCollision -DestDir $TmpDir -FileName 'photo.jpg'
                $result | Should -Be (Join-Path $TmpDir 'photo.jpg')
            }
        }

        It 'appends default -1 suffix on first collision' {
            InModuleScope MediaProcessing -Parameters @{ TmpDir = $script:TmpDir } {
                [System.IO.File]::WriteAllText((Join-Path $TmpDir 'snap.jpg'), '')
                $result = Resolve-FileCollision -DestDir $TmpDir -FileName 'snap.jpg'
                $result | Should -Be (Join-Path $TmpDir 'snap-1.jpg')
            }
        }

        It 'increments suffix until non-colliding path found' {
            InModuleScope MediaProcessing -Parameters @{ TmpDir = $script:TmpDir } {
                [System.IO.File]::WriteAllText((Join-Path $TmpDir 'vid.mp4'), '')
                [System.IO.File]::WriteAllText((Join-Path $TmpDir 'vid-1.mp4'), '')
                $result = Resolve-FileCollision -DestDir $TmpDir -FileName 'vid.mp4'
                $result | Should -Be (Join-Path $TmpDir 'vid-2.mp4')
            }
        }

        It 'applies custom Format for zero-padded suffix' {
            InModuleScope MediaProcessing -Parameters @{ TmpDir = $script:TmpDir } {
                [System.IO.File]::WriteAllText((Join-Path $TmpDir 'img.jpg'), '')
                $result = Resolve-FileCollision -DestDir $TmpDir -FileName 'img.jpg' -Format '_{0:D3}'
                $result | Should -Be (Join-Path $TmpDir 'img_001.jpg')
            }
        }

        It 'handles extensionless files' {
            InModuleScope MediaProcessing -Parameters @{ TmpDir = $script:TmpDir } {
                [System.IO.File]::WriteAllText((Join-Path $TmpDir 'README'), '')
                $result = Resolve-FileCollision -DestDir $TmpDir -FileName 'README'
                $result | Should -Be (Join-Path $TmpDir 'README-1')
            }
        }
    }
}

Describe 'Get-GalleryProcessingStrategy' {
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'reuses existing temp allocation' {
        It 'returns reuse-existing-temp when ExistingTempAlloc is supplied and has TempPath' {
            $existing = [PSCustomObject]@{ Success = $true; TempPath = 'R:\tmp'; RamDiskCreated = $false }
            $files = [System.Collections.ArrayList]::new()
            InModuleScope MediaProcessing -Parameters @{ existing = $existing; files = $files } {
                param($existing, $files)
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' -ExistingTempAlloc $existing `
                    -DoConversion:$true -AllMainFiles $files -EstimatedProcessingBytes 1GB
                $result.Strategy | Should -Be 'reuse-existing-temp'
                $result.ForceInPlace | Should -BeFalse
                $result.TempPathOverride | Should -BeNullOrEmpty
            }
        }
    }

    Context 'user TempPath override' {
        It 'returns user-temp-override when TempPath is specified' {
            $files = [System.Collections.ArrayList]::new()
            InModuleScope MediaProcessing -Parameters @{ files = $files } {
                param($files)
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' -TempPath 'D:\MyTemp' `
                    -DoConversion:$true -AllMainFiles $files -EstimatedProcessingBytes 1GB
                $result.Strategy | Should -Be 'user-temp-override'
                $result.TempPathOverride | Should -Be 'D:\MyTemp'
                $result.ForceInPlace | Should -BeFalse
            }
        }
    }

    Context 'SSD source with conversion enabled → in-place' {
        It 'returns in-place for SSD source when conversion is enabled' {
            $files = [System.Collections.ArrayList]::new()
            foreach ($n in @('a.mov','b.mov','c.mov','d.mov','e.mov','f.mov','g.mov')) {
                [void]$files.Add([PSCustomObject]@{ originalFileName = $n })
            }
            InModuleScope MediaProcessing -Parameters @{ files = $files } {
                param($files)
                Mock Test-IsSSD { return $true }
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' `
                    -DoConversion:$true -AllMainFiles $files -EstimatedProcessingBytes 5GB
                $result.Strategy | Should -Be 'in-place'
                $result.ForceInPlace | Should -BeTrue
                $result.Reason | Should -Match 'SSD'
            }
        }
    }

    Context 'conversion disabled → in-place' {
        It 'returns in-place when DoConversion is false regardless of MOV share' {
            $files = [System.Collections.ArrayList]::new()
            foreach ($n in @('a.mov','b.mov','c.mov','d.mov','e.mov','f.mov','g.mov')) {
                [void]$files.Add([PSCustomObject]@{ originalFileName = $n })
            }
            InModuleScope MediaProcessing -Parameters @{ files = $files } {
                param($files)
                Mock Test-IsSSD { return $false }
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' `
                    -DoConversion:$false -AllMainFiles $files -EstimatedProcessingBytes 5GB
                $result.Strategy | Should -Be 'in-place'
                $result.ForceInPlace | Should -BeTrue
                $result.Reason | Should -Match 'conversion disabled'
            }
        }
    }

    Context 'HDD source low MOV share → in-place' {
        It 'returns in-place when MOV share is below 6%' {
            # 2 MOVs out of 100 files = 2% share
            $names = @('a.mov','b.mov') + (1..98 | ForEach-Object { "img$_.jpg" })
            $files = [System.Collections.ArrayList]::new()
            foreach ($n in $names) { [void]$files.Add([PSCustomObject]@{ originalFileName = $n }) }
            InModuleScope MediaProcessing -Parameters @{ files = $files } {
                param($files)
                Mock Test-IsSSD { return $false }
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' `
                    -DoConversion:$true -AllMainFiles $files -EstimatedProcessingBytes 1GB
                $result.Strategy | Should -Be 'in-place'
                $result.ForceInPlace | Should -BeTrue
                $result.MovShare | Should -BeLessThan 0.06
                $result.Reason | Should -Match 'threshold'
            }
        }
    }

    Context 'HDD source high MOV share with staging candidate' {
        It 'does not force in-place and records movShare ≥ 6% when MOV share is above threshold' {
            # 10 MOVs out of 100 = 10% share
            $names = (1..10 | ForEach-Object { "vid$_.mov" }) + (1..90 | ForEach-Object { "img$_.jpg" })
            $files = [System.Collections.ArrayList]::new()
            foreach ($n in $names) { [void]$files.Add([PSCustomObject]@{ originalFileName = $n }) }
            InModuleScope MediaProcessing -Parameters @{ files = $files } {
                param($files)
                Mock Test-IsSSD { return $false }
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' `
                    -DoConversion:$true -AllMainFiles $files -EstimatedProcessingBytes 1GB
                # Must NOT be forced in-place (even if no staging target found on this runner,
                # strategy is stage-to-fast-local or default — never in-place when share >= 6%).
                $result.ForceInPlace | Should -BeFalse
                $result.MovShare | Should -BeGreaterOrEqual 0.06
            }
        }
    }

    Context 'HDD source high MOV share, no staging target → default' {
        It 'returns default or stage-to-fast-local strategy when all drives report HDD' {
            $names = (1..10 | ForEach-Object { "vid$_.mov" }) + (1..90 | ForEach-Object { "img$_.jpg" })
            $files = [System.Collections.ArrayList]::new()
            foreach ($n in $names) { [void]$files.Add([PSCustomObject]@{ originalFileName = $n }) }
            InModuleScope MediaProcessing -Parameters @{ files = $files } {
                param($files)
                Mock Test-IsSSD { return $false }   # all drives report HDD
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' `
                    -DoConversion:$true -AllMainFiles $files -EstimatedProcessingBytes 1GB
                $result.Strategy | Should -BeIn @('default', 'stage-to-fast-local')
                $result.ForceInPlace | Should -BeFalse
            }
        }
    }

    Context 'MOV share counting' {
        It 'counts only .mov files (case-insensitive) correctly' {
            $names = @('a.MOV','b.Mov','c.mov','d.mp4','e.jpg','f.heic','g.mov')
            $files = [System.Collections.ArrayList]::new()
            foreach ($n in $names) { [void]$files.Add([PSCustomObject]@{ originalFileName = $n }) }
            InModuleScope MediaProcessing -Parameters @{ files = $files } {
                param($files)
                Mock Test-IsSSD { return $false }
                $result = Get-GalleryProcessingStrategy -SourcePath 'C:\photos' `
                    -DoConversion:$true -AllMainFiles $files -EstimatedProcessingBytes 512MB
                $result.TotalCount | Should -Be 7
                $result.MovCount | Should -Be 4
                $result.MovShare | Should -BeGreaterOrEqual 0.5
            }
        }
    }
}

Describe 'Allocate-OrchestratorTempWorkDir' {
    BeforeAll {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object {
            if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }
            (Resolve-Path -LiteralPath $_).Path
        }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force
    }

    Context 'outer RAM disk active — inner allocation must not create a new RAM disk' {
        It 'uses a local directory fallback when outer RAM disk has insufficient free space' {
            # Arrange: outer temp alloc simulates a RAM disk at R:\ that is too small for the section.
            # Get-AvailableSpace will return 0 (not enough space), forcing the inner fallback path.
            $outerAlloc = [PSCustomObject]@{
                Success        = $true
                TempPath       = 'R:\MediaConverterTemp'
                RamDiskCreated = $true
                DriveLetter    = 'R'
                InPlace        = $false
            }

            $callLog = [System.Collections.ArrayList]::new()

            InModuleScope MediaProcessing -Parameters @{ outerAlloc = $outerAlloc; callLog = $callLog } {
                param($outerAlloc, $callLog)

                # Simulate outer RAM disk having no free space so the inner fallback triggers.
                Mock Get-AvailableSpace { return 0L }

                # Capture what Get-ProcessingTempAllocation is called with.
                Mock Get-ProcessingTempAllocation {
                    param($RequiredBytes, $BaseTempPath, $AllowFallbackLocal, $ModelReserveBytes)
                    [void]$callLog.Add([PSCustomObject]@{ BaseTempPath = $BaseTempPath })
                    # Return a successful local-dir allocation (no RAM disk created).
                    return [PSCustomObject]@{
                        Success        = $true
                        TempPath       = $BaseTempPath
                        RamDiskCreated = $false
                        InPlace        = $false
                    }
                }

                $null = Allocate-OrchestratorTempWorkDir `
                    -OuterTempAlloc $outerAlloc `
                    -SourcePath 'C:\source\section' `
                    -RequiredBytes 500MB `
                    -SectionName 'posts'
            }

            # Assert: Get-ProcessingTempAllocation was called with a non-null BaseTempPath
            # (the local-disk fallback) so it cannot create or destroy a RAM disk.
            $callLog.Count | Should -BeGreaterThan 0
            $callLog[0].BaseTempPath | Should -Not -BeNullOrEmpty
            $callLog[0].BaseTempPath | Should -Not -BeLike 'R:\*'
        }

        It 'does not call Get-ProcessingTempAllocation when outer RAM disk has sufficient space' {
            $outerAlloc = [PSCustomObject]@{
                Success        = $true
                TempPath       = 'R:\MediaConverterTemp'
                RamDiskCreated = $true
                DriveLetter    = 'R'
                InPlace        = $false
            }

            $callLog = [System.Collections.ArrayList]::new()

            InModuleScope MediaProcessing -Parameters @{ outerAlloc = $outerAlloc; callLog = $callLog } {
                param($outerAlloc, $callLog)

                # Outer RAM disk has plenty of free space — TempWorkDir should be set from it.
                Mock Get-AvailableSpace { return 10GB }
                Mock New-Item { }

                Mock Get-ProcessingTempAllocation {
                    [void]$callLog.Add('called')
                    return [PSCustomObject]@{ Success = $false; TempPath = $null; RamDiskCreated = $false; InPlace = $true }
                }

                $result = Allocate-OrchestratorTempWorkDir `
                    -OuterTempAlloc $outerAlloc `
                    -SourcePath 'C:\source\section' `
                    -RequiredBytes 100MB `
                    -SectionName 'stories'
            }

            # Should have used the outer disk directly, not fallen through to inner allocation.
            $callLog.Count | Should -Be 0
        }

        It 'sets SrcOnRamDisk when source root matches outer RAM disk root' {
            $outerAlloc = [PSCustomObject]@{
                Success        = $true
                TempPath       = 'R:\MediaConverterTemp'
                RamDiskCreated = $true
                DriveLetter    = 'R'
                InPlace        = $false
            }

            InModuleScope MediaProcessing -Parameters @{ outerAlloc = $outerAlloc } {
                param($outerAlloc)

                Mock Get-AvailableSpace { return 0L }
                Mock Get-ProcessingTempAllocation {
                    return [PSCustomObject]@{ Success = $false; TempPath = $null; RamDiskCreated = $false; InPlace = $true }
                }

                $result = Allocate-OrchestratorTempWorkDir `
                    -OuterTempAlloc $outerAlloc `
                    -SourcePath 'R:\MediaConverterTemp\media\posts' `
                    -RequiredBytes 100MB `
                    -SectionName 'posts'

                $result.SrcOnRamDisk | Should -BeTrue
                $result.TempWorkDir  | Should -BeNullOrEmpty
            }
        }
    }
}


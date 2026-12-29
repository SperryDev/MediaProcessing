. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15

$__modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
Import-Module (Resolve-Path -LiteralPath $__modulePath).Path -Force
. "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"

. (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\GlobalSettings.ps1'))
. (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\Logging.ps1'))

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
# region ── local.invoke-media-processing.legacy-removed.tests.ps1 ──

Describe 'local.orchestrators.invoke-media-processing.legacy-removed' {
    Initialize-PesterTestHeader
    It "verifies the `Invoke-MediaProcessing` shim is removed and new public entrypoint is available" {
        $modulePath = Join-Path -Path $PSScriptRoot -ChildPath '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force

        (Get-Command -Name Invoke-MediaProcessing -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        (Get-Command -Name Repair-MediaFiles -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
    }
}

# endregion ── local.invoke-media-processing.legacy-removed.tests.ps1 ──

# region ── local.clean-media.exports.tests.ps1 ──

Describe 'local.orchestrators.repair-mediafiles.exports' {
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

    It 'exports Repair-MediaFiles as the sole public function' {
        (Get-Command -Name Repair-MediaFiles -Module MediaProcessing -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
    }

    It 'does not export Import-MediaFiles publicly' {
        (Get-Command -Name Import-MediaFiles -Module MediaProcessing -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
    }

    It 'does not export legacy compatibility wrappers' {
        (Get-Command -Name Repair-SnapchatMetadata -Module MediaProcessing -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
        (Get-Command -Name Clean-Media -Module MediaProcessing -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
    }
}

Describe 'local.orchestrators.repair-mediafiles.routing' {
    Initialize-PesterTestHeader

    It 'routes to Repair-GalleryMedia by default' {
        InModuleScope MediaProcessing {
            Mock Repair-GalleryMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Repair-MediaFiles -Perf -SourcePath $env:TEMP -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-GalleryMedia -Times 1
        }
    }

    It 'routes Import-MediaFiles to Repair-GalleryMedia by default' {
        InModuleScope MediaProcessing {
            Mock Repair-GalleryMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Import-MediaFiles -Perf -SourcePath $env:TEMP -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-GalleryMedia -Times 1
        }
    }

    It 'routes snapchat pipeline to Repair-SnapchatMedia' {
        InModuleScope MediaProcessing {
            Mock Repair-SnapchatMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Repair-MediaFiles -Perf -Pipeline snapchat -SourcePath $env:TEMP -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-SnapchatMedia -Times 1
        }
    }

    It 'routes instagram pipeline to Repair-InstagramMedia' {
        InModuleScope MediaProcessing {
            Mock Repair-InstagramMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Repair-MediaFiles -Perf -Pipeline instagram -SourcePath $env:TEMP -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-InstagramMedia -Times 1
        }
    }

    It 'routes tiktok pipeline to Repair-TikTokMedia' {
        InModuleScope MediaProcessing {
            Mock Repair-TikTokMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Repair-MediaFiles -Perf -Pipeline tiktok -SourcePath $env:TEMP -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-TikTokMedia -Times 1
        }
    }

    It 'defaults DestDir to MyDocuments when omitted' {
        InModuleScope MediaProcessing {
            Mock Repair-GalleryMedia {
                return [PSCustomObject]@{ Outcome = 'success' }
            }
            Repair-MediaFiles -Perf -SourcePath $env:TEMP
            Assert-MockCalled -CommandName Repair-GalleryMedia -Times 1 -ParameterFilter {
                $DestDir -eq (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'MediaProcessing')
            }
        }
    }

    It 'passes no GalleryName when Pipeline is gallery (main gallery run)' {
        InModuleScope MediaProcessing {
            Mock Repair-GalleryMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Repair-MediaFiles -Pipeline gallery -SourcePath $env:TEMP -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-GalleryMedia -Times 1 -ParameterFilter { [string]::IsNullOrWhiteSpace($GalleryName) }
        }
    }

    It 'passes leaf folder name as GalleryName when Pipeline is subgallery' {
        InModuleScope MediaProcessing {
            Mock Repair-GalleryMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Repair-MediaFiles -Pipeline subgallery -SourcePath 'C:\Exports\MyAlbum' -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-GalleryMedia -Times 1 -ParameterFilter { $GalleryName -eq 'MyAlbum' }
        }
    }

    It 'passes SourcePath to Repair-GalleryMedia for subgallery (gallery name inferred internally)' {
        InModuleScope MediaProcessing {
            Mock Repair-GalleryMedia { return [PSCustomObject]@{ Outcome = 'success' } }
            Repair-MediaFiles -Pipeline subgallery -SourcePath 'C:\Exports\MyAlbum' -DestDir $env:TEMP
            Assert-MockCalled -CommandName Repair-GalleryMedia -Times 1 -ParameterFilter { $SourcePath -eq 'C:\Exports\MyAlbum' }
        }
    }

    It 'includes Repair-MediaFiles.ps1 when resolving script files for step-based loading' {
        InModuleScope MediaProcessing {
            $scriptList = Get-MediaProcessingScriptSet -Step Repair
            $scriptList | Should -Contain 'Repair-MediaFiles.ps1'
        }
    }

    It 'does not accept SkipGeocoding parameter (removed from public API)' {
        $cmd = Get-Command -Name Repair-MediaFiles
        $cmd.Parameters.ContainsKey('SkipGeocoding') | Should -Be $false
    }

    It 'does not accept IsMain parameter (derived from Pipeline)' {
        $cmd = Get-Command -Name Repair-MediaFiles
        $cmd.Parameters.ContainsKey('IsMain') | Should -Be $false
    }

    It 'does not accept TempPath parameter (settings-driven)' {
        $cmd = Get-Command -Name Repair-MediaFiles
        $cmd.Parameters.ContainsKey('TempPath') | Should -Be $false
    }

    It 'does not accept VideoEncoderPreference parameter (settings-driven)' {
        $cmd = Get-Command -Name Repair-MediaFiles
        $cmd.Parameters.ContainsKey('VideoEncoderPreference') | Should -Be $false
    }

    It 'Import-MediaFiles does not accept SkipGeocoding parameter' {
        InModuleScope MediaProcessing {
            $cmd = Get-Command -Name Import-MediaFiles
            $cmd.Parameters.ContainsKey('SkipGeocoding') | Should -Be $false
        }
    }
}

Describe 'local.helpers.system.resolve-flat-destination-path' {
    Initialize-PesterTestHeader
    BeforeAll {
 try { $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }; . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
}
    It 'returns a unique path when the destination filename already exists' {
        $tmp = Join-Path $env:TEMP "resolve_flat_$(Get-Random)"
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $existing = Join-Path $tmp 'photo.jpg'
        New-Item -ItemType File -Path $existing -Force | Out-Null

        try {
            $resolved = Resolve-FlatDestinationPath -DestRoot $tmp -FileName 'photo.jpg'
            $resolved | Should -Not -BeNullOrEmpty
            $resolved | Should -Not -Be $existing
            (Test-Path -LiteralPath $resolved) | Should -BeFalse
            $resolved | Should -Match 'photo \(\d+\)\.jpg$'
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# endregion ── local.clean-media.exports.tests.ps1 ──

# region ── local.no-csv-usage.tests.ps1 ──

Describe 'local.helpers.system.no-csv-usage' {
    Initialize-PesterTestHeader
    It 'No active Import-Csv or Get-FileListCsv usages in source code' {
        $patterns = @('Import-Csv', 'Get-FileListCsv')
        $violations = [System.Collections.ArrayList]::new()

        # Only scan source folders (exclude tests, temp files, and examples)
        $scanPaths = @((Join-Path $PSScriptRoot '..\src'), (Join-Path $PSScriptRoot '..\scripts'))
        foreach ($scan in $scanPaths) {
            if (-not (Test-Path $scan)) { continue }
            Get-ChildItem -Path $scan -Include *.ps1, *.psm1 -Recurse | ForEach-Object {
                $path = $_.FullName
                $lines = Get-Content -LiteralPath $path -ErrorAction SilentlyContinue
                $inBlockComment = $false
                for ($i = 0; $i -lt $lines.Count; $i++) {
                    $line = $lines[$i]

                    # handle block comments (<# ... #>) — skip lines inside them
                    if ($line -match '<#') { $inBlockComment = $true }
                    if ($inBlockComment) { if ($line -match '#>') { $inBlockComment = $false }; continue }

                    foreach ($pat in $patterns) {
                        if ($line -match "\b$pat\b") {
                            # ignore single-line comments
                            if ($line -match '^\s*#') { continue }
                            $violations.Add([PSCustomObject]@{ File = $path; Line = $i + 1; Text = $line.Trim() }) | Out-Null
                        }
                    }
                }
            }
        }

        ($violations.Count) | Should -Be 0 -Because { "Found active CSV-related usages: $($violations | ForEach-Object { "`n$($_.File):$($_.Line) -> $($_.Text)" } -join '')" }
    }
}

# endregion ── local.no-csv-usage.tests.ps1 ──

# region ── local.install-media-processing.tests.ps1 ──

Describe 'local.helpers.system.install-media-processing' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 30) { throw 'Test exceeded 30s timeout' } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        $fixtureRoot = Join-Path $env:TEMP ('MediaProcessing_SourceFixture_{0}' -f [guid]::NewGuid())
        $fixtureSrc = Join-Path $fixtureRoot 'src'
        New-Item -Path $fixtureSrc -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $fixtureSrc 'MediaProcessing.psm1') -Value '# fixture module file for install tests' -Encoding UTF8
        $script:fixtureRoot = $fixtureRoot
        $tmp = Join-Path $env:TEMP ('MediaProcessing_Test_{0}' -f [guid]::NewGuid())
        if (Test-Path $tmp) { Remove-Item -Path $tmp -Recurse -Force }
        $script:dest = $tmp
        $script:src = $fixtureSrc
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Creates destination when missing' {
        $src = $script:src
        $dst = $script:dest
        $res = InModuleScope MediaProcessing -ArgumentList $src, $dst {
            param($sourcePath, $destinationPath)
            Mock -CommandName Get-ModelManifest -MockWith { $null }
            Install-MediaProcessing -SourcePath $sourcePath -DestinationPath $destinationPath -SkipDependencies -Force
        }
        $res.Success | Should -BeTrue
        Test-Path $script:dest | Should -BeTrue
        Test-Path (Join-Path $script:dest 'MediaProcessing.psm1') | Should -BeTrue
    }

    It 'Removes and reinstalls when Force' {
        New-Item -ItemType File -Path (Join-Path $script:dest 'marker.txt') -Force | Out-Null
        $src = $script:src
        $dst = $script:dest
        $res = InModuleScope MediaProcessing -ArgumentList $src, $dst {
            param($sourcePath, $destinationPath)
            Mock -CommandName Get-ModelManifest -MockWith { $null }
            Install-MediaProcessing -SourcePath $sourcePath -DestinationPath $destinationPath -Force
        }
        $res.Success | Should -BeTrue
        Test-Path (Join-Path $script:dest 'marker.txt') | Should -BeFalse
    }

    It 'Repair-MediaProcessing removes and reinstalls' {
        if (-not (Test-Path $script:dest)) { New-Item -ItemType Directory -Path $script:dest | Out-Null }
        New-Item -ItemType File -Path (Join-Path $script:dest 'todelete.txt') -Force | Out-Null
        $src = $script:src
        $dst = $script:dest
        $r = InModuleScope MediaProcessing -ArgumentList $src, $dst {
            param($sourcePath, $destinationPath)
            Mock -CommandName Get-ModelManifest -MockWith { $null }
            Repair-MediaProcessing -SourcePath $sourcePath -DestinationPath $destinationPath -Force
        }
        $r.Success | Should -BeTrue
        Test-Path (Join-Path $script:dest 'todelete.txt') | Should -BeFalse
    }

    It 'Reports missing optional and runtime dependencies when environment checks fail' {
        $src = $script:src
        $dst = $script:dest
        $res = InModuleScope MediaProcessing -ArgumentList $src, $dst {
            param($sourcePath, $destinationPath)
            Mock -CommandName Get-Command -ParameterFilter { $Name -in @('exiftool','ffmpeg','magick','vipsthumbnail','rawTherapee-cli','python','python3') } -MockWith { $null }
            Mock -CommandName Get-ModelManifest -MockWith { $null }
            Mock -CommandName Test-PythonAvailable -MockWith { $false }
            Mock -CommandName Test-SqliteAvailable -MockWith { $false }
            Mock -CommandName Test-LocalLlmAvailable -MockWith { $false }
            Mock -CommandName Test-OnnxRuntimeAvailable -MockWith { $false }
            Mock -CommandName Get-PreferredOnnxPackage -MockWith { 'Microsoft.ML.OnnxRuntime' }

            Install-MediaProcessing -SourcePath $sourcePath -DestinationPath $destinationPath -Force
        }

        $res.Success | Should -BeTrue
        $res.Details.MissingDependencies | Should -Contain 'exiftool'
        $res.Details.MissingDependencies | Should -Contain 'ffmpeg'
        $res.Details.MissingOptionalDependencies | Should -Contain 'ImageMagick (magick)'
        $res.Details.MissingOptionalDependencies | Should -Contain 'rawTherapee-cli'
        $res.Details.MissingRuntimePrerequisites | Should -Contain 'Python 3.10+'
        $res.Details.MissingRuntimePrerequisites | Should -Contain 'Microsoft.Data.Sqlite'
        $res.Details.MissingRuntimePrerequisites | Should -Contain 'LLamaSharp'
        $res.Details.MissingRuntimePrerequisites | Should -Contain 'Microsoft.ML.OnnxRuntime'
    }

    AfterAll {
        if ($script:dest -and (Test-Path $script:dest)) {
            Remove-Item -Path $script:dest -Recurse -Force
        }
        if ($script:fixtureRoot -and (Test-Path $script:fixtureRoot)) {
            Remove-Item -Path $script:fixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# endregion ── local.install-media-processing.tests.ps1 ──

# region ── local.runtime-dependency-helpers.tests.ps1 ──

Describe 'local.helpers.system.runtime-dependency-helpers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Test-PythonAvailable returns true for Python 3.11' {
        InModuleScope MediaProcessing {
            function global:python { param([Parameter(ValueFromRemainingArguments = $true)]$args) if ($args[0] -eq '--version') { 'Python 3.11.2' } else { '' } }
            Mock -CommandName Get-Command -ModuleName MediaProcessing -ParameterFilter { $Name -eq 'python' } -MockWith { [pscustomobject]@{ Source = 'python'; Name = 'python'; Path = 'python' } }
            Test-PythonAvailable | Should -BeTrue
        }
    }

    It 'Test-PythonAvailable returns false for Python 2.7' {
        InModuleScope MediaProcessing {
            function global:python { param([Parameter(ValueFromRemainingArguments = $true)]$args) if ($args[0] -eq '--version') { 'Python 2.7.18' } else { '' } }
            Mock -CommandName Get-Command -ModuleName MediaProcessing -ParameterFilter { $Name -eq 'python' } -MockWith { [pscustomobject]@{ Source = 'python'; Name = 'python'; Path = 'python' } }
            Test-PythonAvailable | Should -BeFalse
        }
    }

    It 'Test-SqliteAvailable returns a boolean value' {
        InModuleScope MediaProcessing {
            (Test-SqliteAvailable) | Should -BeOfType [bool]
        }
    }
}

# endregion ── local.runtime-dependency-helpers.tests.ps1 ──

# region ── local.convert-filesfromcsv.tests.ps1 ──

Describe 'local.steps.convert-mov-to-mp4.batch-processing' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')) -DisableNameChecking -Force
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Convert-MovToMp4: converts MOV entries from a batch JSON (mocked ffmpeg)' {
        $tmpBase = Join-Path $PSScriptRoot '..\temp\ConvertMovBatch_test'
        if (Test-Path $tmpBase) { Remove-Item -LiteralPath $tmpBase -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -Path $tmpBase -ItemType Directory -Force | Out-Null
        $mov = Join-Path $tmpBase 'a.mov'
        $jpg = Join-Path $tmpBase 'b.jpg'
        New-Item -Path $mov -ItemType File -Force | Out-Null
        New-Item -Path $jpg -ItemType File -Force | Out-Null

        $batch = [pscustomobject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToString('o')
            sourcePath    = $tmpBase
            description   = $null
            settings      = [pscustomobject]@{}
            logs          = [pscustomobject]@{ logFile = ''; errorJsonFile = '' }
            folders       = @(
                [pscustomobject]@{
                    relativePath   = '.'
                    mediaFileCount = 2
                    files          = @(
                        [pscustomobject]@{ id = [guid]::NewGuid().ToString(); folder = '.'; resolvedPath = $mov; fileType = 'video'; fileSizeInKb = 0; originalFileDate = (Get-Date); metaDate = $null; originalMeta = $null; updatedMeta = $null; status = 'pending'; corrupt = $false },
                        [pscustomobject]@{ id = [guid]::NewGuid().ToString(); folder = '.'; resolvedPath = $jpg; fileType = 'image'; fileSizeInKb = 0; originalFileDate = (Get-Date); metaDate = $null; originalMeta = $null; updatedMeta = $null; status = 'pending'; corrupt = $false }
                    )
                }
            )
        }
        $p = Join-Path $env:TEMP ('batch_{0}.json' -f ([guid]::NewGuid()))
        $batch | ConvertTo-Json -Depth 6 | Out-File -FilePath $p -Encoding UTF8 -Force

        # Provide deterministic temp folder and a mocked ffmpeg so conversion path succeeds without external tools
        $work = Join-Path $tmpBase 'work'
        New-Item -Path $work -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-Path $work 'convert') -ItemType Directory -Force | Out-Null
        Mock -CommandName New-ProcessingTempFolder -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Success = $true; TempPath = $work; RamDiskCreated = $false } }
        . "$PSScriptRoot/..\helpers/MockInvokeFFmpeg.ps1"
        & (Create-MockInvokeFFmpegScript -ModuleName 'MediaProcessing' -Available:$true)

        try {
            $res = Convert-MovToMp4 -Path $tmpBase -BatchJsonPath $p -DeleteOriginal:$false -ThrottleLimit 1
            # ensure some output returned; handling for possible batch path string
            $res | Should -Not -BeNullOrEmpty
            # converted count property may not be accessible if $res is just a string, that's fine
        }
        finally {
            Remove-Item -LiteralPath $tmpBase -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Convert-MovToMp4 throws when BatchJsonPath does not exist' {
        $tmpBase = Join-Path $PSScriptRoot '..\temp\ConvertMovThrows_test'
        if (-not (Test-Path $tmpBase)) { New-Item -Path $tmpBase -ItemType Directory -Force | Out-Null }
        { $null = Convert-MovToMp4 -BatchJsonPath (Join-Path $env:TEMP 'nonexistent.json') -Path $tmpBase 2>&1 } | Should -Throw
    }
}

# endregion ── local.convert-filesfromcsv.tests.ps1 ──

# region ── local.rename-filesfromcsv.tests.ps1 ──

Describe 'local.helpers.system.rename-filesfromcsv' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 20) { throw 'Test exceeded 20s timeout' } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Live Photo pairs' {
        It 'Should skip items that are part of Live Photo pairs' {
            $temp = Join-Path $PSScriptRoot '..\temp\temp-livepairs'
            if (Test-Path $temp) { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -ItemType Directory -Path $temp -Force | Out-Null

            $img = Join-Path $temp 'IMG_001.JPG'
            $mov = Join-Path $temp 'IMG_001.MOV'
            Set-Content -Path $img -Value 'i' -NoNewline
            Set-Content -Path $mov -Value 'v' -NoNewline

            $batch = Join-Path $env:TEMP 'rename_livepair_test.json'
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToString('o')
                sourcePath    = $temp
                description   = $null
                settings      = [PSCustomObject]@{}
                logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 2
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); folder = '.'; resolvedPath = $img; fileType = 'image'; fileSizeInKb = ([math]::Round((Get-Item $img).Length / 1KB)); originalFileDate = (Get-Item $img).LastWriteTime; metaDate = '2022-02-02T10:00:00'; originalMeta = @{ DateTimeOriginal = '2022-02-02 10:00:00'; CreateDate = '2022-02-02 10:00:00' }; updatedMeta = $null; status = 'pending' },
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); folder = '.'; resolvedPath = $mov; fileType = 'video'; fileSizeInKb = ([math]::Round((Get-Item $mov).Length / 1KB)); originalFileDate = (Get-Item $mov).LastWriteTime; metaDate = '2022-02-02T10:00:00'; originalMeta = @{ MediaCreateDate = '2022-02-02 10:00:00' }; updatedMeta = $null; status = 'pending' }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 6 | Out-File -FilePath $batch -Encoding UTF8 -Force

            # New API: call image and video renaming separately; both should skip Live Photo pair members
            $resImg = Rename-Photos -BatchJsonPath $batch -BasePath $temp -ImageSeqDigits 3
            $resVid = Rename-Videos -BatchJsonPath $batch -BasePath $temp -VideoSeqDigits 2
            $resImg.Renamed | Should -Be 0
            $resVid.Renamed | Should -Be 0
            $resImg.BatchJsonPath | Should -Be $batch
            $resVid.BatchJsonPath | Should -Be $batch

            Remove-Item $temp -Recurse -Force
            Remove-Item $batch -Force -ErrorAction SilentlyContinue
        }
    }

    Context 'Collisions' {
        It 'Should append suffix when target name exists' {
            $temp = Join-Path $PSScriptRoot '..\temp\temp-collisions'
            if (Test-Path $temp) { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }
            New-Item -ItemType Directory -Path $temp -Force | Out-Null

            $file1 = Join-Path $temp 'photoA.jpg'
            $file2 = Join-Path $temp 'photoB.jpg'
            Set-Content -Path $file1 -Value 'a' -NoNewline
            Set-Content -Path $file2 -Value 'b' -NoNewline

            $batch = Join-Path $env:TEMP ('rename_collision_test_{0}.json' -f [guid]::NewGuid())
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToString('o')
                sourcePath    = $temp
                settings      = [PSCustomObject]@{}
                logs          = [PSCustomObject]@{ logFile = ''; errorJsonFile = '' }
                folders       = @(
                    [PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 2
                        files          = @(
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photoA.jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 1; originalFileDate = (Get-Date).ToString('o'); metaDate = '2022-01-01T12:00:00'; originalMeta = @{ DateTimeOriginal = '2022-01-01 12:00:00'; CreateDate = '2022-01-01 12:00:00' }; updatedMeta = $null; steps = '' },
                            [PSCustomObject]@{ id = [guid]::NewGuid().ToString(); originalFileName = 'photoB.jpg'; originalFolder = $null; fileType = 'image'; fileSizeInKb = 1; originalFileDate = (Get-Date).ToString('o'); metaDate = '2022-01-01T12:00:00'; originalMeta = @{ DateTimeOriginal = '2022-01-01 12:00:00'; CreateDate = '2022-01-01 12:00:00' }; updatedMeta = $null; steps = '' }
                        )
                    }
                )
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batch -Encoding UTF8

            $res = Rename-Photos -BatchJsonPath $batch -BasePath $temp -ImageSeqDigits 3
            $res.Errors | Should -Be 0
            if ($res.Renamed -eq 0) {
                Remove-Item $temp -Recurse -Force
                Remove-Item -LiteralPath $batch -Force -ErrorAction SilentlyContinue
                throw 'Unexpected behavior: Rename-Photos produced no rename plan; collision naming behavior must be exercised in this test.'
            }
            $res.Renamed | Should -Be 2
            $res.BatchJsonPath | Should -Be $batch

            $updatedBatch = Get-Content -Raw -LiteralPath $batch | ConvertFrom-Json
            $updatedNames = @($updatedBatch.folders[0].files | Select-Object -ExpandProperty updatedFileName)
            $updatedNames.Count | Should -Be 2
            $updatedNames | Should -Contain 'IMG_2022-01-01_001.JPG'
            $updatedNames | Should -Contain 'IMG_2022-01-01_002.JPG'
            Remove-Item $temp -Recurse -Force
            Remove-Item -LiteralPath $batch -Force -ErrorAction SilentlyContinue
        }
    }
}

# endregion ── local.rename-filesfromcsv.tests.ps1 ──


# region ── local.global-settings.tests.ps1 ──

InModuleScope MediaProcessing {
    Describe 'local.helpers.system.global-settings' {
        Initialize-PesterTestHeader
        BeforeEach {
            if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
            else { $script:__TestStart = Get-Date }
            # Each test gets a fresh workspace-scoped temp dir under tests\temp
            $testsRoot = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')
            $testsTempRoot = Join-Path $testsRoot.Path 'temp'
            New-Item -Path $testsTempRoot -ItemType Directory -Force | Out-Null
            $script:__TestDir = Join-Path $testsTempRoot ('GlobalSettingsTest_' + [System.Guid]::NewGuid().ToString('N'))
            New-Item -Path $script:__TestDir -ItemType Directory -Force | Out-Null
            # Ensure logs directory exists for log file tests
            New-Item -Path (Join-Path $script:__TestDir 'logs') -ItemType Directory -Force | Out-Null
            # Reset global fallback so tests are independent
            $script:MediaProcessingGlobalLoggingFallback = $null
        }
        AfterEach {
            if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
            else {
                $start = $script:__TestStart -as [datetime]
                if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) {
                    throw 'Test exceeded 15s timeout'
                }
            }
            if (Test-Path -LiteralPath $script:__TestDir) {
                Remove-Item -LiteralPath $script:__TestDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        # -------------------------------------------------------------------------
        Context 'Read-GlobalSettings' {
            It 'returns a skeleton with all required top-level keys when file does not exist' {
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.PSObject.Properties.Name | Should -Contain 'schemaVersion'
                $s.PSObject.Properties.Name | Should -Contain 'logging'
                $s.PSObject.Properties.Name | Should -Contain 'gpsCache'
                $s.PSObject.Properties.Name | Should -Contain 'folders'
                $s.gpsCache.PSObject.Properties.Name | Should -Contain 'locationCache'
                $s.gpsCache.PSObject.Properties.Name | Should -Contain 'cityRegistry'
            }

            It 'returns a fresh skeleton when DestDir is empty' {
                $s = Read-GlobalSettings -DestDir ''
                $s | Should -Not -BeNullOrEmpty
                $s.PSObject.Properties.Name | Should -Contain 'schemaVersion'
            }

            It 'returns parsed settings when file exists and is valid' {
                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                New-Item -Path (Join-Path $script:__TestDir 'batches') -ItemType Directory -Force | Out-Null
                $skeleton = [PSCustomObject]@{
                    schemaVersion  = '1.0'
                    createdAt      = '2026-01-01T00:00:00Z'
                    lastModifiedAt = '2026-01-01T00:00:00Z'
                    logging        = [PSCustomObject]@{ consoleLevel = 'Warning'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
                    gpsCache       = [PSCustomObject]@{ locationCache = @(); cityRegistry = @() }
                    folders        = @()
                }
                $skeleton | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $settingsPath -Encoding UTF8
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.logging.consoleLevel | Should -Be 'Warning'
                $s.logging.fileLevel | Should -Be 'Error'
                $s.logging.fileEnabled | Should -Be $false
            }

            It 'returns a fresh skeleton and does not throw when file contains corrupt JSON' {
                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                New-Item -Path (Join-Path $script:__TestDir 'batches') -ItemType Directory -Force | Out-Null
                '{ this is not valid json !!!' | Set-Content -LiteralPath $settingsPath -Encoding UTF8
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s | Should -Not -BeNullOrEmpty
                $s.PSObject.Properties.Name | Should -Contain 'schemaVersion'
            }

            It 'backs up corrupt JSON to a .bak file' {
                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                New-Item -Path (Join-Path $script:__TestDir 'batches') -ItemType Directory -Force | Out-Null
                '{ bad json' | Set-Content -LiteralPath $settingsPath -Encoding UTF8
                Read-GlobalSettings -DestDir $script:__TestDir | Out-Null
                $bakPath = $settingsPath + '.bak'
                Test-Path -LiteralPath $bakPath | Should -Be $true
            }

            It 'adds missing sections when loading an older settings file' {
                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                New-Item -Path (Join-Path $script:__TestDir 'batches') -ItemType Directory -Force | Out-Null
                # File with no gpsCache or folders
                '{"schemaVersion":"1.0","createdAt":"2025-01-01T00:00:00Z","lastModifiedAt":"2025-01-01T00:00:00Z","logging":{"consoleLevel":"Info","fileLevel":"Debug","fileEnabled":true,"filePath":null}}' |
                Set-Content -LiteralPath $settingsPath -Encoding UTF8
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.PSObject.Properties.Name | Should -Contain 'gpsCache'
                $s.PSObject.Properties.Name | Should -Contain 'folders'
            }

            It 'normalizes model settings under ai.models for schema 1.0' {
                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                New-Item -Path (Join-Path $script:__TestDir 'batches') -ItemType Directory -Force | Out-Null
                '{"schemaVersion":"1.0","generatedAt":"2026-01-01T00:00:00Z","lastModifiedAt":"2026-01-01T00:00:00Z","processing":{"buildSidecar":true,"outputLayout":"PhotoPrism"}}' |
                Set-Content -LiteralPath $settingsPath -Encoding UTF8

                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.processing.PSObject.Properties.Name | Should -Contain 'nsfwDetector'
                $s.processing.PSObject.Properties.Name | Should -Contain 'artClassification'
                $s.processing.nsfwDetector.enabled | Should -Be $true
            }
        }

        # -------------------------------------------------------------------------
        Context 'Write-GlobalSettings' {
            It 'creates the settings file at the expected path' {
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $result = Write-GlobalSettings -DestDir $script:__TestDir -Settings $s
                $result | Should -Be $true
                $expectedPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                Test-Path -LiteralPath $expectedPath | Should -Be $true
            }

            It 'updates lastModifiedAt on every call' {
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.lastModifiedAt = '2000-01-01T00:00:00Z'
                Write-GlobalSettings -DestDir $script:__TestDir -Settings $s | Out-Null
                $s2 = Read-GlobalSettings -DestDir $script:__TestDir
                $s2.lastModifiedAt | Should -Not -Be '2000-01-01T00:00:00Z'
            }

            It 'produces valid JSON that can be re-read' {
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.logging.consoleLevel = 'Error'
                Write-GlobalSettings -DestDir $script:__TestDir -Settings $s | Out-Null
                $s2 = Read-GlobalSettings -DestDir $script:__TestDir
                $s2.logging.consoleLevel | Should -Be 'Error'
            }

            It 'does not emit a logs block in the global batch' {
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.pipelines = @([PSCustomObject]@{ pipeline = 'TestPipeline'; folderPath = 'test'; batchIndexPath = 'batches/test.json'; lastRunAt = '2026-01-01T00:00:00Z'; mediaPath = 'media/test'; stats = [PSCustomObject]@{} })
                $s.folders = @($s.pipelines[0])
                Write-GlobalSettings -DestDir $script:__TestDir -Settings $s | Out-Null

                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                $json = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
                $json.PSObject.Properties.Name | Should -Not -Contain 'logs'
                $json.PSObject.Properties.Name | Should -Contain 'pipelines'
                $json.pipelines.Count | Should -Be 1
            }

            It 'returns false without throwing when DestDir is empty' {
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $result = Write-GlobalSettings -DestDir '' -Settings $s
                $result | Should -Be $false
            }

            It 'does not leave a .tmp file behind on success' {
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                Write-GlobalSettings -DestDir $script:__TestDir -Settings $s | Out-Null
                $tmpPath = (Join-Path $script:__TestDir 'batches\Global-Batch.json') + '.tmp'
                Test-Path -LiteralPath $tmpPath | Should -Be $false
            }
        }

        # -------------------------------------------------------------------------
        Context 'Initialize-DestDir' {
            It 'creates the pipeline subdir under DestDir/source' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                Test-Path -LiteralPath (Join-Path $script:__TestDir 'source\library') | Should -Be $true
            }

            It 'copies prerequisite manifests into DestDir when initializing the destination' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                Test-Path -LiteralPath (Join-Path $script:__TestDir 'requirements.txt') | Should -Be $true
                Test-Path -LiteralPath (Join-Path $script:__TestDir 'nuget-packages.json') | Should -Be $true
            }

            It "maps Clean-Media to 'library' subdir" {
                $ctx = Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media'
                $ctx.EffectivePath | Should -BeLike '*library*'
            }

            It "maps Repair-SnapchatMetadata to 'snapchat' subdir" {
                $ctx = Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMetadata'
                $ctx.EffectivePath | Should -BeLike '*snapchat*'
            }

            It "maps Repair-GalleryMedia to 'library' subdir" {
                $ctx = Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-GalleryMedia'
                $ctx.EffectivePath | Should -BeLike '*library*'
            }

            It "maps Repair-SnapchatMedia to 'snapchat' subdir" {
                $ctx = Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia'
                $ctx.EffectivePath | Should -BeLike '*snapchat*'
            }

            It 'uses a slug for unknown pipeline names' {
                $ctx = Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'My-New-Pipeline'
                $ctx.EffectivePath | Should -BeLike '*my-new-pipeline*'
            }

            It 'returns EffectivePath pointing to the created subdir' {
                $ctx = Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media'
                Test-Path -LiteralPath $ctx.EffectivePath | Should -Be $true
            }

            It 'creates a folders entry for the pipeline' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                @($s.folders).Count | Should -BeGreaterOrEqual 1
                (@($s.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' }).Count | Should -Be 1
            }

            It 'is idempotent — calling twice does not create duplicate folders entries' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                (@($s.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' }).Count | Should -Be 1
            }

            It 'preserves createdAt on second call' {
                $ctx1 = Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media'
                $s1 = Read-GlobalSettings -DestDir $script:__TestDir
                $createdAt1 = (@($s1.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' })[0].createdAt
                Start-Sleep -Milliseconds 50
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                $s2 = Read-GlobalSettings -DestDir $script:__TestDir
                $createdAt2 = (@($s2.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' })[0].createdAt
                $createdAt2 | Should -Be $createdAt1
            }

            It 'seeds Initialize-GeoCaches with global GPS cache entries' {
                # Pre-populate the settings file with a GPS entry
                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $entry = [PSCustomObject]@{
                    Lat = 40.7128; Lon = -74.006; City = 'New York'; State = 'New York'
                    Country = 'United States'; CountryCode = 'US'; DisplayName = 'NY'
                }
                $s.gpsCache | Add-Member -NotePropertyName 'locationCache' -NotePropertyValue @($entry) -Force
                Write-GlobalSettings -DestDir $script:__TestDir -Settings $s | Out-Null

                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null

                # GeoCache should now contain the seeded entry
                $script:GeoCache.Count | Should -BeGreaterOrEqual 1
                ($script:GeoCache | Where-Object { $_.City -eq 'New York' }).Count | Should -Be 1
            }

            It 'sets the global logging fallback from settings' {
                $settingsPath = Join-Path $script:__TestDir 'batches\Global-Batch.json'
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $s.logging.consoleLevel = 'Silent'
                Write-GlobalSettings -DestDir $script:__TestDir -Settings $s | Out-Null

                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null

                $script:MediaProcessingGlobalLoggingFallback | Should -Not -BeNullOrEmpty
                $script:MediaProcessingGlobalLoggingFallback.consoleLevel | Should -Be 'Silent'
            }

            It 'returns null EffectivePath when DestDir is empty' {
                $ctx = Initialize-DestDir -DestDir '' -Pipeline 'Clean-Media'
                $ctx.EffectivePath | Should -BeNullOrEmpty
            }

            It 'creates DestDir when it does not exist but its parent does' {
                $newDir = Join-Path $script:__TestDir ('AutoCreate_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
                Initialize-DestDir -DestDir $newDir -Pipeline 'Clean-Media' | Out-Null
                Test-Path -LiteralPath $newDir | Should -Be $true
            }

            It 'throws when DestDir and its parent do not exist' {
                $missingParent = Join-Path $script:__TestDir ('Ghost_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
                $missingDir = Join-Path $missingParent 'sub'
                { $null = Initialize-DestDir -DestDir $missingDir -Pipeline 'Clean-Media' 2>&1 } | Should -Throw
            }

            It 'returns the shared pipeline destination roots for Repair-SnapchatMedia' {
                $roots = script:Get-PipelineDestRoots -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia'
                $roots | Should -Not -BeNullOrEmpty
                $roots.MediaRoot | Should -Match 'snapchat$'
                $roots.SourceRoot | Should -Match 'source\\snapchat$'
                $roots.BatchesRoot | Should -Be (Join-Path $script:__TestDir 'batches')
                $roots.LogsRoot | Should -Be (Join-Path $script:__TestDir 'logs')
                Test-Path -LiteralPath $roots.LogsRoot | Should -Be $true
                Test-Path -LiteralPath $roots.BatchesRoot | Should -Be $true
            }

            It 'returns the shared pipeline destination roots for Repair-GalleryMedia' {
                $roots = script:Get-PipelineDestRoots -DestDir $script:__TestDir -Pipeline 'Repair-GalleryMedia'
                $roots | Should -Not -BeNullOrEmpty
                $roots.MediaRoot | Should -Match 'library$'
                $roots.SourceRoot | Should -Match 'source\\library$'
                $roots.BatchesRoot | Should -Be (Join-Path $script:__TestDir 'batches')
                $roots.LogsRoot | Should -Be (Join-Path $script:__TestDir 'logs')
                Test-Path -LiteralPath $roots.LogsRoot | Should -Be $true
                Test-Path -LiteralPath $roots.BatchesRoot | Should -Be $true
            }

            It 'returns a canonical batch path under dest/batches for a pipeline' {
                $batchPath = script:Get-PipelineBatchFilePath -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia'
                $batchPath | Should -Be (Join-Path $script:__TestDir 'batches\snapchat\Repair-SnapchatMedia-1.json')
            }

            It 'returns a canonical pipeline batch path even when the file is not yet created' {
                $batchPath = script:Get-OrCreate-PipelineBatchFilePath -SourceFolder $script:__TestDir -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia'
                $batchPath | Should -Be (Join-Path $script:__TestDir 'batches\snapchat\Repair-SnapchatMedia-1.json')
                Test-Path -LiteralPath (Split-Path -Path $batchPath -Parent) | Should -Be $true
                Test-Path -LiteralPath $batchPath | Should -Be $false
            }

            It 'increments the numbered pipeline batch filename for new runs' {
                $sourceFolder = Join-Path $script:__TestDir 'source-run-1'
                New-Item -ItemType Directory -Path $sourceFolder -Force | Out-Null
                New-Item -ItemType File -Path (Join-Path $sourceFolder 'a.jpg') -Force | Out-Null

                $firstBatchPath = script:Get-OrCreate-PipelineBatchFilePath -SourceFolder $sourceFolder -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia' -CreateIfMissing:$true
                $firstBatchPath | Should -Be (Join-Path $script:__TestDir 'batches\snapchat\Repair-SnapchatMedia-1.json')
                Test-Path -LiteralPath $firstBatchPath | Should -Be $true

                $secondBatchPath = script:Get-OrCreate-PipelineBatchFilePath -SourceFolder $sourceFolder -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia' -CreateIfMissing:$true
                $secondBatchPath | Should -Be (Join-Path $script:__TestDir 'batches\snapchat\Repair-SnapchatMedia-2.json')
                Test-Path -LiteralPath $secondBatchPath | Should -Be $true
            }

            It 'creates a pipeline batch from an existing source batch when requested' {
                $sourceFolder = Join-Path $script:__TestDir 'source-batch'
                New-Item -Path $sourceFolder -ItemType Directory -Force | Out-Null
                $sourceBatch = Join-Path $sourceFolder 'MediaProcessing-Batch.json'
                [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    sourcePath    = $sourceFolder
                    folders       = @()
                } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $sourceBatch -Encoding UTF8

                $batchPath = script:Get-OrCreate-PipelineBatchFilePath -SourceFolder $sourceFolder -DestDir $script:__TestDir -Pipeline 'Clean-Media' -CreateIfMissing:$true
                $batchPath | Should -Be (Join-Path $script:__TestDir 'batches\library\Clean-Media-1.json')
                Test-Path -LiteralPath $batchPath | Should -Be $true
                (Get-Content -Raw -LiteralPath $batchPath | ConvertFrom-Json).sourcePath | Should -Be $sourceFolder
            }

            It 'returns a timestamped log path under dest/logs for a pipeline' {
                $logPath = script:Get-PipelineLogFilePath -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia'
                $logPath | Should -Match '\\logs\\Repair-SnapchatMedia-\d{4}-\d{2}-\d{2}_\d{2}-\d{2}\.txt$'
                Test-Path -LiteralPath (Split-Path -Path $logPath -Parent) | Should -Be $true
            }

            It 'writes logFileEnabled and errorJsonEnabled to the global batch file' {
                $settings = script:New-GlobalSettingsSkeleton
                $settings.logging.logFileEnabled = $true
                $settings.logging.errorJsonEnabled = $true

                $result = script:Write-GlobalBatch -DestDir $script:__TestDir -Settings $settings
                $result | Should -Be $true

                $globalBatchPath = script:Get-GlobalSettingsPath -DestDir $script:__TestDir
                Test-Path -LiteralPath $globalBatchPath | Should -Be $true

                $globalBatch = Read-BatchJson -Path $globalBatchPath
                $globalBatch.logging.logFileEnabled | Should -Be $true
                $globalBatch.logging.errorJsonEnabled | Should -Be $true
                $globalBatch.logging.fileEnabled | Should -Be $true
                $globalBatch.logging.errorEnabled | Should -Be $true
            }

            It 'exports Repair-GalleryMedia with a GalleryName parameter' {
                $params = (Get-Command -Name Repair-GalleryMedia).Parameters
                $params.ContainsKey('GalleryName') | Should -Be $true
            }

            It 'does not export Repair-GalleryMedia with IsMain or IsSubGallery (replaced by GalleryName)' {
                $params = (Get-Command -Name Repair-GalleryMedia).Parameters
                $params.ContainsKey('IsMain') | Should -Be $false
                $params.ContainsKey('IsSubGallery') | Should -Be $false
            }

            It 'creates the shared source root under dest/source for a pipeline' {
                $sourceRoot = script:Get-PipelineSourceRoot -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMedia'
                $sourceRoot | Should -Match 'source\\snapchat$'
                Test-Path -LiteralPath $sourceRoot | Should -Be $true
            }
        }

        # -------------------------------------------------------------------------
        Context 'Complete-DestDir' {
            It 'writes stats to the matching folders entry' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' -Stats @{
                    totalFiles = 100; processedFiles = 98; skippedFiles = 1
                    errorFiles = 1; durationSeconds = 42.5
                }
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $entry = @($s.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' }
                $entry | Should -Not -BeNullOrEmpty
                $entry[0].stats.totalFiles | Should -Be 100
                $entry[0].stats.durationSeconds | Should -Be 42.5
            }

            It 'updates lastRunAt' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                $s1 = Read-GlobalSettings -DestDir $script:__TestDir
                $lastRun1 = (@($s1.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' })[0].lastRunAt
                Start-Sleep -Milliseconds 50
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' -Stats @{ totalFiles = 5 }
                $s2 = Read-GlobalSettings -DestDir $script:__TestDir
                $lastRun2 = (@($s2.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' })[0].lastRunAt
                $lastRun2 | Should -Not -Be $lastRun1
            }

            It 'stores pipeline-specific extra stat keys verbatim' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMetadata' | Out-Null
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-SnapchatMetadata' -Stats @{
                    totalFiles = 50; processedFiles = 50; skippedFiles = 0
                    errorFiles = 0; durationSeconds = 10.0; gpsEmbedded = 33
                }
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $entry = (@($s.folders) | Where-Object { $_.pipeline -eq 'Repair-SnapchatMetadata' })[0]
                $entry.stats.gpsEmbedded | Should -Be 33
            }

            It 'stores main gallery batch metadata when _isMain is supplied' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-GalleryMedia' | Out-Null
                $batchPath = Join-Path $script:__TestDir 'batches\library\Repair-GalleryMedia-1.json'
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-GalleryMedia' -Stats @{
                    totalFiles = 1; processedFiles = 1; skippedFiles = 0
                    errorFiles = 0; durationSeconds = 1.0
                    _isMain = $true
                    _mainGalleryBatchPath = $batchPath
                }
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $entry = (@($s.folders) | Where-Object { $_.pipeline -eq 'Repair-GalleryMedia' })[0]
                $entry.isMain | Should -Be $true
                $entry.mainGalleryBatchPath | Should -Be ($batchPath -replace '\\', '/')
            }

            It 'stores galleryName metadata when _galleryName is supplied' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-GalleryMedia' | Out-Null
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Repair-GalleryMedia' -Stats @{
                    totalFiles = 1; processedFiles = 1; skippedFiles = 0
                    errorFiles = 0; durationSeconds = 1.0
                    _galleryName = 'imported-gallery'
                }
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $entry = (@($s.folders) | Where-Object { $_.pipeline -eq 'Repair-GalleryMedia' })[0]
                $entry.galleryName | Should -Be 'imported-gallery'
            }

            It 'exports GPS cache entries into global gpsCache' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                # Seed the in-memory GeoCache with a fake entry
                $fakeEntry = [PSCustomObject]@{
                    Lat = 51.5074; Lon = -0.1278; City = 'London'; State = 'England'
                    Country = 'UK'; CountryCode = 'GB'; DisplayName = 'London, UK'
                }
                $script:GeoCache = [System.Collections.ArrayList]@($fakeEntry)

                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' -Stats @{ totalFiles = 1 }

                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $lcEntries = @($s.gpsCache.locationCache)
                ($lcEntries | Where-Object { $_.City -eq 'London' }).Count | Should -Be 1
            }

            It 'is a no-op when DestDir is empty' {
                { Complete-DestDir -DestDir '' -Pipeline 'Clean-Media' -Stats @{ totalFiles = 1 } } | Should -Not -Throw
            }

            It 'creates the DestDir error_reports root and writes error report files there' -Tag 'ErrorReportRoot' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                $settings = Read-GlobalSettings -DestDir $script:__TestDir
                $outputRoot = [string]$settings.logging.errorJsonPath
                $outputRoot | Should -Not -BeNullOrEmpty
                if (Test-Path -LiteralPath $outputRoot) { Remove-Item -LiteralPath $outputRoot -Recurse -Force }

                $handle     = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Clean-Media' -ContextLabel 'run'
                Add-ErrorReportEntry -ErrorReportHandle $handle -Severity 'Hard' `
                    -StepNumber 1 -StepDescription 'test' -ErrorDescription 'Test failure'
                $reportPath = Complete-ErrorReport -ErrorReportHandle $handle

                $reportPath | Should -Not -BeNullOrEmpty
                (Test-Path -LiteralPath $reportPath) | Should -BeTrue
                $reportPath | Should -Match 'error_reports'

                $json = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
                $json.hardErrorCount | Should -Be 1
                $json.pipeline       | Should -Be 'Clean-Media'
                $json.schemaVersion  | Should -Be '2.0'
            }

            It 'updates batchIndexPath when _batchIndexPath is passed in Stats' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                $relPath = 'library/MediaProcessing-Batch_abc123.json'
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' -Stats @{
                    totalFiles = 0; _batchIndexPath = $relPath
                }
                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $entry = (@($s.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' })[0]
                $entry.batchIndexPath | Should -Be $relPath
            }

            It 'appends errorReports when _errorReportPaths is passed in Stats' {
                Initialize-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' | Out-Null
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' -Stats @{
                    totalFiles        = 1
                    _errorReportPaths = @('library/errors/ErrorReport-clean-media-a.json', 'library/errors/ErrorReport-clean-media-b.json')
                }
                Complete-DestDir -DestDir $script:__TestDir -Pipeline 'Clean-Media' -Stats @{
                    totalFiles        = 1
                    _errorReportPaths = @('library/errors/ErrorReport-clean-media-c.json')
                }

                $s = Read-GlobalSettings -DestDir $script:__TestDir
                $entry = (@($s.folders) | Where-Object { $_.pipeline -eq 'Clean-Media' })[0]
                @($entry.errorReports).Count | Should -Be 3
                $entry.errorReports[0] | Should -Be 'library/errors/ErrorReport-clean-media-a.json'
                $entry.errorReports[2] | Should -Be 'library/errors/ErrorReport-clean-media-c.json'
            }
        }

        # -------------------------------------------------------------------------
        Context 'Initialize-GeoCaches -Append' {
            It 'appends entries without resetting existing cache state' {
                $batch1 = [PSCustomObject]@{
                    locationCache = @(
                        [PSCustomObject]@{ Lat = 40.7128; Lon = -74.006; City = 'New York'; State = 'NY'; Country = 'US'; DisplayName = 'NY' }
                    )
                    cityRegistry  = @()
                }
                Initialize-GeoCaches -BatchObject $batch1
                $countAfterFirst = $script:GeoCache.Count

                $batch2 = [PSCustomObject]@{
                    locationCache = @(
                        [PSCustomObject]@{ Lat = 51.5074; Lon = -0.1278; City = 'London'; State = 'England'; Country = 'UK'; DisplayName = 'London' }
                    )
                    cityRegistry  = @()
                }
                Initialize-GeoCaches -BatchObject $batch2 -Append

                $script:GeoCache.Count | Should -Be ($countAfterFirst + 1)
                ($script:GeoCache | Where-Object { $_.City -eq 'New York' }).Count | Should -Be 1
                ($script:GeoCache | Where-Object { $_.City -eq 'London' }).Count | Should -Be 1
            }

            It 'resets cache state when Append is not specified' {
                $batch1 = [PSCustomObject]@{
                    locationCache = @(
                        [PSCustomObject]@{ Lat = 40.7128; Lon = -74.006; City = 'New York'; State = 'NY'; Country = 'US'; DisplayName = 'NY' }
                    )
                    cityRegistry  = @()
                }
                Initialize-GeoCaches -BatchObject $batch1
                Initialize-GeoCaches -BatchObject $null  # no Append — full reset
                $script:GeoCache.Count | Should -Be 0
            }
        }

        # -------------------------------------------------------------------------
        Context 'Resolve-LoggingConfigFromBatch with global fallback' {
            It 'applies global settings logging when no batch JSON is provided' {
                $script:MediaProcessingGlobalLoggingFallback = [PSCustomObject]@{
                    consoleLevel = 'Warning'
                    fileLevel    = 'Error'
                    fileEnabled  = $false
                    filePath     = $null
                }
                $cfg = Resolve-LoggingConfigFromBatch -BatchJsonPath '' -BasePath $script:__TestDir
                $cfg.consoleLevel | Should -Be 'Warning'
                $cfg.fileLevel | Should -Be 'Error'
                $cfg.fileEnabled | Should -Be $false
            }

            It 'batch JSON logging takes precedence over global settings fallback' {
                $script:MediaProcessingGlobalLoggingFallback = [PSCustomObject]@{
                    consoleLevel = 'Silent'
                    fileLevel    = 'Silent'
                    fileEnabled  = $false
                    filePath     = $null
                }
                # Write a batch JSON with different logging config
                $batchDir = Join-Path $script:__TestDir 'lib'
                New-Item -Path $batchDir -ItemType Directory -Force | Out-Null
                $batchPath = Join-Path $batchDir 'test-batch.json'
                $fakeBatch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    sourcePath    = $batchDir
                    logging       = [PSCustomObject]@{
                        consoleLevel = 'Debug'
                        fileLevel    = 'Info'
                        fileEnabled  = $true
                        filePath     = $null
                    }
                    folders       = @()
                }
                $fakeBatch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

                $cfg = Resolve-LoggingConfigFromBatch -BatchJsonPath $batchPath -BasePath $batchDir
                $cfg.consoleLevel | Should -Be 'Debug'
                $cfg.fileLevel | Should -Be 'Info'
            }

            It 'does not apply global fallback when it is null' {
                $script:MediaProcessingGlobalLoggingFallback = $null
                $cfg = Resolve-LoggingConfigFromBatch -BatchJsonPath '' -BasePath $script:__TestDir
                # Should return module defaults (Info / Debug)
                $cfg.consoleLevel | Should -Be 'Info'
                $cfg.fileLevel | Should -Be 'Debug'
            }
        }

        # -------------------------------------------------------------------------
        Context 'Batch error report references via Complete-ErrorReport' {
            It 'Writes logs.errorJsonFile into batch JSON and removes legacy errorReports' {
                $batchPath = Join-Path $script:__TestDir 'MediaProcessing-Batch.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    sourcePath    = $script:__TestDir
                    folders       = @()
                }
                Write-BatchJson -BatchObject $batch -Path $batchPath | Out-Null

                $outRoot = Join-Path $script:__TestDir 'error_reports_batchref'
                $h = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'Clean-Media' -ContextLabel 'run'
                Set-ErrorReportBatchPath -ErrorReportHandle $h -BatchJsonPath $batchPath
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' -ErrorDescription 'err'
                Complete-ErrorReport -ErrorReportHandle $h | Out-Null

                $reloaded = Read-BatchJson -Path $batchPath -IncludeCorrupt -IncludeDuplicates
                $reloaded.PSObject.Properties.Name | Should -Not -Contain 'errorReports'
                $reloaded.logs.errorJsonFile | Should -Match 'ErrorReport-'
            }

            It 'Overwrites logs.errorJsonFile across multiple Complete-ErrorReport calls' {
                $batchPath = Join-Path $script:__TestDir 'MediaProcessing-Batch2.json'
                $batch = [PSCustomObject]@{
                    schemaVersion = '2.0'
                    generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                    sourcePath    = $script:__TestDir
                    folders       = @()
                }
                Write-BatchJson -BatchObject $batch -Path $batchPath | Out-Null

                $outRoot = Join-Path $script:__TestDir 'error_reports_batchref2'
                $h1 = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'Clean-Media' -ContextLabel 'run1'
                Set-ErrorReportBatchPath -ErrorReportHandle $h1 -BatchJsonPath $batchPath
                Add-ErrorReportEntry -ErrorReportHandle $h1 -Severity 'Hard' -ErrorDescription 'err1'
                Complete-ErrorReport -ErrorReportHandle $h1 | Out-Null

                Start-Sleep -Milliseconds 10

                $h2 = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'Clean-Media' -ContextLabel 'run2'
                Set-ErrorReportBatchPath -ErrorReportHandle $h2 -BatchJsonPath $batchPath
                Add-ErrorReportEntry -ErrorReportHandle $h2 -Severity 'Hard' -ErrorDescription 'err2'
                Complete-ErrorReport -ErrorReportHandle $h2 | Out-Null

                $reloaded = Read-BatchJson -Path $batchPath -IncludeCorrupt -IncludeDuplicates
                $reloaded.PSObject.Properties.Name | Should -Not -Contain 'errorReports'
                $reloaded.logs.errorJsonFile | Should -Match 'run2\.json$'
            }
        }

        # -------------------------------------------------------------------------
        Context 'Initialize-ErrorReport' {
            It 'does not throw and returns a handle with FilePath' {
                $outRoot = Join-Path $script:__TestDir 'er_init_test'
                $handle = Initialize-ErrorReport -OutputRoot $outRoot -Pipeline 'Clean-Media' -ContextLabel 'run'
                $handle | Should -Not -BeNullOrEmpty
                $handle.FilePath | Should -Not -BeNullOrEmpty
                Complete-ErrorReport -ErrorReportHandle $handle | Out-Null
            }
        }

        # -------------------------------------------------------------------------
        Context 'Add-ErrorReportEntry' {
            It 'adds a hard entry with a plain string ErrorDescription' {
                $outputRoot = Join-Path $script:__TestDir 'er_add_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Test' -ContextLabel 'run'
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' -ErrorDescription 'something went wrong'
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $json.hardErrorCount | Should -Be 1
                $json.pipeline       | Should -Be 'Test'
                $json.hardErrors[0].errorDescription | Should -Be 'something went wrong'
            }

            It 'populates errorDescription from an Exception object' {
                $outputRoot = Join-Path $script:__TestDir 'er_exc_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Test' -ContextLabel 'run'
                $ex = [System.Exception]::new('disk full')
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' -ErrorObject $ex
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $json.hardErrors[0].errorDescription | Should -Be 'disk full'
            }

            It 'populates errorDescription from an ErrorRecord' {
                $outputRoot = Join-Path $script:__TestDir 'er_errec_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Test' -ContextLabel 'run'
                $errRecord = $null
                try { throw [System.IO.FileNotFoundException]::new('file.jpg not found') }
                catch { $errRecord = $_ }
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' -ErrorObject $errRecord
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $json.hardErrors[0].errorDescription | Should -Match 'file\.jpg not found'
            }

            It 'prefers explicit ErrorDescription over ErrorObject message' {
                $outputRoot = Join-Path $script:__TestDir 'er_override_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Test' -ContextLabel 'run'
                $ex = [System.Exception]::new('auto message')
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' -ErrorDescription 'override message' -ErrorObject $ex
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $json.hardErrors[0].errorDescription | Should -Be 'override message'
            }

            It 'falls back to Unknown error when no description or object is given' {
                $outputRoot = Join-Path $script:__TestDir 'er_fallback_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Test' -ContextLabel 'run'
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard'
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $json.hardErrors[0].errorDescription | Should -Be 'Unknown error'
            }

            It 'extracts sourceFileName from sourcePath (no destinationPath in v2.0)' {
                $outputRoot = Join-Path $script:__TestDir 'er_paths_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Test' -ContextLabel 'run'
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' `
                    -SourcePath 'C:\photos\IMG_001.jpg' -ErrorDescription 'copy failed'
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $json  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $entry = $json.hardErrors[0]
                $entry.sourceFileName | Should -Be 'IMG_001.jpg'
                $entry.sourcePath     | Should -Be 'C:\photos\IMG_001.jpg'
                $entry.PSObject.Properties.Name | Should -Not -Contain 'destinationPath'
                $entry.PSObject.Properties.Name | Should -Not -Contain 'batchNumber'
            }

            It 'records stepNumber and stepDescription' {
                $outputRoot = Join-Path $script:__TestDir 'er_step_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Repair-GalleryMedia' -ContextLabel 'run'
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' `
                    -StepNumber 2 -StepDescription 'Repair' -ErrorDescription 'bad date'
                $path  = Complete-ErrorReport -ErrorReportHandle $h
                $json  = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $entry = $json.hardErrors[0]
                $entry.stepNumber      | Should -Be 2
                $entry.stepDescription | Should -Be 'Repair'
            }

            It 'serializes two hard entries correctly' {
                $outputRoot = Join-Path $script:__TestDir 'er_two_test'
                $h = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Clean-Media' -ContextLabel 'unit'
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' `
                    -StepNumber 1 -StepDescription 'S1' -ErrorDescription 'first error'
                Add-ErrorReportEntry -ErrorReportHandle $h -Severity 'Hard' `
                    -StepNumber 2 -StepDescription 'S2' -ErrorDescription 'second error'
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $path | Should -Not -BeNullOrEmpty
                $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
                $json.hardErrorCount | Should -Be 2
                $json.hardErrors[0].errorDescription | Should -Be 'first error'
                $json.hardErrors[1].errorDescription | Should -Be 'second error'
            }

            It 'Complete-ErrorReport always returns FilePath (even with no errors)' {
                $outputRoot = Join-Path $script:__TestDir 'er_empty_test'
                $h    = Initialize-ErrorReport -OutputRoot $outputRoot -Pipeline 'Clean-Media' -ContextLabel 'unit'
                $path = Complete-ErrorReport -ErrorReportHandle $h
                $path | Should -Not -BeNullOrEmpty
                Test-Path -LiteralPath $path | Should -BeTrue
            }
        }
    }
} # end InModuleScope

# region ── local.repair-exifmetadata-parameter-contract.tests.ps1 ──

Describe 'local.steps.repair-exifmetadata-parameter-contract' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Repair-ExifMetadata parameter contract' {
        It 'Should error on non-existent path' {
            $invalidPath = Join-Path $PSScriptRoot '..\..\tests\test-data\nonexistent_folder_12345'
            { $null = Repair-ExifMetadata -Path $invalidPath -ErrorAction Stop 2>&1 } | Should -Throw
        }

        It 'Should default to current directory when no path provided' {
            $params = InModuleScope MediaProcessing { (Get-Command Repair-ExifMetadata).Parameters }
            $params['Path'].Attributes |
            Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } |
            ForEach-Object { $_.Mandatory } |
            Should -Contain $false
        }

        It 'Should not accept TempPath parameter' {
            $params = InModuleScope MediaProcessing { (Get-Command Repair-ExifMetadata).Parameters }
            $params.ContainsKey('TempPath') | Should -Be $false
        }
    }
}

# endregion ── local.repair-exifmetadata-parameter-contract.tests.ps1 ──

# endregion ── local.global-settings.tests.ps1 ──

# region ── local.global-settings.new-schema.tests.ps1 ──

Describe 'local.helpers.system.global-settings.new-schema-skeleton' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
            $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    Context 'GlobalSettings new schema skeleton' {
        It 'skeleton has top-level steps block with correct values' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $skel.PSObject.Properties.Name | Should -Contain 'steps'
                $skel.steps.geocoding      | Should -Be 'enabled'
                $skel.steps.dedup          | Should -Be 'enabled'
                $skel.steps.integrity      | Should -Be 'enabled'
                $skel.steps.thumbnails     | Should -Be 'enabled'
                $skel.steps.deleteOriginal | Should -Be 'disabled'
            }
        }

        It 'skeleton steps.reencode has jpegReencode/webPReencode/pngReencode' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $skel.steps.reencode.jpegReencode | Should -Be 'enabled'
                $skel.steps.reencode.webPReencode | Should -Be 'enabled'
                $skel.steps.reencode.pngReencode  | Should -Be 'enabled'
            }
        }

        It 'skeleton steps.detections has all detection keys' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $d = $skel.steps.detections
                $d.PSObject.Properties.Name | Should -Contain 'nsfwDetection'
                $d.PSObject.Properties.Name | Should -Contain 'artClassification'
                $d.PSObject.Properties.Name | Should -Contain 'sceneClassifier'
                $d.PSObject.Properties.Name | Should -Contain 'outfitClassification'
                $d.PSObject.Properties.Name | Should -Contain 'faceDetection'
                $d.PSObject.Properties.Name | Should -Contain 'ocr'
            }
        }

        It 'skeleton has top-level software block with ffmpegSettings and imageProcessing' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $skel.PSObject.Properties.Name | Should -Contain 'software'
                $skel.software.PSObject.Properties.Name | Should -Contain 'ffmpegSettings'
                $skel.software.PSObject.Properties.Name | Should -Contain 'imageProcessing'
            }
        }

        It 'skeleton ai block has onnxRuntime with executionProvider defaulting to cpu' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $skel.ai.PSObject.Properties.Name | Should -Contain 'onnxRuntime'
                $skel.ai.onnxRuntime.PSObject.Properties.Name | Should -Contain 'executionProvider'
                $skel.ai.onnxRuntime.executionProvider | Should -Be 'cpu'
            }
        }

        It 'skeleton ai.models has all 6 model keys' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $skel.ai.PSObject.Properties.Name | Should -Contain 'models'
                $keys = $skel.ai.models.PSObject.Properties.Name
                $keys | Should -Contain 'nsfwDetector'
                $keys | Should -Contain 'artClassification'
                $keys | Should -Contain 'sceneClassifier'
                $keys | Should -Contain 'outfitClassification'
                $keys | Should -Contain 'faceDetection'
                $keys | Should -Contain 'scanDetection'
            }
        }

        It 'skeleton processing block has only 4 keys and no tempPath or skip* fields' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $keys = $skel.processing.PSObject.Properties.Name
                $keys | Should -Contain 'buildSidecar'
                $keys | Should -Contain 'outputLayout'
                $keys | Should -Contain 'homeTimezone'
                $keys | Should -Contain 'deleteOriginal'
                $keys | Should -Not -Contain 'tempPath'
                $keys | Should -Not -Contain 'skipGeocoding'
                $keys | Should -Not -Contain 'nsfwDetector'
                $keys | Should -Not -Contain 'videoEncoderPreference'
            }
        }

        It 'skeleton does not have a top-level settings key' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $skel.PSObject.Properties.Name | Should -Not -Contain 'settings'
            }
        }

        It 'skeleton schemaVersion is 2.0' {
            InModuleScope MediaProcessing {
                $skel = script:New-GlobalSettingsSkeleton
                $skel.schemaVersion | Should -Be '2.0'
            }
        }
    }
}

# endregion ── local.global-settings.new-schema.tests.ps1 ──

# region ── local.global-settings.migration.tests.ps1 ──

Describe 'local.helpers.system.global-settings.migration' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
            $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    Context 'GlobalSettings migration from old schema' {
        It 'migrates processing.skipGeocoding=true to steps.geocoding=disabled' {
            InModuleScope MediaProcessing {
                $old = [PSCustomObject]@{
                    processing = [PSCustomObject]@{ skipGeocoding=$true; skipDedup=$false; buildSidecar=$true; outputLayout='PhotoPrism'; homeTimezone='' }
                }
                script:Ensure-GlobalSettingsDefaults -DestDir 'TestDrive:\dest' -Settings $old -Pipeline 'Repair-MediaFiles'
                $old.steps.geocoding | Should -Be 'disabled'
                $old.steps.dedup     | Should -Be 'enabled'
            }
        }

        It 'migrates processing.nsfwDetector into ai.models.nsfwDetector' {
            InModuleScope MediaProcessing {
                $old = [PSCustomObject]@{
                    processing = [PSCustomObject]@{
                        nsfwDetector = [PSCustomObject]@{ enabled=$true; modelPath='C:\model.onnx'; provider='auto'; confidenceThreshold=0.7 }
                        buildSidecar=$true; outputLayout='PhotoPrism'; homeTimezone=''
                    }
                }
                script:Ensure-GlobalSettingsDefaults -DestDir 'TestDrive:\dest' -Settings $old -Pipeline 'Repair-MediaFiles'
                $old.ai.models.nsfwDetector.confidenceThreshold | Should -Be 0.7
                $old.ai.models.nsfwDetector.modelPath | Should -Be 'C:\model.onnx'
            }
        }

        It 'does not overwrite existing ai.models entries during migration' {
            InModuleScope MediaProcessing {
                $old = [PSCustomObject]@{
                    ai = [PSCustomObject]@{ models = [PSCustomObject]@{ nsfwDetector = [PSCustomObject]@{ confidenceThreshold=0.9 } } }
                    processing = [PSCustomObject]@{ nsfwDetector = [PSCustomObject]@{ confidenceThreshold=0.3 }; buildSidecar=$true; outputLayout='PhotoPrism'; homeTimezone='' }
                }
                script:Ensure-GlobalSettingsDefaults -DestDir 'TestDrive:\dest' -Settings $old -Pipeline 'Repair-MediaFiles'
                $old.ai.models.nsfwDetector.confidenceThreshold | Should -Be 0.9
            }
        }

        It 'ensures software block exists after migration' {
            InModuleScope MediaProcessing {
                $old = [PSCustomObject]@{
                    processing = [PSCustomObject]@{ buildSidecar=$true; outputLayout='PhotoPrism'; homeTimezone='' }
                }
                script:Ensure-GlobalSettingsDefaults -DestDir 'TestDrive:\dest' -Settings $old -Pipeline 'Repair-MediaFiles'
                $old.PSObject.Properties.Name | Should -Contain 'software'
                $old.software.PSObject.Properties.Name | Should -Contain 'ffmpegSettings'
            }
        }

        It 'shrinks processing to 4 fields after migration' {
            InModuleScope MediaProcessing {
                $old = [PSCustomObject]@{
                    processing = [PSCustomObject]@{
                        buildSidecar=$true; outputLayout='PhotoPrism'; homeTimezone=''; deleteOriginal=$false
                        skipGeocoding=$false; skipDedup=$false; tempPath=$null; videoEncoderPreference=@()
                        nsfwDetector=[PSCustomObject]@{ enabled=$true }
                    }
                }
                script:Ensure-GlobalSettingsDefaults -DestDir 'TestDrive:\dest' -Settings $old -Pipeline 'Repair-MediaFiles'
                $keys = $old.processing.PSObject.Properties.Name
                $keys | Should -Contain 'buildSidecar'
                $keys | Should -Contain 'outputLayout'
                $keys | Should -Contain 'homeTimezone'
                $keys | Should -Contain 'deleteOriginal'
                $keys | Should -Not -Contain 'tempPath'
                $keys | Should -Not -Contain 'skipGeocoding'
                $keys | Should -Not -Contain 'nsfwDetector'
                $keys | Should -Not -Contain 'videoEncoderPreference'
            }
        }
    }
}

# endregion ── local.global-settings.migration.tests.ps1 ──

# region ── local.global-settings.onnxruntime.tests.ps1 ──

Describe 'local.helpers.system.global-settings.onnxRuntime' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
            $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
            Import-Module (Resolve-Path -Path (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -DisableNameChecking -Force
        }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
    }

    Context 'ConvertTo-OnnxProviderTristate' {
        It 'maps cpu to cpu' {
            InModuleScope MediaProcessing {
                script:ConvertTo-OnnxProviderTristate -ExecutionProvider 'cpu' | Should -Be 'cpu'
            }
        }

        It 'maps CUDA to gpu' {
            InModuleScope MediaProcessing {
                script:ConvertTo-OnnxProviderTristate -ExecutionProvider 'CUDA' | Should -Be 'gpu'
            }
        }

        It 'maps TensorRT to gpu' {
            InModuleScope MediaProcessing {
                script:ConvertTo-OnnxProviderTristate -ExecutionProvider 'TensorRT' | Should -Be 'gpu'
            }
        }

        It 'maps OpenVINO to gpu' {
            InModuleScope MediaProcessing {
                script:ConvertTo-OnnxProviderTristate -ExecutionProvider 'OpenVINO' | Should -Be 'gpu'
            }
        }

        It 'maps null to auto' {
            InModuleScope MediaProcessing {
                script:ConvertTo-OnnxProviderTristate -ExecutionProvider $null | Should -Be 'auto'
            }
        }

        It 'maps array with CUDA to gpu' {
            InModuleScope MediaProcessing {
                script:ConvertTo-OnnxProviderTristate -ExecutionProvider @('CUDA', 'cpu') | Should -Be 'gpu'
            }
        }

        It 'maps array with only cpu to cpu' {
            InModuleScope MediaProcessing {
                script:ConvertTo-OnnxProviderTristate -ExecutionProvider @('cpu') | Should -Be 'cpu'
            }
        }
    }

    Context 'Get-GlobalOnnxRuntimeSettings' {
        It 'returns batch settings onnxRuntime when present' {
            InModuleScope MediaProcessing {
                $batchSettings = [PSCustomObject]@{
                    ai = [PSCustomObject]@{
                        onnxRuntime = [PSCustomObject]@{ executionProvider = 'TensorRT'; intraOpNumThreads = 4 }
                    }
                }
                $result = Get-GlobalOnnxRuntimeSettings -BatchSettings $batchSettings
                $result.executionProvider | Should -Be 'TensorRT'
                $result.intraOpNumThreads | Should -Be 4
            }
        }

        It 'returns skeleton defaults when no batch settings and no global settings' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-GlobalSettings { return $null }
                $result = Get-GlobalOnnxRuntimeSettings
                $result.PSObject.Properties.Name | Should -Contain 'executionProvider'
                $result.executionProvider | Should -Be 'cpu'
            }
        }

        It 'prefers batch settings over global settings' {
            InModuleScope MediaProcessing {
                Mock -CommandName Get-GlobalSettings {
                    return [PSCustomObject]@{
                        ai = [PSCustomObject]@{ onnxRuntime = [PSCustomObject]@{ executionProvider = 'cpu' } }
                    }
                }
                $batchSettings = [PSCustomObject]@{
                    ai = [PSCustomObject]@{ onnxRuntime = [PSCustomObject]@{ executionProvider = 'CUDA' } }
                }
                $result = Get-GlobalOnnxRuntimeSettings -BatchSettings $batchSettings
                $result.executionProvider | Should -Be 'CUDA'
            }
        }
    }
}

# endregion ── local.global-settings.onnxruntime.tests.ps1 ──




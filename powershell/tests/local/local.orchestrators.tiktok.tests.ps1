. "$PSScriptRoot/../helpers/TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

Describe 'integration.pipeline.tiktok' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        . "$PSScriptRoot/../helpers/MockInvokeFFmpeg.ps1"
        . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
        . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"

        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -Path $modulePath).Path -Force -DisableNameChecking

        $script:StubJson = @'
{
  "Profile And Settings": {
    "Profile Info": {
      "ProfileMap": {
        "userName": "testuser",
        "profilePhoto": "https://example.com/photo.webp",
        "profileVideo": "None",
        "displayName": "Test User"
      }
    }
  },
  "Post": {
    "Posts": {
      "VideoList": [
        {
          "Date": "2024-03-15 12:00:00",
          "Link": "https://example.com/video1.mp4",
          "CoverImage": "https://example.com/cover1.jpg",
          "Title": "My first video",
          "Likes": "42",
          "WhoCanView": "Everyone",
          "Sound": "original sound",
          "Location": "N/A",
          "AIGeneratedContent": "N/A",
          "AddYoursText": "N/A",
          "AlternateText": "N/A",
          "NumberOfCollections": "N/A"
        },
        {
          "Date": "2024-04-01 09:30:00",
          "Link": "https://example.com/video2.mp4",
          "CoverImage": "https://example.com/cover2.jpg",
          "Title": "N/A",
          "Likes": "7",
          "WhoCanView": "Only You",
          "Sound": "N/A",
          "Location": "N/A",
          "AIGeneratedContent": "N/A",
          "AddYoursText": "N/A",
          "AlternateText": "N/A",
          "NumberOfCollections": "N/A"
        }
      ]
    }
  }
}
'@
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:TempWork = Join-Path (Join-Path $PSScriptRoot '..\test-data\tmp') ('tiktok_{0}' -f ([guid]::NewGuid().ToString()))
        New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
        $script:OldTemp = $env:TEMP
        $env:TEMP = $script:TempWork

        $script:JsonFile = Join-Path $script:TempWork 'user_data_tiktok.json'
        [System.IO.File]::WriteAllText($script:JsonFile, $script:StubJson, [System.Text.Encoding]::UTF8)

        $script:DestDir = Join-Path $script:TempWork 'dest'
        New-Item -Path $script:DestDir -ItemType Directory -Force | Out-Null
    }

    AfterEach {
        $env:TEMP = $script:OldTemp
        Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'creates user folder under DestDir/media/tiktok/<userName>' {
        $jsonPath = $script:JsonFile
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'

        InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath; DestDir = $destDir; EffectivePath = $effectivePath } {
            param($JsonPath, $DestDir, $EffectivePath)
            $null = $EffectivePath
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) $null = $BatchJsonPath; return $BatchJsonPath }
            Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
            Mock Invoke-OutputLayout { }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
            Mock Resume-FolderIndexing { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Write-ProcessingLog { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Advance-OrchestratorProgressBar { }
            Mock Initialize-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload {
                param($DestPath)
                [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                return [PSCustomObject]@{ Success = $true; Error = $null }
            }

            Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir | Out-Null
        }

        $userFolder = Join-Path $effectivePath 'testuser'
        Test-Path -LiteralPath $userFolder | Should -Be $true
    }

    It 'reports VideosDownloaded equal to the number of video entries successfully downloaded' {
        $jsonPath = $script:JsonFile
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'

        InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath; DestDir = $destDir; EffectivePath = $effectivePath } {
            param($JsonPath, $DestDir, $EffectivePath)
            $null = $EffectivePath
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) $null = $BatchJsonPath; return $BatchJsonPath }
            Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
            Mock Invoke-OutputLayout { }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
            Mock Resume-FolderIndexing { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Write-ProcessingLog { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Advance-OrchestratorProgressBar { }
            Mock Initialize-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload {
                param($DestPath)
                [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                return [PSCustomObject]@{ Success = $true; Error = $null }
            }

            $result = Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir
            $result.VideosDownloaded | Should -Be 2
        }
    }

    It 'throws expired export error when first 5 video downloads all fail' {
        $expiredJson = @'
{
  "Profile And Settings": { "Profile Info": { "ProfileMap": { "userName": "xuser", "profilePhoto": "N/A", "profileVideo": "None" } } },
  "Post": { "Posts": { "VideoList": [
    { "Date":"2024-01-01 00:00:00","Link":"https://expired1.example.com/v.mp4","CoverImage":"N/A","Title":"N/A","Likes":"0","WhoCanView":"Everyone","Sound":"N/A","Location":"N/A","AIGeneratedContent":"N/A","AddYoursText":"N/A","AlternateText":"N/A","NumberOfCollections":"N/A" },
    { "Date":"2024-01-02 00:00:00","Link":"https://expired2.example.com/v.mp4","CoverImage":"N/A","Title":"N/A","Likes":"0","WhoCanView":"Everyone","Sound":"N/A","Location":"N/A","AIGeneratedContent":"N/A","AddYoursText":"N/A","AlternateText":"N/A","NumberOfCollections":"N/A" },
    { "Date":"2024-01-03 00:00:00","Link":"https://expired3.example.com/v.mp4","CoverImage":"N/A","Title":"N/A","Likes":"0","WhoCanView":"Everyone","Sound":"N/A","Location":"N/A","AIGeneratedContent":"N/A","AddYoursText":"N/A","AlternateText":"N/A","NumberOfCollections":"N/A" },
    { "Date":"2024-01-04 00:00:00","Link":"https://expired4.example.com/v.mp4","CoverImage":"N/A","Title":"N/A","Likes":"0","WhoCanView":"Everyone","Sound":"N/A","Location":"N/A","AIGeneratedContent":"N/A","AddYoursText":"N/A","AlternateText":"N/A","NumberOfCollections":"N/A" },
    { "Date":"2024-01-05 00:00:00","Link":"https://expired5.example.com/v.mp4","CoverImage":"N/A","Title":"N/A","Likes":"0","WhoCanView":"Everyone","Sound":"N/A","Location":"N/A","AIGeneratedContent":"N/A","AddYoursText":"N/A","AlternateText":"N/A","NumberOfCollections":"N/A" }
  ] } }
}
'@
        $expiredJsonFile = Join-Path $script:TempWork 'expired.json'
        [System.IO.File]::WriteAllText($expiredJsonFile, $expiredJson, [System.Text.Encoding]::UTF8)
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'

        InModuleScope MediaProcessing -Parameters @{ JsonPath = $expiredJsonFile; DestDir = $destDir; EffectivePath = $effectivePath } {
            param($JsonPath, $DestDir, $EffectivePath)
            $null = $DestDir
            $null = $EffectivePath
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
            Mock Resume-FolderIndexing { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Write-ProcessingLog { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Advance-OrchestratorProgressBar { }
            Mock Initialize-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload { return [PSCustomObject]@{ Success = $false; Error = 'HTTP 403' } }

            $jpLocal = $JsonPath
            { Repair-TikTokMedia -JsonPath $jpLocal -DestDir $DestDir } |
                Should -Throw -ExpectedMessage '*expired*'
        }
    }

    It 'announces a gap-free StepStart sequence for Repair-TikTokMedia' {
        Set-StepCountMocks -ModuleName MediaProcessing

        $jsonPath = $script:JsonFile
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'

        InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath; DestDir = $destDir; EffectivePath = $effectivePath } {
            param($JsonPath, $DestDir, $EffectivePath)
            $null = $EffectivePath
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) $null = $BatchJsonPath; return $BatchJsonPath }
            Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
            Mock Invoke-OutputLayout { }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
            Mock Resume-FolderIndexing { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Initialize-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload {
                param($DestPath)
                [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                return [PSCustomObject]@{ Success = $true; Error = $null }
            }

            Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir | Out-Null
        }

        $result = Get-StepCountResult
        $result.Totals.Count | Should -Be 1 -Because 'StepTotal must remain constant across all StepStart entries'
        $result.InvalidStepBounds | Should -BeNullOrEmpty -Because 'Step X of Y is invalid when X > Y; every StepStart must satisfy X <= Y'
        $stepCount = $result.Indices.Count
        $stepCount | Should -BeGreaterThan 0 -Because 'Repair-TikTokMedia should emit at least one StepStart entry'
        $result.Indices | Sort-Object | Should -Be (1..$stepCount) -Because 'StepIndex must be a gap-free sequence'
        $result.AdvanceCount | Should -Be $stepCount -Because 'Advance-OrchestratorProgressBar should be called once per announced step'
        (Get-StepMessagesZeroOrSkipMatch -Messages $result.Messages) | Should -BeNullOrEmpty -Because 'No step message should claim zero files or skipped pipeline behavior'
        $result.StepStartsWithSkippedOutput | Should -BeNullOrEmpty `
            -Because 'no announced step should report zero files processed or disabled/skipped output in its FunctionSummary'
        $result.PipelineWarnings | Should -BeNullOrEmpty `
            -Because 'PipelineSkipped error means Invoke-MediaPipeline was called with cancellation already set — pipeline steps were silently dropped'
    }

    It 'emits BatchStart log with video count before first step' {
        $jsonPath = $script:JsonFile
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'
        $logLines = [System.Collections.ArrayList]::new()

        InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath; DestDir = $destDir; EffectivePath = $effectivePath; LogLines = $logLines } {
            param($JsonPath, $DestDir, $EffectivePath, $LogLines)
            $null = $EffectivePath
            $capturedLines = $LogLines
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) $null = $BatchJsonPath; return $BatchJsonPath }
            Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
            Mock Invoke-OutputLayout { }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
            Mock Resume-FolderIndexing { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Advance-OrchestratorProgressBar { }
            Mock Initialize-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload {
                param($DestPath)
                [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                return [PSCustomObject]@{ Success = $true; Error = $null }
            }
            Mock Write-ProcessingLog {
                param($Level, $EventType, $Function, $Message)
                $null = $Level; $null = $Function
                if ($EventType -eq 'BatchStart') {
                    [void]$capturedLines.Add([PSCustomObject]@{ EventType = $EventType; Message = $Message })
                }
            }
            Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir | Out-Null
        }

        $batchStartLines = @($logLines | Where-Object { $_.EventType -eq 'BatchStart' })
        $batchStartLines | Should -Not -BeNullOrEmpty -Because 'A BatchStart log must be emitted before the first step'
        $batchStartLines[0].Message | Should -Match '2 video\(s\)' -Because 'BatchStart must include the video count from the stub JSON'
    }

    It 'emits Match step pre-action count line with downloaded file count' {
        $jsonPath = $script:JsonFile
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'

        $output = & {
            InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath; DestDir = $destDir; EffectivePath = $effectivePath } {
                param($JsonPath, $DestDir, $EffectivePath)
                $null = $EffectivePath
                Mock Complete-DestDir { }
                Mock Initialize-ProcessingLogging { }
                Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
                Mock Invoke-MediaPipeline { param($BatchJsonPath) $null = $BatchJsonPath; return $BatchJsonPath }
                Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
                Mock Invoke-OutputLayout { }
                Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
                Mock Resume-FolderIndexing { }
                Mock Register-ProcessingCancellationHandler { }
                Mock Unregister-ProcessingCancellationHandler { }
                Mock Test-ProcessingCancellationRequested { return $false }
                Mock Get-ProcessingCancellationSignal { return $null }
                Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
                Mock Remove-ProcessingTempFolder { }
                Mock Initialize-OrchestratorProgressBar { }
                Mock Advance-OrchestratorProgressBar { }
                Mock Initialize-StepProgressBar { }
                Mock Update-StepProgressBar { }
                Mock Complete-StepProgressBar { }
                Mock Clear-AllProgressBars { }
                Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
                Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
                Mock Invoke-TikTokFileDownload {
                    param($DestPath)
                    [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                    return [PSCustomObject]@{ Success = $true; Error = $null }
                }
                Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir | Out-Null
            }
        } 6>&1

        $infoMessages = @(
            $output |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                ForEach-Object { [string]$_.MessageData }
        )

        $countLine = $infoMessages | Where-Object { $_ -match 'Starting match for \d+ file\(s\)' }
        $countLine | Should -Not -BeNullOrEmpty -Because 'Match step must emit a pre-action count line before applying metadata'
        $countLine | Should -Match 'Starting match for 2 file\(s\)' -Because 'Pre-action count must match the downloaded file count'
    }

    It 'emits Match StepSummary with file count and success outcome' {
        $jsonPath = $script:JsonFile
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'
        $logLines = [System.Collections.ArrayList]::new()

        InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath; DestDir = $destDir; EffectivePath = $effectivePath; LogLines = $logLines } {
            param($JsonPath, $DestDir, $EffectivePath, $LogLines)
            $null = $EffectivePath
            $capturedLines = $LogLines
            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) $null = $BatchJsonPath; return $BatchJsonPath }
            Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
            Mock Invoke-OutputLayout { }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
            Mock Resume-FolderIndexing { }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Advance-OrchestratorProgressBar { }
            Mock Initialize-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload {
                param($DestPath)
                [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                return [PSCustomObject]@{ Success = $true; Error = $null }
            }
            Mock Write-ProcessingLog {
                param($Level, $EventType, $Function, $Message, $Outcome)
                $null = $Level; $null = $Function
                if ($EventType -eq 'StepSummary') {
                    [void]$capturedLines.Add([PSCustomObject]@{ EventType = $EventType; Message = $Message; Outcome = $Outcome })
                }
            }
            Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir | Out-Null
        }

        $matchSummary = @($logLines | Where-Object { $_.EventType -eq 'StepSummary' -and $_.Message -match 'Match:' })
        $matchSummary | Should -Not -BeNullOrEmpty -Because 'Match step must emit a StepSummary log entry'
        $matchSummary[0].Message | Should -Match '\d+ file\(s\) in' -Because 'StepSummary must include total file count in'
        $matchSummary[0].Outcome | Should -Be 'success'
    }

    It 'emits a trailing blank line after Repair-TikTokMedia FunctionSummary' {
        $jsonPath = $script:JsonFile
        $destDir = $script:DestDir
        $effectivePath = Join-Path $destDir 'media\tiktok'

        $output = & {
            InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath; DestDir = $destDir; EffectivePath = $effectivePath } {
                param($JsonPath, $DestDir, $EffectivePath)
                $null = $EffectivePath
                Mock Complete-DestDir { }
                Mock Initialize-ProcessingLogging { }
                Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $false } }
                Mock Invoke-MediaPipeline { param($BatchJsonPath) $null = $BatchJsonPath; return $BatchJsonPath }
                Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
                Mock Invoke-OutputLayout { }
                Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = ''; Suspended = $false } }
                Mock Resume-FolderIndexing { }
                Mock Register-ProcessingCancellationHandler { }
                Mock Unregister-ProcessingCancellationHandler { }
                Mock Test-ProcessingCancellationRequested { return $false }
                Mock Get-ProcessingCancellationSignal { return $null }
                Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
                Mock Remove-ProcessingTempFolder { }
                Mock Initialize-OrchestratorProgressBar { }
                Mock Advance-OrchestratorProgressBar { }
                Mock Initialize-StepProgressBar { }
                Mock Update-StepProgressBar { }
                Mock Complete-StepProgressBar { }
                Mock Clear-AllProgressBars { }
                Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
                Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
                Mock Invoke-TikTokFileDownload {
                    param($DestPath)
                    [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                    return [PSCustomObject]@{ Success = $true; Error = $null }
                }
                Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir | Out-Null
            }
        } 6>&1

        $messages = @(
            $output |
                Where-Object { $_ -is [System.Management.Automation.InformationRecord] } |
                ForEach-Object { [string]$_.MessageData }
        )

        $summaryIdx = [array]::FindLastIndex(
            $messages,
            [Predicate[string]]{ param($m) $m -match '\[INFO\].*Completed\.' }
        )

        ($summaryIdx -ge 0) | Should -BeTrue -Because 'FunctionSummary line should be present in TikTok output.'
        $blankIdx = $summaryIdx + 1
        while ($blankIdx -lt $messages.Count -and -not [string]::IsNullOrWhiteSpace($messages[$blankIdx])) { $blankIdx++ }
        ($blankIdx -lt $messages.Count) | Should -BeTrue -Because 'A trailing blank line record should exist after FunctionSummary.'
        [string]::IsNullOrWhiteSpace($messages[$blankIdx]) | Should -BeTrue -Because 'Write-ProcessingLog should emit a trailing blank line after FunctionSummary.'
    }

}

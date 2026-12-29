Describe 'local.steps.pipeline-setup' {
    BeforeAll {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') |
            ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
    }

    Context 'logging contract' {
        It 'emits FunctionStart with StepIndex=0' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'setup_test'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ tmp = $tmp; logPath = $logPath } {
                    $orchContext = [PSCustomObject]@{
                        IndexStates            = [System.Collections.ArrayList]::new()
                        DefenderExclusionPaths = [System.Collections.ArrayList]::new()
                        TempAlloc              = $null
                        ModelReadyState        = $null
                        ModelReserveBytes      = 0L
                        Caps                   = $null
                        ResolvedParams         = $null
                        DestCtx                = $null
                    }
                    Mock Invoke-ModelPreflight { return @{} }
                    Mock Get-ModelMemoryReserveBytes { return 0L }
                    Mock Get-PipelineCapabilities { return [PSCustomObject]@{ DefenderAvailable = $false; CanConvertMov = $false; CanConvertStill = $false; CanConvertRaw = $false; CanEmbedThumbnails = $false } }
                    Mock Resolve-PipelineParameters { return $null }
                    Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $true; TempPath = $null; InPlace = $true; RamDiskCreated = $false; DiskType = 'in-place' } }
                    Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = 'mock'; WasEnabled = $false } }
                    Mock Add-DefenderExclusion { return $false }
                    Invoke-PipelineSetup -SourcePath $tmp -StepTotal 10 -OrchContext $orchContext -BoundParameters @{}
                }
                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'function=Invoke-PipelineSetup'
                $content | Should -Match 'Step 0'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'emits FunctionSummary with outcome=success' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'setup_test'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                Initialize-LogCapture -LogPath $logPath
                InModuleScope MediaProcessing -Parameters @{ tmp = $tmp } {
                    $orchContext = [PSCustomObject]@{
                        IndexStates            = [System.Collections.ArrayList]::new()
                        DefenderExclusionPaths = [System.Collections.ArrayList]::new()
                        TempAlloc              = $null
                        ModelReadyState        = $null
                        ModelReserveBytes      = 0L
                        Caps                   = $null
                        ResolvedParams         = $null
                        DestCtx                = $null
                    }
                    Mock Invoke-ModelPreflight { return @{} }
                    Mock Get-ModelMemoryReserveBytes { return 0L }
                    Mock Get-PipelineCapabilities { return [PSCustomObject]@{ DefenderAvailable = $false; CanConvertMov = $false; CanConvertStill = $false; CanConvertRaw = $false; CanEmbedThumbnails = $false } }
                    Mock Resolve-PipelineParameters { return $null }
                    Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $true; TempPath = $null; InPlace = $true; RamDiskCreated = $false; DiskType = 'in-place' } }
                    Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = 'mock'; WasEnabled = $false } }
                    Mock Add-DefenderExclusion { return $false }
                    Invoke-PipelineSetup -SourcePath $tmp -StepTotal 10 -OrchContext $orchContext -BoundParameters @{}
                }
                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'appends to orchContext.IndexStates and DefenderExclusionPaths before returning' {
            $tmp = New-TestTempPath -Prefix 'setup_test'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $result = InModuleScope MediaProcessing -Parameters @{ tmp = $tmp } {
                    $orchContext = [PSCustomObject]@{
                        IndexStates            = [System.Collections.ArrayList]::new()
                        DefenderExclusionPaths = [System.Collections.ArrayList]::new()
                        TempAlloc              = $null
                        ModelReadyState        = $null
                        ModelReserveBytes      = 0L
                        Caps                   = $null
                        ResolvedParams         = $null
                        DestCtx                = $null
                    }
                    Mock Invoke-ModelPreflight { return @{} }
                    Mock Get-ModelMemoryReserveBytes { return 0L }
                    Mock Get-PipelineCapabilities { return [PSCustomObject]@{ DefenderAvailable = $true; CanConvertMov = $false; CanConvertStill = $false; CanConvertRaw = $false; CanEmbedThumbnails = $false } }
                    Mock Resolve-PipelineParameters { return $null }
                    Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $true; TempPath = 'R:\MediaConverterTemp'; InPlace = $false; RamDiskCreated = $false; DiskType = 'RAM disk' } }
                    Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = 'mock'; WasEnabled = $true } }
                    Mock Add-DefenderExclusion {
                        param($Path, $ExclusionList)
                        [void]$ExclusionList.Add($Path)
                        return $true
                    }
                    Invoke-PipelineSetup -SourcePath $tmp -StepTotal 10 -OrchContext $orchContext -BoundParameters @{}
                    return $orchContext
                }
                $result.IndexStates.Count | Should -BeGreaterThan 0 -Because 'indexing must be suspended'
                $result.DefenderExclusionPaths.Count | Should -BeGreaterThan 0 -Because 'AV exclusion must be recorded'
                $result.TempAlloc | Should -Not -BeNullOrEmpty
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

. "$PSScriptRoot\..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}

Describe 'system.prereq.installers' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
        if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) { New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'exports the preferred ONNX requirements package helper' {
        InModuleScope MediaProcessing { Get-Command Get-PreferredOnnxRequirementsPackage -ErrorAction SilentlyContinue } | Should -Not -BeNullOrEmpty
    }

    It 'generates a Windows GPU-aware pip requirements package name' {
        $package = InModuleScope MediaProcessing { Get-PreferredOnnxRequirementsPackage }
        $package | Should -BeIn @('onnxruntime', 'onnxruntime-gpu')
    }

    It 'copies prerequisite manifests into the destination folder' {
        $tempDir = Join-Path $script:TestsTempRoot "MediaProcessingPrereqTest_$([System.Guid]::NewGuid())"
        try {
            New-Item -Path $tempDir -ItemType Directory -Force | Out-Null
            Set-Variable -Name 'SystemPrereqDestDir' -Value $tempDir -Scope Global
            $result = InModuleScope MediaProcessing { Ensure-PrerequisiteFilesForDestDir -DestDir $global:SystemPrereqDestDir }
            $result | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $tempDir 'requirements.txt') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $tempDir 'nuget-packages.json') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path $tempDir 'choco-packages.json') | Should -BeTrue
        }
        finally {
            Remove-Variable -Name 'SystemPrereqDestDir' -Scope Global -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $tempDir) { Remove-Item -LiteralPath $tempDir -Recurse -Force }
        }
    }
}

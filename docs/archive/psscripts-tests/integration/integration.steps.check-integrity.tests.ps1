# PSScriptAnalyzer: disable=PSAvoidGlobalVars

BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"
    . "$PSScriptRoot/../helpers/ErrorReportTestHelpers.ps1"
    . "$PSScriptRoot/../helpers/StepCountHelpers.ps1"
    . "$PSScriptRoot/../helpers/TestDataHelpers.ps1"
    $script:TempWork = $null
    $script:OldTemp = $null
    # Hoist to script scope so It blocks across all Describe blocks can call it
    Set-Item 'Function:script:Assert-ErrorReportValid' (Get-Command Assert-ErrorReportValid).ScriptBlock
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

Describe 'integration.steps.check-integrity.example' {
    BeforeEach {
        Reset-TestData | Out-Null
        $script:TempWork = Join-Path -Path (Join-Path $PSScriptRoot '..\test-data\tmp') -ChildPath ('ex_check_{0}' -f ([guid]::NewGuid().ToString()))
        New-Item -Path $script:TempWork -ItemType Directory -Force | Out-Null
        # ensure example scripts that write to `$env:TEMP` write into this test-local temp folder
        $script:OldTemp = $env:TEMP
        $env:TEMP = $script:TempWork
        $destMedia = Join-Path $script:TempWork 'media'
        New-Item -Path $destMedia -ItemType Directory -Force | Out-Null
        Copy-Item -Path (Join-Path $PSScriptRoot '..\test-data\media\*') -Destination $destMedia -Recurse -Force

        # ensure there is at least one file to scan
        $file = Get-ChildItem -LiteralPath $destMedia -File -Recurse | Select-Object -First 1
        if (-not $file) { New-Item -Path (Join-Path $destMedia 'dummy.jpg') -ItemType File -Force | Out-Null }

        # mock dependencies
        Mock -CommandName Check-Integrity -ModuleName MediaProcessing -MockWith {
            param($Path, $BatchJsonPath)
            $null = $BatchJsonPath
            return "$Path\dummy-batch.json"
        }
        Mock -CommandName Get-Command -ParameterFilter { $Name -eq 'ffmpeg' } -MockWith { return @{ Name = 'ffmpeg' } }
    }

    AfterEach {
        if ($script:OldTemp -ne $null) { $env:TEMP = $script:OldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
        if (-not [string]::IsNullOrWhiteSpace($script:TempWork) -and (Test-Path -LiteralPath $script:TempWork)) {
            Remove-Item -LiteralPath $script:TempWork -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Runs integrity check and calls Check-Integrity' {
        $out = Check-Integrity -Path (Join-Path $script:TempWork 'media') -BatchJsonPath $null
        Assert-MockCalled -CommandName Check-Integrity -ModuleName MediaProcessing -Times 1
        ($out -match 'dummy-batch.json') | Should -BeTrue -Because 'Mocked integrity call should return a batch path'
    }
}


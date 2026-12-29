# PSScriptAnalyzer: disable=PSAvoidGlobalVars
# Integration-only tests for Convert-MovToMp4.ps1 (normalized filename)
# Extracted from the original local.convert-mov-to-mp4.tests.ps1

Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue

Describe "integration.helpers.system.system-testdata" {
    BeforeEach {
        $systemPath = Join-Path -Path $PSScriptRoot -ChildPath '..\test-data\system'
        if (Test-Path $systemPath) { Remove-Item -LiteralPath $systemPath -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "Reset-TestData -Target System should populate system folder and generate manifest" {
        Reset-TestData -TestDataPath (Join-Path $PSScriptRoot '..\test-data\system') -Target System | Out-Null

        $systemPath = Join-Path -Path $PSScriptRoot -ChildPath '..\test-data\system'
        Test-Path $systemPath | Should -BeTrue

        $manifest = Join-Path $systemPath 'fixtures.json'
        Test-Path $manifest | Should -BeTrue

        $generated = Join-Path $systemPath 'fixtures.generated.json'

        $content = $null
        try { $content = Get-Content -Path $manifest -Raw | ConvertFrom-Json } catch { $content = $null }

        if (-not $content) {
            $candidates = @(Join-Path $PSScriptRoot 'Generate-SystemFixtures.ps1', Join-Path $PSScriptRoot 'helpers\Generate-SystemFixtures.ps1')
            foreach ($cand in $candidates) {
                if (Test-Path $cand) {
                    try { & $cand -TargetFolder $systemPath -Quiet ; break } catch { Write-Verbose "integration.system-testdata: probe candidate failed: $($_.Exception.Message)" }
                }
            }
            try { $content = Get-Content -Path $manifest -Raw | ConvertFrom-Json } catch { $content = $null }
        }

        $found = @(Get-ChildItem -Path $systemPath -File -Recurse -ErrorAction SilentlyContinue)
        ($found.Count -gt 0) | Should -BeTrue

        ((Test-Path $generated) -or ($found.Count -gt 0)) | Should -BeTrue
    }
}

BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
    . "$PSScriptRoot/..\helpers/MockInvokeFFmpeg.ps1"
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}


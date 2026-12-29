<#
Example: Repair-InstagramMetadata_example.ps1
Enriches and processes Instagram data-export files using the full media pipeline.

Usage:
    .\Repair-InstagramMetadata_example.ps1 -InstagramExportPath 'C:\Instagram\export' -DestDir 'E:\insta_dest'
    .\Repair-InstagramMetadata_example.ps1 -InstagramExportPath 'C:\Instagram\export.zip' -DestDir 'E:\insta_dest'

    # Processed files land in <DestDir>/instagram
    # -Reset deletes <DestDir>/instagram and re-extracts the source zip. Intended for test-set runs.
    # Pipeline behaviour (geocoding, re-encode, etc.) is controlled via Global-Batch.json steps.*
#>
param(
    [Parameter(Mandatory = $false)][string]$InstagramExportPath = '',
    [Parameter(Mandatory = $true)][string]$DestDir = '',
    [Parameter(Mandatory = $false)][switch]$Reset
)

function Setup {
    if ([string]::IsNullOrWhiteSpace($InstagramExportPath)) {
        $localFixture = Join-Path $PSScriptRoot '..\tests\test-data\instagram'
        $InstagramExportPath = if (Test-Path -LiteralPath $localFixture) { $localFixture } else { 'E:/integration_tests/insta_test' }
    }

    $sanityPath = Join-Path $PSScriptRoot 'sanity-checks.ps1'
    if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }
    $helpersPath = Join-Path $PSScriptRoot 'example-helpers.ps1'
    if (Test-Path -LiteralPath $helpersPath) { . $helpersPath }

    $script:InstagramExportPath = script:Resolve-InputPath $InstagramExportPath
    $script:DestDir = script:Get-ExampleDestDir -DestDir $DestDir -ExampleName 'instagram'

    if ($Reset) {
        if (-not (script:Reset-InstagramExampleExport -InstagramExportPath $script:InstagramExportPath -DestDir $script:DestDir)) {
            exit 1
        }
    }

    if (-not [System.IO.Directory]::Exists($script:InstagramExportPath) -and
        -not (Test-Path -LiteralPath $script:InstagramExportPath)) {
        Write-Error "InstagramExportPath '$($script:InstagramExportPath)' not found. Aborting."
        exit 1
    }

    $ok = Ensure-ExamplePrereqs -Path $script:InstagramExportPath -RequireExifTool
    if (-not $ok) { exit 1 }

    script:Assert-RepairMediaFilesAvailable
}

function Run {
    $sw = script:Start-ExampleTimer
    try {
        script:Write-ExampleLaunchHeader -ScriptName 'Repair-InstagramMetadata' -BoundParameters $script:BoundParams
        $result = Repair-MediaFiles -Perf -Pipeline instagram -SourcePath $script:InstagramExportPath -DestDir $script:DestDir

        Write-Output ('Repair-InstagramMetadata complete: posts={0} stories={1} reels={2} orphans={3} gpsEmbedded={4} dupes={5} errors={6}' -f
            $result.PostsProcessed, $result.StoriesProcessed, $result.ReelsProcessed,
            $result.OrphansRenamed, $result.GPSEmbedded, $result.DuplicatesFound, $result.Errors)
    }
    catch { throw }
    finally { script:Write-ExampleElapsed -Timer $sw }
}

$script:BoundParams = $PSBoundParameters
Setup
Run

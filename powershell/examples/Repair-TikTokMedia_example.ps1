<#
Example: Repair-TikTokMedia_example.ps1
Downloads and processes a TikTok user data export using the full media pipeline.

Usage:
    .\Repair-TikTokMedia_example.ps1 -JsonPath 'C:\TikTok\user_data_tiktok.json' -DestDir 'E:\tiktok_dest'

    # Processed files land in <DestDir>/media/tiktok/<userName>/
    # Pipeline behaviour (geocoding, re-encode, thumbnails, etc.) is controlled via Global-Batch.json steps.*
#>
param(
    [Parameter(Mandatory = $false)][string]$JsonPath = '',
    [Parameter(Mandatory = $true)][string]$DestDir = ''
)

$script:BoundParams = $PSBoundParameters

if ([string]::IsNullOrWhiteSpace($JsonPath)) {
    $JsonPath = Join-Path $PSScriptRoot '..\tests\test-data\tiktok\user_data_tiktok.json'
}

function Setup {
    $sanityPath = Join-Path $PSScriptRoot 'sanity-checks.ps1'
    if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }
    $helpersPath = Join-Path $PSScriptRoot 'example-helpers.ps1'
    if (Test-Path -LiteralPath $helpersPath) { . $helpersPath }

    $script:JsonPath = script:Resolve-InputPath $JsonPath
    $script:DestDir  = script:Get-ExampleDestDir -DestDir $DestDir -ExampleName 'tiktok'

    if (-not (Test-Path -LiteralPath $script:JsonPath)) {
        Write-Error "JsonPath '$($script:JsonPath)' not found. Aborting."
        exit 1
    }

    $ok = Ensure-ExamplePrereqs -Path (Split-Path $script:JsonPath -Parent) -RequireExifTool
    if (-not $ok) { exit 1 }

    script:Assert-RepairMediaFilesAvailable
}

function Run {
    $sw = script:Start-ExampleTimer
    try {
        script:Write-ExampleLaunchHeader -ScriptName 'Repair-TikTokMedia' -BoundParameters $script:BoundParams
        $result = Repair-MediaFiles -Perf -Pipeline tiktok -SourcePath (Split-Path $script:JsonPath) -DestDir $script:DestDir

        Write-Output ('Repair-TikTokMedia complete: videos={0} covers={1} enriched={2} synced={3} dupes={4} errors={5}' -f
            $result.VideosDownloaded, $result.CoverImagesDownloaded,
            $result.MetadataEnriched, $result.DatesSynced,
            $result.DuplicatesFound, $result.Errors)
    }
    catch { throw }
    finally { script:Write-ExampleElapsed -Timer $sw }
}

Setup
Run

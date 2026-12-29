<#
Example: Repair-GalleryMedia_example.ps1
Full example: run the canonical `Repair-MediaFiles -Perf` pipeline (EXIF repair, MOV→MP4 conversion, date sync, and renaming).
Usage: .\Repair-GalleryMedia_example.ps1 -Path 'C:\MyPhotos' [-GalleryName 'MyGallery'] [-Pipeline gallery|subgallery] [-DestDir 'C:\dest']
       -Pipeline gallery    (default) main gallery run.
       -Pipeline subgallery named sub-gallery: single folder uses leaf name; directory of ZIPs fans out one sub-gallery per ZIP.
       -GalleryName         override the sub-gallery name (only meaningful with -Pipeline subgallery).
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = '.',
    [Parameter(Mandatory = $false)][string]$GalleryName,
    [Parameter(Mandatory = $false)]
    [ValidateSet('gallery', 'subgallery')]
    [string]$Pipeline = 'gallery',
    [Parameter(Mandatory = $false)][string]$DestDir
)

function Setup {
    $sanityPath = Join-Path $PSScriptRoot 'sanity-checks.ps1'
    if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }
    $helpersPath = Join-Path $PSScriptRoot 'example-helpers.ps1'
    if (Test-Path -LiteralPath $helpersPath) { . $helpersPath }

    $Path = script:Resolve-InputPath $Path
    $DestDir = script:Get-ExampleDestDir -DestDir $DestDir -ExampleName 'gallery'

    $ok = Ensure-ExamplePrereqs -Path $Path -RequireExifTool
    if (-not $ok) { exit 1 }

    script:Assert-RepairMediaFilesAvailable
}

function Run {
    $sw = script:Start-ExampleTimer
    try {
        script:Write-ExampleLaunchHeader -ScriptName 'Repair-GalleryMedia' -BoundParameters $script:BoundParams
        $callArgs = @{ SourcePath = $Path; Pipeline = $Pipeline; Perf = $true }
        if ($DestDir) { $callArgs.DestDir = $DestDir }
        if ($script:BoundParams.ContainsKey('GalleryName')) { $callArgs.GalleryName = $GalleryName }
        $result = Repair-MediaFiles @callArgs
    }
    catch { throw }
    finally { script:Write-ExampleElapsed -Timer $sw }
}

$script:BoundParams = $PSBoundParameters
Setup
Run

function Import-MediaFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath = '.',
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][string]$GalleryName,

        [Parameter(Mandatory = $false)][switch]$Perf,

        [Parameter(Mandatory = $false)]
        [ValidateSet('gallery', 'subgallery', 'snapchat', 'instagram', 'tiktok')]
        [string]$Pipeline = 'gallery',

        [Parameter(Mandatory = $false)]
        [ValidateSet('Repair', 'Rename', 'Convert', 'Enrich', 'Sync', 'Thumbnail', 'Integrity', 'Nsfw', 'Screenshots')]
        [string]$Step
    )

    return Repair-MediaFiles @PSBoundParameters
}

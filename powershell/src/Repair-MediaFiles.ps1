function Repair-MediaFilesInternal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath = '.',
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$Perf,
        [Parameter(Mandatory = $false)]
        [ValidateSet('gallery', 'subgallery', 'snapchat', 'instagram', 'tiktok')]
        [string]$Pipeline = 'gallery',
        # Sub-gallery name override. Only meaningful with -Pipeline subgallery.
        # When supplied, all source ZIPs are treated as one named gallery instead of fanning out.
        [Parameter(Mandatory = $false)][string]$GalleryName,
        [Parameter(Mandatory = $false)]
        [ValidateSet('Repair', 'Rename', 'Convert', 'Enrich', 'Sync', 'Thumbnail', 'Integrity', 'Nsfw', 'Screenshots')]
        [string]$Step
    )

    function Invoke-RepairMediaTimedStep {
        param(
            [Parameter(Mandatory = $true)][string]$Label,
            [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock
        )

        if (-not $Perf) {
            return & $ScriptBlock
        }

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            return & $ScriptBlock
        }
        finally {
            $sw.Stop()
            Write-ProcessingPerfStep -Label $Label -Elapsed $sw.Elapsed
        }
    }

    if (-not $PSBoundParameters.ContainsKey('DestDir') -or [string]::IsNullOrWhiteSpace($DestDir)) {
        $DestDir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'MediaProcessing'
    }

    if ($PSBoundParameters.ContainsKey('Step') -and -not [string]::IsNullOrWhiteSpace($Step)) {
        switch ($Step) {
            'Repair'    { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Repair-ExifMetadata' -ScriptBlock { Repair-ExifMetadata -Path $SourcePath } }
            'Rename'    {
                Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Rename-LivePhotos' -ScriptBlock { Rename-LivePhotos -Path $SourcePath }
                Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Rename-Photos' -ScriptBlock { Rename-Photos -Path $SourcePath }
                return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Rename-Videos' -ScriptBlock { Rename-Videos -Path $SourcePath }
            }
            'Convert'   { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Convert-MovToMp4' -ScriptBlock { Convert-MovToMp4 -Path $SourcePath } }
            'Enrich'    { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Enrich-MediaMetadata' -ScriptBlock { Enrich-MediaMetadata -Path $SourcePath } }
            'Sync'      { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Sync-FileDates' -ScriptBlock { Sync-FileDates -Path $SourcePath } }
            'Thumbnail' { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Add-EmbeddedThumbnail' -ScriptBlock { Add-EmbeddedThumbnail -Path $SourcePath } }
            'Integrity' { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Check-Integrity' -ScriptBlock { Check-Integrity -Path $SourcePath -CorruptFolder (Join-Path $SourcePath 'Corrupt') } }
            'Nsfw'      { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Detect-NsfwImages' -ScriptBlock { Detect-NsfwImages -Path $SourcePath } }
            'Screenshots' { return Invoke-RepairMediaTimedStep -Label 'Repair-MediaFiles/Rename-Screenshots' -ScriptBlock { Rename-Screenshots -Path $SourcePath } }
        }
    }

    if ($Perf) { Start-ProcessingPerfTrace -Label ("Repair-MediaFiles/{0}" -f $Pipeline) }
    try {
        switch ($Pipeline) {
            'gallery' {
                return Repair-GalleryMedia -SourcePath $SourcePath -DestDir $DestDir -Perf:$Perf
            }
            'subgallery' {
                $subGalleryName = if (-not [string]::IsNullOrWhiteSpace($GalleryName)) { $GalleryName } else { Split-Path -Path $SourcePath -Leaf }
                return Repair-GalleryMedia -SourcePath $SourcePath -DestDir $DestDir -GalleryName $subGalleryName -Perf:$Perf
            }
            'snapchat' {
                return Repair-SnapchatMedia -SourcePath $SourcePath -DestDir $DestDir -Perf:$Perf
            }
            'instagram' {
                return Repair-InstagramMedia -SourcePath $SourcePath -DestDir $DestDir -Perf:$Perf
            }
            'tiktok' {
                $jsonPath = Join-Path $SourcePath 'user_data_tiktok.json'
                return Repair-TikTokMedia -JsonPath $jsonPath -DestDir $DestDir -Perf:$Perf
            }
        }
    }
    finally {
        if ($Perf) { Stop-ProcessingPerfTrace }
    }
}

# TikTokProcessing.ps1
# Helper functions for parsing TikTok user data export JSON and enriching
# batch records with TikTok metadata.
# Called by Repair-TikTokMedia.ps1.
#
# Functions:
#   ConvertFrom-TikTokField        — normalise N/A / empty values to $null
#   Read-TikTokJson                — parse user_data_tiktok.json into a structured object
#   ConvertTo-ExifDateString       — convert TikTok date string to EXIF date format
#   Get-TikTokVideoKeywords        — build keyword array from a video list entry
#   Invoke-TikTokFileDownload      — download a single file from a TikTok CDN URL
#   Set-TikTokMediaMetadata        — queue AllDates / description / keywords on a batch record
#   Download-TikTokProfileAssets    — download TikTok profile photo and profile video assets
#   Download-TikTokVideoEntries     — download TikTok videos and cover images from export entries
#   Build-TikTokBatch              — build canonical batch JSON from downloaded TikTok records
#   Invoke-TikTokWriteBack           — move TikTok work files to final destination and embed covers

# ---------------------------------------------------------------------------
# ConvertFrom-TikTokField
# Returns $null when the value is null, empty, or the TikTok placeholder "N/A".
# ---------------------------------------------------------------------------
function ConvertFrom-TikTokField {
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)][object]$Value
    )
    if ($null -eq $Value) { return $null }
    $s = [string]$Value
    if ($s -eq '' -or $s -eq 'N/A' -or $s -eq 'None') { return $null }
    return $s
}

# ---------------------------------------------------------------------------
# Read-TikTokJson
# Parses a TikTok user data export JSON file and returns a structured object.
#
# Returns PSCustomObject:
#   UserName     (string)   — from Profile And Settings > Profile Info > ProfileMap.userName
#   ProfilePhoto (string)   — CDN URL or $null
#   ProfileVideo (string)   — CDN URL or $null
#   VideoList    (object[]) — array of video entries from Post > Posts > VideoList
# ---------------------------------------------------------------------------
function Read-TikTokJson {
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)][string]$JsonPath
    )

    if (-not (Test-Path -LiteralPath $JsonPath)) {
        throw "Read-TikTokJson: JSON file not found at '$JsonPath'."
    }

    $raw = Get-Content -LiteralPath $JsonPath -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Read-TikTokJson: JSON file '$JsonPath' is empty."
    }

    try {
        $data = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Read-TikTokJson: Failed to parse '$JsonPath': $($_.Exception.Message)"
    }

    # Profile Info is nested under "Profile And Settings" > "Profile Info" > "ProfileMap"
    $profileMap = $null
    $profileSection = $data.PSObject.Properties['Profile And Settings']
    if ($profileSection) {
        $profileInfo = $profileSection.Value.PSObject.Properties['Profile Info']
        if ($profileInfo) {
            $profileMap = $profileInfo.Value.PSObject.Properties['ProfileMap']
            if ($profileMap) { $profileMap = $profileMap.Value }
        }
    }

    $userName     = $null
    $profilePhoto = $null
    $profileVideo = $null

    if ($null -ne $profileMap) {
        $userName     = ConvertFrom-TikTokField -Value $profileMap.PSObject.Properties['userName']?.Value
        $profilePhoto = ConvertFrom-TikTokField -Value $profileMap.PSObject.Properties['profilePhoto']?.Value
        $profileVideo = ConvertFrom-TikTokField -Value $profileMap.PSObject.Properties['profileVideo']?.Value
    }

    if ([string]::IsNullOrWhiteSpace($userName)) {
        $userName = 'tiktok_user'
    }

    # Sanitise userName for use as a folder name
    $userName = $userName -replace '[\\/:*?"<>|]', '_'

    # Video list: Post > Posts > VideoList
    $videoList = @()
    $postSection = $data.PSObject.Properties['Post']
    if ($postSection) {
        $posts = $postSection.Value.PSObject.Properties['Posts']
        if ($posts) {
            $vl = $posts.Value.PSObject.Properties['VideoList']
            if ($vl -and $null -ne $vl.Value) {
                $videoList = @($vl.Value)
            }
        }
    }

    return [PSCustomObject]@{
        UserName     = $userName
        ProfilePhoto = $profilePhoto
        ProfileVideo = $profileVideo
        VideoList    = $videoList
    }
}

# ---------------------------------------------------------------------------
# Get-TikTokVideoKeywords
# Builds a keyword array from a TikTok video list entry.
# Each non-empty field is formatted as "fieldName: value".
# Fields treated as empty when null, "", or "N/A".
# ---------------------------------------------------------------------------
function Get-TikTokVideoKeywords {
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][object]$Entry
    )

    $keywords = [System.Collections.ArrayList]::new()

    $fieldMap = [ordered]@{
        AIGeneratedContent  = 'AIGeneratedContent'
        Sound               = 'Sound'
        Location            = 'Location'
        AddYoursText        = 'AddYoursText'
        AlternateText       = 'AlternateText'
        NumberOfCollections = 'NumberOfCollections'
        Likes               = 'Likes'
        WhoCanView          = 'WhoCanView'
    }

    foreach ($field in $fieldMap.Keys) {
        $raw = $Entry.PSObject.Properties[$field]
        if ($null -eq $raw) { continue }
        $val = ConvertFrom-TikTokField -Value $raw.Value
        if ($null -ne $val) {
            [void]$keywords.Add("$($fieldMap[$field]): $val")
        }
    }

    return @($keywords)
}

# ---------------------------------------------------------------------------
# Invoke-TikTokFileDownload
# Downloads a single file from a TikTok CDN URL to $DestPath.
# Logs a Warning (console + structured log) on failure.
# Returns PSCustomObject { Success; Error }
# ---------------------------------------------------------------------------
function Invoke-TikTokFileDownload {
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $false)][string]$Url,
        [Parameter(Mandatory = $false)][string]$DestPath,
        [Parameter(Mandatory = $false)][string]$FunctionName = 'Repair-TikTokMedia'
    )

    if ([string]::IsNullOrWhiteSpace($Url) -or [string]::IsNullOrWhiteSpace($DestPath)) {
        $why = if ([string]::IsNullOrWhiteSpace($Url)) { 'URL is empty' } else { 'DestPath is empty' }
        Write-ProcessingLog -Level 'Warning' -EventType 'DownloadFailed' -Function $FunctionName `
            -Message "Skipping download: $why"
        return [PSCustomObject]@{ Success = $false; Error = $why }
    }

    $headers = @{
        'User-Agent'      = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'
        'Referer'         = 'https://www.tiktok.com/'
        'Accept'          = 'image/avif,image/webp,image/apng,video/mp4,*/*;q=0.8'
        'Accept-Language' = 'en-US,en;q=0.9'
        'Accept-Encoding' = 'gzip, deflate, br'
        'sec-fetch-dest'  = 'empty'
        'sec-fetch-mode'  = 'cors'
        'sec-fetch-site'  = 'cross-site'
    }
    try {
        Invoke-WebRequest -Uri $Url -OutFile $DestPath -UseBasicParsing -Headers $headers -ErrorAction Stop
        return [PSCustomObject]@{ Success = $true; Error = $null }
    }
    catch {
        $msg = "Failed to download '$Url' to '$DestPath': $($_.Exception.Message)"
        Write-Warning $msg
        Write-ProcessingLog -Level 'Warning' -EventType 'DownloadFailed' -Function $FunctionName `
            -Message $msg
        return [PSCustomObject]@{ Success = $false; Error = $msg }
    }
}

# ---------------------------------------------------------------------------
# Set-TikTokMediaMetadata
# Queues AllDates, description, and keywords on a batch record via Set-PendingMeta.
# Fields absent or equal to N/A are skipped.
# ---------------------------------------------------------------------------
function Set-TikTokMediaMetadata {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $true)][object]$Entry
    )

    $fields = [ordered]@{}

    # Date — AllDates sets DateTimeOriginal + CreateDate + MediaCreateDate
    $exifDate = ConvertTo-ExifDateString -InputDate $Entry.Date
    if (-not [string]::IsNullOrWhiteSpace($exifDate)) {
        $fields['AllDates'] = $exifDate
    }

    # Description from Title
    $title = ConvertFrom-TikTokField -Value $Entry.PSObject.Properties['Title']?.Value
    if (-not [string]::IsNullOrWhiteSpace($title)) {
        $fields['XMP:Description']        = $title
        $fields['IPTC:Caption-Abstract']  = $title
        $fields['EXIF:ImageDescription']  = $title
    }

    $keywords = Get-TikTokVideoKeywords -Entry $Entry

    if ($PSCmdlet.ShouldProcess($Record.originalFileName, 'Set TikTok metadata')) {
        if ($keywords.Count -gt 0) {
            Set-PendingMeta -Record $Record -Fields $fields -AppendKeywords $keywords
        }
        else {
            Set-PendingMeta -Record $Record -Fields $fields
        }
    }
}

# ---------------------------------------------------------------------------
# Download-TikTokProfileAssets
# Downloads profile photo and profile video assets to the TikTok output folder.
# ---------------------------------------------------------------------------
function Download-TikTokProfileAssets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$TikTokData,
        [Parameter(Mandatory = $true)][string]$UserFolder,
        [Parameter(Mandatory = $true)][string]$FunctionName
    )

    if ($null -eq $TikTokData) { return }

    if ($TikTokData.ProfilePhoto) {
        $ppExt = '.webp'
        $ppMatch = [System.IO.Path]::GetExtension(($TikTokData.ProfilePhoto -split '[?#]')[0])
        if ($ppMatch -match '^[.][a-zA-Z0-9]+$') { $ppExt = $ppMatch.ToLower() }

        $ppDest = Join-Path $UserFolder "profilePhoto$ppExt"
        $ppResult = Invoke-TikTokFileDownload -Url $TikTokData.ProfilePhoto -DestPath $ppDest -FunctionName $FunctionName
        if ($ppResult.Success) {
            Write-Verbose "${FunctionName}: profilePhoto saved to '$ppDest'."
        }
    }

    if ($TikTokData.ProfileVideo) {
        $pvDest = Join-Path $UserFolder 'ProfileVideo.mp4'
        $pvResult = Invoke-TikTokFileDownload -Url $TikTokData.ProfileVideo -DestPath $pvDest -FunctionName $FunctionName
        if ($pvResult.Success) {
            Write-Verbose "${FunctionName}: profileVideo saved to '$pvDest'."
        }
    }
}

# ---------------------------------------------------------------------------
# Download-TikTokVideoEntries
# Downloads TikTok video and cover files from export entries.
# Returns PSCustomObject { DownloadedRecords; CoverMap; VideosDownloaded; CoverImagesDownloaded }
# ---------------------------------------------------------------------------
function Download-TikTokVideoEntries {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$VideoList,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $true)][string]$FunctionName,
        [Parameter(Mandatory = $false)][int]$MaxConsecutiveFails = 5
    )

    $coversDir = Join-Path $WorkDir 'covers'
    if (-not (Test-Path -LiteralPath $coversDir)) {
        New-Item -Path $coversDir -ItemType Directory -Force | Out-Null
    }

    $downloadedRecords = [System.Collections.ArrayList]::new()
    $coverMap = @{}
    $consecutiveFails = 0
    $videosDownloaded = 0
    $coverImagesDownloaded = 0

    for ($vi = 0; $vi -lt $VideoList.Count; $vi++) {
        $entry = $VideoList[$vi]
        $rawLink = ConvertFrom-TikTokField -Value $entry.PSObject.Properties['Link']?.Value
        if ([string]::IsNullOrWhiteSpace($rawLink)) {
            Write-ProcessingLog -Level 'Warning' -EventType 'SkippedEntry' -Function $FunctionName `
                -Message "Entry $vi has no Link — skipped."
            continue
        }

        $linkUrls = @($rawLink -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
        $entryDownloaded = $false

        foreach ($link in $linkUrls) {
            $isVideo = $link -match 'tiktokv\.us/storage/v1/' -or $link -match '\.mp4'
            $vidExt = if ($isVideo) { '.mp4' } elseif ($link -match '\.(jpe?g|png)') { $Matches[0].ToLower() } else { '.webp' }
            $recId = [guid]::NewGuid().ToString('N')
            $videoTemp = Join-Path $WorkDir "$recId$vidExt"
            $vidResult = Invoke-TikTokFileDownload -Url $link -DestPath $videoTemp -FunctionName $FunctionName

            if (-not $vidResult.Success) {
                if (-not $entryDownloaded) {
                    $consecutiveFails++
                    if ($videosDownloaded -eq 0 -and $consecutiveFails -ge $MaxConsecutiveFails) {
                        $errMsg = 'TikTok export URLs appear to have expired. Re-export your data from TikTok and retry.'
                        Write-ProcessingLog -Level 'Error' -EventType 'ExpiredExport' -Function $FunctionName `
                            -Message $errMsg
                        throw $errMsg
                    }
                }
                continue
            }

            $isFirstUrl = -not $entryDownloaded
            $entryDownloaded = $true
            $videosDownloaded++
            $consecutiveFails = 0

            $coverPath = $null
            if ($isVideo -and $isFirstUrl) {
                $coverUrl = ConvertFrom-TikTokField -Value $entry.PSObject.Properties['CoverImage']?.Value
                if (-not [string]::IsNullOrWhiteSpace($coverUrl)) {
                    $coverExt = '.jpg'
                    $coverTemp = Join-Path $coversDir "${recId}_cover$coverExt"
                    $covResult = Invoke-TikTokFileDownload -Url $coverUrl -DestPath $coverTemp -FunctionName $FunctionName
                    if ($covResult.Success) {
                        $coverPath = $coverTemp
                        $coverImagesDownloaded++
                    }
                }
            }

            [void]$downloadedRecords.Add([PSCustomObject]@{
                RecordId  = $recId
                VideoPath = $videoTemp
                CoverPath = $coverPath
                Entry     = $entry
            })

            if ($coverPath) {
                $coverMap[$recId] = $coverPath
            }
        }
    }

    return [PSCustomObject]@{
        DownloadedRecords    = $downloadedRecords
        CoverMap             = $coverMap
        VideosDownloaded     = $videosDownloaded
        CoverImagesDownloaded = $coverImagesDownloaded
    }
}

# ---------------------------------------------------------------------------
# Build-TikTokBatch
# Builds a canonical batch object from downloaded TikTok records.
# ---------------------------------------------------------------------------
function Build-TikTokBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$DownloadedRecords,
        [Parameter(Mandatory = $true)][string]$WorkDir
    )

    $batchFiles = [System.Collections.ArrayList]::new()

    foreach ($dr in $DownloadedRecords) {
        if (-not [System.IO.File]::Exists($dr.VideoPath)) { continue }

        $fi = [System.IO.FileInfo]::new($dr.VideoPath)
        $ext = $fi.Extension.ToLower()
        $bFile = [PSCustomObject]@{
            id               = $dr.RecordId
            sourcePath       = $WorkDir
            originalFileName = $fi.Name
            resolvedPath     = $dr.VideoPath
            fileType         = if ($ext -in @('.mp4', '.mov', '.avi', '.mkv', '.webm')) { 'video' } else { 'image' }
            fileSizeInKb     = [math]::Round($fi.Length / 1KB)
            originalFileDate = $fi.LastWriteTime
            metaDate         = ''
            originalMeta     = [PSCustomObject]@{ Software = '{"transType":"1","source":"1"}' }
            updatedMeta      = $null
            pendingMeta      = $null
            pendingKeywords  = $null
            steps            = ''
            tiktokRecordId   = $dr.RecordId
        }

        Set-TikTokMediaMetadata -Record $bFile -Entry $dr.Entry
        $exifDate = ConvertTo-ExifDateString -InputDate ($dr.Entry.PSObject.Properties['Date']?.Value)
        if (-not [string]::IsNullOrWhiteSpace($exifDate)) {
            $bFile.metaDate = $exifDate -replace '^(\d{4}):(\d{2}):(\d{2})', '$1-$2-$3'
        }

        [void]$batchFiles.Add($bFile)
    }

    return [PSCustomObject]@{
        schemaVersion = '1.0'
        generatedAt   = (Get-Date).ToString('o')
        sourcePath    = $WorkDir
        folders       = @(
            [PSCustomObject]@{
                folderPath = $WorkDir
                files      = $batchFiles.ToArray()
            }
        )
    }
}

# ---------------------------------------------------------------------------
# Invoke-TikTokWriteBack
# Moves cleaned TikTok work files to the final destination and embeds cover images.
# ---------------------------------------------------------------------------
function Invoke-TikTokWriteBack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][string]$UserFolder,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $true)][hashtable]$CoverMap
    )

    $coverArgs = [System.Collections.ArrayList]::new()
    $wbBatch = $null

    try {
        $wbBatch = Read-BatchJson -Path $BatchJsonPath
        foreach ($wbFolder in $wbBatch.folders) {
            if (-not $wbFolder) { continue }
            foreach ($wbFile in $wbFolder.files) {
                if (-not $wbFile -or $wbFile.corrupt -or $wbFile.quarantined) { continue }
                $destName = if ($wbFile.updatedFileName) { $wbFile.updatedFileName } else { $wbFile.originalFileName }
                $wbSrcPath = $wbFile.resolvedPath

                if ($wbSrcPath -and -not [System.IO.File]::Exists($wbSrcPath)) {
                    $alt = Join-Path ([System.IO.Path]::GetDirectoryName($wbSrcPath)) $destName
                    if ([System.IO.File]::Exists($alt)) { $wbSrcPath = $alt }
                }

                if (-not $wbSrcPath -or -not [System.IO.File]::Exists($wbSrcPath)) { continue }

                $dest = Resolve-FlatDestinationPath -DestRoot $UserFolder -FileName $destName
                try {
                    [System.IO.File]::Move($wbSrcPath, $dest)
                }
                catch {
                    Write-Verbose "Invoke-TikTokWriteBack: move failed '$wbSrcPath': $($_.Exception.Message)"
                    $Stats['Errors']++
                    continue
                }

                if ([System.IO.File]::Exists($dest)) {
                    $destLeaf = [System.IO.Path]::GetFileName($dest)
                    $wbFile | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $dest -Force
                    $wbFile | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue $destLeaf -Force
                    $wbFile | Add-Member -NotePropertyName 'updatedFolder' -NotePropertyValue $null -Force

                    $metaForDt = if ($wbFile.PSObject.Properties['updatedMeta'] -and $wbFile.updatedMeta) { $wbFile.updatedMeta } elseif ($wbFile.PSObject.Properties['originalMeta'] -and $wbFile.originalMeta) { $wbFile.originalMeta } else { $null }
                    $wbDate = if ($metaForDt) { Get-BestExifDate -Rec $metaForDt -ExtLower ([System.IO.Path]::GetExtension($dest).TrimStart('.').ToLower()) } else { $null }
                    if ($wbDate) {
                        $wbDate = script:Ensure-DateLocal $wbDate
                        [System.IO.File]::SetCreationTime($dest, $wbDate)
                        [System.IO.File]::SetLastWriteTime($dest, $wbDate)
                    }

                    $recId = $wbFile.PSObject.Properties['tiktokRecordId']?.Value
                    $destExtLower = [System.IO.Path]::GetExtension($dest).ToLower()
                    if ($recId -and $CoverMap.ContainsKey($recId) -and $destExtLower -eq '.mp4') {
                        $cvPath = $CoverMap[$recId]
                        if ([System.IO.File]::Exists($cvPath)) {
                            [void]$coverArgs.Add([PSCustomObject]@{ VideoPath = $dest; CoverPath = $cvPath })
                        }
                    }
                }
            }
        }

        if ($wbBatch) {
            try { [void](Write-BatchJson -BatchObject $wbBatch -Path $BatchJsonPath) }
            catch { Write-Verbose "Invoke-TikTokWriteBack: batch write failed — $($_.Exception.Message)"; $Stats['Errors']++ }
        }
    }
    catch {
        Write-Verbose "Invoke-TikTokWriteBack: failed — $($_.Exception.Message)"
        $Stats['Errors']++
    }

    if ($coverArgs.Count -gt 0) {
        $thumbArgFile = Join-Path ([System.IO.Path]::GetTempPath()) "tiktok_thumb_$PID.txt"
        try {
            $thumbLines = [System.Collections.ArrayList]::new()
            foreach ($ca in $coverArgs) {
                [void]$thumbLines.Add("-ThumbnailImage<=$($ca.CoverPath)")
                [void]$thumbLines.Add('-overwrite_original')
                [void]$thumbLines.Add($ca.VideoPath)
                [void]$thumbLines.Add('-execute')
            }
            [System.IO.File]::WriteAllLines($thumbArgFile, $thumbLines, [System.Text.UTF8Encoding]::new($false))
            $null = Invoke-ExifTool '-@' $thumbArgFile
            $Stats['ThumbnailsEmbedded'] += $coverArgs.Count
        }
        catch {
            Write-Verbose "Invoke-TikTokWriteBack: cover thumbnail embedding failed — $($_.Exception.Message)"
            $Stats['Errors']++
        }
        finally {
            if (Test-Path -LiteralPath $thumbArgFile) { Remove-Item -LiteralPath $thumbArgFile -Force -ErrorAction SilentlyContinue }
        }
    }
}

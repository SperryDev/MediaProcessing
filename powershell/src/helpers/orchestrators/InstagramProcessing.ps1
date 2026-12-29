# InstagramProcessing.ps1
# Helper functions for parsing and enriching Instagram data export metadata.
# Called by Repair-InstagramMetadata.ps1.
#
# Functions:
#   Read-InstagramJsonFiles      — parse Instagram JSON files into a URI-keyed hashtable
#   ConvertFrom-InstagramTimestamp — convert Unix epoch to LocalDateTime
#   Get-InstagramExifData        — extract date, GPS, caption, hashtags from an Instagram record
#   Get-InstagramHashtags        — extract hashtag strings from a caption
#   Set-InstagramMediaMetadata   — annotate a batch file record with Instagram metadata

# ---------------------------------------------------------------------------
# Read-InstagramJsonFiles
# Scans $ActivityPath for Instagram media JSON files and returns a hashtable
# keyed by normalized URI → Instagram record.  First-seen wins on duplicates.
#
# Supported file names and root keys:
#   posts_*.json        → root key 'ig_posts'           (or bare array)
#   stories.json        → root key 'ig_stories'         (or bare array)
#                          Stories variant: entry has { uri: '...', title: '...', media: null }
#   reels.json          → root key 'ig_reels_media'      (or bare array)
#   archived_posts.json → root key 'ig_archived_post_media' (or bare array)
#   profile_photos.json → root key 'ig_profile_picture' (or bare array)
# ---------------------------------------------------------------------------
function Read-InstagramJsonFiles {
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ActivityPath
    )

    $map = @{}

    if (-not (Test-Path -LiteralPath $ActivityPath)) {
        Write-Verbose "Read-InstagramJsonFiles: path '$ActivityPath' not found — returning empty map."
        return $map
    }

    # File-to-rootKey mapping
    $fileSpecs = @(
        @{ Pattern = 'posts_*.json'; RootKey = 'ig_posts' }
        @{ Pattern = 'stories.json'; RootKey = 'ig_stories' }
        @{ Pattern = 'reels.json'; RootKey = 'ig_reels_media' }
        @{ Pattern = 'archived_posts.json'; RootKey = 'ig_archived_post_media' }
        @{ Pattern = 'profile_photos.json'; RootKey = 'ig_profile_picture' }
    )

    foreach ($spec in $fileSpecs) {
        $files = @(Get-ChildItem -LiteralPath $ActivityPath -Filter $spec.Pattern -File -ErrorAction SilentlyContinue)
        foreach ($file in $files) {
            try {
                $raw = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
                if ([string]::IsNullOrWhiteSpace($raw)) { continue }
                $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
            }
            catch {
                Write-Verbose "Read-InstagramJsonFiles: failed to parse '$($file.Name)': $($_.Exception.Message)"
                continue
            }

            # Resolve the array of records — support wrapper object or bare array.
            [object[]]$records = @()
            if ($parsed -is [array]) {
                $records = $parsed
            }
            elseif ($null -ne $parsed -and ($parsed.PSObject.Properties.Name -contains $spec.RootKey)) {
                $inner = $parsed.($spec.RootKey)
                if ($inner -is [array]) { $records = $inner }
                elseif ($null -ne $inner) { $records = @($inner) }
            }
            else {
                # Unknown structure — try enumerating direct children
                $records = @($parsed)
            }

            foreach ($rec in $records) {
                if ($null -eq $rec) { continue }

                # Resolve the media array.  Each record may be:
                #   { media: [ { uri, title, ... } ] }            — normal post/reel/archived
                #   { uri, title, ... }                           — story direct-uri variant
                $mediaEntries = @()

                $propNames = $rec.PSObject.Properties.Name
                $hasUri = $propNames -contains 'uri'
                $hasMedia = $propNames -contains 'media'

                if ($hasUri -and (-not $hasMedia -or $null -eq $rec.media)) {
                    # Story direct-uri variant — the record itself IS the media entry
                    $mediaEntries = @($rec)
                }
                elseif ($hasMedia -and $null -ne $rec.media) {
                    $mArr = $rec.media
                    if ($mArr -is [array]) { $mediaEntries = $mArr }
                    else { $mediaEntries = @($mArr) }
                }
                else {
                    continue
                }

                # PostTitle / caption comes from the outer record
                $postTitle = [string]$rec.title

                foreach ($entry in $mediaEntries) {
                    if ($null -eq $entry) { continue }
                    $rawUri = [string]$entry.uri
                    if ([string]::IsNullOrWhiteSpace($rawUri)) { continue }

                    # Normalize URI: unescape percent-encoding, unify path separators, strip leading /
                    $normUri = ([Uri]::UnescapeDataString($rawUri) -replace '\\', '/').TrimStart('/')

                    if ($map.ContainsKey($normUri)) { continue }   # first-seen wins

                    # Build an enriched record for the map entry
                    $mediaTs = $null
                    if ($entry.PSObject.Properties.Name -contains 'creation_timestamp') { $mediaTs = $entry.creation_timestamp }

                    $postTs = $null
                    if ($rec.PSObject.Properties.Name -contains 'creation_timestamp') { $postTs = $rec.creation_timestamp }

                    $exifData = $null
                    if ($entry.PSObject.Properties.Name -contains 'media_metadata' -and $null -ne $entry.media_metadata) {
                        if ($entry.media_metadata.PSObject.Properties.Name -contains 'photo_exif_data') {
                            $exifData = $entry.media_metadata.photo_exif_data
                        }
                        elseif ($entry.media_metadata.PSObject.Properties.Name -contains 'video_metadata' -and
                                $null -ne $entry.media_metadata.video_metadata -and
                                $entry.media_metadata.video_metadata.PSObject.Properties.Name -contains 'exif_data') {
                            $exifData = $entry.media_metadata.video_metadata.exif_data
                        }
                    }

                    $mapRec = [PSCustomObject]@{
                        NormUri        = $normUri
                        OrigUri        = $rawUri
                        PostTitle      = $postTitle
                        MediaTimestamp = $mediaTs
                        PostTimestamp  = $postTs
                        ExifData       = $exifData
                        SourceFile     = $file.Name
                    }
                    $map[$normUri] = $mapRec
                }
            }
        }
    }

    Write-Verbose ("Read-InstagramJsonFiles: mapped {0} media entries from '$ActivityPath'." -f $map.Count)
    return $map
}

# ---------------------------------------------------------------------------
# Measure-InstagramInputSize
# Estimates the uncompressed input size for an Instagram export.
# Uses ZIP central directory metadata or folder size for extracted inputs.
# ---------------------------------------------------------------------------
function Measure-InstagramInputSize {
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$ExportPath
    )

    $inputBytes = 0L
    $isZipInput = $false

    if ((Test-Path -LiteralPath $ExportPath -PathType Leaf) -and $ExportPath.ToLower().EndsWith('.zip')) {
        $isZipInput = $true
        $inputBytes = Measure-ZipUncompressedBytes -ZipPath $ExportPath
    }
    elseif (Test-Path -LiteralPath $ExportPath -PathType Container) {
        $zipFiles = @(Get-ChildItem -LiteralPath $ExportPath -File -Filter '*.zip' -ErrorAction SilentlyContinue)
        if ($zipFiles.Count -gt 0) {
            $isZipInput = $true
            foreach ($zip in $zipFiles) {
                $inputBytes += Measure-ZipUncompressedBytes -ZipPath $zip.FullName
            }
        }
        else {
            $mediaRoot = Join-Path $ExportPath 'media'
            if (Test-Path -LiteralPath $mediaRoot) {
                $size = Get-FolderSize -Path $mediaRoot -Recurse
                if ($size -gt 0) { $inputBytes = [long]$size }
            }
        }
    }

    $ramNeededBytes = if ($isZipInput) {
        [long]([math]::Max([long]($inputBytes * 1.2) + 50MB, 512MB))
    }
    else {
        [long]([math]::Max($inputBytes + 50MB, 256MB))
    }

    return [PSCustomObject]@{
        InputBytes     = $inputBytes
        RamNeededBytes = $ramNeededBytes
        IsZipInput     = $isZipInput
    }
}

# ---------------------------------------------------------------------------
# ConvertFrom-InstagramTimestamp
# Converts a Unix epoch (integer seconds) to a local DateTime.
# Returns $null for missing, zero, or negative values.
# ---------------------------------------------------------------------------
function ConvertFrom-InstagramTimestamp {
    [OutputType([nullable[datetime]])]
    param(
        [object]$Timestamp
    )

    if ($null -eq $Timestamp) { return $null }
    $ts = 0L
    if (-not [long]::TryParse([string]$Timestamp, [ref]$ts)) { return $null }
    if ($ts -le 0) { return $null }
    try {
        return [DateTimeOffset]::FromUnixTimeSeconds($ts).LocalDateTime
    }
    catch {
        return $null
    }
}

# ---------------------------------------------------------------------------
# ConvertFrom-MojibakeText
# Best-effort fix for UTF-8 text that was decoded as Latin-1/Windows-1252,
# e.g. "Clown outfitâ¨" -> "Clown outfit✨".
# Returns the input unchanged when no improvement is detected.
# ---------------------------------------------------------------------------
function ConvertFrom-MojibakeText {
    [OutputType([string])]
    param(
        [string]$Text
    )

    if ([string]::IsNullOrWhiteSpace($Text)) { return $Text }

    function script:Get-MojibakeScore {
        param([string]$Value)
        if ([string]::IsNullOrEmpty($Value)) { return 0 }
        $score = 0
        foreach ($ch in $Value.ToCharArray()) {
            $code = [int][char]$ch
            if ($code -ge 0x80 -and $code -le 0x9F) { $score += 2 } # C1 control range
            if ($ch -eq 'Â' -or $ch -eq 'Ã' -or $ch -eq 'â' -or $ch -eq 'ð') { $score++ }
        }
        return $score
    }

    # Fast path: only attempt repair when text looks suspicious.
    if (($Text -notmatch '[ÂÃâð]') -and ($Text -notmatch '[\x80-\x9F]')) {
        return $Text
    }

    try {
        $origScore = script:Get-MojibakeScore -Value $Text

        # Pass 1: Latin-1 round-trip (most reliable for UTF-8 bytes decoded as ISO-8859-1).
        $latin1 = [System.Text.Encoding]::GetEncoding('iso-8859-1')
        $bytes1 = $latin1.GetBytes($Text)
        $candidate1 = [System.Text.Encoding]::UTF8.GetString($bytes1)
        $cand1Score = script:Get-MojibakeScore -Value $candidate1
        if ($cand1Score -lt $origScore) { return $candidate1 }

        # Pass 2: Windows-1252 fallback (covers some smart-quote style mojibake).
        $cp1252 = [System.Text.Encoding]::GetEncoding(1252)
        $bytes2 = $cp1252.GetBytes($Text)
        $candidate2 = [System.Text.Encoding]::UTF8.GetString($bytes2)
        $cand2Score = script:Get-MojibakeScore -Value $candidate2
        if ($cand2Score -lt $origScore) { return $candidate2 }
    }
    catch {
        Write-Verbose "ConvertFrom-MojibakeText: decode probe failed: $($_.Exception.Message)"
    }

    return $Text
}

# ---------------------------------------------------------------------------
# Get-InstagramHashtags
# Extracts unique hashtag strings (without the # sign) from a caption string.
# ---------------------------------------------------------------------------
function Get-InstagramHashtags {
    [OutputType([string[]])]
    param(
        [string]$Caption
    )

    if ([string]::IsNullOrWhiteSpace($Caption)) { return @() }

    $tagMatches = [regex]::Matches($Caption, '(?<!\w)#(\w+)')
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $result = [System.Collections.ArrayList]::new()
    foreach ($m in $tagMatches) {
        $tag = $m.Groups[1].Value
        if ($seen.Add($tag)) { [void]$result.Add($tag) }
    }
    return $result.ToArray([string])
}

# ---------------------------------------------------------------------------
# Get-InstagramExifData
# Derives date, GPS, caption, and hashtag metadata from a mapped Instagram record.
# Returns a PSCustomObject with the following fields:
#   DateTimeOriginal   — EXIF date string from exif_data, or $null
#   DateFromEpoch      — best epoch-derived date as 'yyyy:MM:dd HH:mm:ss', or $null
#   Latitude           — decimal latitude, or $null (null-island rejected)
#   Longitude          — decimal longitude, or $null
#   Caption            — PostTitle string, or $null
#   Hashtags           — [string[]] tags extracted from Caption
# ---------------------------------------------------------------------------
function Get-InstagramExifData {
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$InstaRec
    )

    $exifDateStr = $null
    $latitude = $null
    $longitude = $null
    $deviceId = $null
    $lensModel = $null
    $lensMake = $null
    $focalLength = $null
    $apertureValue = $null
    $iso = $null
    $exposureTime = $null
    $cameraPosition = $null
    $isFrontCamera = $false
    $software = $null

    # Resolve exif_data array (may be PSCustomObject or array of items)
    $exifArr = $null
    if ($null -ne $InstaRec.ExifData) {
        if ($InstaRec.ExifData -is [array]) { $exifArr = $InstaRec.ExifData }
        else { $exifArr = @($InstaRec.ExifData) }
    }

    if ($null -ne $exifArr -and $exifArr.Count -gt 0) {
        $first = $exifArr[0]
        if ($null -ne $first) {
            # Date from EXIF
            $dtoRaw = [string]$first.date_time_original
            if (-not [string]::IsNullOrWhiteSpace($dtoRaw) -and (Test-ValidExifDate -DateString $dtoRaw)) {
                $exifDateStr = $dtoRaw
            }
            else {
                $dtoRaw = [string]$first.date_time_digitized
                if (-not [string]::IsNullOrWhiteSpace($dtoRaw) -and (Test-ValidExifDate -DateString $dtoRaw)) {
                    $exifDateStr = $dtoRaw
                }
            }

            # GPS — reject null-island (within 10 m of 0,0)
            $latRaw = $null
            if ($first.PSObject.Properties.Name -contains 'latitude') { $latRaw = $first.latitude }
            $lonRaw = $null
            if ($first.PSObject.Properties.Name -contains 'longitude') { $lonRaw = $first.longitude }
            if ($null -ne $latRaw -and $null -ne $lonRaw) {
                $latVal = 0.0
                $lonVal = 0.0
                if ([double]::TryParse([string]$latRaw, [System.Globalization.NumberStyles]::Float,
                        [System.Globalization.CultureInfo]::InvariantCulture, [ref]$latVal) -and
                    [double]::TryParse([string]$lonRaw, [System.Globalization.NumberStyles]::Float,
                        [System.Globalization.CultureInfo]::InvariantCulture, [ref]$lonVal)) {
                    $distFromOrigin = Get-HaversineDistance -Lat1 $latVal -Lon1 $lonVal -Lat2 0.0 -Lon2 0.0
                    if ($distFromOrigin -gt 10) {
                        $latitude = $latVal
                        $longitude = $lonVal
                    }
                }
            }

            $props = $first.PSObject.Properties.Name
            if ($props -contains 'device_id' -and -not [string]::IsNullOrWhiteSpace($first.device_id)) {
                $deviceId = [string]$first.device_id
            }
            if ($props -contains 'lens_model' -and -not [string]::IsNullOrWhiteSpace($first.lens_model)) {
                $lensModel = [string]$first.lens_model
            }
            if ($props -contains 'lens_make' -and -not [string]::IsNullOrWhiteSpace($first.lens_make)) {
                $lensMake = [string]$first.lens_make
            }
            if ($props -contains 'focal_length' -and -not [string]::IsNullOrWhiteSpace($first.focal_length)) {
                $focalLength = [string]$first.focal_length
            }
            if ($props -contains 'aperture' -and -not [string]::IsNullOrWhiteSpace($first.aperture)) {
                $apertureValue = [string]$first.aperture
            }
            if ($props -contains 'iso' -and -not [string]::IsNullOrWhiteSpace($first.iso)) {
                $iso = [string]$first.iso
            }
            if ($props -contains 'shutter_speed' -and -not [string]::IsNullOrWhiteSpace($first.shutter_speed)) {
                $exposureTime = [string]$first.shutter_speed
            }
            if ($props -contains 'camera_position' -and -not [string]::IsNullOrWhiteSpace($first.camera_position)) {
                $cameraPosition = [string]$first.camera_position
                $isFrontCamera = ($cameraPosition -eq 'front')
            }
            if ($props -contains 'software' -and -not [string]::IsNullOrWhiteSpace($first.software)) {
                $software = [string]$first.software
            }
        }
    }

    # Best epoch date: MediaTimestamp → PostTimestamp
    $epochDate = $null
    $epochSrc = if ($null -ne $InstaRec.MediaTimestamp) { $InstaRec.MediaTimestamp } else { $InstaRec.PostTimestamp }
    $epochDt = ConvertFrom-InstagramTimestamp -Timestamp $epochSrc
    if ($null -ne $epochDt) {
        $epochDate = $epochDt.ToString('yyyy:MM:dd HH:mm:ss')
    }

    $caption = if (-not [string]::IsNullOrWhiteSpace($InstaRec.PostTitle)) {
        ConvertFrom-MojibakeText -Text ([string]$InstaRec.PostTitle)
    }
    else { $null }
    $hashtags = Get-InstagramHashtags -Caption $caption

    return [PSCustomObject]@{
        DateTimeOriginal = $exifDateStr
        DateFromEpoch    = $epochDate
        Latitude         = $latitude
        Longitude        = $longitude
        Caption          = $caption
        Hashtags         = $hashtags
        DeviceId         = $deviceId
        LensModel        = $lensModel
        LensMake         = $lensMake
        FocalLength      = $focalLength
        ApertureValue    = $apertureValue
        ISO              = $iso
        ExposureTime     = $exposureTime
        CameraPosition   = $cameraPosition
        IsFrontCamera    = $isFrontCamera
        Software         = $software
    }
}

# ---------------------------------------------------------------------------
# Set-InstagramMediaMetadata (exported as Add-InstagramMediaMetadata to avoid ShouldProcess requirement)
# Annotates a batch file record with Instagram metadata and queues pending
# EXIF writes via Set-PendingMeta.
#
# Parameters:
#   InstaRec   — PSCustomObject from Read-InstagramJsonFiles map (or $null for orphans)
#   BFile      — batch file record
#   GpsPoints  — [System.Collections.ArrayList] to accumulate GPS points for pre-clustering
#   Stats      — [hashtable] stats accumulator
# ---------------------------------------------------------------------------
function Add-InstagramMediaMetadata {
    param(
        [PSCustomObject]$InstaRec,
        [object]$BFile,
        [System.Collections.ArrayList]$GpsPoints,
        [hashtable]$Stats
    )

    # Tag source on all records regardless of match
    $BFile | Add-Member -NotePropertyName 'source' -NotePropertyValue 'Instagram' -Force

    if ($null -eq $InstaRec) {
        # Orphan — mark as unmatched and return
        $BFile | Add-Member -NotePropertyName 'instagramData' -NotePropertyValue ([PSCustomObject]@{
                matched = $false
            }) -Force
        return
    }

    $exif = Get-InstagramExifData -InstaRec $InstaRec

    # Determine best date: EXIF DTO wins over epoch-derived
    $bestDate = if (-not [string]::IsNullOrWhiteSpace($exif.DateTimeOriginal)) {
        $exif.DateTimeOriginal
    }
    else {
        $exif.DateFromEpoch
    }

    # Build metadata fields hashtable
    $fields = [ordered]@{}

    if (-not [string]::IsNullOrWhiteSpace($bestDate)) {
        $fields['AllDates'] = $bestDate
    }

    if ($null -ne $exif.Latitude -and $null -ne $exif.Longitude) {
        $latRef = if ($exif.Latitude -ge 0) { 'N' } else { 'S' }
        $lonRef = if ($exif.Longitude -ge 0) { 'E' } else { 'W' }
        $fields['GPSLatitude'] = [math]::Abs($exif.Latitude)
        $fields['GPSLatitudeRef'] = $latRef
        $fields['GPSLongitude'] = [math]::Abs($exif.Longitude)
        $fields['GPSLongitudeRef'] = $lonRef

        [void]$GpsPoints.Add([PSCustomObject]@{
                Latitude  = $exif.Latitude
                Longitude = $exif.Longitude
            })
        $Stats['GPSEmbedded']++
    }

    if (-not [string]::IsNullOrWhiteSpace($exif.Caption)) {
        $fields['XMP:Description'] = $exif.Caption
        $fields['IPTC:Caption-Abstract'] = $exif.Caption
        $fields['EXIF:ImageDescription'] = $exif.Caption
    }

    # Instagram photo_exif_data device / lens fields
    if (-not [string]::IsNullOrWhiteSpace($exif.LensModel)) {
        $fields['XMP-aux:Lens'] = $exif.LensModel
        $fields['XMP-exifEX:LensModel'] = $exif.LensModel
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.LensMake)) {
        $fields['XMP-exifEX:LensMake'] = $exif.LensMake
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.FocalLength)) {
        $fields['EXIF:FocalLength'] = $exif.FocalLength
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.ApertureValue)) {
        $fields['EXIF:ApertureValue'] = $exif.ApertureValue
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.ISO)) {
        $fields['EXIF:ISOSpeedRatings'] = $exif.ISO
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.ExposureTime)) {
        $fields['EXIF:ExposureTime'] = $exif.ExposureTime
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.DeviceId)) {
        $fields['XMP:ImageUniqueID'] = $exif.DeviceId
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.CameraPosition)) {
        $fields['XMP-exifEX:CameraPosition'] = $exif.CameraPosition
    }
    if (-not [string]::IsNullOrWhiteSpace($exif.Software)) {
        $origSoftware = $false
        if ($BFile.PSObject.Properties.Name -contains 'originalMeta' -and
            $null -ne $BFile.originalMeta -and
            $BFile.originalMeta.PSObject.Properties.Name -contains 'Software' -and
            -not [string]::IsNullOrWhiteSpace($BFile.originalMeta.Software)) {
            $origSoftware = $true
        }
        if (-not $origSoftware) {
            $fields['EXIF:Software'] = $exif.Software
        }
    }

    # Apply rights fields (calls the private script: function from BatchJson.ps1)
    script:Add-RightsFields -Fields $fields

    # Queue the metadata write
    $appendKeywords = $exif.Hashtags
    if ($appendKeywords.Count -gt 0) {
        Set-PendingMeta -Record $BFile -Fields $fields -AppendKeywords $appendKeywords
    }
    else {
        Set-PendingMeta -Record $BFile -Fields $fields
    }

    # Annotate batch record
    $BFile | Add-Member -NotePropertyName 'instagramData' -NotePropertyValue ([PSCustomObject]@{
            matched          = $true
            normUri          = $InstaRec.NormUri
            postTitle        = $InstaRec.PostTitle
            dateTimeOriginal = $exif.DateTimeOriginal
            dateFromEpoch    = $exif.DateFromEpoch
            latitude         = $exif.Latitude
            longitude        = $exif.Longitude
            hashtags         = $exif.Hashtags
            deviceId         = $exif.DeviceId
            lensModel        = $exif.LensModel
            lensMake         = $exif.LensMake
            focalLength      = $exif.FocalLength
            cameraPosition   = $exif.CameraPosition
            isFrontCamera    = $exif.IsFrontCamera
            software         = $exif.Software
            sourceFile       = $InstaRec.SourceFile
        }) -Force

    $Stats['MetadataEnriched']++
}

# ---------------------------------------------------------------------------
function Get-InstagramSectionDefinitions {
    [OutputType([System.Collections.ArrayList])]
    param()

    return [System.Collections.ArrayList]@(
        [PSCustomObject]@{ Name = 'posts'; Folder = 'posts'; StatKey = 'PostsProcessed' },
        [PSCustomObject]@{ Name = 'stories'; Folder = 'stories'; StatKey = 'StoriesProcessed' },
        [PSCustomObject]@{ Name = 'reels'; Folder = 'reels'; StatKey = 'ReelsProcessed' },
        [PSCustomObject]@{ Name = 'archived_posts'; Folder = 'archived_posts'; StatKey = 'ArchivedPostsProcessed' },
        [PSCustomObject]@{ Name = 'profile_photos'; Folder = 'profile_photos'; StatKey = 'ProfilePhotosProcessed' },
        [PSCustomObject]@{ Name = 'other'; Folder = 'other'; StatKey = 'OtherProcessed' }
    )
}

# ---------------------------------------------------------------------------
function Get-ActiveInstagramSections {
    [OutputType([System.Collections.ArrayList])]
    param(
        [Parameter(Mandatory = $true)][string]$MediaRoot
    )

    $sections = Get-InstagramSectionDefinitions
    return [System.Collections.ArrayList]@(
        $sections | Where-Object {
            Test-Path -LiteralPath (Join-Path $MediaRoot $_.Folder)
        }
    )
}

# ---------------------------------------------------------------------------
function Get-InstagramUsernameFromExport {
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][Alias('InstagramExportPath')][string]$ExportPath
    )

    $instaUsername = $null
    $piJsonPaths = @(
        (Join-Path (Join-Path $ExportPath 'personal_information') 'personal_information.json'),
        (Join-Path (Join-Path (Join-Path $ExportPath 'personal_information') 'personal_information') 'personal_information.json')
    )
    $piJsonPath = $piJsonPaths | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

    if ($piJsonPath) {
        try {
            $piJson = Get-Content -LiteralPath $piJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $profileUser = $piJson.PSObject.Properties['profile_user']
            if ($profileUser -and $profileUser.Value.Count -gt 0) {
                $smd = $profileUser.Value[0].PSObject.Properties['string_map_data']
                if ($smd -and $smd.Value.PSObject.Properties['Username']) {
                    $instaUsername = [string]$smd.Value.Username.value
                }
            }
        }
        catch {
            Write-Verbose "Get-InstagramUsernameFromExport: could not read personal_information.json — $($_.Exception.Message)"
        }
    }

    if ([string]::IsNullOrWhiteSpace($instaUsername)) {
        $instaUsername = [System.IO.Path]::GetFileName($ExportPath) -replace '[^\w-]', '_'
    }

    return $instaUsername
}

# ---------------------------------------------------------------------------
function Get-InstagramSectionBatchPath {
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$BatchesDir,
        [Parameter(Mandatory = $true)][string]$Username,
        [Parameter(Mandatory = $true)][string]$SectionName,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][string]$Pipeline = 'Repair-InstagramMedia'
    )

    $batchFileName = "${Username}-${SectionName}.json"
    if ($DestDir) {
        $subdir = script:Get-PipelineSubdir -Pipeline $Pipeline
        $sectionBatchDir = Join-Path $BatchesDir $subdir
        if (-not (Test-Path -LiteralPath $sectionBatchDir)) {
            New-Item -Path $sectionBatchDir -ItemType Directory -Force | Out-Null
        }
        return Join-Path $sectionBatchDir $batchFileName
    }

    if (-not (Test-Path -LiteralPath $BatchesDir)) {
        New-Item -Path $BatchesDir -ItemType Directory -Force | Out-Null
    }
    return Join-Path $BatchesDir $batchFileName
}

# ---------------------------------------------------------------------------
function Invoke-InstagramCrossDedup {
    <#
    .SYNOPSIS
        Runs cross-section duplicate detection for a processed Instagram export.
    .PARAMETER EffectiveInstaDest
        Root folder containing all processed Instagram media files.
    .PARAMETER DuplicatesFolder
        Name of the duplicates quarantine folder.
    .PARAMETER DestDir
        Optional destination root for processed output.
    .PARAMETER Stats
        [ref] hashtable holding cumulative pipeline statistics.
    .PARAMETER ErrorHandle
        Error report handle used for structured error reporting.
    .OUTPUTS
        Nothing. Mutates Stats.Value.
    .NOTES
        Uses Get-FileListBatch when DestDir is set, preserving the existing batch
        file semantics used by the pipeline.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$EffectiveInstaDest,
        [Parameter(Mandatory = $true)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $true)][ref]$Stats,
        [Parameter(Mandatory = $true)][pscustomobject]$ErrorHandle
    )

    if ([string]::IsNullOrWhiteSpace($EffectiveInstaDest) -or -not (Test-Path -LiteralPath $EffectiveInstaDest)) {
        return
    }

    try {
        $batchPath = if ($DestDir) { Get-FileListBatch -Path $EffectiveInstaDest -DestDir $DestDir } else { $null }
        $dedupArgs = @{ Path = $EffectiveInstaDest; DuplicatesFolder = $DuplicatesFolder }
        if ($batchPath) { $dedupArgs['BatchJsonPath'] = $batchPath }

        $dedupResult = Find-MediaDuplicates @dedupArgs
        $Stats.Value['DuplicatesFound'] += $dedupResult.DuplicatesFound
        $Stats.Value['Errors'] += $dedupResult.Errors
        Write-Verbose ('Repair-InstagramMetadata: Cross-section dedup — {0} duplicate(s) quarantined.' -f $dedupResult.DuplicatesFound)
    }
    catch {
        Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
            -Message "Cross-section dedup failed: $($_.Exception.Message)"
        $Stats.Value['Errors']++
        Add-ErrorReportEntry -ErrorReportHandle $ErrorHandle -Severity 'Hard' `
            -StepNumber 0 -StepDescription 'CrossSection-Dedup' `
            -SourcePath $EffectiveInstaDest `
            -ErrorDescription 'Cross-section dedup failed' -ErrorObject $_
    }
}

# ---------------------------------------------------------------------------
function Copy-InstagramSectionFilesToTemp {
    param(
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$BatchFiles,
        [Parameter(Mandatory = $true)][string]$SrcDir,
        [Parameter(Mandatory = $true)][string]$TempWorkDir,
        [Parameter(Mandatory = $true)][hashtable]$OrigPaths
    )

    if ([string]::IsNullOrWhiteSpace($TempWorkDir)) { return }
    $createdTmpDirs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($bFile in $BatchFiles) {
        $origSrcPath = $OrigPaths[[object]$bFile]
        if (-not $origSrcPath -or -not (Test-Path -LiteralPath $origSrcPath)) { continue }

        $relativePath = Get-RelativePath -BasePath $SrcDir -TargetPath $origSrcPath
        $destPath = Join-Path $TempWorkDir $relativePath
        $destDir = [System.IO.Path]::GetDirectoryName($destPath)
        if ($createdTmpDirs.Add($destDir) -and -not [System.IO.Directory]::Exists($destDir)) {
            [System.IO.Directory]::CreateDirectory($destDir) | Out-Null
        }

        try {
            [System.IO.File]::Copy($origSrcPath, $destPath, $true)
            $bFile.resolvedPath = $destPath
        }
        catch {
            Write-Verbose "Copy-InstagramSectionFilesToTemp: copy failed for '$origSrcPath' — $($_.Exception.Message)"
        }
    }
}

function Invoke-InstagramWriteBack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ChunkBatchPath,
        [Parameter(Mandatory = $true)][string]$InstaBatchPath,
        [Parameter(Mandatory = $true)][string]$SrcDir,
        [Parameter(Mandatory = $false)][string]$TempWorkDir,
        [Parameter(Mandatory = $true)][bool]$SrcOnRamDisk,
        [Parameter(Mandatory = $true)][string]$EffectiveInstaDest,
        [Parameter(Mandatory = $true)][bool]$DestDirEnabled,
        [Parameter(Mandatory = $true)][int]$ChunkCount,
        [Parameter(Mandatory = $true)][int]$ChunkIndex,
        [Parameter(Mandatory = $true)][int]$StepNumber,
        [Parameter(Mandatory = $true)][string]$SectionName,
        [Parameter(Mandatory = $true)][hashtable]$Stats,
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle
    )

    $needsWriteBack = ($TempWorkDir -and -not $SrcOnRamDisk -and
        (Test-Path -LiteralPath $TempWorkDir)) -or
        $SrcOnRamDisk -or
        ($DestDirEnabled -and (-not $TempWorkDir))
    if (-not $needsWriteBack -or -not $ChunkBatchPath) { return }

    $wbBatch = $null
    try {
        $wbBatch = Read-BatchJson -Path $ChunkBatchPath
        foreach ($wbFolder in $wbBatch.folders) {
            if (-not $wbFolder) { continue }
            foreach ($wbFile in $wbFolder.files) {
                if (-not $wbFile -or $wbFile.corrupt) { continue }
                $destName = if ($wbFile.updatedFileName) { $wbFile.updatedFileName }
                else { $wbFile.originalFileName }
                $wbSrcPath = $wbFile.resolvedPath
                $effWorkDir = if ($SrcOnRamDisk) { $SrcDir }
                elseif ($TempWorkDir) { $TempWorkDir }
                else { $null }
                if ($effWorkDir -and (Test-Path -LiteralPath $effWorkDir)) {
                    $tempCurrent = Join-Path $effWorkDir $destName
                    if (-not [System.IO.File]::Exists($tempCurrent) -and $wbSrcPath) {
                        $srcParent = [System.IO.Path]::GetDirectoryName($wbSrcPath)
                        if ($srcParent -and (Test-Path -LiteralPath $srcParent)) {
                            $tempAlt = Join-Path $srcParent $destName
                            if ([System.IO.File]::Exists($tempAlt)) { $tempCurrent = $tempAlt }
                        }
                    }
                    if ([System.IO.File]::Exists($tempCurrent)) { $wbSrcPath = $tempCurrent }
                }
                if (-not $wbSrcPath -or -not [System.IO.File]::Exists($wbSrcPath)) { continue }

                $destFolder = $EffectiveInstaDest
                if (-not [System.IO.Directory]::Exists($destFolder)) {
                    [System.IO.Directory]::CreateDirectory($destFolder) | Out-Null
                }
                $dest = Resolve-FlatDestinationPath -DestRoot $destFolder -FileName $destName
                try {
                    [System.IO.File]::Move($wbSrcPath, $dest)
                }
                catch {
                    Write-Verbose "Repair-InstagramMetadata: Write-Back move failed for '$wbSrcPath' — $($_.Exception.Message)"
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Hard' `
                        -StepNumber $StepNumber -StepDescription 'Write-Back' `
                        -SourcePath $wbSrcPath `
                        -ErrorDescription 'Write-back move failed' -ErrorObject $_
                    continue
                }
                if ([System.IO.File]::Exists($dest)) {
                    $destLeaf = [System.IO.Path]::GetFileName($dest)
                    $wbFile | Add-Member -NotePropertyName 'resolvedPath' -NotePropertyValue $dest -Force
                    $wbFile | Add-Member -NotePropertyName 'updatedFileName' -NotePropertyValue $destLeaf -Force
                    $wbFile | Add-Member -NotePropertyName 'updatedFolder' -NotePropertyValue $null -Force
                    $wbExt = [System.IO.Path]::GetExtension($dest).TrimStart('.').ToLower()
                    $metaForDate = if ($wbFile.PSObject.Properties['updatedMeta']) { $wbFile.updatedMeta }
                    elseif ($wbFile.PSObject.Properties['originalMeta']) { $wbFile.originalMeta }
                    else { $null }
                    $wbDate = if ($metaForDate) {
                        Get-BestExifDate -Rec $metaForDate -ExtLower $wbExt
                    }
                    else { $null }
                    if ($wbDate) {
                        $wbDate = script:Ensure-DateLocal $wbDate
                        [System.IO.File]::SetCreationTime($dest, $wbDate)
                        [System.IO.File]::SetLastWriteTime($dest, $wbDate)
                    }
                }
            }
        }
    }
    catch {
        Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
            -Message "Write-Back ($SectionName chunk $($ChunkIndex + 1)) failed: $($_.Exception.Message)"
        $Stats['Errors']++
    }

    if ($null -ne $wbBatch) {
        try {
            [void](Write-BatchJson -BatchObject $wbBatch -Path $ChunkBatchPath)
        }
        catch {
            Write-ProcessingLog -Level 'Error' -EventType 'Exception' -Function 'Repair-InstagramMedia' `
                -Message "Failed to persist write-back paths ($SectionName chunk $($ChunkIndex + 1)): $($_.Exception.Message)"
            $Stats['Errors']++
        }
    }

    if ($ChunkBatchPath -and $ChunkBatchPath -ne $InstaBatchPath) {
        try {
            script:Merge-ChunkBatch -MainBatchPath $InstaBatchPath `
                -MiniBatchPath $ChunkBatchPath
        }
        catch {
            Write-Verbose "Repair-InstagramMetadata: Merge-ChunkBatch ($SectionName chunk $($ChunkIndex + 1)) failed — $($_.Exception.Message)"
        }
    }

    if ($DestDirEnabled) {
        try {
            $cleanupBatch = Read-BatchJson -Path $ChunkBatchPath
            foreach ($cbFolder in $cleanupBatch.folders) {
                if (-not $cbFolder) { continue }
                foreach ($cbFile in $cbFolder.files) {
                    if (-not $cbFile -or $cbFile.corrupt) { continue }
                    $origRelDir = if ($cbFile.originalFolder) { $cbFile.originalFolder } else { '.' }
                    $origFileDir = if ($origRelDir -eq '.') { $SrcDir }
                    else { Join-Path $SrcDir $origRelDir }
                    $origPath = Join-Path $origFileDir $cbFile.originalFileName
                    if (Test-Path -LiteralPath $origPath) {
                        Remove-Item -LiteralPath $origPath -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }
        catch {
            Write-Verbose "Repair-InstagramMetadata: DestDir origin cleanup ($SectionName chunk $($ChunkIndex + 1)) failed — $($_.Exception.Message)"
        }
    }

    if ($TempWorkDir -and $ChunkCount -gt 1) {
        Get-ChildItem -LiteralPath $TempWorkDir -Recurse -File -ErrorAction SilentlyContinue |
        ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------------------------------------------------------------------------
function Finalize-InstagramOutputRoot {
    param(
        [Parameter(Mandatory = $true)][string]$FlatRoot,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$DestDir
    )

    if (-not (Test-Path -LiteralPath $FlatRoot)) { return }

    $files = Get-ChildItem -LiteralPath $FlatRoot -Recurse -File -ErrorAction SilentlyContinue
    foreach ($file in $files) {
        $parent = Split-Path -Path $file.FullName -Parent
        if ($parent -ne $FlatRoot) {
            $dest = Resolve-FlatDestinationPath -DestRoot $FlatRoot -FileName $file.Name
            try {
                Move-Item -LiteralPath $file.FullName -Destination $dest -Force -ErrorAction Stop
            }
            catch {
                Write-Verbose "Finalize-InstagramOutputRoot: move failed for '$($file.FullName)' — $($_.Exception.Message)"
            }
        }
    }

    $subdirs = Get-ChildItem -LiteralPath $FlatRoot -Directory -Recurse -ErrorAction SilentlyContinue |
        Sort-Object -Property FullName -Descending
    foreach ($dir in $subdirs) {
        try {
            Remove-Item -LiteralPath $dir.FullName -Force -Recurse -ErrorAction SilentlyContinue
        }
        catch {
            Write-Verbose "Finalize-InstagramOutputRoot: remove dir failed for '$($dir.FullName)' — $($_.Exception.Message)"
        }
    }

    try {
        if ($BatchJsonPath -and (Test-Path -LiteralPath $BatchJsonPath)) {
            Rename-Photos -BatchJsonPath $BatchJsonPath -BasePath $FlatRoot | Out-Null
            Rename-Videos -BatchJsonPath $BatchJsonPath -BasePath $FlatRoot | Out-Null
        }
        else {
            $renameBatch = if ($DestDir) { Get-FileListBatch -Path $FlatRoot -DestDir $DestDir } else { $null }
            if ($renameBatch) {
                Rename-Photos -BatchJsonPath $renameBatch -BasePath $FlatRoot | Out-Null
                Rename-Videos -BatchJsonPath $renameBatch -BasePath $FlatRoot | Out-Null
            }
            else {
                Rename-Photos -Path $FlatRoot -BasePath $FlatRoot | Out-Null
                Rename-Videos -Path $FlatRoot -BasePath $FlatRoot | Out-Null
            }
        }
    }
    catch {
        Write-Verbose "Finalize-InstagramOutputRoot: canonical rename failed — $($_.Exception.Message)"
    }
}

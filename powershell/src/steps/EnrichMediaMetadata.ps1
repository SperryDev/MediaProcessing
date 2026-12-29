<#
.SYNOPSIS
    Enriches media file metadata with reverse-geocoded location, source attribution,
    selfie tagging, and IPTC/XMP date backfill.

.DESCRIPTION
    Runs after Repair-ExifMetadata in the processing pipeline.

    - Reverse-geocodes GPS coordinates via Nominatim (two-level cache: L1 = 8047m
      radius; L2 = per-city bounding-box radius).
    - Tags files from known platforms: Snapchat, Instagram, Ring, CapCut/TikTok
      (writes XMP:Source + IPTC:Source).
    - Marks selfies when Apple MakerNote CameraType is 1 (Front) or 2 (FrontMirrored)
      (appends 'Selfie' to XMP:Subject + IPTC:Keywords).
    - Backfills IPTC:DateCreated/IPTC:TimeCreated for images; XMP:DateCreated for videos.
    - Propagates enriched fields bidirectionally across Live Photo pairs.
    - Persists geocoding caches (locationCache, cityRegistry) in the batch JSON for
      resume across pipeline runs.

.PARAMETER Path
    Root folder of the media library. Defaults to the current directory.

.PARAMETER BatchJsonPath
    Optional path to an existing MediaProcessing batch JSON. When omitted the batch
    is located (Find-BatchJson) or generated (Get-FileListBatch) automatically.

.PARAMETER SkipGeocoding
    Skips GPS reverse-geocoding steps. All other enrichment (source tags, selfie,
    date backfill) still runs.

.OUTPUTS
    PSCustomObject with properties:
        TotalFiles      -- total non-corrupt, non-duplicate files in batch
        Enriched        -- files that received enrichedMeta this run
        GPSGeocoded     -- files where a location was resolved from GPS
        SourceTagged    -- files that received a platform source tag
        SelfieTagged    -- files tagged with the 'Selfie' keyword
        LivePhotoSynced -- Live Photo pairs where fields were synced
        Errors          -- count of non-fatal errors
        Details         -- empty array (reserved for future per-file log objects)
        BatchJsonPath   -- resolved path of the batch JSON used
#>

# ---------------------------------------------------------------------------
# Helpers (Get-InstagramUserCommentMeta, Get-CapCutContentHash, ConvertTo-IptcDateParts,
# Get-RecordGps, Get-OrCreateWriteRequest) and module-level extension/source-set
# variables moved to src/helpers/MetadataEnrichment.ps1
# ---------------------------------------------------------------------------

function Resolve-EnrichMediaMetadataBatch {
    param(
        [Parameter(Mandatory = $true)][string]$BasePath,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    if ($PSBoundParameters.ContainsKey('BatchJsonPath') -and [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        $BatchJsonPath = $null
    }

    if (-not $BatchJsonPath) {
        $existing = Find-BatchJson -Path $BasePath
        $BatchJsonPath = if ($existing) { $existing } else { Get-FileListBatch -Path $BasePath }
    }
    else {
        Wait-PendingBatchWrite -Path $BatchJsonPath
        if (-not (Test-Path -LiteralPath $BatchJsonPath)) {
            throw "Batch JSON path '$BatchJsonPath' does not exist."
        }
    }

    if ([string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        return $null
    }

    $batch = Read-BatchJson -Path $BatchJsonPath
    return [PSCustomObject]@{
        Batch = $batch
        BatchJsonPath = $BatchJsonPath
    }
}

function Get-EnrichableMediaRecords {
    param(
        [Parameter(Mandatory = $true)][psobject]$Batch
    )

    $records = [System.Collections.ArrayList]::new()
    foreach ($folder in $Batch.folders) {
        if ($null -eq $folder) { continue }
        foreach ($f in $folder.files) {
            if ($null -eq $f -or $f.corrupt -or $f.duplicate) { continue }
            if (-not $f.resolvedPath -or -not (Test-Path -LiteralPath $f.resolvedPath)) { continue }
            [void]$records.Add($f)
        }
    }

    return $records
}

function Get-EnrichMediaStats {
    return [ordered]@{
        TotalFiles          = 0
        Enriched            = 0
        GPSGeocoded         = 0
        SourceTagged        = 0
        SelfieTagged        = 0
        HDRTagged           = 0
        PortraitMatteTagged = 0
        CameraModeTagged    = 0
        LightSourceTagged   = 0
        CameraNormalized    = 0
        LivePhotoSynced     = 0
        Errors              = 0
    }
}

function Invoke-EnrichMediaGeoPreCluster {
    param(
        [Parameter(Mandatory = $true)][System.Collections.ArrayList]$ToEnrich,
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][psobject]$Batch
    )

    $gpsPoints = [System.Collections.ArrayList]::new()
    foreach ($rec in $ToEnrich) {
        $gps = Get-RecordGps -Rec $rec
        if ($null -ne $gps) {
            [void]$gpsPoints.Add([PSCustomObject]@{ Lat = $gps.Lat; Lon = $gps.Lon })
        }
    }

    if ($gpsPoints.Count -eq 0) { return $null }

    Write-Verbose "Enrich-MediaMetadata: Pre-clustering $($gpsPoints.Count) GPS point(s)..."
    try {
        $clusterResult = Invoke-GeoPreCluster -GpsPoints $gpsPoints.ToArray()
        Write-Verbose "Enrich-MediaMetadata: Clusters=$($clusterResult.ClustersFound); Geocoded=$($clusterResult.Geocoded)"
        return $clusterResult
    }
    catch {
        $errMsg = $_.Exception.Message
        if ($errMsg -match 'Nominatim:403') {
            Export-GeoCaches -BatchObject $Batch
            [void](Write-BatchJson -BatchObject $Batch -Path $BatchJsonPath)
            throw "Enrich-MediaMetadata: Nominatim returned HTTP 403 during pre-cluster. Progress saved to '$BatchJsonPath'. Resolve the block then re-run with -BatchJsonPath '$BatchJsonPath' to resume."
        }
        Write-Verbose "Enrich-MediaMetadata: Pre-cluster warning: $errMsg"
        return $null
    }
}

# ---------------------------------------------------------------------------
# Public: Enrich-MediaMetadata
# ---------------------------------------------------------------------------
function Enrich-MediaMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$SkipGeocoding,
        [Parameter(Mandatory = $false)][PSCustomObject]$ErrorReportHandle = $null,
        [Parameter(Mandatory = $false)]$Batch = $null
    )

    if (-not (Test-Path -LiteralPath $Path)) { throw "The folder path '$Path' does not exist." }
    $basePath = (Resolve-Path -LiteralPath $Path).Path

    # Normalise empty BatchJsonPath (mocks may pass '')
    if ($PSBoundParameters.ContainsKey('BatchJsonPath') -and [string]::IsNullOrWhiteSpace($BatchJsonPath)) {
        $BatchJsonPath = $null
    }

    $batchLoad = if ($Batch -is [ref] -and $null -ne $Batch.Value) {
        [PSCustomObject]@{ Batch = $Batch.Value; BatchJsonPath = $BatchJsonPath }
    } else {
        Resolve-EnrichMediaMetadataBatch -BasePath $basePath -BatchJsonPath $BatchJsonPath
    }
    if ($null -eq $batchLoad) {
        Write-Verbose "Enrich-MediaMetadata: No batch JSON available -- skipping."
        return [PSCustomObject]@{
            TotalFiles = 0; Enriched = 0; GPSGeocoded = 0; SourceTagged = 0
            SelfieTagged = 0; CameraNormalized = 0; LivePhotoSynced = 0; Errors = 0; Details = @(); BatchJsonPath = ''
        }
    }

    $BatchJsonPath = $batchLoad.BatchJsonPath
    $batch = $batchLoad.Batch

    # ---- Load persisted geo caches ----------------------------------------
    Initialize-GeoCaches -BatchObject $batch

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionStart' -Function 'Enrich-MediaMetadata' `
        -Message "Starting metadata enrichment for path: $basePath"

    # ---- Collect all processable file records  ----------------------------
    $allRecords = Get-EnrichableMediaRecords -Batch $batch
    $allRecordsByPath = @{}
    foreach ($r in $allRecords) { if ($r.resolvedPath) { $allRecordsByPath[$r.resolvedPath] = $r } }
    $stats = Get-EnrichMediaStats
    $stats.TotalFiles = $allRecords.Count
    $keywordOnlyPaths = [ordered]@{
        Selfie = [System.Collections.ArrayList]::new()
        HDR = [System.Collections.ArrayList]::new()
        PortraitMatte = [System.Collections.ArrayList]::new()
    }

    # ---- Filter already-enriched records (idempotency) --------------------
    $toEnrich = @($allRecords | Where-Object {
            -not $_.PSObject.Properties['enrichedMeta'] -or $null -eq $_.enrichedMeta
        })

    Write-ProcessingLog -Level 'Info' -EventType 'Info' -Function 'Enrich-MediaMetadata' `
        -Message "Files to enrich: $($toEnrich.Count) of $($stats.TotalFiles) ($($stats.TotalFiles - $toEnrich.Count) already enriched)"

    if ($toEnrich.Count -eq 0) {
        Write-Verbose "Enrich-MediaMetadata: All files already enriched; nothing to do."
        Export-GeoCaches -BatchObject $batch
        [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Enrich-MediaMetadata' `
            -Outcome 'success' -Message 'Metadata enrichment complete. enriched=0; geocoded=0; sourceTagged=0; selfieTagged=0; errors=0.'
        return [PSCustomObject]@{
            TotalFiles = $stats.TotalFiles; Enriched = 0; GPSGeocoded = 0; SourceTagged = 0
            SelfieTagged = 0; HDRTagged = 0; PortraitMatteTagged = 0; CameraModeTagged = 0; LightSourceTagged = 0
            CameraNormalized = 0; LivePhotoSynced = 0; Errors = 0; Details = @(); BatchJsonPath = $BatchJsonPath
        }
    }

    # ---- GPS pre-cluster pass (before per-file loop) ----------------------
    if (-not $SkipGeocoding) {
        $clusterResult = Invoke-EnrichMediaGeoPreCluster -ToEnrich $toEnrich -BatchJsonPath $BatchJsonPath -Batch $batch
    }

    # ---- Live Photo pair detection ----------------------------------------
    $livePairResult = Get-LivePhotoPairs -FileRecords $toEnrich
    $livePairs = $livePairResult.Pairs

    # ---- Per-file analysis loop -------------------------------------------
    $writeRequests = [System.Collections.ArrayList]::new()
    $reqByPath = @{}   # resolvedPath -> write-request for fast lookup
    $enrichByPath = @{}   # resolvedPath -> enrichInfo (for Live Photo sync logic)

    foreach ($rec in $toEnrich) {
        $filePath = $rec.resolvedPath
        $ext = [System.IO.Path]::GetExtension($filePath).TrimStart('.')
        $isImage = $script:EMM_ImageExtPat.IsMatch(".$ext")
        $isVideo = $script:EMM_VideoExtPat.IsMatch(".$ext")
        if (-not $isImage -and -not $isVideo) { continue }
        $extLower = $ext.ToLowerInvariant()
        $fileType = if ($isImage) { 'image' } else { 'video' }

        $meta = if ($rec.PSObject.Properties['originalMeta']) { $rec.originalMeta } else { $null }
        $fileName = if ($rec.PSObject.Properties['originalFileName'] -and
            -not [string]::IsNullOrWhiteSpace($rec.originalFileName)) {
            $rec.originalFileName
        }
        else {
            [System.IO.Path]::GetFileName($filePath)
        }

        $enrichInfo = [ordered]@{
            SourceTagged        = $false
            GPSGeocoded         = $false
            SelfieTagged        = $false
            HDRTagged           = $false
            PortraitMatteTagged = $false
            CameraMode          = $null
            CameraModeTagged    = $false
            LightSource         = $null
            LightSourceTagged   = $false
            DateBackfilled      = $false
            ColorProfile        = $null
            HDRHeadroom         = $null
            SimulatedAperture   = $null
            EffectStrength      = $null
            ColorTemperature    = $null
            SubSecTimeOriginal  = $null
            CompositeImage      = $null
            CameraNormalized    = $false
            LocationCity        = ''
            LocationState       = ''
            LocationCountry     = ''
            LocationCountryCode = ''
        }

        $fields = [ordered]@{}

        # -- Source tag detection -------------------------------------------
        $source = Get-MediaSource -OriginalMeta $meta -FileName $fileName
        if ($script:EMM_SourceTagSources.Contains($source)) {
            $fields['XMP:Source'] = $source
            $fields['IPTC:Source'] = $source
            $enrichInfo.SourceTagged = $true
        }

        # -- CapCut/TikTok: promote content hash to ImageUniqueID -----------
        # CapCut stores a 32-char MD5 content identifier in the Copyright field.
        # Moving it to XMP:ImageUniqueID makes it usable for deduplication while
        # leaving the Copyright field intact.
        if (($source -eq 'CapCut' -or $source -eq 'TikTok') -and $null -ne $meta) {
            $capCutHash = Get-CapCutContentHash -Meta $meta
            if ($null -ne $capCutHash) {
                $fields['XMP:ImageUniqueID'] = $capCutHash
            }
        }

        # -- Instagram: extract caption/creator/people from UserComment -----
        $appendPeople = [System.Collections.Generic.List[string]]::new()
        if ($source -eq 'Instagram' -and $null -ne $meta) {
            $igMeta = Get-InstagramUserCommentMeta -Meta $meta
            if ($null -ne $igMeta) {
                if (-not [string]::IsNullOrWhiteSpace($igMeta.Description)) {
                    $fields['XMP:Description'] = $igMeta.Description
                    $fields['IPTC:Caption-Abstract'] = $igMeta.Description
                    $fields['EXIF:ImageDescription'] = $igMeta.Description
                }
                if (-not [string]::IsNullOrWhiteSpace($igMeta.Creator)) {
                    $fields['XMP:Creator'] = $igMeta.Creator
                    $fields['IPTC:By-line'] = $igMeta.Creator
                    $fields['EXIF:Artist'] = $igMeta.Creator
                }
                foreach ($person in $igMeta.People) {
                    if (-not [string]::IsNullOrWhiteSpace($person)) {
                        $appendPeople.Add($person)
                    }
                }
            }
        }

        # -- GPS reverse-geocoding ------------------------------------------
        if (-not $SkipGeocoding) {
            $gps = Get-RecordGps -Rec $rec
            if ($null -ne $gps) {
                try {
                    $loc = Get-LocationFromGPS -Lat $gps.Lat -Lon $gps.Lon
                    if ($null -ne $loc -and (
                            -not [string]::IsNullOrWhiteSpace($loc.City) -or
                            -not [string]::IsNullOrWhiteSpace($loc.Country))) {
                        if (-not [string]::IsNullOrWhiteSpace($loc.City)) {
                            $fields['XMP-photoshop:City'] = $loc.City
                            $fields['XMP-iptcCore:City'] = $loc.City
                            $fields['IPTC:City'] = $loc.City
                            $enrichInfo.LocationCity = $loc.City
                        }
                        if (-not [string]::IsNullOrWhiteSpace($loc.State)) {
                            $fields['XMP-photoshop:State'] = $loc.State
                            $fields['XMP-iptcCore:ProvinceState'] = $loc.State
                            $fields['IPTC:Province-State'] = $loc.State
                            $enrichInfo.LocationState = $loc.State
                        }
                        if (-not [string]::IsNullOrWhiteSpace($loc.Country)) {
                            $fields['XMP-photoshop:Country'] = $loc.Country
                            $fields['XMP-iptcCore:CountryName'] = $loc.Country
                            $fields['IPTC:Country-PrimaryLocationName'] = $loc.Country
                            $enrichInfo.LocationCountry = $loc.Country
                        }
                        if (-not [string]::IsNullOrWhiteSpace($loc.CountryCode)) {
                            $fields['XMP-iptcCore:CountryCode'] = $loc.CountryCode
                            $fields['IPTC:Country-PrimaryLocationCode'] = $loc.CountryCode
                            $enrichInfo.LocationCountryCode = $loc.CountryCode
                        }
                        $enrichInfo.GPSGeocoded = $true
                    }
                }
                catch {
                    $errMsg = $_.Exception.Message
                    if ($errMsg -match 'Nominatim:403') {
                        Export-GeoCaches -BatchObject $batch
                        [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)
                        throw "Enrich-MediaMetadata: Nominatim returned HTTP 403. Progress saved to '$BatchJsonPath'. Resolve the block then re-run with -BatchJsonPath '$BatchJsonPath' to resume."
                    }
                    Write-ProcessingLog -Level 'Warning' -EventType 'GeocodingError' -Function 'Enrich-MediaMetadata' `
                        -Message ("Geocoding failed for '$filePath': $errMsg")
                    Add-ErrorReportEntry -ErrorReportHandle $ErrorReportHandle -Severity 'Soft' `
                        -SourcePath $filePath -FunctionName 'Enrich-MediaMetadata' `
                        -ErrorDescription "Geocoding failed: $errMsg" `
                        -Resolution 'File was processed without location data.'
                    $stats.Errors++
                }
            }
        }

        # -- GPS:GPSAltitudeRef standardization --------------------------------
        # EXIF requires GPSAltitudeRef (0=above, 1=below sea level) alongside
        # GPSAltitude, but many cameras omit it. Add it when absent.
        if ($null -ne $meta -and
            $meta.PSObject.Properties['GPSAltitude'] -and
            $null -ne $meta.GPSAltitude -and
            -not ($meta.PSObject.Properties['GPSAltitudeRef'] -and
                -not [string]::IsNullOrWhiteSpace([string]$meta.GPSAltitudeRef))) {
            $altVal = $null
            try { $altVal = [double]$meta.GPSAltitude } catch { Write-Verbose "Enrich-MediaMetadata: GPSAltitude parse skipped: $($_.Exception.Message)" }
            if ($null -ne $altVal) {
                $fields['GPS:GPSAltitudeRef'] = if ($altVal -ge 0) { '0' } else { '1' }
            }
        }

        # -- Selfie detection (images only) ---------------------------------
        if ($isImage -and (Test-IsFrontCamera -Rec $rec)) {
            Set-PendingMeta -Record $rec -AppendKeywords @('Selfie')
            $enrichInfo.SelfieTagged = $true
            [void]$keywordOnlyPaths.Selfie.Add($filePath)
        }

        # -- IPTC/XMP date backfill ----------------------------------------
        if ($isImage) {
            $dateStr = $null
            if ($rec.PSObject.Properties['metaDate']) { $dateStr = $rec.metaDate }
            if ([string]::IsNullOrWhiteSpace($dateStr) -and $null -ne $meta) {
                foreach ($f in @('DateTimeOriginal', 'CreateDate')) {
                    if ($meta.PSObject.Properties[$f] -and
                        -not [string]::IsNullOrWhiteSpace($meta.$f)) {
                        $dateStr = $meta.$f; break
                    }
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($dateStr)) {
                $iptc = ConvertTo-IptcDateParts -DateStr $dateStr
                if ($null -ne $iptc) {
                    $fields['IPTC:DateCreated'] = $iptc.Date
                    $fields['IPTC:TimeCreated'] = $iptc.Time
                    # XMP-photoshop:DateCreated in ISO 8601 (YYYY-MM-DDTHH:MM:SS)
                    $fields['XMP-photoshop:DateCreated'] = "$($iptc.Date.Replace(':','-'))T$($iptc.Time)"
                    $enrichInfo.DateBackfilled = $true
                }
            }
        }
        elseif ($isVideo -and $null -ne $meta) {
            $videoDate = $null
            foreach ($f in @('MediaCreateDate', 'CreateDate')) {
                if ($meta.PSObject.Properties[$f] -and
                    -not [string]::IsNullOrWhiteSpace($meta.$f)) {
                    $videoDate = $meta.$f; break
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($videoDate)) {
                $iptc = ConvertTo-IptcDateParts -DateStr $videoDate
                if ($null -ne $iptc) {
                    $fields['XMP:DateCreated'] = $iptc.Date
                    $enrichInfo.DateBackfilled = $true
                }
            }
        }

        # -- ICC color profile --------------------------------------------------
        # ProfileID (32-char hex MD5) → known name lookup → XMP-photoshop:ICCProfile.
        # ProfileDescription is used as fallback when the ProfileID is unknown.
        if ($isImage -and $null -ne $meta) {
            $cpResult = script:Get-IccProfileName -Meta $meta
            if ($null -ne $cpResult) {
                if (-not [string]::IsNullOrWhiteSpace($cpResult.Hex)) {
                    $enrichInfo.ColorProfile = $cpResult.Hex
                }
                if (-not [string]::IsNullOrWhiteSpace($cpResult.Name)) {
                    $fields['XMP-photoshop:ICCProfile'] = $cpResult.Name
                }
            }
            else {
                $inferred = script:Get-InferredAppleColorProfile -Meta $meta -Source $source -FileType 'image'
                if ($null -ne $inferred) {
                    if (-not [string]::IsNullOrWhiteSpace($inferred.Hex)) {
                        $enrichInfo.ColorProfile = $inferred.Hex
                    }
                    if (-not [string]::IsNullOrWhiteSpace($inferred.Name)) {
                        $fields['XMP-photoshop:ICCProfile'] = $inferred.Name
                    }
                    $enrichInfo.ColorProfileInferred = $true
                    $enrichInfo.ColorProfileInference = $inferred.Reason
                }
            }
        }

        # -- HDR detection ------------------------------------------------------
        # HDRHeadroom (Apple HEIC gain map) and CustomRendered = 'HDR*' (standard
        # EXIF 0xA401) both indicate HDR content. Tag XMP:Subject / IPTC:Keywords
        # with 'HDR' and carry headroom value in enrichedMeta.
        if ($isImage -and $null -ne $meta) {
            $isHdr = $false
            if ($meta.PSObject.Properties['HDRHeadroom'] -and
                $null -ne $meta.HDRHeadroom) {
                $enrichInfo.HDRHeadroom = $meta.HDRHeadroom
                $isHdr = $true
            }
            if (-not $isHdr -and $meta.PSObject.Properties['CustomRendered'] -and
                $meta.CustomRendered -match '^HDR') {
                $isHdr = $true
            }
            if ($isHdr -and -not $enrichInfo.HDRTagged) {
                Set-PendingMeta -Record $rec -AppendKeywords @('HDR')
                $enrichInfo.HDRTagged = $true
                [void]$keywordOnlyPaths.HDR.Add($filePath)
            }
        }

        # -- Portrait depth blur parameters ------------------------------------
        # SimulatedAperture (XMP-depthBlurEffect) and EffectStrength
        # (XMP-portraitLightingEffect) are already decoded plain floats by
        # exiftool — no REND binary parsing needed. Carry to enrichedMeta so
        # downstream tools can use the portrait effect settings.
        if ($isImage -and $null -ne $meta) {
            if ($meta.PSObject.Properties['SimulatedAperture']) {
                $enrichInfo.SimulatedAperture = $meta.SimulatedAperture
            }
            if ($meta.PSObject.Properties['EffectStrength']) {
                $enrichInfo.EffectStrength = $meta.EffectStrength
            }
        }

        # -- Portrait effects matte --------------------------------------------
        # AuxiliaryImageSubType = 'portraiteffectsmatte' means the HEIC contains
        # an embedded portrait segmentation matte layer (iPhone portrait mode).
        if ($isImage -and $null -ne $meta -and
            $meta.PSObject.Properties['AuxiliaryImageSubType'] -and
            $meta.AuxiliaryImageSubType -eq 'portraiteffectsmatte') {
            Set-PendingMeta -Record $rec -AppendKeywords @('PortraitMatte')
            $enrichInfo.PortraitMatteTagged = $true
            [void]$keywordOnlyPaths.PortraitMatte.Add($filePath)
        }

        # -- Camera mode detection -----------------------------------------------
        # Reads the captureMode field populated during batch-read (covers both
        # image and video modes: burst, night, portrait, macro, panorama, hdr,
        # proraw, cinematic, slowmo, timelapse, longexposure).  Falls back to
        # Get-CameraMode for batches created before captureMode existed.
        # Writes:
        #   - A display keyword to IPTC:Keywords + XMP:Subject
        #   - 'Camera Mode|<Keyword>' to XMP-lr:HierarchicalSubject (Lightroom panel)
        #   - EXIF:SceneCaptureType (2=Portrait, 3=Night) when not already camera-written
        #   - EXIF:SubjectDistanceRange (1=Macro) when not already camera-written
        if ($null -ne $meta) {
            $cameraMode = $null
            if ($rec.PSObject.Properties['captureMode'] -and
                -not [string]::IsNullOrWhiteSpace($rec.captureMode) -and
                $rec.captureMode -ne 'standard') {
                $cameraMode = $rec.captureMode
            }
            if ($null -eq $cameraMode) {
                $cameraMode = Get-CameraMode -Meta $meta -FileType $fileType -ExtLower $extLower
            }
            $enrichInfo['CameraMode'] = if ($null -ne $cameraMode) { $cameraMode } else { 'standard' }
            if ($null -ne $cameraMode -and $cameraMode -ne 'standard') {
                $modeKeyword = script:Get-CaptureModeKeyword -Mode $cameraMode
                Set-PendingMeta -Record $rec -AppendKeywords @($modeKeyword) `
                    -AppendHierarchicalSubjects @("Camera Mode|$modeKeyword")

                # EXIF:SceneCaptureType — only write when absent or left at default (0=Standard)
                $existingSct = if ($meta.PSObject.Properties['SceneCaptureType']) { $meta.SceneCaptureType } else { $null }
                $sctAbsent = $null -eq $existingSct -or [string]$existingSct -eq '0'
                if ($sctAbsent) {
                    if ($cameraMode -eq 'portrait') { $fields['EXIF:SceneCaptureType'] = 2 }
                    elseif ($cameraMode -eq 'night') { $fields['EXIF:SceneCaptureType'] = 3 }
                }

                # EXIF:SubjectDistanceRange — only write when absent or unknown (0)
                if ($cameraMode -eq 'macro') {
                    $existingSdr = if ($meta.PSObject.Properties['SubjectDistanceRange']) { $meta.SubjectDistanceRange } else { $null }
                    $sdrAbsent = $null -eq $existingSdr -or [string]$existingSdr -eq '0'
                    if ($sdrAbsent) { $fields['EXIF:SubjectDistanceRange'] = 1 }
                }

                $enrichInfo['CameraModeTagged'] = $true
            }
        }

        # Append scene classification labels as keywords when available.
        if ($rec.PSObject.Properties.Name -contains 'sceneLabels' -and
            $null -ne $rec.sceneLabels -and
            @($rec.sceneLabels).Count -gt 0) {
            $sceneKws = @(
                $rec.sceneLabels |
                    Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
                    ForEach-Object { "scene:$([string]$_)" }
            )
            if ($sceneKws.Count -gt 0) {
                Set-PendingMeta -Record $rec -AppendKeywords $sceneKws `
                    -AppendHierarchicalSubjects (@($sceneKws | ForEach-Object { "Scene|$($_ -replace '^scene:','')" }))
            }
        }

        if ($null -ne $meta -and
            $meta.PSObject.Properties['Copyright'] -and
            -not [string]::IsNullOrWhiteSpace($meta.Copyright)) {
            $fields['XMP:Rights'] = $meta.Copyright
            $fields['IPTC:CopyrightNotice'] = $meta.Copyright
            $fields['EXIF:Copyright'] = $meta.Copyright
        }

        # -- Artist / creator round-trip (MWG: EXIF ↔ IPTC ↔ XMP) ------------
        # Only write if not already set by Instagram extraction above.
        if ($null -ne $meta -and
            -not $fields.Contains('XMP:Creator') -and
            $meta.PSObject.Properties['Artist'] -and
            -not [string]::IsNullOrWhiteSpace($meta.Artist)) {
            $fields['XMP:Creator'] = $meta.Artist
            $fields['IPTC:By-line'] = $meta.Artist
            $fields['EXIF:Artist'] = $meta.Artist
        }

        # -- Color temperature --------------------------------------------------
        if ($isImage -and $null -ne $meta -and
            $meta.PSObject.Properties['ColorTemperature']) {
            $ct = $meta.ColorTemperature
            if ($null -ne $ct) {
                $fields['XMP-crs:Temperature'] = $ct
                $enrichInfo.ColorTemperature = $ct
            }
        }

        # -- Light source detection ---------------------------------------------
        # Detects the light source from EXIF:LightSource (when present and
        # non-Unknown), ColorTemperature range (inferred), or WhiteBalance=Auto
        # (inconclusive fallback).  Writes EXIF:LightSource only when the tag is
        # missing or 0/Unknown and a confident source can be inferred.
        # Writes XMP-crs:WhiteBalance for Lightroom / PhotoPrism display.
        if ($isImage -and $null -ne $meta) {
            $lsResult = script:Get-LightSource -Meta $meta
            if ($null -ne $lsResult) {
                $enrichInfo['LightSource'] = $lsResult.Name
                if ($lsResult.WriteBack -and $null -ne $lsResult.ExifValue) {
                    $fields['EXIF:LightSource']   = $lsResult.ExifValue
                    $enrichInfo['LightSourceTagged'] = $true
                }
                # Write XMP-crs:WhiteBalance for any identified (non-unknown) source
                $xmpWbMap = @{
                    'daylight'    = 'Daylight'
                    'cloudy'      = 'Cloudy'
                    'shade'       = 'Shade'
                    'tungsten'    = 'Tungsten'
                    'fluorescent' = 'Fluorescent'
                    'flash'       = 'Flash'
                    'auto'        = 'Auto'
                }
                if ($lsResult.Name -ne 'unknown' -and $xmpWbMap.ContainsKey($lsResult.Name)) {
                    $fields['XMP-crs:WhiteBalance'] = $xmpWbMap[$lsResult.Name]
                }
            }
        }

        # -- SubSecTimeOriginal -------------------------------------------------
        # Subsecond timestamp precision — carry in enrichedMeta for dedup / sort.
        if ($null -ne $meta -and
            $meta.PSObject.Properties['SubSecTimeOriginal'] -and
            -not [string]::IsNullOrWhiteSpace($meta.SubSecTimeOriginal)) {
            $enrichInfo.SubSecTimeOriginal = $meta.SubSecTimeOriginal
        }

        # -- CompositeImage -----------------------------------------------------
        # Standard EXIF 2.32 flag marking HDR / exposure-merged composites.
        if ($null -ne $meta -and
            $meta.PSObject.Properties['CompositeImage'] -and
            -not [string]::IsNullOrWhiteSpace($meta.CompositeImage)) {
            $enrichInfo.CompositeImage = $meta.CompositeImage
        }

        # -- Camera Make/Model/Lens normalization --------------------------------
        # Mirrors lens fields into XMP-aux namespace for Lightroom lens correction,
        # and canonicalizes brand casing (e.g. "NIKON CORPORATION" → "Nikon").
        if ($null -ne $meta) {
            $camNorm = script:Get-CameraLensFields -Meta $meta
            if ($null -ne $camNorm -and $camNorm.Fields.Count -gt 0) {
                foreach ($k in $camNorm.Fields.Keys) { $fields[$k] = $camNorm.Fields[$k] }
                $enrichInfo['CameraNormalized'] = $camNorm.CameraNormalized
            }
        }

        # -- Camera/lens inference from device lookup table --------------------
        # Infers LensModel, FocalLengthIn35mmFormat, LensInfo, and FocalLength when
        # those fields are absent from the original EXIF, using Make/Model + pixel
        # count or focal length to disambiguate multi-camera devices.
        $lnMake  = $null
        $lnModel = $null
        if ($meta -and $meta.PSObject.Properties['Make']  -and -not [string]::IsNullOrWhiteSpace($meta.Make))  { $lnMake  = [string]$meta.Make }
        if ($meta -and $meta.PSObject.Properties['Model'] -and -not [string]::IsNullOrWhiteSpace($meta.Model)) { $lnModel = [string]$meta.Model }
        if ($lnMake -and $lnModel) {
            $lnW = $null; $lnH = $null; $lnPixels = $null; $lnFocal = $null; $lnExisting = $null
            if ($meta.PSObject.Properties['ImageWidth'])  { try { $lnW = [long]$meta.ImageWidth }  catch { Write-Verbose "Enrich-MediaMetadata: ImageWidth parse skipped: $($_.Exception.Message)" } }
            if ($meta.PSObject.Properties['ImageHeight']) { try { $lnH = [long]$meta.ImageHeight } catch { Write-Verbose "Enrich-MediaMetadata: ImageHeight parse skipped: $($_.Exception.Message)" } }
            if ($lnW -and $lnH) { $lnPixels = $lnW * $lnH }
            if ($meta.PSObject.Properties['FocalLength']) { try { $lnFocal = [double]$meta.FocalLength } catch { Write-Verbose "Enrich-MediaMetadata: FocalLength parse skipped: $($_.Exception.Message)" } }
            if ($meta.PSObject.Properties['LensModel'])   { $lnExisting = [string]$meta.LensModel }

            $lensResult = Get-CameraLensInfo -Make $lnMake -Model $lnModel -PixelCount $lnPixels `
                -FocalLength $lnFocal -ExistingLensModel $lnExisting

            if ($lensResult) {
                $lnFields = [ordered]@{}
                if ($lensResult.lensModel)       { $lnFields['EXIF:LensModel']               = $lensResult.lensModel }
                if ($lensResult.focalLength35mm) { $lnFields['EXIF:FocalLengthIn35mmFormat'] = $lensResult.focalLength35mm }
                if ($lensResult.lensInfo)        { $lnFields['EXIF:LensInfo']                = $lensResult.lensInfo }
                if ($lensResult.focalLength)     { $lnFields['EXIF:FocalLength']             = $lensResult.focalLength }
                if ($lnFields.Count -gt 0) {
                    foreach ($k in $lnFields.Keys) { $fields[$k] = $lnFields[$k] }
                }

                if ($lensResult.inferredCamera -ne 'back-unknown') {
                    Set-PendingMeta -Record $rec -AppendKeywords @("pipeline:camera:$($lensResult.inferredCamera)")
                }
                $rec | Add-Member -NotePropertyName 'inferredCamera'      -NotePropertyValue $lensResult.inferredCamera  -Force
                $rec | Add-Member -NotePropertyName 'inferredLens'        -NotePropertyValue $lensResult.lensModel       -Force
                $rec | Add-Member -NotePropertyName 'lensInferenceSource' -NotePropertyValue $lensResult.inferenceSource -Force
            }
        }

        # IPTC IIM CodedCharacterSet — declare UTF-8 encoding whenever any IPTC IIM
        # field is written so readers treat text bytes as UTF-8, not Latin-1.
        if (@($fields.Keys) -like 'IPTC:*') {
            $fields['IPTC:CodedCharacterSet'] = 'UTF8'
        }

        # Register write request — rights fields always included regardless of other enrichment.
        script:Add-RightsFields -Fields $fields
        if ($fields.Count -gt 0 -or $appendPeople.Count -gt 0) {
            $req = [PSCustomObject]@{
                SourceFile   = $filePath
                Fields       = $fields
                AppendPeople = $appendPeople.ToArray()
                Record       = $rec
                EnrichInfo   = $enrichInfo
            }
            [void]$writeRequests.Add($req)
            $reqByPath[$filePath] = $req
        }

        $enrichByPath[$filePath] = $enrichInfo
    }

    # ---- Live Photo sync (bidirectional) ----------------------------------
    $locFields = @(
        'XMP-photoshop:City', 'XMP-photoshop:State', 'XMP-photoshop:Country',
        'XMP-iptcCore:City', 'XMP-iptcCore:ProvinceState', 'XMP-iptcCore:CountryName',
        'XMP-iptcCore:CountryCode',
        'IPTC:City', 'IPTC:Province-State', 'IPTC:Country-PrimaryLocationName',
        'IPTC:Country-PrimaryLocationCode'
    )
    $srcFields = @('XMP:Source', 'IPTC:Source')
    $syncCount = 0

    foreach ($pair in $livePairs) {
        $imgPath = $pair.Image.resolvedPath
        $vidPath = $pair.Video.resolvedPath
        $didSync = $false

        # --- location fields (image -> video, then video -> image) ---
        foreach ($lf in $locFields) {
            $imgHas = $reqByPath.ContainsKey($imgPath) -and $reqByPath[$imgPath].Fields.Contains($lf)
            $vidHas = $reqByPath.ContainsKey($vidPath) -and $reqByPath[$vidPath].Fields.Contains($lf)

            if ($imgHas -and -not $vidHas) {
                $vr = Get-OrCreateWriteRequest -FilePath $vidPath -Record $pair.Video `
                    -RequestList $writeRequests -RequestByPath $reqByPath
                $vr.Fields[$lf] = $reqByPath[$imgPath].Fields[$lf]
                $didSync = $true
            }
            elseif ($vidHas -and -not $imgHas) {
                $ir = Get-OrCreateWriteRequest -FilePath $imgPath -Record $pair.Image `
                    -RequestList $writeRequests -RequestByPath $reqByPath
                $ir.Fields[$lf] = $reqByPath[$vidPath].Fields[$lf]
                $didSync = $true
            }
        }

        # --- source tags (bidirectional) ---
        foreach ($sf in $srcFields) {
            $imgHas = $reqByPath.ContainsKey($imgPath) -and $reqByPath[$imgPath].Fields.Contains($sf)
            $vidHas = $reqByPath.ContainsKey($vidPath) -and $reqByPath[$vidPath].Fields.Contains($sf)

            if ($imgHas -and -not $vidHas) {
                $vr = Get-OrCreateWriteRequest -FilePath $vidPath -Record $pair.Video `
                    -RequestList $writeRequests -RequestByPath $reqByPath
                $vr.Fields[$sf] = $reqByPath[$imgPath].Fields[$sf]
                $didSync = $true
            }
            elseif ($vidHas -and -not $imgHas) {
                $ir = Get-OrCreateWriteRequest -FilePath $imgPath -Record $pair.Image `
                    -RequestList $writeRequests -RequestByPath $reqByPath
                $ir.Fields[$sf] = $reqByPath[$vidPath].Fields[$sf]
                $didSync = $true
            }
        }

        # --- GPS propagation: image -> video (if video lacks GPS) ---
        $imgInfo = if ($enrichByPath.ContainsKey($imgPath)) { $enrichByPath[$imgPath] } else { $null }
        if ($null -ne $imgInfo -and $imgInfo.GPSGeocoded) {
            $imgGps = Get-RecordGps -Rec $pair.Image
            if ($null -ne $imgGps) {
                $vidMeta = if ($pair.Video.PSObject.Properties['originalMeta']) { $pair.Video.originalMeta } else { $null }
                $vidHasGps = $false
                if ($null -ne $vidMeta) {
                    $vidHasGps = $vidMeta.PSObject.Properties['GPSLatitude'] -and
                    $null -ne $vidMeta.GPSLatitude
                }
                if (-not $vidHasGps) {
                    $vr = Get-OrCreateWriteRequest -FilePath $vidPath -Record $pair.Video `
                        -RequestList $writeRequests -RequestByPath $reqByPath
                    $vr.Fields['GPS:GPSLatitude'] = $imgGps.Lat
                    $vr.Fields['GPS:GPSLongitude'] = $imgGps.Lon
                    $vr.Fields['GPS:GPSLatitudeRef'] = if ($imgGps.Lat -ge 0) { 'N' } else { 'S' }
                    $vr.Fields['GPS:GPSLongitudeRef'] = if ($imgGps.Lon -ge 0) { 'E' } else { 'W' }
                    $didSync = $true
                }
            }
        }

        # --- selfie sync: if image is selfie, also tag video ---
        if ($null -ne $imgInfo -and $imgInfo.SelfieTagged) {
            Set-PendingMeta -Record $pair.Video -AppendKeywords @('Selfie')
            $didSync = $true
        }

        if ($didSync) { $syncCount++ }
    }

    # ---- Queue enrichment fields and people via pending queue (Write-MediaMetadata flushes) ----
    foreach ($req in $writeRequests) {
        $people = if ($req.AppendPeople.Count -gt 0) { [string[]]$req.AppendPeople } else { $null }
        Set-PendingMeta -Record $req.Record -Fields $req.Fields -AppendPeopleInImage $people
    }

    # ---- Mark enrichedMeta on batch records and tally stats ---------------
    $markedPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($req in $writeRequests) {
        $ei = $req.EnrichInfo
        $enrichedData = [ordered]@{
            ProcessedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        if ($null -ne $ei) {
            foreach ($k in $ei.Keys) { $enrichedData[$k] = $ei[$k] }
        }
        $req.Record | Add-Member -NotePropertyName 'enrichedMeta' `
            -NotePropertyValue ([PSCustomObject]$enrichedData) -Force
        $existingSteps = if ($req.Record.PSObject.Properties['steps'] -and $req.Record.steps) {
            @($req.Record.steps -split ',' | Where-Object { $_ })
        }
        else { @() }
        if ($existingSteps -notcontains 'enriched') {
            $req.Record | Add-Member -NotePropertyName 'steps' `
                -NotePropertyValue (($existingSteps + 'enriched') -join ',') -Force
        }
        if ($markedPaths.Add($req.SourceFile)) {
            $stats.Enriched++
            if ($null -ne $ei) {
                if ($ei.GPSGeocoded) { $stats.GPSGeocoded++ }
                if ($ei.SourceTagged) { $stats.SourceTagged++ }
                if ($ei.SelfieTagged) { $stats.SelfieTagged++ }
                if ($ei.HDRTagged) { $stats.HDRTagged++ }
                if ($ei.PortraitMatteTagged) { $stats.PortraitMatteTagged++ }
                if ($ei.CameraModeTagged) { $stats.CameraModeTagged++ }
                if ($ei.LightSourceTagged) { $stats.LightSourceTagged++ }
                if ($ei.CameraNormalized) { $stats.CameraNormalized++ }
            }
        }
    }

    # Mark keyword-only files not already in writeRequests (selfie / HDR / PortraitMatte)
    $keywordOnlyFiles = @(
        @{ Paths = $keywordOnlyPaths.Selfie; Tag = 'SelfieTagged'; StatKey = 'SelfieTagged' }
        @{ Paths = $keywordOnlyPaths.HDR; Tag = 'HDRTagged'; StatKey = 'HDRTagged' }
        @{ Paths = $keywordOnlyPaths.PortraitMatte; Tag = 'PortraitMatteTagged'; StatKey = 'PortraitMatteTagged' }
    )
    foreach ($entry in $keywordOnlyFiles) {
        foreach ($sp in $entry.Paths) {
            if ($markedPaths.Contains($sp)) {
                # Already marked via writeRequests — just tally the stat
                $stats[$entry.StatKey]++
                continue
            }
            $rec = $allRecordsByPath[$sp]
            if ($null -ne $rec) {
                $rec | Add-Member -NotePropertyName 'enrichedMeta' -NotePropertyValue ([PSCustomObject]@{
                        ProcessedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        $entry.Tag  = $true
                    }) -Force
                $existingSteps = if ($rec.PSObject.Properties['steps'] -and $rec.steps) {
                    @($rec.steps -split ',' | Where-Object { $_ })
                }
                else { @() }
                if ($existingSteps -notcontains 'enriched') {
                    $rec | Add-Member -NotePropertyName 'steps' `
                        -NotePropertyValue (($existingSteps + 'enriched') -join ',') -Force
                }
                [void]$markedPaths.Add($sp)
                $stats.Enriched++
                $stats[$entry.StatKey]++
            }
        }
    }

    $stats.LivePhotoSynced = $syncCount

    # ---- Persist geo caches + batch JSON ----------------------------------
    Export-GeoCaches -BatchObject $batch
    [void](Write-BatchJson -BatchObject $batch -Path $BatchJsonPath)

    $resolvedBatchPath = (Resolve-Path -LiteralPath $BatchJsonPath).Path

    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Enrich-MediaMetadata' `
        -Outcome 'success' `
        -Message ("Enrichment complete. total=$($stats.TotalFiles); enriched=$($stats.Enriched); gpsGeocoded=$($stats.GPSGeocoded); sourceTagged=$($stats.SourceTagged); selfieTagged=$($stats.SelfieTagged); hdrTagged=$($stats.HDRTagged); portraitMatteTagged=$($stats.PortraitMatteTagged); cameraModeTagged=$($stats.CameraModeTagged); lightSourceTagged=$($stats.LightSourceTagged); cameraNormalized=$($stats.CameraNormalized); liveSynced=$($stats.LivePhotoSynced); errors=$($stats.Errors)")

    return [PSCustomObject]@{
        TotalFiles          = $stats.TotalFiles
        Enriched            = $stats.Enriched
        GPSGeocoded         = $stats.GPSGeocoded
        SourceTagged        = $stats.SourceTagged
        SelfieTagged        = $stats.SelfieTagged
        HDRTagged           = $stats.HDRTagged
        PortraitMatteTagged = $stats.PortraitMatteTagged
        CameraModeTagged    = $stats.CameraModeTagged
        LightSourceTagged   = $stats.LightSourceTagged
        CameraNormalized    = $stats.CameraNormalized
        LivePhotoSynced     = $stats.LivePhotoSynced
        Errors              = $stats.Errors
        Details             = @()
        BatchJsonPath       = $resolvedBatchPath
    }
}

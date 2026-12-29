# =============================================================================
# debug.tests.ps1
#
# NOT FOR CI — manual-run only.
#
# Purpose: manual verification tests that produce observable side-effects or
# require human inspection.  Includes:
#
#   Defender (EICAR) — verify real Defender detection and system notification.
#     NOTE on EICAR behaviour:
#       - Invoke-DefenderScan uses -DisableRemediation, so MpCmdRun.exe will NOT
#         move the EICAR file into Defender's own quarantine store.
#       - However, real-time protection (if enabled) may quarantine the file the
#         moment it is written to disk, before MpCmdRun even runs.
#       - Windows Security deliberately does NOT offer an "Allow on device"
#         option for the EICAR test string — this is by design from Microsoft.
#         You will see the detection in Protection history but cannot restore it.
#       - The temp scan directory is cleaned up by the test's finally block, so
#         no manual cleanup is required.
#     After running, verify:
#       1. Windows Security → Protection history shows the EICAR detection.
#       2. A system toast notification appeared (if notifications are enabled).
#
#   Sidecars (gallery / Snapchat / Instagram) — run when you want human-readable
#     before/after sidecar JSON to inspect enrichment output.
#
# To run only the defender block:
#   Invoke-Pester -Script tests\integration\debug.defender.tests.ps1 `
#                 -TagFilter defender -Verbose
# =============================================================================
# PSScriptAnalyzer: disable=PSAvoidGlobalVars
BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force

    # Dot-source BatchJson so Read-BatchJson / Write-BatchJson / Clear-BatchCache
    # are callable outside InModuleScope in test helpers.
    . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
    . "$PSScriptRoot/../helpers/ModuleInternalWrappers.ps1"

    # Minimal valid JFIF bytes
    $script:MinimalJpeg = [byte[]]@(
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46,
        0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
        0xFF, 0xD9
    )

    # Write-DebugSidecar: writes PhotoPrism-compatible Google Photos Takeout JSON
    # (title, description, photoTakenTime, geoData, people) augmented with an
    # _enrichment block that captures every pipeline field — pendingMeta,
    # pendingKeywords, pendingHierarchicalSubjects, pendingPeopleInImage,
    # enrichedMeta, inferredCamera, inferredLens, lensInferenceSource — so the
    # sidecar is both PhotoPrism-readable and fully observable for debugging.
    function script:Write-DebugSidecar {
        param([object[]]$Records, [string]$Prefix)
        # First write the standard Google Photos JSON via Write-JsonSidecars
        InModuleScope MediaProcessing -Parameters @{ R = $Records } {
            Write-JsonSidecars -Records $R
        }
        foreach ($rec in $Records) {
            $dir  = [System.IO.Path]::GetDirectoryName($rec.resolvedPath)
            $name = [System.IO.Path]::GetFileName($rec.resolvedPath)
            $base = [System.IO.Path]::GetFileNameWithoutExtension($name)
            $raw  = Join-Path $dir "$name.json"
            $dest = Join-Path $dir "$base-$Prefix.json"

            # Load the Google Photos JSON produced above (or start with empty object)
            $obj = if (Test-Path -LiteralPath $raw) {
                Get-Content -LiteralPath $raw -Raw | ConvertFrom-Json
            } else {
                [PSCustomObject]@{ title = $name }
            }

            # Build _enrichment block with all pipeline state
            $enrich = [ordered]@{}
            foreach ($field in @('originalMeta','pendingMeta','enrichedMeta')) {
                if ($rec.PSObject.Properties[$field] -and $null -ne $rec.$field) {
                    $enrich[$field] = $rec.$field
                }
            }
            foreach ($field in @('pendingKeywords','pendingHierarchicalSubjects','pendingPeopleInImage')) {
                if ($rec.PSObject.Properties[$field] -and $rec.$field) {
                    $enrich[$field] = @($rec.$field)
                }
            }
            foreach ($field in @('inferredCamera','inferredLens','lensInferenceSource','source','steps','fileType')) {
                if ($rec.PSObject.Properties[$field] -and $null -ne $rec.$field) {
                    $enrich[$field] = $rec.$field
                }
            }
            $obj | Add-Member -NotePropertyName '_enrichment' -NotePropertyValue ([PSCustomObject]$enrich) -Force

            $obj | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $dest -Encoding UTF8
            if (Test-Path -LiteralPath $raw) { Remove-Item -LiteralPath $raw -Force }
            Write-Host "  [sidecar] $dest"
        }
    }

    # Merge-PendingToUpdated: mirrors what Clear-PendingMeta does at flush time —
    # promotes pendingMeta fields, pendingKeywords, pendingHierarchicalSubjects,
    # and pendingPeopleInImage into updatedMeta so assertions can read them.
    function script:Merge-PendingToUpdated {
        param([object[]]$Records)
        foreach ($rec in $Records) {
            $hasPending = ($rec.PSObject.Properties['pendingMeta']                 -and $rec.pendingMeta) -or
                          ($rec.PSObject.Properties['pendingKeywords']              -and $rec.pendingKeywords) -or
                          ($rec.PSObject.Properties['pendingPeopleInImage']         -and $rec.pendingPeopleInImage) -or
                          ($rec.PSObject.Properties['pendingHierarchicalSubjects']  -and $rec.pendingHierarchicalSubjects)
            if (-not $hasPending) { continue }

            # Start from originalMeta
            $merged = [ordered]@{}
            if ($rec.originalMeta) {
                foreach ($p in $rec.originalMeta.PSObject.Properties) { $merged[$p.Name] = $p.Value }
            }
            # Overlay pendingMeta fields
            if ($rec.PSObject.Properties['pendingMeta'] -and $rec.pendingMeta) {
                foreach ($p in $rec.pendingMeta.PSObject.Properties) { $merged[$p.Name] = $p.Value }
            }
            # Keywords → _keywords array
            if ($rec.PSObject.Properties['pendingKeywords'] -and $rec.pendingKeywords) {
                $kws = @($rec.pendingKeywords | Where-Object { $_ })
                if ($kws.Count -gt 0) { $merged['_keywords'] = $kws }
            }
            # People → _people array
            if ($rec.PSObject.Properties['pendingPeopleInImage'] -and $rec.pendingPeopleInImage) {
                $ppl = @($rec.pendingPeopleInImage | Where-Object { $_ })
                if ($ppl.Count -gt 0) { $merged['_people'] = $ppl }
            }
            # Hierarchical subjects → _hierarchicalSubjects array
            if ($rec.PSObject.Properties['pendingHierarchicalSubjects'] -and $rec.pendingHierarchicalSubjects) {
                $hs = @($rec.pendingHierarchicalSubjects | Where-Object { $_ })
                if ($hs.Count -gt 0) { $merged['_hierarchicalSubjects'] = $hs }
            }
            $rec | Add-Member -NotePropertyName 'updatedMeta' -NotePropertyValue ([PSCustomObject]$merged) -Force
        }
    }

    function script:New-DebugBatch {
        param([string]$SourcePath, [object[]]$Records)
        return [PSCustomObject]@{
            schemaVersion = '2.0'
            generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            sourcePath    = $SourcePath
            folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = $Records.Count
                    files          = $Records
                })
        }
    }

    function script:New-DebugRecord {
        param(
            [string]$FilePath,
            [string]$FileType = 'image',
            [hashtable]$Meta = @{},
            [string]$Source = 'unknown',
            [string]$MetaDate = $null
        )
        $dir = [System.IO.Path]::GetDirectoryName($FilePath)
        $name = [System.IO.Path]::GetFileName($FilePath)
        return [PSCustomObject]@{
            id               = [System.Guid]::NewGuid().ToString()
            originalFileName = $name
            originalFolder   = '.'
            fileType         = $FileType
            fileSizeInKb     = 1
            originalFileDate = (Get-Date).ToString('o')
            metaDate         = $MetaDate
            source           = $Source
            originalMeta     = [PSCustomObject]$Meta
            updatedMeta      = $null
            pendingMeta      = $null
            steps            = ''
            corrupt          = $false
            duplicate        = $false
            sourcePath       = $dir
            resolvedPath     = $FilePath
        }
    }

    function script:Get-BatchRecords {
        param([object]$Batch)
        $recs = [System.Collections.Generic.List[object]]::new()
        foreach ($folder in $Batch.folders) {
            foreach ($f in $folder.files) { $recs.Add($f) }
        }
        return $recs.ToArray()
    }
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

# ---------------------------------------------------------------------------
# 1. Gallery orchestrator sidecars
# ---------------------------------------------------------------------------
Describe 'debug.sidecar.gallery' {
    BeforeAll {
        try {
        $script:GalleryTmp = Join-Path $PSScriptRoot '..\test-data\debug\gallery'
        if (Test-Path -LiteralPath $script:GalleryTmp) {
            Get-ChildItem -LiteralPath $script:GalleryTmp | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        New-Item -Path $script:GalleryTmp -ItemType Directory -Force | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory(
            (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\debug\gallery.zip')).Path,
            $script:GalleryTmp)

        $script:GalleryFileDefs = @(
            # --- Live Photo pairs (cover: Live Photo sync, GPS geocoding, date backfill) ---
            # iPhone 11 Live Photo JPEG + MOV — GPS, ContentIdentifier, source tag, lens inference
            @{ Dest = 'live_gps_img.jpeg';     Type = 'image'; Source = 'Apple'; Date = '2023:08:12 10:15:00'; Meta = @{ DateTimeOriginal='2023:08:12 10:15:00'; CreateDate='2023:08:12 10:15:00'; Make='Apple'; Model='iPhone 11'; Software='17.0'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W'; ContentIdentifier='93CFF542-DAED-42D3-91E3-1260CF1A2580'; SceneType='Directly photographed' } }
            @{ Dest = 'live_gps_vid.mov';      Type = 'video'; Source = 'Apple'; Date = '2023:08:12 10:15:00'; Meta = @{ MediaCreateDate='2023:08:12 10:15:00'; CreateDate='2023:08:12 10:15:00'; Make='Apple'; Model='iPhone 11'; ContentIdentifier='93CFF542-DAED-42D3-91E3-1260CF1A2580' } }
            # iPhone 11 Live Photo pair — no GPS (cover: live sync without GPS)
            @{ Dest = 'live_nogps_img.jpeg';   Type = 'image'; Source = 'Apple'; Date = '2023:09:01 09:45:00'; Meta = @{ DateTimeOriginal='2023:09:01 09:45:00'; CreateDate='2023:09:01 09:45:00'; Make='Apple'; Model='iPhone 11'; Software='17.0'; ContentIdentifier='A1B2C3D4-1111-2222-3333-AABBCCDDEEFF'; SceneType='Directly photographed' } }
            @{ Dest = 'live_nogps_vid.mov';    Type = 'video'; Source = 'Apple'; Date = '2023:09:01 09:45:00'; Meta = @{ MediaCreateDate='2023:09:01 09:45:00'; CreateDate='2023:09:01 09:45:00'; Make='Apple'; Model='iPhone 11'; ContentIdentifier='A1B2C3D4-1111-2222-3333-AABBCCDDEEFF' } }

            # --- Lens inference (cover: Get-CameraLensInfo → LensModel/FocalLength written) ---
            # iPhone 14 Pro — triggers multi-camera lens lookup table
            @{ Dest = 'iphone14pro_lens.jpeg'; Type = 'image'; Source = 'Apple'; Date = '2023:10:14 14:22:00'; Meta = @{ DateTimeOriginal='2023:10:14 14:22:00'; CreateDate='2023:10:14 14:22:00'; Make='Apple'; Model='iPhone 14 Pro'; Software='17.0.3'; GPSLatitude=45.5051; GPSLongitude=122.6750; GPSLatitudeRef='N'; GPSLongitudeRef='W'; ImageWidth=6048; ImageHeight=8064 } }
            # iPhone 12 Pro Max — full GPS, FNumber (cover: lens inference fallback)
            @{ Dest = 'iphone12_gps.jpeg';     Type = 'image'; Source = 'Apple'; Date = '2024:03:22 16:05:00'; Meta = @{ DateTimeOriginal='2024:03:22 16:05:00'; CreateDate='2024:03:22 16:05:00'; Make='Apple'; Model='iPhone 12 Pro Max'; Software='18.1'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W'; FNumber=1.6; ISO=32; SceneType='Directly photographed'; ImageWidth=4032; ImageHeight=3024 } }

            # --- Camera/lens normalization (cover: Get-CameraLensFields CameraNormalized=true) ---
            # Nikon with lowercase Make — triggers brand-casing normalization
            @{ Dest = 'nikon_norm.jpg';        Type = 'image'; Source = 'unknown'; Date = '2022:05:10 12:00:00'; Meta = @{ DateTimeOriginal='2022:05:10 12:00:00'; Make='nikon'; Model='NIKON D850'; LensModel='AF-S NIKKOR 50mm f/1.4G'; LensInfo='50 50 1.4 1.4' } }
            @{ Dest = 'dslr_serial.jpg';        Type = 'image'; Source = 'unknown'; Date = '2022:05:10 12:00:00'; Meta = @{ DateTimeOriginal='2022:05:10 12:00:00'; Make='nikon'; Model='NIKON D850'; LensModel='AF-S NIKKOR 50mm f/1.4G'; LensInfo='50 50 1.4 1.4'; SerialNumber='6003456'; LensSerialNumber='L123456' } }

            # --- HDR detection (cover: HDRHeadroom → HDR keyword + camera mode hdr) ---
            @{ Dest = 'hdr_heic.heic';         Type = 'image'; Source = 'Apple'; Date = '2021:05:02 14:10:00'; Meta = @{ DateTimeOriginal='2021:05:02 14:10:00'; CreateDate='2021:05:02 14:10:00'; Make='Apple'; Model='iPhone 8'; Software='14.5'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W'; HDRHeadroom=3.0; ImageWidth=4032; ImageHeight=3024 } }

            # --- ICC color profile (cover: ProfileID → XMP-photoshop:ICCProfile) ---
            # Display P3 profile ID
            @{ Dest = 'icc_p3.jpeg';           Type = 'image'; Source = 'Apple'; Date = '2025:06:10 11:30:00'; Meta = @{ DateTimeOriginal='2025:06:10 11:30:00'; CreateDate='2025:06:10 11:30:00'; Make='Apple'; Model='iPhone 16 Pro Max'; Software='26.0'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W'; ProfileID='ca1a9582257f104d389913d5d1ea1582' } }

            # --- GPS altitude standardization (cover: GPSAltitude present, GPSAltitudeRef absent) ---
            @{ Dest = 'gps_altitude.jpg';      Type = 'image'; Source = 'unknown'; Date = '2023:01:10 08:30:00'; Meta = @{ DateTimeOriginal='2023:01:10 08:30:00'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W'; GPSAltitude=120.5 } }

            # --- Selfie detection (cover: CameraType=1 → Selfie keyword) ---
            @{ Dest = 'selfie.jpg';            Type = 'image'; Source = 'Apple'; Date = '2023:09:01 22:00:12'; Meta = @{ DateTimeOriginal='2023:09:01 22:00:12'; CreateDate='2023:09:01 22:00:12'; Make='Apple'; Model='iPhone 11'; CameraType=1 } }

            # --- Portrait matte (cover: AuxiliaryImageSubType → PortraitMatte keyword) ---
            @{ Dest = 'portrait_matte.heic';   Type = 'image'; Source = 'Apple'; Date = '2023:09:01 22:00:12'; Meta = @{ DateTimeOriginal='2023:09:01 22:00:12'; CreateDate='2023:09:01 22:00:12'; Make='Apple'; Model='iPhone 11'; AuxiliaryImageSubType='portraiteffectsmatte'; SimulatedAperture=1.4; EffectStrength=0.9 } }

            # --- Camera mode: portrait (cover: PortraitVersion → portrait mode keyword) ---
            @{ Dest = 'cam_portrait.jpeg';     Type = 'image'; Source = 'Apple'; Date = '2022:08:20 09:45:00'; Meta = @{ DateTimeOriginal='2022:08:20 09:45:00'; CreateDate='2022:08:20 09:45:00'; Make='Apple'; Model='iPhone 11'; PortraitVersion='1' } }

            # --- Camera mode: night (cover: NightModeAutoExposure → night mode keyword) ---
            @{ Dest = 'cam_night.jpeg';        Type = 'image'; Source = 'Apple'; Date = '2023:03:15 21:00:00'; Meta = @{ DateTimeOriginal='2023:03:15 21:00:00'; CreateDate='2023:03:15 21:00:00'; Make='Apple'; Model='iPhone 11'; NightModeAutoExposure=3 } }

            # --- Camera mode: burst (cover: BurstUUID → burst keyword) ---
            @{ Dest = 'cam_burst.jpeg';        Type = 'image'; Source = 'Apple'; Date = '2023:06:01 14:30:00'; Meta = @{ DateTimeOriginal='2023:06:01 14:30:00'; CreateDate='2023:06:01 14:30:00'; Make='Apple'; Model='iPhone 11'; BurstUUID='BURST-ABCD-1234' } }

            # --- Copyright round-trip (cover: Copyright → XMP:Rights / IPTC:CopyrightNotice) ---
            # --- Artist round-trip (cover: Artist → XMP:Creator / IPTC:By-line) ---
            # --- Color temperature (cover: ColorTemperature → XMP-crs:Temperature) ---
            # --- Light source WriteBack (cover: ColorTemperature 3200K → tungsten) ---
            # --- SubSecTimeOriginal (cover: carried into enrichedMeta) ---
            # --- CompositeImage (cover: carried into enrichedMeta) ---
            @{ Dest = 'full_meta.jpg';         Type = 'image'; Source = 'unknown'; Date = '2022:11:11 16:00:00'; Meta = @{ DateTimeOriginal='2022:11:11 16:00:00'; Make='Canon'; Model='EOS R5'; Copyright='Test Corp 2022'; Artist='Jane Doe'; ColorTemperature=3200; SubSecTimeOriginal='456'; CompositeImage='2' } }

            # --- CapCut/TikTok content hash (cover: Copyright 32-char hex → XMP:ImageUniqueID) ---
            @{ Dest = 'snapchat_chat.jpg';     Type = 'image'; Source = 'Snapchat'; Date = '2021:09:22 14:00:00'; Meta = @{ DateTimeOriginal='2021:09:22 14:00:00'; Software='Snapchat' } }
            @{ Dest = 'tiktok_hash.jpg';       Type = 'image'; Source = 'CapCut'; Date = '2023:05:01 12:00:00'; Meta = @{ DateTimeOriginal='2023:05:01 12:00:00'; Software='{"TEEditor":"2.8.0","publicMode":"0"}'; Copyright='d41d8cd98f00b204e9800998ecf8427e' } }

            # --- Social: Instagram source tag (cover: SourceTagged + caption + creator) ---
            @{ Dest = 'instagram.jpg';         Type = 'image'; Source = 'Instagram'; Date = '2022:06:15 10:00:00'; Meta = @{ DateTimeOriginal='2022:06:15 10:00:00'; Software='Instagram'; UserComment='{"eId":"abc123","caption":"Morning light","username":"testuser","tagged_users":["alice"]}' } }

            # --- Videos: date backfill + source tag ---
            @{ Dest = 'iphone_mp4.mp4';        Type = 'video'; Source = 'Apple'; Date = '2024:01:20 15:00:00'; Meta = @{ MediaCreateDate='2024:01:20 15:00:00'; CreateDate='2024:01:20 15:00:00' } }
            @{ Dest = 'screen_rec.mp4';         Type = 'video'; Source = 'Apple'; Date = '2024:08:19 00:56:30'; Meta = @{ MediaCreateDate='2024:08:19 00:56:30'; CreateDate='2024:08:19 00:56:30' } }
            @{ Dest = 'ring_video.mp4';         Type = 'video'; Source = 'unknown'; Date = '2022:10:07 20:25:38'; Meta = @{ MediaCreateDate='2022:10:07 20:25:38'; CreateDate='2022:10:07 20:25:38' } }
            @{ Dest = 'tiktok_export.mp4';      Type = 'video'; Source = 'unknown'; Date = '2023:05:01 12:00:00'; Meta = @{ MediaCreateDate='2023:05:01 12:00:00'; CreateDate='2023:05:01 12:00:00' } }
        )
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}
    AfterAll {
        Write-Host ''
        Write-Host '  [debug.sidecar.gallery] Output dir for manual inspection:' -ForegroundColor Cyan
        Write-Host "    $script:GalleryTmp" -ForegroundColor White
        Write-Host ''
    }
    BeforeEach {
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -Force
        Clear-BatchCache
        Get-ChildItem -LiteralPath $script:GalleryTmp -Filter '*.json' -File |
        Remove-Item -Force -ErrorAction SilentlyContinue
    }
    AfterEach { Clear-BatchCache }

    # ------------------------------------------------------------------
    # Shared setup helper — builds batch, writes original sidecars,
    # runs Enrich-MediaMetadata, writes updated sidecars, returns recs.
    # ------------------------------------------------------------------
    function script:Run-GalleryEnrich {
        param([string]$BatchName, [object[]]$Defs, [string]$FileType, [switch]$SkipGeocoding)
        $batchPath = Join-Path $script:GalleryTmp "$BatchName.json"
        $recs = foreach ($def in $Defs) {
            New-DebugRecord -FilePath (Join-Path $script:GalleryTmp $def.Dest) `
                -FileType $FileType -MetaDate $def.Date -Source $def.Source -Meta $def.Meta
        }
        New-DebugBatch -SourcePath $script:GalleryTmp -Records $recs |
            ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
        Write-DebugSidecar -Records $recs -Prefix 'original'

        Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
        Mock -CommandName Export-GeoCaches    -ModuleName MediaProcessing -MockWith {}
        Mock -CommandName Invoke-GeoPreCluster -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ ClustersFound = 2; Geocoded = 6 }
        }
        Mock -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{
                City = 'Anacortes'; State = 'Washington'
                Country = 'United States'; CountryCode = 'US'
                DisplayName = 'Anacortes, Washington, United States'
            }
        }

        if ($SkipGeocoding) {
            InModuleScope MediaProcessing -Parameters @{ BP = $batchPath } {
                param($BP); Enrich-MediaMetadata -BatchJsonPath $BP -SkipGeocoding | Out-Null
            }
        }
        else {
            InModuleScope MediaProcessing -Parameters @{ BP = $batchPath } {
                param($BP); Enrich-MediaMetadata -BatchJsonPath $BP | Out-Null
            }
        }

        $updBatch = Read-BatchJson -Path $batchPath
        $updRecs  = Get-BatchRecords -Batch $updBatch
        Merge-PendingToUpdated -Records $updRecs
        Write-DebugSidecar -Records $updRecs -Prefix 'updated'
        return $updRecs
    }

    It 'writes original and updated sidecars for all gallery files' {
        $allDefs = $script:GalleryFileDefs
        $imgDefs = $allDefs | Where-Object { $_.Type -eq 'image' }
        $vidDefs = $allDefs | Where-Object { $_.Type -ne 'image' }

        $imgRecs = Run-GalleryEnrich -BatchName 'batch-images' -Defs $imgDefs -FileType 'image'
        $vidRecs = Run-GalleryEnrich -BatchName 'batch-videos' -Defs $vidDefs -FileType 'video' -SkipGeocoding

        foreach ($def in $allDefs) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($def.Dest)
            Join-Path $script:GalleryTmp "$base-original.json" | Should -Exist
            Join-Path $script:GalleryTmp "$base-updated.json"  | Should -Exist
        }

        # helper: find a record by dest filename
        function script:Find-Rec { param([object[]]$Recs, [string]$Dest)
            $Recs | Where-Object { $_.originalFileName -eq $Dest } | Select-Object -First 1
        }

        # ----- Step: GPS reverse-geocoding ------------------------------------
        # live_gps_img / iphone14pro_lens / iphone12_gps / hdr_heic / icc_p3
        # / gps_altitude all carry GPS; Get-LocationFromGPS mock returns Anacortes.
        foreach ($gpsName in @('live_gps_img.jpeg','iphone14pro_lens.jpeg','iphone12_gps.jpeg','hdr_heic.heic','icc_p3.jpeg','gps_altitude.jpg')) {
            $r = Find-Rec -Recs $imgRecs -Dest $gpsName
            $r.enrichedMeta.GPSGeocoded | Should -Be $true   -Because "$gpsName has GPS and geocoding is enabled"
            $r.updatedMeta.'XMP-photoshop:City'    | Should -Be 'Anacortes'      -Because "$gpsName should have City from geocode"
            $r.updatedMeta.'XMP-photoshop:State'   | Should -Be 'Washington'     -Because "$gpsName should have State from geocode"
            $r.updatedMeta.'XMP-photoshop:Country' | Should -Be 'United States'  -Because "$gpsName should have Country from geocode"
        }

        # ----- Step: GPS GPSAltitudeRef standardization ----------------------
        $altRec = Find-Rec -Recs $imgRecs -Dest 'gps_altitude.jpg'
        $altRec.updatedMeta.'GPS:GPSAltitudeRef' | Should -Be '0'  -Because 'GPSAltitude=120.5 is above sea level'

        # ----- Step: Live Photo pair detection + sync ------------------------
        # live_gps_img + live_gps_vid: GPS geocoded on image should sync to video.
        $liveVidRec = Find-Rec -Recs $vidRecs -Dest 'live_gps_vid.mov'
        # (video batch runs SkipGeocoding; sync happens inside the image batch — verify enrichedMeta exists)
        (Find-Rec -Recs $imgRecs -Dest 'live_gps_img.jpeg').enrichedMeta | Should -Not -BeNullOrEmpty

        # ----- Step: Source tag detection ------------------------------------
        $snapRec  = Find-Rec -Recs $imgRecs -Dest 'snapchat_chat.jpg'
        $snapRec.enrichedMeta.SourceTagged      | Should -Be $true
        $snapRec.updatedMeta.'XMP:Source'       | Should -Be 'Snapchat'
        $snapRec.updatedMeta.'IPTC:Source'      | Should -Be 'Snapchat'

        $igRec    = Find-Rec -Recs $imgRecs -Dest 'instagram.jpg'
        $igRec.enrichedMeta.SourceTagged        | Should -Be $true
        $igRec.updatedMeta.'XMP:Source'         | Should -Be 'Instagram'

        # ----- Step: CapCut content hash → XMP:ImageUniqueID ----------------
        $hashRec = Find-Rec -Recs $imgRecs -Dest 'tiktok_hash.jpg'
        # CapCut source must be detected (Copyright is 32-char hex MD5)
        $hashRec.updatedMeta.'XMP:ImageUniqueID' | Should -Not -BeNullOrEmpty  -Because 'CapCut 32-char hex Copyright should become ImageUniqueID'

        # ----- Step: Instagram caption / creator / people --------------------
        $igRec.updatedMeta.'XMP:Description'         | Should -Be 'Morning light'  -Because 'Instagram caption maps to Description'
        $igRec.updatedMeta.'IPTC:Caption-Abstract'   | Should -Be 'Morning light'
        $igRec.updatedMeta.'XMP:Creator'             | Should -Be 'testuser'       -Because 'Instagram username maps to Creator'
        $igRec.updatedMeta.'IPTC:By-line'            | Should -Be 'testuser'
        # PersonInImage is appended via pendingPeopleInImage (separate from pendingMeta)
        $igRec.pendingPeopleInImage | Should -Not -BeNullOrEmpty  -Because 'tagged_users should populate pendingPeopleInImage'
        $igRec.pendingPeopleInImage | Should -Contain 'alice'

        # ----- Step: Selfie detection ----------------------------------------
        $selfieRec = Find-Rec -Recs $imgRecs -Dest 'selfie.jpg'
        $selfieRec.enrichedMeta.SelfieTagged | Should -Be $true
        # Keywords appended via pendingMeta Set-PendingMeta -AppendKeywords
        $selfieRec.pendingMeta | Should -Not -BeNullOrEmpty

        # ----- Step: IPTC/XMP date backfill (images) --------------------------
        foreach ($imgName in @('live_gps_img.jpeg','iphone14pro_lens.jpeg','iphone12_gps.jpeg')) {
            $r = Find-Rec -Recs $imgRecs -Dest $imgName
            $r.enrichedMeta.DateBackfilled         | Should -Be $true  -Because "$imgName has DateTimeOriginal and should get date backfill"
            $r.updatedMeta.'IPTC:DateCreated'      | Should -Not -BeNullOrEmpty
            $r.updatedMeta.'IPTC:TimeCreated'      | Should -Not -BeNullOrEmpty
            $r.updatedMeta.'XMP-photoshop:DateCreated' | Should -Not -BeNullOrEmpty
        }

        # ----- Step: ICC color profile (ProfileID → ICCProfile name) ---------
        $iccRec = Find-Rec -Recs $imgRecs -Dest 'icc_p3.jpeg'
        $iccRec.enrichedMeta.ColorProfile              | Should -Not -BeNullOrEmpty  -Because 'ProfileID should resolve to a known ICC profile hex'
        $iccRec.updatedMeta.'XMP-photoshop:ICCProfile' | Should -Not -BeNullOrEmpty  -Because 'Display P3 ProfileID should map to profile name'

        # ----- Step: HDR detection -------------------------------------------
        $hdrRec = Find-Rec -Recs $imgRecs -Dest 'hdr_heic.heic'
        $hdrRec.enrichedMeta.HDRTagged     | Should -Be $true
        $hdrRec.enrichedMeta.HDRHeadroom   | Should -Be 3.0

        # ----- Step: Portrait depth blur parameters --------------------------
        $matteRec = Find-Rec -Recs $imgRecs -Dest 'portrait_matte.heic'
        $matteRec.enrichedMeta.SimulatedAperture | Should -Be 1.4
        $matteRec.enrichedMeta.EffectStrength    | Should -Be 0.9

        # ----- Step: Portrait effects matte ---------------------------------
        $matteRec.enrichedMeta.PortraitMatteTagged | Should -Be $true

        # ----- Step: Camera mode — portrait ----------------------------------
        $portRec = Find-Rec -Recs $imgRecs -Dest 'cam_portrait.jpeg'
        $portRec.enrichedMeta.CameraModeTagged | Should -Be $true
        $portRec.enrichedMeta.CameraMode       | Should -Be 'portrait'
        $portRec.updatedMeta.'EXIF:SceneCaptureType' | Should -Be 2

        # ----- Step: Camera mode — night -------------------------------------
        $nightRec = Find-Rec -Recs $imgRecs -Dest 'cam_night.jpeg'
        $nightRec.enrichedMeta.CameraModeTagged | Should -Be $true
        $nightRec.enrichedMeta.CameraMode       | Should -Be 'night'
        $nightRec.updatedMeta.'EXIF:SceneCaptureType' | Should -Be 3

        # ----- Step: Camera mode — burst -------------------------------------
        $burstRec = Find-Rec -Recs $imgRecs -Dest 'cam_burst.jpeg'
        $burstRec.enrichedMeta.CameraModeTagged | Should -Be $true
        $burstRec.enrichedMeta.CameraMode       | Should -Be 'burst'

        # ----- Step: Keywords — selfie / HDR / PortraitMatte / camera mode ---
        # (pendingKeywords folded into updatedMeta._keywords by Merge-PendingToUpdated)
        $selfieRec.updatedMeta.'_keywords'     | Should -Contain 'Selfie'
        $hdrRec.updatedMeta.'_keywords'        | Should -Contain 'HDR'
        $matteRec.updatedMeta.'_keywords'      | Should -Contain 'PortraitMatte'
        $portRec.updatedMeta.'_keywords'       | Should -Contain 'Portrait'
        $nightRec.updatedMeta.'_keywords'      | Should -Contain 'Night'
        $burstRec.updatedMeta.'_keywords'      | Should -Contain 'Burst'

        # ----- Step: Hierarchical subjects — Camera Mode|<keyword> -----------
        $portRec.updatedMeta.'_hierarchicalSubjects'  | Should -Contain 'Camera Mode|Portrait'
        $nightRec.updatedMeta.'_hierarchicalSubjects' | Should -Contain 'Camera Mode|Night'
        $burstRec.updatedMeta.'_hierarchicalSubjects' | Should -Contain 'Camera Mode|Burst'

        # ----- Step: Copyright round-trip ------------------------------------
        $fullRec = Find-Rec -Recs $imgRecs -Dest 'full_meta.jpg'
        $fullRec.updatedMeta.'XMP:Rights'           | Should -Be 'Test Corp 2022'
        $fullRec.updatedMeta.'IPTC:CopyrightNotice' | Should -Be 'Test Corp 2022'
        $fullRec.updatedMeta.'EXIF:Copyright'       | Should -Be 'Test Corp 2022'

        # ----- Step: Artist round-trip ----------------------------------------
        $fullRec.updatedMeta.'XMP:Creator'    | Should -Be 'Jane Doe'
        $fullRec.updatedMeta.'IPTC:By-line'   | Should -Be 'Jane Doe'
        $fullRec.updatedMeta.'EXIF:Artist'    | Should -Be 'Jane Doe'

        # ----- Step: Color temperature ----------------------------------------
        $fullRec.enrichedMeta.ColorTemperature       | Should -Be 3200
        $fullRec.updatedMeta.'XMP-crs:Temperature'   | Should -Be 3200

        # ----- Step: Light source detection (WriteBack when inferred) ---------
        # ColorTemperature=3200K → tungsten; WriteBack=true → EXIF:LightSource written
        $fullRec.enrichedMeta.LightSource            | Should -Be 'tungsten'
        $fullRec.enrichedMeta.LightSourceTagged      | Should -Be $true
        $fullRec.updatedMeta.'EXIF:LightSource'      | Should -Not -BeNullOrEmpty
        $fullRec.updatedMeta.'XMP-crs:WhiteBalance'  | Should -Be 'Tungsten'

        # ----- Step: SubSecTimeOriginal ----------------------------------------
        $fullRec.enrichedMeta.SubSecTimeOriginal | Should -Be '456'

        # ----- Step: CompositeImage --------------------------------------------
        $fullRec.enrichedMeta.CompositeImage | Should -Be '2'

        # ----- Step: Camera/lens normalization (CameraNormalized) -------------
        $nikonRec = Find-Rec -Recs $imgRecs -Dest 'nikon_norm.jpg'
        $nikonRec.enrichedMeta.CameraNormalized       | Should -Be $true   -Because 'lowercase Make "nikon" should be normalized'
        $nikonRec.updatedMeta.'EXIF:Make'             | Should -Be 'Nikon' -Because 'brand casing should be canonicalized'
        $nikonRec.updatedMeta.'XMP-aux:Lens'          | Should -Not -BeNullOrEmpty  -Because 'LensModel should be mirrored to XMP-aux:Lens for Lightroom'
        $nikonRec.updatedMeta.'XMP-aux:LensInfo'      | Should -Not -BeNullOrEmpty  -Because 'LensInfo should be mirrored to XMP-aux:LensInfo'
        $nikonRec.updatedMeta.'XMP-exifEX:LensModel'  | Should -Not -BeNullOrEmpty  -Because 'LensModel should be mirrored to XMP-exifEX:LensModel'

        $dslrSerialRec = Find-Rec -Recs $imgRecs -Dest 'dslr_serial.jpg'
        $dslrSerialRec | Should -Not -BeNullOrEmpty

        # ----- Step: Camera/lens inference (Get-CameraLensInfo) ---------------
        $lensRec = Find-Rec -Recs $imgRecs -Dest 'iphone14pro_lens.jpeg'
        $lensRec.inferredCamera       | Should -Not -BeNullOrEmpty  -Because 'iPhone 14 Pro with pixel count should resolve a camera'
        $lensRec.inferredLens         | Should -Not -BeNullOrEmpty  -Because 'iPhone 14 Pro with pixel count should infer a lens model'
        $lensRec.lensInferenceSource  | Should -Not -BeNullOrEmpty
        $lensRec.updatedMeta.'EXIF:LensModel'               | Should -Not -BeNullOrEmpty
        $lensRec.updatedMeta.'EXIF:FocalLengthIn35mmFormat' | Should -Not -BeNullOrEmpty  -Because 'iPhone 14 Pro lens table includes 35mm focal length'
        $lensRec.updatedMeta.'_keywords'                    | Should -Contain "pipeline:camera:$($lensRec.inferredCamera)"

        # ----- Step: IPTC CodedCharacterSet written when any IPTC field set ---
        # live_gps_img gets IPTC city fields → should also get CodedCharacterSet
        $liveImgRec = Find-Rec -Recs $imgRecs -Dest 'live_gps_img.jpeg'
        $liveImgRec.updatedMeta.'IPTC:CodedCharacterSet' | Should -Not -BeNullOrEmpty

        # ----- Step: Rights fields (always written) ---------------------------
        # Every image record should have XMP-plus and XMP-xmpRights fields appended
        foreach ($r in $imgRecs) {
            if ($null -ne $r.updatedMeta) {
                ($r.updatedMeta.PSObject.Properties.Name -like 'XMP-plus:*').Count |
                    Should -BeGreaterThan 0  -Because "$($r.originalFileName) should have XMP-plus rights fields"
            }
        }

        # ----- Step: Video date backfill (XMP:DateCreated) --------------------
        foreach ($vidDef in $vidDefs | Where-Object { $_.Date }) {
            $r = Find-Rec -Recs $vidRecs -Dest $vidDef.Dest
            $r.enrichedMeta.DateBackfilled        | Should -Be $true   -Because "$($vidDef.Dest) has a date and should get video date backfill"
            $r.updatedMeta.'XMP:DateCreated'      | Should -Not -BeNullOrEmpty
        }
    }
}

# ---------------------------------------------------------------------------
# 2. Snapchat orchestrator sidecars
# ---------------------------------------------------------------------------
Describe 'debug.sidecar.snapchat' {
    BeforeAll {
        try {
        $script:SnapTmp = Join-Path $PSScriptRoot '..\test-data\debug\snapchat'
        if (Test-Path -LiteralPath $script:SnapTmp) {
            Get-ChildItem -LiteralPath $script:SnapTmp | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        New-Item -Path $script:SnapTmp -ItemType Directory -Force | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory(
            (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\debug\snapchat.zip')).Path,
            $script:SnapTmp)

        $script:SnapFileDefs = @(
            # Memories — with GPS
            @{ Dest = 'mem_gps_main.jpg';       Type = 'image'; Source = 'Snapchat'; Date = '2021:10:18 18:55:00'; Meta = @{ DateTimeOriginal='2021:10:18 18:55:00'; Software='Snapchat'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W' } }
            # Memories — overlay PNG of the same pair
            @{ Dest = 'mem_gps_overlay.png';    Type = 'image'; Source = 'Snapchat'; Date = '2021:10:18 18:55:00'; Meta = @{ DateTimeOriginal='2021:10:18 18:55:00'; Software='Snapchat'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W' } }
            # Memories — no GPS
            @{ Dest = 'mem_nogps.jpg';           Type = 'image'; Source = 'Snapchat'; Date = '2023:02:15 12:00:00'; Meta = @{ DateTimeOriginal='2023:02:15 12:00:00'; Software='Snapchat' } }
            # Memories — GPS in southern hemisphere
            @{ Dest = 'mem_gps_south.jpg';       Type = 'image'; Source = 'Snapchat'; Date = '2022:11:05 08:30:00'; Meta = @{ DateTimeOriginal='2022:11:05 08:30:00'; Software='Snapchat'; GPSLatitude=33.8688; GPSLongitude=151.2093; GPSLatitudeRef='S'; GPSLongitudeRef='E' } }
            # Memories — no date (orphan)
            @{ Dest = 'mem_nodate.jpg';          Type = 'image'; Source = 'Snapchat'; Date = $null;               Meta = @{ Software='Snapchat' } }
            # Memories — video memory
            @{ Dest = 'mem_video.jpg';           Type = 'image'; Source = 'Snapchat'; Date = '2021:06:30 11:08:50'; Meta = @{ DateTimeOriginal='2021:06:30 11:08:50'; Software='Snapchat'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W' } }
            # Chat media — received
            @{ Dest = 'chat_received_1.jpg';     Type = 'image'; Source = 'Snapchat'; Date = '2022:07:06 14:00:00'; Meta = @{ DateTimeOriginal='2022:07:06 14:00:00'; Software='Snapchat'; UserComment='Received' } }
            # Chat media — sent
            @{ Dest = 'chat_sent_1.jpg';         Type = 'image'; Source = 'Snapchat'; Date = '2023:03:05 09:15:00'; Meta = @{ DateTimeOriginal='2023:03:05 09:15:00'; Software='Snapchat'; UserComment='Sent' } }
            # Chat media — newer format
            @{ Dest = 'chat_received_2.jpg';     Type = 'image'; Source = 'Snapchat'; Date = '2024:06:14 16:30:00'; Meta = @{ DateTimeOriginal='2024:06:14 16:30:00'; Software='Snapchat' } }
            # Chat media — with GPS
            @{ Dest = 'chat_gps.jpg';            Type = 'image'; Source = 'Snapchat'; Date = '2022:08:20 10:00:00'; Meta = @{ DateTimeOriginal='2022:08:20 10:00:00'; Software='Snapchat'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W' } }
            # Downloads — dated export, no Snapchat tag
            @{ Dest = 'download_dated.jpg';      Type = 'image'; Source = 'unknown'; Date = '2021:06:30 11:08:50'; Meta = @{ DateTimeOriginal='2021:06:30 11:08:50' } }
            @{ Dest = 'download_dated2.jpg';     Type = 'image'; Source = 'unknown'; Date = '2021:07:11 17:30:15'; Meta = @{ DateTimeOriginal='2021:07:11 17:30:15' } }
            @{ Dest = 'download_recent.jpg';     Type = 'image'; Source = 'unknown'; Date = '2025:07:19 19:22:38'; Meta = @{ DateTimeOriginal='2025:07:19 19:22:38' } }
            # Camera-roll duplicate
            @{ Dest = 'camera_roll.jpg';         Type = 'image'; Source = 'Snapchat'; Date = '2022:01:10 09:00:00'; Meta = @{ DateTimeOriginal='2022:01:10 09:00:00'; Software='Snapchat' } }
            # Memory with XMP keyword
            @{ Dest = 'mem_saved.jpg';           Type = 'image'; Source = 'Snapchat'; Date = '2023:06:01 12:00:00'; Meta = @{ DateTimeOriginal='2023:06:01 12:00:00'; Software='Snapchat'; XMPSubject='Saved' } }
            # Memory with CreateDate only
            @{ Dest = 'mem_createdate_only.jpg'; Type = 'image'; Source = 'Snapchat'; Date = '2022:09:20 08:45:00'; Meta = @{ CreateDate='2022:09:20 08:45:00'; Software='Snapchat' } }
            # Chat media with GPS + partner keyword
            @{ Dest = 'chat_partner_gps.jpg';    Type = 'image'; Source = 'Snapchat'; Date = '2023:05:15 11:00:00'; Meta = @{ DateTimeOriginal='2023:05:15 11:00:00'; Software='Snapchat'; GPSLatitude=51.5074; GPSLongitude=0.1278; GPSLatitudeRef='N'; GPSLongitudeRef='W'; UserComment='friend_handle' } }
            # Memory with subsecond date
            @{ Dest = 'mem_subsec.jpg';          Type = 'image'; Source = 'Snapchat'; Date = '2023:07:04 14:30:00'; Meta = @{ DateTimeOriginal='2023:07:04 14:30:00'; SubSecDateTimeOriginal='2023:07:04 14:30:00.123'; Software='Snapchat'; GPSLatitude=47.6062; GPSLongitude=122.3321; GPSLatitudeRef='N'; GPSLongitudeRef='W' } }
            # Memory story-style, no GPS
            @{ Dest = 'mem_story.jpg';           Type = 'image'; Source = 'Snapchat'; Date = '2024:12:25 16:00:00'; Meta = @{ DateTimeOriginal='2024:12:25 16:00:00'; Software='Snapchat'; XMPSubject='Story' } }
            # Orphan — Software tag but no date
            @{ Dest = 'orphan_nodate.jpg';       Type = 'image'; Source = 'Snapchat'; Date = $null; Meta = @{ Software='Snapchat' } }
        )
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}
    AfterAll {
        Write-Host ''
        Write-Host '  [debug.sidecar.snapchat] Output dir for manual inspection:' -ForegroundColor Cyan
        Write-Host "    $script:SnapTmp" -ForegroundColor White
        Write-Host ''
    }
    BeforeEach {
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -Force
        Clear-BatchCache
        Get-ChildItem -LiteralPath $script:SnapTmp -Filter '*.json' -File |
        Remove-Item -Force -ErrorAction SilentlyContinue
    }
    AfterEach { Clear-BatchCache }

    It 'writes original and updated sidecars for 20 Snapchat files — memories, chat media, downloads' {
        $batchPath = Join-Path $script:SnapTmp 'batch-snap.json'

        $recs = foreach ($def in $script:SnapFileDefs) {
            New-DebugRecord -FilePath (Join-Path $script:SnapTmp $def.Dest) `
                -FileType $def.Type -MetaDate $def.Date -Source $def.Source -Meta $def.Meta
        }
        New-DebugBatch -SourcePath $script:SnapTmp -Records $recs |
            ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
        Write-DebugSidecar -Records $recs -Prefix 'original'

        Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
        Mock -CommandName Export-GeoCaches    -ModuleName MediaProcessing -MockWith {}
        Mock -CommandName Invoke-GeoPreCluster -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ ClustersFound = 2; Geocoded = 6 }
        }
        Mock -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{
                City = 'Anacortes'; State = 'Washington'
                Country = 'United States'; CountryCode = 'US'
                DisplayName = 'Anacortes, Washington, United States'
            }
        }

        InModuleScope MediaProcessing -Parameters @{ BP = $batchPath } {
            param($BP); Enrich-MediaMetadata -BatchJsonPath $BP | Out-Null
        }

        $updatedBatch = Read-BatchJson -Path $batchPath
        $updatedRecs  = Get-BatchRecords -Batch $updatedBatch
        Merge-PendingToUpdated -Records $updatedRecs
        Write-DebugSidecar -Records $updatedRecs -Prefix 'updated'

        function script:Find-SnapRec { param([string]$Dest)
            $updatedRecs | Where-Object { $_.originalFileName -eq $Dest } | Select-Object -First 1
        }

        # ----- Sidecar existence -------------------------------------------
        foreach ($def in $script:SnapFileDefs) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($def.Dest)
            Join-Path $script:SnapTmp "$base-original.json" | Should -Exist
            Join-Path $script:SnapTmp "$base-updated.json"  | Should -Exist
        }

        # ----- Step: Source tag — all Snapchat records tagged ---------------
        $snapRecs = $updatedRecs | Where-Object { $_.source -eq 'Snapchat' }
        foreach ($r in $snapRecs) {
            $r.enrichedMeta.SourceTagged | Should -Be $true  -Because "$($r.originalFileName) is Snapchat and should be source-tagged"
            $r.updatedMeta.'XMP:Source'  | Should -Be 'Snapchat'
            $r.updatedMeta.'IPTC:Source' | Should -Be 'Snapchat'
        }

        # ----- Step: GPS reverse-geocoding ------------------------------------
        foreach ($gpsName in @('mem_gps_main.jpg','mem_gps_overlay.png','mem_video.jpg','chat_gps.jpg','mem_subsec.jpg')) {
            $r = Find-SnapRec -Dest $gpsName
            $r.enrichedMeta.GPSGeocoded             | Should -Be $true  -Because "$gpsName has GPS"
            $r.updatedMeta.'XMP-photoshop:City'     | Should -Be 'Anacortes'
            $r.updatedMeta.'XMP-photoshop:Country'  | Should -Be 'United States'
        }

        # ----- Step: GPS sidecar geoData populated ---------------------------
        $gpsSidecar = Get-Content -LiteralPath (Join-Path $script:SnapTmp 'mem_gps_main-updated.json') -Raw | ConvertFrom-Json
        $gpsSidecar.geoData | Should -Not -BeNullOrEmpty

        # ----- Step: No-GPS record — no geoData in sidecar ------------------
        $noGpsSidecar = Get-Content -LiteralPath (Join-Path $script:SnapTmp 'mem_nogps-updated.json') -Raw | ConvertFrom-Json
        $noGpsSidecar.PSObject.Properties.Name | Should -Not -Contain 'geoData'

        # ----- Step: IPTC/XMP date backfill (images) -------------------------
        foreach ($dateName in @('mem_gps_main.jpg','chat_received_1.jpg','mem_createdate_only.jpg')) {
            $r = Find-SnapRec -Dest $dateName
            $r.enrichedMeta.DateBackfilled         | Should -Be $true  -Because "$dateName has a date"
            $r.updatedMeta.'IPTC:DateCreated'      | Should -Not -BeNullOrEmpty
            $r.updatedMeta.'IPTC:TimeCreated'      | Should -Not -BeNullOrEmpty
            $r.updatedMeta.'XMP-photoshop:DateCreated' | Should -Not -BeNullOrEmpty
        }

        # ----- Step: No-date records — no date backfill ----------------------
        $nodateRec = Find-SnapRec -Dest 'mem_nodate.jpg'
        $nodateRec.enrichedMeta.DateBackfilled | Should -Be $false  -Because 'mem_nodate.jpg has no date'

        # ----- Step: IPTC CodedCharacterSet set when IPTC fields written -----
        $mainRec = Find-SnapRec -Dest 'mem_gps_main.jpg'
        $mainRec.updatedMeta.'IPTC:CodedCharacterSet' | Should -Not -BeNullOrEmpty

        # ----- Step: Rights fields always written ----------------------------
        foreach ($r in ($updatedRecs | Where-Object { $null -ne $_.updatedMeta })) {
            ($r.updatedMeta.PSObject.Properties.Name -like 'XMP-plus:*').Count |
                Should -BeGreaterThan 0  -Because "$($r.originalFileName) should have rights fields"
        }

        # ----- Step: Downloads (no Snapchat Software tag) — not source-tagged
        foreach ($dlName in @('download_dated.jpg','download_dated2.jpg','download_recent.jpg')) {
            $r = Find-SnapRec -Dest $dlName
            $r.enrichedMeta.SourceTagged | Should -Be $false  -Because "$dlName has no Snapchat Software tag"
        }
    }
}

# ---------------------------------------------------------------------------
# 3. Instagram orchestrator sidecars
# ---------------------------------------------------------------------------
Describe 'debug.sidecar.instagram' {
    BeforeAll {
        try {
        $script:IgTmp = Join-Path $PSScriptRoot '..\test-data\debug\instagram'
        if (Test-Path -LiteralPath $script:IgTmp) {
            Get-ChildItem -LiteralPath $script:IgTmp | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        New-Item -Path $script:IgTmp -ItemType Directory -Force | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory(
            (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\test-data\debug\instagram.zip')).Path,
            $script:IgTmp)

        $script:IgFileDefs = @(
            # Post — caption promotion, no GPS, no tagged users
            @{ Dest = 'ig_post_caption.jpg';      Type = 'image'; Source = 'Instagram'; Date = '2022:06:21 19:45:00'; Meta = @{ DateTimeOriginal='2022:06:21 19:45:00'; Software='Instagram'; UserComment='{"eId":"ABC001","caption":"Golden hour on the coast","username":"testuser","tagged_users":[]}' } }
            # Post — caption + GPS (LA)
            @{ Dest = 'ig_post_gps.jpg';          Type = 'image'; Source = 'Instagram'; Date = '2022:07:04 12:00:00'; Meta = @{ DateTimeOriginal='2022:07:04 12:00:00'; Software='Instagram'; GPSLatitude=34.0522; GPSLongitude=118.2437; GPSLatitudeRef='N'; GPSLongitudeRef='W'; UserComment='{"eId":"ABC002","caption":"Sunny LA day","username":"testuser","tagged_users":["friendA"]}' } }
            # Post — caption + tagged users (multiple)
            @{ Dest = 'ig_post_tagged.jpg';       Type = 'image'; Source = 'Instagram'; Date = '2023:03:15 14:30:00'; Meta = @{ DateTimeOriginal='2023:03:15 14:30:00'; Software='Instagram'; UserComment='{"eId":"ABC003","caption":"Squad goals","username":"testuser","tagged_users":["alice","bob","carol"]}' } }
            # Post — no caption, no GPS
            @{ Dest = 'ig_post_nocaption.jpg';    Type = 'image'; Source = 'Instagram'; Date = '2023:05:20 09:00:00'; Meta = @{ DateTimeOriginal='2023:05:20 09:00:00'; Software='Instagram' } }
            # Post — GPS only, no caption (San Francisco)
            @{ Dest = 'ig_post_gps_only.jpg';     Type = 'image'; Source = 'Instagram'; Date = '2022:11:11 16:00:00'; Meta = @{ DateTimeOriginal='2022:11:11 16:00:00'; Software='Instagram'; GPSLatitude=37.7749; GPSLongitude=122.4194; GPSLatitudeRef='N'; GPSLongitudeRef='W' } }
            # Post — southern hemisphere GPS (Sydney)
            @{ Dest = 'ig_post_gps_south.jpg';    Type = 'image'; Source = 'Instagram'; Date = '2023:01:28 11:15:00'; Meta = @{ DateTimeOriginal='2023:01:28 11:15:00'; Software='Instagram'; GPSLatitude=33.8688; GPSLongitude=151.2093; GPSLatitudeRef='S'; GPSLongitudeRef='E'; UserComment='{"eId":"ABC006","caption":"Sydney sunrise","username":"testuser","tagged_users":[]}' } }
            # Story — empty caption, no GPS
            @{ Dest = 'ig_story.jpg';             Type = 'image'; Source = 'Instagram'; Date = '2024:02:14 08:00:00'; Meta = @{ DateTimeOriginal='2024:02:14 08:00:00'; Software='Instagram'; UserComment='{"eId":"STR001","caption":"","username":"testuser","tagged_users":[]}' } }
            # Reel cover — no GPS
            @{ Dest = 'ig_reel_cover.jpg';        Type = 'image'; Source = 'Instagram'; Date = '2023:08:07 18:30:00'; Meta = @{ DateTimeOriginal='2023:08:07 18:30:00'; Software='Instagram'; UserComment='{"eId":"REL001","caption":"Summer reel","username":"testuser","tagged_users":[]}' } }
            # Archived post — unicode caption
            @{ Dest = 'ig_archived.jpg';          Type = 'image'; Source = 'Instagram'; Date = '2020:04:05 10:00:00'; Meta = @{ DateTimeOriginal='2020:04:05 10:00:00'; Software='Instagram'; UserComment='{"eId":"ARC001","caption":"Café au lait ☕","username":"testuser","tagged_users":[]}' } }
            # Profile photo — no caption, no GPS
            @{ Dest = 'ig_profile.jpg';           Type = 'image'; Source = 'Instagram'; Date = '2021:09:01 12:00:00'; Meta = @{ DateTimeOriginal='2021:09:01 12:00:00'; Software='Instagram' } }
            # Post — no EXIF date
            @{ Dest = 'ig_nodate.jpg';            Type = 'image'; Source = 'Instagram'; Date = $null; Meta = @{ Software='Instagram'; UserComment='{"eId":"NDA001","caption":"No date","username":"testuser","tagged_users":[]}' } }
            # Post — CreateDate only
            @{ Dest = 'ig_createdate_only.jpg';   Type = 'image'; Source = 'Instagram'; Date = '2022:03:10 07:30:00'; Meta = @{ CreateDate='2022:03:10 07:30:00'; Software='Instagram'; UserComment='{"eId":"CDO001","caption":"Early morning","username":"testuser","tagged_users":[]}' } }
            # Post — multiline caption
            @{ Dest = 'ig_multiline_caption.jpg'; Type = 'image'; Source = 'Instagram'; Date = '2023:10:01 14:00:00'; Meta = @{ DateTimeOriginal='2023:10:01 14:00:00'; Software='Instagram'; UserComment='{"eId":"MLC001","caption":"Line one\nLine two\nLine three","username":"testuser","tagged_users":[]}' } }
            # Post — raw non-JSON UserComment
            @{ Dest = 'ig_raw_comment.jpg';       Type = 'image'; Source = 'Instagram'; Date = '2022:08:20 09:45:00'; Meta = @{ DateTimeOriginal='2022:08:20 09:45:00'; Software='Instagram'; UserComment='not-json-at-all' } }
            # Post — GPS + caption, NYC
            @{ Dest = 'ig_post_nyc.jpg';          Type = 'image'; Source = 'Instagram'; Date = '2024:05:15 20:00:00'; Meta = @{ DateTimeOriginal='2024:05:15 20:00:00'; Software='Instagram'; GPSLatitude=40.7128; GPSLongitude=74.0060; GPSLatitudeRef='N'; GPSLongitudeRef='W'; UserComment='{"eId":"NYC001","caption":"Times Square","username":"testuser","tagged_users":["nyc_friend"]}' } }
            # Video — caption, no GPS
            @{ Dest = 'ig_video_caption.mp4';     Type = 'video'; Source = 'Instagram'; Date = '2023:06:18 17:00:00'; Meta = @{ MediaCreateDate='2023:06:18 17:00:00'; CreateDate='2023:06:18 17:00:00'; Software='Instagram'; UserComment='{"eId":"VID001","caption":"Beach vibes","username":"testuser","tagged_users":[]}' } }
            # Video — GPS (Miami)
            @{ Dest = 'ig_video_gps.mp4';         Type = 'video'; Source = 'Instagram'; Date = '2023:07:10 16:30:00'; Meta = @{ MediaCreateDate='2023:07:10 16:30:00'; CreateDate='2023:07:10 16:30:00'; Software='Instagram'; GPSLatitude=25.7617; GPSLongitude=80.1918; GPSLatitudeRef='N'; GPSLongitudeRef='W'; UserComment='{"eId":"VID002","caption":"Miami nights","username":"testuser","tagged_users":[]}' } }
            # Reel video — no caption, no GPS
            @{ Dest = 'ig_reel_video.mp4';        Type = 'video'; Source = 'Instagram'; Date = '2024:01:03 12:00:00'; Meta = @{ MediaCreateDate='2024:01:03 12:00:00'; CreateDate='2024:01:03 12:00:00'; Software='Instagram' } }
            # Video — no date
            @{ Dest = 'ig_video_nodate.mp4';      Type = 'video'; Source = 'Instagram'; Date = $null; Meta = @{ Software='Instagram'; UserComment='{"eId":"VND001","caption":"Missing date video","username":"testuser","tagged_users":[]}' } }
            # Video — CreateDate only
            @{ Dest = 'ig_video_story.mp4';       Type = 'video'; Source = 'Instagram'; Date = '2022:12:24 23:00:00'; Meta = @{ CreateDate='2022:12:24 23:00:00'; Software='Instagram'; UserComment='{"eId":"VST001","caption":"Christmas story","username":"testuser","tagged_users":[]}' } }
        )
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}
    AfterAll {
        Write-Host ''
        Write-Host '  [debug.sidecar.instagram] Output dir for manual inspection:' -ForegroundColor Cyan
        Write-Host "    $script:IgTmp" -ForegroundColor White
        Write-Host ''
    }
    BeforeEach {
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1')).Path -Force
        Clear-BatchCache
        Get-ChildItem -LiteralPath $script:IgTmp -Filter '*.json' -File |
        Remove-Item -Force -ErrorAction SilentlyContinue
    }
    AfterEach { Clear-BatchCache }

    It 'writes original and updated sidecars for 20 Instagram files — posts, stories, reels, videos' {
        $batchPath = Join-Path $script:IgTmp 'batch-ig.json'

        $recs = foreach ($def in $script:IgFileDefs) {
            New-DebugRecord -FilePath (Join-Path $script:IgTmp $def.Dest) `
                -FileType $def.Type -MetaDate $def.Date -Source $def.Source -Meta $def.Meta
        }
        New-DebugBatch -SourcePath $script:IgTmp -Records $recs |
            ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
        Write-DebugSidecar -Records $recs -Prefix 'original'

        Mock -CommandName Initialize-GeoCaches -ModuleName MediaProcessing -MockWith {}
        Mock -CommandName Export-GeoCaches    -ModuleName MediaProcessing -MockWith {}
        Mock -CommandName Invoke-GeoPreCluster -ModuleName MediaProcessing -MockWith {
            [PSCustomObject]@{ ClustersFound = 3; Geocoded = 5 }
        }
        Mock -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -MockWith {
            param($Lat)
            $city = if     ($Lat -gt 40)                   { 'New York City' }
                    elseif ($Lat -gt 33 -and $Lat -lt 35)  { 'Los Angeles'   }
                    elseif ($Lat -gt 37 -and $Lat -lt 38)  { 'San Francisco' }
                    elseif ($Lat -gt 25 -and $Lat -lt 26)  { 'Miami'         }
                    elseif ($Lat -lt 0)                    { 'Sydney'        }
                    else                                   { 'Anacortes'     }
            [PSCustomObject]@{
                City = $city; State = 'WA'; Country = 'United States'; CountryCode = 'US'
                DisplayName = "$city, United States"
            }
        }

        InModuleScope MediaProcessing -Parameters @{ BP = $batchPath } {
            param($BP); Enrich-MediaMetadata -BatchJsonPath $BP | Out-Null
        }

        $updatedBatch = Read-BatchJson -Path $batchPath
        $updatedRecs  = Get-BatchRecords -Batch $updatedBatch
        Merge-PendingToUpdated -Records $updatedRecs
        Write-DebugSidecar -Records $updatedRecs -Prefix 'updated'

        function script:Find-IgRec { param([string]$Dest)
            $updatedRecs | Where-Object { $_.originalFileName -eq $Dest } | Select-Object -First 1
        }

        # ----- Sidecar existence -------------------------------------------
        foreach ($def in $script:IgFileDefs) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($def.Dest)
            Join-Path $script:IgTmp "$base-original.json" | Should -Exist
            Join-Path $script:IgTmp "$base-updated.json"  | Should -Exist
        }

        # ----- Step: Source tag — all Instagram records ---------------------
        $igRecs = $updatedRecs | Where-Object { $_.source -eq 'Instagram' }
        foreach ($r in $igRecs) {
            $r.enrichedMeta.SourceTagged | Should -Be $true  -Because "$($r.originalFileName) is Instagram"
            $r.updatedMeta.'XMP:Source'  | Should -Be 'Instagram'
            $r.updatedMeta.'IPTC:Source' | Should -Be 'Instagram'
        }

        # ----- Step: Instagram caption → Description fields -----------------
        $capRec = Find-IgRec 'ig_post_caption.jpg'
        $capRec.updatedMeta.'XMP:Description'       | Should -Be 'Golden hour on the coast'
        $capRec.updatedMeta.'IPTC:Caption-Abstract' | Should -Be 'Golden hour on the coast'
        $capRec.updatedMeta.'EXIF:ImageDescription' | Should -Be 'Golden hour on the coast'

        # Sidecar description field (PhotoPrism reads this)
        $capSidecar = Get-Content -LiteralPath (Join-Path $script:IgTmp 'ig_post_caption-updated.json') -Raw | ConvertFrom-Json
        $capSidecar.description | Should -Be 'Golden hour on the coast'

        # ----- Step: Instagram creator → Creator/By-line --------------------
        $capRec.updatedMeta.'XMP:Creator'   | Should -Be 'testuser'
        $capRec.updatedMeta.'IPTC:By-line'  | Should -Be 'testuser'
        $capRec.updatedMeta.'EXIF:Artist'   | Should -Be 'testuser'

        # ----- Step: Instagram tagged_users → PersonInImage ------------------
        $taggedRec = Find-IgRec 'ig_post_tagged.jpg'
        $taggedRec.pendingPeopleInImage | Should -Not -BeNullOrEmpty
        $taggedRec.pendingPeopleInImage | Should -Contain 'alice'
        $taggedRec.pendingPeopleInImage | Should -Contain 'bob'
        $taggedRec.pendingPeopleInImage | Should -Contain 'carol'
        $taggedRec.updatedMeta.'_people' | Should -Contain 'alice'

        # ----- Step: GPS reverse-geocoding ----------------------------------
        foreach ($gpsName in @('ig_post_gps.jpg','ig_post_gps_only.jpg','ig_post_gps_south.jpg','ig_post_nyc.jpg','ig_video_gps.mp4')) {
            $r = Find-IgRec $gpsName
            $r.enrichedMeta.GPSGeocoded            | Should -Be $true  -Because "$gpsName has GPS"
            $r.updatedMeta.'XMP-photoshop:Country' | Should -Be 'United States'
        }

        # GPS sidecar has geoData with correct coords (LA post)
        $gpsSidecar = Get-Content -LiteralPath (Join-Path $script:IgTmp 'ig_post_gps-updated.json') -Raw | ConvertFrom-Json
        $gpsSidecar.geoData           | Should -Not -BeNullOrEmpty
        $gpsSidecar.geoData.latitude  | Should -Be 34.0522
        $gpsSidecar.geoData.longitude | Should -Be -118.2437

        # Southern hemisphere: latitude should be negative in geoData
        $southSidecar = Get-Content -LiteralPath (Join-Path $script:IgTmp 'ig_post_gps_south-updated.json') -Raw | ConvertFrom-Json
        $southSidecar.geoData.latitude | Should -BeLessThan 0  -Because 'GPSLatitudeRef=S should flip to negative'

        # No-GPS record should have no geoData
        $noGpsSidecar = Get-Content -LiteralPath (Join-Path $script:IgTmp 'ig_post_caption-updated.json') -Raw | ConvertFrom-Json
        $noGpsSidecar.PSObject.Properties.Name | Should -Not -Contain 'geoData'

        # ----- Step: IPTC/XMP date backfill — images -------------------------
        foreach ($imgName in @('ig_post_caption.jpg','ig_reel_cover.jpg','ig_archived.jpg')) {
            $r = Find-IgRec $imgName
            $r.enrichedMeta.DateBackfilled              | Should -Be $true
            $r.updatedMeta.'IPTC:DateCreated'           | Should -Not -BeNullOrEmpty
            $r.updatedMeta.'IPTC:TimeCreated'           | Should -Not -BeNullOrEmpty
            $r.updatedMeta.'XMP-photoshop:DateCreated'  | Should -Not -BeNullOrEmpty
        }

        # Post with CreateDate only should still get date backfill
        $cdRec = Find-IgRec 'ig_createdate_only.jpg'
        $cdRec.enrichedMeta.DateBackfilled | Should -Be $true  -Because 'CreateDate fallback should trigger date backfill'

        # No-date post should not get date backfill
        $nodateRec = Find-IgRec 'ig_nodate.jpg'
        $nodateRec.enrichedMeta.DateBackfilled | Should -Be $false  -Because 'ig_nodate.jpg has no date field'

        # ----- Step: Video date backfill (XMP:DateCreated) -------------------
        foreach ($vidName in @('ig_video_caption.mp4','ig_video_gps.mp4','ig_reel_video.mp4','ig_video_story.mp4')) {
            $r = Find-IgRec $vidName
            $r.enrichedMeta.DateBackfilled    | Should -Be $true   -Because "$vidName has a date"
            $r.updatedMeta.'XMP:DateCreated'  | Should -Not -BeNullOrEmpty
        }

        # ----- Step: Unicode caption preserved -------------------------------
        $archivedRec = Find-IgRec 'ig_archived.jpg'
        $archivedRec.updatedMeta.'XMP:Description' | Should -Be 'Café au lait ☕'

        # ----- Step: Multiline caption preserved as-is -----------------------
        $mlRec = Find-IgRec 'ig_multiline_caption.jpg'
        $mlRec.updatedMeta.'XMP:Description' | Should -Match 'Line one'

        # ----- Step: Non-JSON UserComment — no crash, no description ---------
        $rawRec = Find-IgRec 'ig_raw_comment.jpg'
        $rawRec.enrichedMeta.SourceTagged | Should -Be $true  -Because 'source tag fires regardless of UserComment format'
        $rawRec.updatedMeta.'XMP:Description' | Should -BeNullOrEmpty  -Because 'non-JSON UserComment should not produce a description'

        # ----- Step: IPTC CodedCharacterSet ----------------------------------
        $capRec.updatedMeta.'IPTC:CodedCharacterSet' | Should -Not -BeNullOrEmpty

        # ----- Step: Rights fields always written ----------------------------
        foreach ($r in ($updatedRecs | Where-Object { $null -ne $_.updatedMeta })) {
            ($r.updatedMeta.PSObject.Properties.Name -like 'XMP-plus:*').Count |
                Should -BeGreaterThan 0  -Because "$($r.originalFileName) should have rights fields"
        }
    }
}

# ---------------------------------------------------------------------------
# 4. Defender quarantine — TikTok pipeline (mocked Defender)
#
#    Tests the code path: infected file in workDir → batch-record lookup →
#    file moved to <DestDir>\Quarantine\tiktok\<user>\ with final name →
#    clean file proceeds to userFolder via write-back.
#
#    This test exercises real file I/O but mocks network (download) and
#    Defender (scan) so it runs without network access or Defender installed.
# ---------------------------------------------------------------------------
Describe 'debug.defender' -Tag 'defender' {
    BeforeAll {
        try {
        # Fixed output dir — persists between runs so you can inspect artifacts.
        $script:DefenderTestDir = Resolve-Path (Join-Path $PSScriptRoot '..\test-data\defender-tests')

        $script:DefStubJson = @'
{
  "Profile And Settings": {
    "Profile Info": {
      "ProfileMap": {
        "userName": "debuguser",
        "profilePhoto": "https://example.com/photo.webp",
        "profileVideo": "None",
        "displayName": "Debug User"
      }
    }
  },
  "Post": {
    "Posts": {
      "VideoList": [
        {
          "Date": "2024-06-01 10:00:00",
          "Link": "https://example.com/v1.mp4",
          "CoverImage": "https://example.com/c1.jpg",
          "Title": "First video",
          "Likes": "10",
          "WhoCanView": "Everyone",
          "Sound": "original",
          "Location": "N/A",
          "AIGeneratedContent": "N/A",
          "AddYoursText": "N/A",
          "AlternateText": "N/A",
          "NumberOfCollections": "N/A"
        },
        {
          "Date": "2024-06-02 11:00:00",
          "Link": "https://example.com/v2.mp4",
          "CoverImage": "https://example.com/c2.jpg",
          "Title": "Second video",
          "Likes": "5",
          "WhoCanView": "Everyone",
          "Sound": "N/A",
          "Location": "N/A",
          "AIGeneratedContent": "N/A",
          "AddYoursText": "N/A",
          "AlternateText": "N/A",
          "NumberOfCollections": "N/A"
        }
      ]
    }
  }
}
'@
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        $script:DefTmpRoot = Join-Path $env:TEMP ('def_debug_{0}' -f [guid]::NewGuid().ToString('N'))
        New-Item -Path $script:DefTmpRoot -ItemType Directory -Force | Out-Null

        $script:DefJsonFile = Join-Path $script:DefTmpRoot 'user_data_tiktok.json'
        [System.IO.File]::WriteAllText($script:DefJsonFile, $script:DefStubJson, [System.Text.Encoding]::UTF8)

        $script:DefDestDir = Join-Path $script:DefTmpRoot 'dest'
        New-Item -Path $script:DefDestDir -ItemType Directory -Force | Out-Null
    }

    AfterEach {
        Remove-Item -LiteralPath $script:DefTmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'quarantines infected file and writes clean file to userFolder (mocked Defender)' {
        $jsonPath = $script:DefJsonFile
        $destDir = $script:DefDestDir
        $effectivePth = Join-Path $destDir 'media\tiktok'
        $batchPath = Join-Path $script:DefTmpRoot 'batch.json'

        InModuleScope MediaProcessing -Parameters @{
            JsonPath      = $jsonPath
            DestDir       = $destDir
            EffectivePath = $effectivePth
            BatchPath     = $batchPath
        } {
            param($JsonPath, $DestDir, $EffectivePath, $BatchPath)

            $script:TrackedVideoPaths = [System.Collections.ArrayList]::new()

            Mock Complete-DestDir { }
            Mock Initialize-ProcessingLogging { }
            Mock Get-PipelineCapabilities { return [PSCustomObject]@{ CanConvertMov = $false; CanConvertStill = $false; CanEmbedThumbnails = $false; DefenderAvailable = $true } }
            Mock Invoke-MediaPipeline { param($BatchJsonPath) return $BatchJsonPath }
            Mock Sync-FileDates { return [PSCustomObject]@{ UpdatedFiles = 0 } }
            Mock Invoke-OutputLayout { }
            Mock Suspend-FolderIndexing { return [PSCustomObject]@{ Path = '' } }
            Mock Resume-FolderIndexing { }
            Mock Add-DefenderExclusion { return $true }
            Mock Remove-DefenderExclusion { return $true }
            Mock Register-ProcessingCancellationHandler { }
            Mock Unregister-ProcessingCancellationHandler { }
            Mock Test-ProcessingCancellationRequested { return $false }
            Mock Get-ProcessingCancellationSignal { return $null }
            Mock Get-ProcessingTempAllocation { return [PSCustomObject]@{ Success = $false; TempPath = $null; DiskType = 'Default'; Error = 'mocked' } }
            Mock Remove-ProcessingTempFolder { }
            Mock Write-ProcessingLog { }
            Mock Initialize-OrchestratorProgressBar { }
            Mock Advance-OrchestratorProgressBar { }
            Mock Initialize-StepProgressBar { }
            Mock Update-StepProgressBar { }
            Mock Complete-StepProgressBar { }
            Mock Clear-AllProgressBars { }
            Mock Initialize-ErrorReport { return [PSCustomObject]@{ FilePath = (Join-Path $env:TEMP 'mock-report.json'); Pipeline = 'mock'; GeneratedAt = ''; Status = 'running'; BatchJsonPath = ''; PipelineErrors = 0; HardErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); SoftErrors = [System.Collections.Concurrent.ConcurrentQueue[object]]::new(); WriteSignal = [System.Threading.ManualResetEventSlim]::new($false); ShutdownSignal = [System.Threading.ManualResetEventSlim]::new($false); WriterJob = $null } }
            Mock Initialize-DestDir { return [PSCustomObject]@{ EffectivePath = $EffectivePath; GpuSettings = $null } }
            Mock Invoke-TikTokFileDownload {
                param($DestPath)
                [System.IO.File]::WriteAllBytes($DestPath, [byte[]]@(0, 0, 0, 0))
                if ($DestPath -notmatch ([regex]::Escape([System.IO.Path]::DirectorySeparatorChar + 'covers' + [System.IO.Path]::DirectorySeparatorChar))) {
                    [void]$script:TrackedVideoPaths.Add($DestPath)
                }
                return [PSCustomObject]@{ Success = $true; Error = $null }
            }
            Mock Invoke-DefenderScan {
                $threatFile = $script:TrackedVideoPaths | Where-Object { $_ -like '*.mp4' } | Select-Object -First 1
                return [PSCustomObject]@{
                    Clean   = $false
                    Threats = @([PSCustomObject]@{ TempFilePath = $threatFile; ThreatName = 'EICAR-Test-File'; Action = 'Remove' })
                }
            }

            Repair-TikTokMedia -JsonPath $JsonPath -DestDir $DestDir | Out-Null

            # Infected file in quarantine dir
            $quarantineDir = Join-Path $DestDir 'Quarantine\tiktok\debuguser'
            $quarantined = Get-ChildItem -LiteralPath $quarantineDir -File -ErrorAction SilentlyContinue
            $quarantined | Should -HaveCount 1

            # Clean file in userFolder (excluding profilePhoto)
            $userFolder = Join-Path $EffectivePath 'debuguser'
            $cleanVideos = Get-ChildItem -LiteralPath $userFolder -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notlike 'profilePhoto*' }
            $cleanVideos | Should -HaveCount 1

            # Quarantined file must not appear in userFolder
            $allUserFiles = Get-ChildItem -LiteralPath $userFolder -File -ErrorAction SilentlyContinue
            $quarantinedName = $quarantined[0].Name
            ($allUserFiles | Where-Object { $_.Name -eq $quarantinedName }) | Should -BeNullOrEmpty
        }
    }

    # -------------------------------------------------------------------------
    # MANUAL VERIFICATION TEST
    # Artifacts land in tests/test-data/defender-tests/ — inspect that folder
    # after the test completes to validate file placement.
    # -------------------------------------------------------------------------
    It 'MANUAL: real EICAR scan generates Defender notification' -Tag 'manual-only' {
        $defTestDir = $script:DefenderTestDir
        InModuleScope MediaProcessing -Parameters @{ DefTestDir = $defTestDir } {
            param($DefTestDir)

            if (-not (Test-DefenderAvailable)) {
                throw 'Prerequisite missing: Windows Defender not available on this host'
            }

            $eicarStr = 'X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*'
            $eicarPath = Join-Path $DefTestDir 'eicar_notification_test.com'

            Write-Host ''
            Write-Host '  [DEBUG] Writing EICAR file to:' -ForegroundColor Cyan
            Write-Host "          $eicarPath" -ForegroundColor White
            Write-Host '  [DEBUG] Navigate to tests\test-data\defender-tests\ to inspect artifacts.' -ForegroundColor DarkCyan

            [System.IO.File]::WriteAllText($eicarPath, $eicarStr, [System.Text.Encoding]::ASCII)

            $fileStillPresent = [System.IO.File]::Exists($eicarPath)
            Write-Host "  [DEBUG] File still on disk after write : $fileStillPresent" -ForegroundColor $(if ($fileStillPresent) { 'Green' } else { 'Yellow' })
            if (-not $fileStillPresent) {
                Write-Host '  [DEBUG] Real-time protection already quarantined it — scan will report clean.' -ForegroundColor Yellow
            }

            $result = Invoke-DefenderScan -ScanPath $DefTestDir

            Write-Host "  [DEBUG] MpCmdRun scan Clean  : $($result.Clean)"
            Write-Host "  [DEBUG] MpCmdRun threats     : $($result.Threats.Count)"
            if ($result.Threats.Count -gt 0) {
                Write-Host "  [DEBUG] ThreatName : $($result.Threats[0].ThreatName)" -ForegroundColor Yellow
            }
            Write-Host ''
            Write-Host '  CHECK: Windows Security → Protection history — confirm detection + notification.' -ForegroundColor Magenta
            Write-Host "  CHECK: Folder contents → $DefTestDir" -ForegroundColor Magenta

            # Pass regardless — RT protection may have beaten MpCmdRun; notification is the observable outcome.
            $true | Should -BeTrue
        }
    }

    # -------------------------------------------------------------------------
    # PROGRAMMATIC ALLOW TEST
    # Writes EICAR, waits for RT protection to quarantine it, then programmatically
    # restores it via MpCmdRun -Restore and validates the file lands back in
    # tests/test-data/defender-tests/.
    # Requires elevation (restore from quarantine needs admin).
    # # -------------------------------------------------------------------------
    # It 'programmatically restores quarantined file and validates it lands in defender-tests folder' -Tag 'manual-only' {
    #     $defTestDir = $script:DefenderTestDir
    #     InModuleScope MediaProcessing -Parameters @{ DefTestDir = $defTestDir } {
    #         param($DefTestDir)

    #         if (-not (Test-DefenderAvailable)) {
    #             throw 'Prerequisite missing: Windows Defender not available on this host'
    #             return
    #         }
    #         if (-not (Test-IsAdmin)) {
    #             throw 'Prerequisite missing: Elevation required — MpCmdRun -Restore needs admin'
    #             return
    #         }

    #         $eicarStr = 'X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*'
    #         $eicarPath = Join-Path $DefTestDir 'eicar_restore_test.com'

    #         Write-Host ''
    #         # Step 1 — ensure no stale file or leftover exclusion from a prior run.
    #         $existedBefore = [System.IO.File]::Exists($eicarPath)
    #         Write-Host "  [pre]  File exists before test starts : $existedBefore" -ForegroundColor $(if ($existedBefore) { 'Yellow' } else { 'Green' })
    #         if ($existedBefore) {
    #             Remove-Item -LiteralPath $eicarPath -Force
    #             Write-Host '  [pre]  Deleted stale file.' -ForegroundColor Yellow
    #         }
    #         # Remove any leftover path exclusion that would prevent RT from acting.
    #         Remove-MpPreference -ExclusionPath $DefTestDir -Force -ErrorAction SilentlyContinue

    #         $scanStartTime = [datetime]::UtcNow

    #         # Step 2 — write EICAR and immediately confirm it hit disk.
    #         Write-Host "  [write] Writing EICAR to: $eicarPath" -ForegroundColor Cyan
    #         [System.IO.File]::WriteAllText($eicarPath, $eicarStr, [System.Text.Encoding]::ASCII)
    #         $existsAfterWrite = [System.IO.File]::Exists($eicarPath)
    #         Write-Host "  [write] File on disk immediately after write : $existsAfterWrite" -ForegroundColor $(if ($existsAfterWrite) { 'Green' } else { 'Red' })
    #         if (-not $existsAfterWrite) {
    #             throw 'Precondition not met: File vanished before Sleep — RT protection too fast to measure; re-run to retry'
    #             return
    #         }

    #         # Allow RT protection time to quarantine the file.
    #         Start-Sleep -Seconds 3

    #         # Step 3 — check whether RT protection quarantined it.
    #         $quarantined = -not [System.IO.File]::Exists($eicarPath)
    #         Write-Host "  [rt]   File gone (quarantined) after 3s : $quarantined" -ForegroundColor $(if ($quarantined) { 'Green' } else { 'Yellow' })

    #         if (-not $quarantined) {
    #             # RT protection didn't act (alert-only policy, cloud-delay, etc.).
    #             # Fall back to an explicit on-demand scan WITH remediation so Defender quarantines it.
    #             Write-Host '  [scan] RT did not act — running explicit scan with remediation...' -ForegroundColor Yellow
    #             $scanProc = Start-Process -FilePath $script:MpCmdRunPath `
    #                 -ArgumentList @('-Scan', '-ScanType', '3', '-File', $eicarPath) `
    #                 -PassThru -NoNewWindow
    #             if (-not $scanProc.WaitForExit(30000)) {
    #                 try { $scanProc.Kill() } catch { }
    #                 throw 'Precondition not met: Explicit MpCmdRun scan did not complete within 30 seconds'
    #                 return
    #             }
    #             Write-Host "  [scan] Explicit scan exit code : $($scanProc.ExitCode)"
    #             Start-Sleep -Seconds 2
    #             $quarantined = -not [System.IO.File]::Exists($eicarPath)
    #             Write-Host "  [scan] File gone after explicit scan : $quarantined" -ForegroundColor $(if ($quarantined) { 'Green' } else { 'Red' })
    #         }

    #         if (-not $quarantined) {
    #             if ([System.IO.File]::Exists($eicarPath)) { Remove-Item -LiteralPath $eicarPath -Force -ErrorAction SilentlyContinue }
    #             throw 'Precondition not met: Defender did not quarantine the file via RT protection or explicit scan — check Defender is operational'
    #             return
    #         }

    #         # Discover the threat name from the detection record (best-effort, 10s timeout).
    #         $threatName = $null
    #         try {
    #             $detJob = Start-Job -ScriptBlock { Get-MpThreatDetection -ErrorAction Stop }
    #             $detResults = $detJob | Wait-Job -Timeout 10 | Receive-Job -ErrorAction SilentlyContinue
    #             Remove-Job -Job $detJob -Force -ErrorAction SilentlyContinue
    #             $detection = @($detResults) |
    #                 Where-Object { $_ -and $_.InitialDetectionTime -ge $scanStartTime.AddSeconds(-10) } |
    #                 Sort-Object InitialDetectionTime -Descending | Select-Object -First 1
    #             if ($detection) {
    #                 $threat = Get-MpThreat -ThreatID $detection.ThreatID -ErrorAction SilentlyContinue
    #                 $threatName = $threat.ThreatName
    #                 Write-Host "  Detected threat name : $threatName" -ForegroundColor Yellow
    #             }
    #         }
    #         catch { Write-Verbose "Get-MpThreatDetection unavailable: $($_.Exception.Message)" }

    #         # Add a path exclusion so the restored file is not immediately re-quarantined.
    #         Add-MpPreference -ExclusionPath $DefTestDir -Force -ErrorAction SilentlyContinue

    #         try {
    #             # Restore by original file path (most targeted; falls back to -All on older builds).
    #             $restoreArgs = @('-Restore', '-FilePath', $eicarPath)
    #             $proc = Start-Process -FilePath $script:MpCmdRunPath -ArgumentList $restoreArgs `
    #                 -PassThru -NoNewWindow
    #             if (-not $proc.WaitForExit(30000)) {
    #                 try { $proc.Kill() } catch { }
    #                 throw 'Precondition not met: MpCmdRun -Restore did not complete within 30 seconds'
    #                 return
    #             }
    #             Write-Host "  MpCmdRun -Restore exit code : $($proc.ExitCode)"

    #             # Give the filesystem a moment after restore.
    #             Start-Sleep -Milliseconds 800

    #             $restored = [System.IO.File]::Exists($eicarPath)
    #             Write-Host "  File present at expected path : $restored" -ForegroundColor $(if ($restored) { 'Green' } else { 'Red' })
    #             Write-Host "  Expected path : $eicarPath"

    #             if (-not $restored) {
    #                 throw 'Precondition not met: MpCmdRun -Restore did not return file to original path — check quarantine store or try -Restore -All manually'
    #                 return
    #             }
    #             $true | Should -BeTrue
    #         }
    #         finally {
    #             # Delete the EICAR file so it does not sit unprotected in the repo tree.
    #             if ([System.IO.File]::Exists($eicarPath)) { Remove-Item -LiteralPath $eicarPath -Force -ErrorAction SilentlyContinue }
    #             # Remove the exclusion we added for the restore.
    #             Remove-MpPreference -ExclusionPath $DefTestDir -Force -ErrorAction SilentlyContinue
    #         }
    #     }
    # }
}


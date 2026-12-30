# Metadata behaviour (PowerShell reference)

Source of truth for the C# port. Paths are relative to the repo root. Tags: [keep] = port as-is, [change] = port with a planned change, [bug] = defect in the PowerShell version.

## Date priority

- [keep] Image date from SubSecDateTimeOriginal + OffsetTime when the sub-second field is present (`src/helpers/core/CommonFunctions.ps1:426-430`).
- [keep] MOV files use TrackCreateDate before the standard chain (`src/helpers/core/CommonFunctions.ps1:433-436`).
- [change] Standard chain order is MediaCreateDate, TrackCreateDate, DateTimeOriginal, CreateDate (`src/helpers/core/CommonFunctions.ps1:439-443`). C#: stills use the same order as videos (decided 2026-12-30); the PowerShell version used DateTimeOriginal first for stills.
- [change] A second priority chain exists for video vs image: DateTimeOriginal first for images, MediaCreateDate first for video, plus AllDates, XMP:DateCreated, XMP:CreateDate, metaDate and originalFileDate fallbacks (`src/helpers/core/CommonFunctions.ps1:312-329`). Unify into one chain.
- [keep] Invalid placeholders are rejected: all-zero `0000:` values and the Instagram midnight 2003-07-04 placeholder (`src/helpers/core/CommonFunctions.ps1:257-268`).
- [keep] The noon 2003-07-04 12:00:00 sentinel is accepted as a valid value (`src/helpers/core/CommonFunctions.ps1:490`, `src/helpers/core/CommonFunctions.ps1:69`).
- [keep] When no date is found, the sentinel 2003-07-04 12:00 is used (`src/helpers/core/CommonFunctions.ps1:68-70`).
- [bug] Sync-FileDates overwrites file timestamps with the sentinel when no date is found, discarding a valid mtime (`src/steps/SyncFileDates.ps1:84-98`).
- [bug] Sub-second path subtracts the offset to reach UTC but returns an Unspecified-kind DateTime, which Ensure-DateLocal does not convert, so file times are shifted by the machine offset (`src/helpers/core/CommonFunctions.ps1:361-380`, `src/helpers/core/CommonFunctions.ps1:221-226`). Its own doc comment says it returns UTC (`src/helpers/core/CommonFunctions.ps1:404-406`).
- [change] Standard chain returns naive wall-clock (local) values, so UTC and local results are mixed across paths (`src/helpers/core/CommonFunctions.ps1:439-452`).
- [keep] Naive EXIF strings are parsed as local, and the colon date form is normalised to dashes (`src/helpers/core/CommonFunctions.ps1:732-733`, `src/helpers/core/CommonFunctions.ps1:770-787`, `src/helpers/core/CommonFunctions.ps1:823`).
- [keep] Snapchat `... UTC` suffix dates are parsed as UTC (`src/helpers/core/CommonFunctions.ps1:736-749`).
- [keep] Filename date pattern: YYYY with optional separators, optional HHMMSS; time defaults to 12:00:00 (`src/helpers/core/CommonFunctions.ps1:1112-1128`).
- [keep] Repair uses a filename date only when DateTimeOriginal is absent or invalid, and tags `pipeline:date-estimated:filename` (`src/steps/RepairExifMetadata.ps1:200-206`, `src/steps/RepairExifMetadata.ps1:633-638`).
- [bug] Consistency check counts distinct raw values across DateTimeOriginal, CreateDate, MediaCreateDate and ModifyDate, so a later ModifyDate flags a file as inconsistent and rewrites it (`src/steps/RepairExifMetadata.ps1:421-427`, `src/helpers/core/CommonFunctions.ps1:491-500`).
- [bug] With inconsistent dates the chosen date is the first key of an unordered hashtable (`src/steps/RepairExifMetadata.ps1:473-476`).
- [keep] Repair fix dates are converted to local before setting filesystem times (`src/steps/RepairExifMetadata.ps1:762-764`).
- [change] Sync-FileDates equality check is exact to the tick, so sub-second differences rewrite times on each run (`src/steps/SyncFileDates.ps1:87`).
- [keep] Sync-FileDates restricts to batch files when a batch is supplied, otherwise scans recursively for listed extensions (`src/steps/SyncFileDates.ps1:58-64`).
- [keep] Sync-FileDates sets creation, write and access times together (`src/steps/SyncFileDates.ps1:97-99`).
- [change] Repair also normalises DMS-style timezone data via GPS-derived `aiTimezone` (`src/steps/RepairExifMetadata.ps1:236-246`). C#: small intentional difference.

## Offsets

- [keep] Subsecond offset `+HH:MM` / `-HH:MM` is subtracted from the local time to reach UTC (`src/helpers/core/CommonFunctions.ps1:373-377`).
- [keep] Canonical offset rule 1: GPS, DST-aware via capture date (`src/helpers/core/CommonFunctions.ps1:1702-1728`).
- [keep] Canonical offset rule 2: consensus of 2 or more OffsetTime* fields (`src/helpers/core/CommonFunctions.ps1:1732-1744`).
- [keep] Canonical offset rule 3: neighbour offset from the same session (`src/helpers/core/CommonFunctions.ps1:1747-1749`).
- [keep] Canonical offset rule 4: source default with home timezone and capture date (`src/helpers/core/CommonFunctions.ps1:1752-1755`).
- [change] Canonical offset rule 5: Zulu `+00:00` fallback (`src/helpers/core/CommonFunctions.ps1:1758`). C#: small intentional difference.
- [change] Get-StandardOffsetFromGps is named "standard" but is DST-aware (`src/helpers/core/CommonFunctions.ps1:1550-1575`).
- [keep] Source-default offsets apply to Instagram, TikTok, Facebook, Snapchat, Ring, Chime and CapCut only (`src/helpers/core/CommonFunctions.ps1:1639`).
- [change] Write-MediaMetadata offset precedence: updatedMeta, then originalMeta OffsetTime* fields, then Get-CanonicalOffsetTime (`src/steps/Write-MediaMetadata.ps1:152-168`). C#: small intentional difference.
- [keep] Written only for images, as OffsetTime, OffsetTimeOriginal and OffsetTimeDigitized together (`src/steps/Write-MediaMetadata.ps1:147`, `src/steps/Write-MediaMetadata.ps1:169-173`).
- [bug] Write-MediaMetadata drops a Zulu result (`src/steps/Write-MediaMetadata.ps1:165`), but Repair writes `+00:00` as the canonical offset (`src/steps/RepairExifMetadata.ps1:527-531`). The Repair comment at 524-526 says Zulu should be omitted, so code and comment disagree.
- [change] Write-MediaMetadata calls Get-CanonicalOffsetTime without NeighborOffset, MediaSource or HomeTimezoneId, so rules 3 and 4 never fire there (`src/steps/Write-MediaMetadata.ps1:164`).
- [keep] Repair offset check flags a mismatch unless all three OffsetTime* fields are present and equal (`src/steps/RepairExifMetadata.ps1:458-467`).
- [keep] Neighbour offsets are built from the same batch (`src/steps/RepairExifMetadata.ps1:495`).
- [change] Home timezone is read from global settings `processing.homeTimezone` (`src/steps/RepairExifMetadata.ps1:498-506`). C#: small intentional difference.

## Source detection (Get-MediaSource)

- [keep] Order: Ring (RingVideo prefix or Comment `-AMZN`), Chime, ScreenRecording, Screenshot, Snapchat, Instagram, Facebook, app/editor software, camera ImageDescription, CapCut/TikTok, Apple, Make-based (`src/helpers/core/CommonFunctions.ps1:998-1102`).
- [keep] Ring detection by filename prefix `RingVideo` or Comment `-AMZN` (`src/helpers/core/CommonFunctions.ps1:999-1000`).
- [keep] Chime detection by filename prefix `cm-chat-media-` (`src/helpers/core/CommonFunctions.ps1:1003`).
- [keep] ScreenRecording by filename prefix `ScreenRecording_` or Author `ReplayKitRecording` (`src/helpers/core/CommonFunctions.ps1:1006-1007`).
- [keep] Screenshot by UserComment or ImageDescription equal to `Screenshot` (`src/helpers/core/CommonFunctions.ps1:1013-1014`).
- [keep] Snapchat by `SNAP_` prefix, Software `Snapchat`, or base64-decoded UserComment/Description containing `Snapchat/` (`src/helpers/core/CommonFunctions.ps1:1019-1034`).
- [keep] Instagram by Software `Instagram`, UserComment containing `"eId":`, or VendorID `FFmpeg` (`src/helpers/core/CommonFunctions.ps1:1038-1046`).
- [keep] Facebook by Software `Facebook` (`src/helpers/core/CommonFunctions.ps1:1049`).
- [keep] Editor/app software: iPhoto, Picsart, Lensa, Google, Picasa, Windows Phone, Photoshop, Nikon (`src/helpers/core/CommonFunctions.ps1:1053-1062`).
- [keep] CapCut versus TikTok from the Software JSON `source` value (`src/helpers/core/CommonFunctions.ps1:1075-1091`).
- [bug] `Get-MediaSource` returns `ScreenRecording` for filename matches, but docs/instructions/media-source-detection.md:16 lists Ring as detected by Software field only, while the code uses filename or Comment. The doc is stale.
- [bug] docs/instructions/media-source-detection.md is referenced as the detection table, but the code has no Software check for Ring (`src/helpers/core/CommonFunctions.ps1:999-1000`).
- [change] Get-ScannedPrintHeuristic treats unknown source with no GPS, orientation or camera fields as a scan (`src/helpers/core/CommonFunctions.ps1:1136-1166`). C#: dropped.

## Filename prefixes (Get-MediaFilePrefix)

- [keep] Art status produces `ART_` for gallery and `<PIPELINE>-Art_` otherwise (`src/helpers/core/CommonFunctions.ps1:1409-1415`).
- [keep] Capture-mode prefixes override source prefixes: CINE_VID, SLOMO_VID, TLAPSE_VID, LONGEXP_IMG (`src/helpers/core/CommonFunctions.ps1:1417-1423`).
- [keep] DNG files are always `RAW` (`src/helpers/core/CommonFunctions.ps1:1427`).
- [keep] WebP: SNAP_WEBP, SNAP_CHAT_WEBP, SNAP_CHAT_WEBP_UNK, otherwise WEBP (`src/helpers/core/CommonFunctions.ps1:1428-1435`).
- [keep] Image source prefixes map Snapchat to SNAP_IMG, Instagram to INSTA_IMG, Apple to CAM_IMG, and others (`src/helpers/core/CommonFunctions.ps1:1437-1458`).
- [keep] Image default is CAM_IMG when Make is set, otherwise IMG (`src/helpers/core/CommonFunctions.ps1:1459`).
- [keep] Video source prefixes map Snapchat to SNAP_VID, Instagram to INSTA_VID, Apple to CAM_VID, and others (`src/helpers/core/CommonFunctions.ps1:1465-1486`).
- [keep] Video default is TIKTOK when a CapCut export is detected, otherwise VID (`src/helpers/core/CommonFunctions.ps1:1487`).
- [bug] `Facebook` and `Chime` have no case in the switch, so they fall to IMG/VID although Get-MediaSource returns them (`src/helpers/core/CommonFunctions.ps1:1437-1488`).
- [change] ScreenRecording is SCREENRECORDING for images but SCREEN_REC for video (`src/helpers/core/CommonFunctions.ps1:1443`, `src/helpers/core/CommonFunctions.ps1:1471`).
- [change] Get-InstagramBatchPrefix builds `INSTA_<BATCH>` from a normalised batch name, or `INSTA` (`src/helpers/core/CommonFunctions.ps1:1358-1381`).

## Fields written

- [keep] Baseline write (only when no pending work and metaDate is valid): AllDates in EXIF form, XMP:CreateDate and XMP:DateCreated in ISO form (`src/steps/Write-MediaMetadata.ps1:127-149`).
- [bug] Baseline date write is skipped whenever any pending work exists, so a keyword-only pending change (for example Selfie) leaves a missing date unwritten (`src/steps/Write-MediaMetadata.ps1:127`).
- [keep] Rights fields added to every baseline and enrichment write: DataMining, Marked, ImageFileConstraints, UsageTerms (`src/helpers/core/BatchJson.ps1:2657-2673`, `src/steps/Write-MediaMetadata.ps1:175`, `src/steps/EnrichMediaMetadata.ps1:710`).
- [keep] IPTCDigest=new appended to every flush (`src/helpers/system/MetadataWriter.ps1:83`).
- [change] Multi-line values go through a temp file with `<=` (`src/helpers/system/MetadataWriter.ps1:106-112`). C#: implementation detail, not behaviour.
- [keep] Face regions are normalised and clamped to 0..1 before writing (`src/helpers/system/MetadataWriter.ps1:240`).
- [keep] Keywords and people are appended with `+=` on IPTC:Keywords, XMP:Subject, XMP-iptcExt:PersonInImage, XMP-lr:HierarchicalSubject (`src/helpers/system/MetadataWriter.ps1:120-139`).
- [keep] Keywords and people are de-duplicated on queue (`src/helpers/system/MetadataStore.ps1:61-119`).
- [keep] Source tags XMP:Source and IPTC:Source for 18 sources (`src/steps/EnrichMediaMetadata.ps1:288-293`, `src/helpers/core/MetadataEnrichment.ps1:15-22`).
- [keep] CapCut and TikTok copy the 32-char hex Copyright to XMP:ImageUniqueID (`src/steps/EnrichMediaMetadata.ps1:299-304`).
- [keep] Instagram UserComment fills Description, Creator and People (`src/steps/EnrichMediaMetadata.ps1:308-326`).
- [keep] Location fields written: City, State, Country and CountryCode in XMP and IPTC (`src/steps/EnrichMediaMetadata.ps1:335-361`).
- [keep] GPS altitude ref 0 or 1 added when absent (`src/steps/EnrichMediaMetadata.ps1:385-395`).
- [keep] Selfie keyword for Apple CameraType 1 or 2 (`src/steps/EnrichMediaMetadata.ps1:398-402`).
- [keep] IPTC:DateCreated and IPTC:TimeCreated written as a pair with XMP-photoshop:DateCreated (`src/steps/EnrichMediaMetadata.ps1:417-423`).
- [keep] Video date backfill writes XMP:DateCreated only (`src/steps/EnrichMediaMetadata.ps1:427-442`).
- [keep] ICC profile name written to XMP-photoshop:ICCProfile (`src/steps/EnrichMediaMetadata.ps1:447-464`).
- [keep] Copyright and Artist copied to XMP:Rights, IPTC:CopyrightNotice, EXIF:Copyright, and XMP:Creator, IPTC:By-line, EXIF:Artist (`src/steps/EnrichMediaMetadata.ps1:582-595`).
- [keep] Colour temperature, light source and white balance (`src/steps/EnrichMediaMetadata.ps1:603-633`).
- [bug] `IPTC:CodedCharacterSet` is written as `UTF8`, but docs/instructions/metadata-fields.md:43 and :76 say it must be `\x1b%G` (`src/steps/EnrichMediaMetadata.ps1:705-707`).
- [change] Repair schema pass auto-corrects date and offset format values (`src/steps/RepairExifMetadata.ps1:675-704`, `src/helpers/core/MetadataSchema.ps1:74-80`). C#: small intentional difference.
- [bug] Repair writes AllDates as ISO with Z (`src/steps/RepairExifMetadata.ps1:284`, `src/steps/RepairExifMetadata.ps1:290`). AllDates is EXIF form, and the value is UTC rather than the local wall clock, so the EXIF time shifts.
- [keep] Repair GPS normalisation writes the sign as N/S/E/W with absolute values (`src/steps/RepairExifMetadata.ps1:728-746`).
- [bug] Repair GPS normalisation skips records where both values are non-negative, so a positive decimal with W or S ref is never normalised (`src/steps/RepairExifMetadata.ps1:726`).
- [keep] Repair writes `pipeline:tz-uncertain` when the timezone confidence is low (`src/steps/RepairExifMetadata.ps1:262-266`).
- [change] Metadata flush marks records `metawritten` and removes `metascheduled` (`src/helpers/system/MetadataStore.ps1:225-238`). C#: the library store replaces the batch JSON.
- [bug] Write-PendingMeta clears all pending queues and stamps `metawritten` even when exiftool exits non-zero (`src/helpers/system/MetadataWriter.ps1:145-165`, `src/helpers/system/MetadataStore.ps1:149-238`). Errors are only counted when exit is non-zero and the line matches error or fail (`src/helpers/system/MetadataWriter.ps1:153`).

## Geocoding

- [keep] Nominatim reverse geocode at zoom 10 with address details (`src/helpers/core/GeocodingCache.ps1:230`).
- [bug] Latitude and longitude are interpolated into the URL with the current culture, so a comma decimal locale produces an invalid URL (`src/helpers/core/GeocodingCache.ps1:230`).
- [keep] Shared rate floor of 1100 ms between Nominatim and Overpass calls (`src/helpers/core/GeocodingCache.ps1:18`, `src/helpers/core/GeocodingCache.ps1:233-239`, `src/helpers/core/GeocodingCache.ps1:510-516`).
- [keep] 429 handling: Retry-After or 5 s, plus 500 ms, with the floor raised to half the sleep (`src/helpers/core/GeocodingCache.ps1:268-285`).
- [change] Three consecutive 429s set the floor to 5000 ms and it is never lowered again (`src/helpers/core/GeocodingCache.ps1:259`, `src/helpers/core/GeocodingCache.ps1:282`).
- [keep] 5xx responses retry with exponential backoff, three attempts (`src/helpers/core/GeocodingCache.ps1:233`, `src/helpers/core/GeocodingCache.ps1:287-290`).
- [keep] HTTP 403 throws `Nominatim:403`, the batch is saved, and the step can resume (`src/helpers/core/GeocodingCache.ps1:264-266`, `src/steps/EnrichMediaMetadata.ps1:366-369`).
- [change] L1 cache: linear scan, Haversine 8047 m, capped at 5000 entries (`src/helpers/core/GeocodingCache.ps1:15-16`, `src/helpers/core/GeocodingCache.ps1:706-719`). C#: small intentional difference.
- [keep] L2 city registry: radius from the Nominatim bounding box, capped at 25 km, default 8047 m (`src/helpers/core/GeocodingCache.ps1:850-858`).
- [keep] County-only results use a 1609 m radius and no city label (`src/helpers/core/GeocodingCache.ps1:830-838`).
- [change] L2 centre is the Nominatim result point, not the city centre (`src/helpers/core/GeocodingCache.ps1:842-849`).
- [change] Every L2 hit makes an Overpass call and writes a new L1 entry (`src/helpers/core/GeocodingCache.ps1:726-738`).
- [keep] Venue name from Nominatim `name`, else Overpass within 50 m (`src/helpers/core/GeocodingCache.ps1:787-810`).
- [keep] Venue category from OSM type via a mapping table, else title-cased type excluding generic types (`src/helpers/core/GeocodingCache.ps1:791-798`).
- [keep] Pre-cluster pass groups GPS points into 8047 m clusters (`src/helpers/core/GeocodingCache.ps1:894-909`).
- [keep] Geocode cache state persists in the batch JSON and in SQLite when available (`src/steps/EnrichMediaMetadata.ps1:189-190`, `src/steps/EnrichMediaMetadata.ps1:890-891`).

## Sidecars

- [change] Default sidecar format is XMP plus Google JSON when none is specified (`src/steps/Write-MediaMetadata.ps1:197-199`). C#: real XMP sidecars replace the old formats.
- [change] SidecarFormat values: ExifToolJson, GooglePhotosJson, default XMP plus Google JSON, None (`src/steps/Write-MediaMetadata.ps1:202-207`). C#: real XMP sidecars replace the old formats.
- [change] XMP sidecars via one batch exiftool call with `-w!` `.xmp` (`src/helpers/core/SidecarGeneration.ps1:139-169`). C#: real XMP sidecars replace the old formats.
- [keep] Google JSON sidecar is `<name>.<ext>.json` with title, description, photoTakenTime, geoData, geoDataExif and people (`src/helpers/core/SidecarGeneration.ps1:26-137`).
- [keep] photoTakenTime uses epoch seconds and UTC formatted text (`src/helpers/core/SidecarGeneration.ps1:56-63`).
- [bug] Google JSON geoData reads only the bare `GPSLatitude` and `GPSLongitude` keys (`src/helpers/core/SidecarGeneration.ps1:77-78`), but Repair stores normalised values under `GPS:GPSLatitude` (`src/steps/RepairExifMetadata.ps1:742-745`). Because updatedMeta is preferred when present (`src/helpers/core/SidecarGeneration.ps1:49-51`), normalised coordinates produce no geoData.
- [keep] Description is taken from the first non-empty Description, XMP:Description, ImageDescription or IPTC:Caption-Abstract field (`src/helpers/core/SidecarGeneration.ps1:70-86`).
- [keep] People come from XMP-iptcExt:PersonInImage, split on commas (`src/helpers/core/SidecarGeneration.ps1:82`, `src/helpers/core/SidecarGeneration.ps1:115-120`).
- [change] ExifTool JSON sidecar uses `-json -w! json` (`src/helpers/core/SidecarGeneration.ps1:197-199`). C#: real XMP sidecars replace the old formats.
- [change] Sidecar writes are best-effort; failures are logged at verbose level only (`src/helpers/core/SidecarGeneration.ps1:133-135`, `src/helpers/core/SidecarGeneration.ps1:163-165`). C#: a failure delivers or keeps the source and records an error.

## Hashing

- [change] Content hash strips all metadata to a temp copy (`-all=`) before hashing, so metadata edits do not change identity (`src/helpers/core/ContentHash.ps1:62-72`, `src/helpers/core/ContentHash.ps1:144-147`). C#: content hashing and duplicate handling work differently inside.
- [change] Batch hashing strips all files in one exiftool call and hashes the stripped copies (`src/helpers/core/ContentHash.ps1:129-166`). C#: implementation detail, not behaviour.
- [bug] If the strip fails for one file, that file is hashed unstripped, so identity depends on strip success (`src/helpers/core/ContentHash.ps1:70`, `src/helpers/core/ContentHash.ps1:164`).
- [change] Algorithm is SHA256 unless free physical memory is below 2 GiB, then SHA1 (`src/helpers/core/ContentHash.ps1:21-31`). Hash values then differ between machines.
- [change] CapCut content identifier is a 32-char lowercase hex Copyright value (`src/helpers/core/MetadataEnrichment.ps1:111-118`). C#: small intentional difference.
- [change] Perceptual hash uses a native accelerator with a PowerShell fallback and Hamming distance (`src/helpers/core/ContentHash.ps1:182-341`, `src/helpers/core/ContentHash.ps1:421`). C#: implementation detail, not behaviour.
- [change] Duplicate winner is chosen by format rank, then resolution, then date (`src/helpers/core/ContentHash.ps1:593-764`). C#: content hashing and duplicate handling work differently inside.
- [keep] Temp files use `$env:TEMP` (`src/helpers/core/ContentHash.ps1:62-64`, `src/helpers/core/ContentHash.ps1:129`).

## Notable

- [change] `docs/instructions/metadata-fields.md:3` points at `src/helpers/MetadataSchema.ps1`, but the file is at `src/helpers/core/MetadataSchema.ps1`. C#: implementation detail, not behaviour.
- [change] Write-XmpSidecars and Write-PendingMeta write argfiles under `$env:TEMP` (`src/helpers/core/SidecarGeneration.ps1:151`, `src/helpers/system/MetadataWriter.ps1:69`). C#: implementation detail, not behaviour.

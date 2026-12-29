# MediaProcessing Function Index

Reference index for all functions in the module. Used to prevent duplicate code and guide new development. Always check here before writing new logic.

> **Key rule from CLAUDE.md:** Before writing any new logic, check whether a helper already exists. Writing inline alternatives creates spaghetti code.

---

## How to use this index

- **Find an existing helper** — search by keyword (date, hash, gps, ffmpeg, batch, etc.)
- **Decide where new code goes** — `src/helpers/` for reusable logic, `src/steps/` for entry-point functions, and `src/orchestrators/` for pipeline orchestrators
- **Check "Called By"** — if a function is only called from one place, consider whether it should move to that caller's helper domain

---

## src/helpers/core/AiEnrichment.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-AiEnrichmentSettings` | 4 | public | Loads AI enrichment configuration and limits |

---

## src/helpers/core/BatchJson.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Update-BatchResolvedPaths` | 2 | public | Updates resolved paths for batch records |
| `Get-BatchOutputPath` | 22 | public | Computes the output batch file path |
| `Get-OrCreate-PipelineBatchFilePath` | 49 | public | Returns or creates a canonical batch path for a pipeline |
| `Get-TempBatchPath` | 159 | public | Generates a unique temp batch JSON file path |
| `script:Get-BatchLocalTimestamp` | 178 | private | Returns a local timestamp string for batch metadata |
| `script:Format-IsoDate` | 192 | private | Formats a date as ISO-8601 for JSON output |
| `script:Get-BatchTimezoneAbbreviation` | 200 | private | Computes a timezone abbreviation for batch metadata |
| `script:Normalize-PsObjectDates` | 216 | private | Normalizes datetime values inside PSCustomObjects |
| `script:Expand-MetadataJsonStrings` | 243 | private | Parses JSON-encoded metadata strings into typed objects |
| `script:Expand-MetadataJsonNodeStrings` | 309 | private | Recursively expands JSON string nodes in metadata objects |
| `Find-BatchJson` | 378 | public | Locates batch JSON files in a directory |
| `script:Format-BatchObject` | 437 | private | Formats the batch object for output serialization |
| `script:Format-BatchJsonNode` | 557 | private | Formats an individual batch node for JSON output |
| `script:Initialize-BatchSerializer` | 730 | private | Initializes the JSON serializer used by batch writes |
| `script:ThrowIfMediaPipelineBatchTarget` | 816 | private | Validates that a batch path is not a pipeline target |
| `Write-BatchJson` | 850 | public | Atomically writes batch object to disk |
| `Wait-PendingBatchWrite` | 916 | public | Waits for pending batch JSON writes to complete |
| `Clear-BatchCache` | 945 | public | Clears in-memory batch cache to force reload |
| `Read-BatchJson` | 972 | public | Reads and parses a batch JSON file |
| `Validate-BatchSchema` | 1167 | public | Validates batch JSON structure against schema |
| `Get-FileListBatch` | 1178 | public | Generates a batch JSON from a folder using exiftool |
| `script:Test-MetadataExtractorAvailable` | 1312 | private | Checks if MetadataExtractor .NET is available |
| `script:ConvertTo-MetaRecord` | 1348 | private | Converts exiftool output into normalized batch records |
| `Read-BatchChunkMetadata` | 1452 | public | Reads metadata for a batch chunk |
| `Split-BatchFileRecords` | 1746 | public | Splits batch records into memory-safe chunks |
| `Read-MediaPreScan` | 1833 | public | Pre-scans media files for size and type estimation |
| `script:New-ChunkBatch` | 1943 | private | Creates a new chunk batch object |
| `script:Merge-ChunkBatch` | 2019 | private | Merges completed chunk batches into the main batch |
| `Get-AllDestDirBatches` | 2071 | public | Enumerates all batch files under a destination dir |
| `Sync-BatchFolders` | 2128 | public | Synchronizes physical folders with batch JSON records |
| `Write-ProgressBatch` | 2309 | public | Writes batch progress markers into JSON |
| `Copy-FilesToTemp` | 2361 | public | Copies files to a temp working folder preserving structure |
| `Set-IndexingDisabled` | 2482 | public | Disables Windows indexing on a folder |
| `Get-ChangedFiles` | 2506 | public | Identifies files changed since batch generation |
| `script:Invoke-BulkExifWrite` | 2527 | private | Performs bulk exiftool metadata writes via argfile |
| `script:EscapeCsvCell` | 2621 | private | Escapes a CSV cell for exiftool import |
| `script:Add-RightsFields` | 2627 | private | Adds rights metadata fields for copyright writes |
| `Backfill-LegacyResolvedPaths` | 2652 | public | Backfills missing resolvedPath fields for legacy batches |
| `Resolve-BatchInput` | 2746 | public | Resolves a BatchJsonPath or folder path into a loaded batch |

---

## src/helpers/core/CameraLensLookup.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-CameraLensInfo` | 95 | public | Returns lens identification information for camera metadata |

---

## src/helpers/core/CameraNormalization.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `script:Normalize-CameraMake` | 65 | private | Canonicalizes camera make strings |
| `script:Normalize-CameraModel` | 94 | private | Strips redundant make prefixes from camera model names |
| `script:Get-CameraMode` | 130 | private | Detects capture mode from metadata |
| `script:Get-CaptureModeKeyword` | 246 | private | Returns a keyword for capture mode |
| `script:Get-LightSource` | 276 | private | Infers light source information from metadata |
| `script:Get-CameraLensFields` | 405 | private | Maps camera make/model to lens-related metadata fields |

---

## src/helpers/core/CameraProfileManager.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `script:Get-SafeProfileName` | 192 | private | Normalizes a camera profile name |
| `script:Get-CameraProfilePath` | 214 | private | Builds a camera profile file path |
| `script:Ensure-ProfileDirectory` | 227 | private | Ensures the camera profile directory exists |
| `script:New-CameraProfile` | 240 | private | Creates a new camera profile file |
| `script:Get-GenericCameraProfile` | 259 | private | Returns a generic fallback camera profile |
| `script:Resolve-BatchCameraProfiles` | 283 | private | Resolves camera profiles for batch records |

---

## src/helpers/core/ColorProfile.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `script:Get-IccProfileName` | 31 | private | Resolves ICC profile names from metadata |
| `script:Test-HasUsableColorProfile` | 61 | private | Checks whether a color profile can be used |
| `script:Get-IPhoneGenerationFromModel` | 93 | private | Infers iPhone generation from model metadata |
| `script:Get-IPhoneCaptureDate` | 116 | private | Extracts capture date heuristics from iPhone metadata |
| `script:Get-InferredAppleColorProfile` | 137 | private | Infers an Apple color profile from metadata |
| `script:Test-IsDisplayP3` | 199 | private | Detects Display P3 profiles |
| `script:Get-P3ToSrgbMagickArgs` | 212 | private | Returns ImageMagick args to convert P3 to sRGB |

---

## src/helpers/core/CommonFunctions.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Extract-ZipOrZipFolderToTemp` | 2 | public | Extracts a zip or zip folder to a temp location |
| `Get-FallbackDate` | 68 | public | Returns the sentinel fallback EXIF date |
| `Get-RelativePath` | 96 | public | Computes a relative path from base to target |
| `Resolve-FlatDestinationPath` | 128 | public | Resolves destination paths without nested roots |
| `Test-IsAdmin` | 154 | public | Checks for administrative privileges |
| `Get-ImageExtensionPattern` | 184 | public | Returns the image extension regex pattern |
| `Get-StillMediaConvertiblePattern` | 185 | public | Returns the convertible still-media regex pattern |
| `Get-RawImageExtensionPattern` | 186 | public | Returns raw image file extension patterns |
| `Get-VideoExtensionPattern` | 187 | public | Returns the video extension regex pattern |
| `Format-FileSize` | 201 | public | Formats bytes as a human-readable size string |
| `script:Ensure-DateLocal` | 221 | private | Converts UTC dates to local time for file timestamps |
| `Get-BaseNameWithoutNumberSuffix` | 240 | public | Removes trailing `(n)` suffixes from filenames |
| `Test-ValidExifDate` | 257 | public | Validates an EXIF date string |
| `Get-ExifDateFromRow` | 309 | public | Extracts a best date from a batch metadata row |
| `ConvertTo-ExifDateString` | 796 | public | Converts ISO-style date strings to EXIF format |
| `Format-ExifDateTime` | 821 | public | Formats datetime values as EXIF date strings |
| `Build-GpsFields` | 837 | public | Builds GPS EXIF fields from latitude/longitude |
| `script:ConvertFrom-ExifQuotedValue` | 353 | private | Unescapes quoted EXIF string values |
| `script:Get-SubsecDateWithOffset` | 361 | private | Combines subsecond and offset date components |
| `script:Get-MovTrackCreateDate` | 383 | private | Extracts MOV track creation timestamps |
| `Get-BestExifDate` | 418 | public | Determines the best available EXIF date for a file |
| `Test-ExifDateFields` | 487 | public | Validates all standard EXIF date/time fields |
| `Get-FolderSize` | 528 | public | Returns folder size in bytes |
| `Get-TempCsvPath` | 530 | public | Generates a temporary CSV path |
| `Test-IsSSD` | 542 | public | Detects whether a path resides on SSD |
| `Get-SystemDiskType` | 556 | public | Returns a description of the system disk type |
| `Get-AvailableSpace` | 583 | public | Returns free space available at a path |
| `exiftool` | 587 | public | Locates the installed exiftool executable |
| `Test-ExifToolAvailable` | 606 | public | Checks whether exiftool is accessible |
| `Test-PythonAvailable` | 616 | public | Checks whether Python is available |
| `Test-SqliteAvailable` | 653 | public | Checks whether sqlite is available |
| `ConvertFrom-ExifDateString` | 678 | public | Parses EXIF or ISO-8601 date strings |
| `Validate-ProcessingPath` | 798 | public | Validates a path for media processing |
| `Invoke-OptionalFunction` | 827 | public | Calls a function if it exists in the session |
| `Get-MediaSource` | 882 | public | Identifies the source/origin of media files |
| `Get-FilenameDateFromFileName` | 1002 | public | Derives date information from a filename |
| `Get-ScannedPrintHeuristic` | 1026 | public | Detects scanned photo heuristics |
| `Test-IsFrontCamera` | 1065 | public | Detects front-camera metadata examples |
| `Get-LivePhotoPairs` | 1102 | public | Detects Live Photo image/video pairs |
| `Test-CapCutExport` | 1235 | public | Detects CapCut-edited media exports |
| `Get-InstagramBatchPrefix` | 1248 | public | Returns Instagram batch filename prefix |
| `Get-MediaFilePrefix` | 1273 | public | Returns the standardized media filename prefix |
| `script:Test-TzLibsAvailable` | 1391 | private | Validates timezone conversion library availability |
| `Get-StandardOffsetFromGps` | 1440 | public | Infers offset from GPS coordinates |
| `Get-DstAwareOffset` | 1467 | public | Returns DST-aware timezone offset string |
| `Get-SourceDefaultOffset` | 1501 | public | Determines a default source timezone offset |
| `Get-CanonicalOffsetTime` | 1549 | public | Normalizes EXIF OffsetTime values |
| `New-MediaFileName` | 1651 | public | Builds a canonical media filename |
| `Find-OrphanedLivePhotoPairsByMeta` | 1693 | public | Detects orphaned Live Photo pairs by metadata |

---

## src/helpers/core/ContentHash.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-PreferredHashAlgorithm` | 21 | public | Chooses SHA256 or SHA1 based on available RAM |
| `Get-ContentHash` | 37 | public | Computes metadata-stripped content hashes |
| `Initialize-PHashLibrary` | 82 | public | Initializes perceptual hash libraries |
| `Get-HammingDistance` | 111 | public | Computes Hamming distance between hashes |
| `Get-PerceptualHash` | 127 | public | Computes an image perceptual hash |
| `Get-ColorHistogramCorrelation` | 256 | public | Compares images by color histogram |
| `Get-ColorHistogramVector` | 300 | public | Computes color histogram vectors |
| `Get-RecordFormatRank` | 356 | public | Ranks formats for duplicate selection |
| `Get-RecordResolutionMetric` | 382 | public | Computes resolution metrics for records |
| `Get-RecordDateTimeOriginal` | 494 | public | Reads DateTimeOriginal from a record |
| `Get-RecordComparablePath` | 515 | public | Normalizes record path for comparisons |
| `Select-DuplicateWinner` | 527 | public | Chooses the winning duplicate file |

---

## src/helpers/core/CrossBatchDuplicates.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-MetaFieldCount` | 26 | public | Counts meaningful metadata fields in a record |
| `script:Get-BatchesFromPath` | 65 | private | Enumerates batch files from a path |
| `Get-LibraryDuplicatesOfGallery` | 116 | public | Finds library duplicates of gallery media |
| `Move-GalleryDuplicatesFromLibrary` | 280 | public | Moves duplicate gallery files to a duplicates folder |

---

## src/helpers/core/GeocodingCache.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-SqliteAvailable` | 77 | public | Checks whether sqlite-based geocoding cache is available |
| `Test-GeoTimeZoneAvailable` | 93 | public | Checks whether timezone geocoding support is available |
| `ConvertFrom-GpsToTimezone` | 109 | public | Converts GPS coordinates to a timezone identifier |
| `Get-HaversineDistance` | 133 | public | Calculates great-circle distance in meters |
| `script:Convert-GpsDmsToDecimal` | 159 | private | Converts GPS DMS values to decimal degrees |
| `script:Invoke-NominatimRequest` | 201 | private | Sends a rate-limited Nominatim request |
| `script:Open-GeoCacheDb` | 279 | private | Opens the cached geocoding database |
| `script:Load-GeoCacheDbToMemory` | 322 | private | Loads geo cache entries into memory |
| `script:Write-GeoCacheEntryToDb` | 387 | private | Writes geocoding entries to the cache DB |
| `script:Write-CityRegistryEntryToDb` | 415 | private | Writes city registry entries to the cache DB |
| `script:Write-OverpassEntryToDb` | 442 | private | Writes Nominatim overpass responses to cache |
| `Invoke-OverpassQuery` | 469 | public | Queries the Overpass API for geographic data |
| `Initialize-GeoCaches` | 556 | public | Initializes geocoding caches from persisted state |
| `Export-GeoCaches` | 646 | public | Persists geocoding cache state to disk |
| `Get-LocationFromGPS` | 675 | public | Reverse-geocodes GPS coordinates via cache or Nominatim |
| `Invoke-GeoPreCluster` | 870 | public | Starts GPS point pre-clustering |
| `Get-GpsPointsFromFileRecords` | 910 | public | Extracts GPS points from batch records |
| `Get-GpsPointsFromBatchJson` | 930 | public | Extracts GPS points from a batch JSON file |
| `Start-GeoPreClusterJob` | 963 | public | Launches an async GPS pre-cluster job |
| `Wait-GeoPreClusterJob` | 1008 | public | Waits for a GPS pre-cluster job to finish |

---

## src/helpers/core/ImageConversionUtilities.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-MagickFailureReason` | 9 | public | Parses ImageMagick errors into a human-readable message |
| `Get-RawTherapeeFailureReason` | 31 | public | Parses RawTherapee errors into a human-readable message |
| `Get-StillMediaConversionTarget` | 53 | public | Chooses the correct target format for still media conversion |

---

## src/helpers/core/MediaInputContext.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `New-MediaInputContext` | 40 | public | Builds a media input context for folder or zip sources |
| `Expand-MediaInputBatch` | 257 | public | Extracts a batch into a temp working folder |
| `Remove-MediaInputBatch` | 386 | public | Removes a processed media input batch |

---

## src/helpers/core/MetadataEnrichment.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-InstagramUserCommentMeta` | 32 | public | Extracts metadata from Instagram user comments |
| `Get-CapCutContentHash` | 111 | public | Extracts a content hash from CapCut metadata |
| `ConvertTo-IptcDateParts` | 125 | public | Converts a date into IPTC date/time components |
| `Get-RecordGps` | 142 | public | Extracts GPS coordinates from a metadata record |
| `Get-OrCreateWriteRequest` | 204 | public | Builds or returns a pending metadata write request |

---

## src/helpers/core/MetadataSchema.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-MetadataFieldSchema` | 27 | public | Returns canonical metadata field schema definitions |
| `Test-MetadataFieldCompliance` | 703 | public | Validates metadata values against schema rules |

---

## src/helpers/core/NearDuplicateDetection.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Process-PHashPair` | 4 | public | Processes a perceptual hash pair for near-duplicate detection |
| `Test-HasEditSignal` | 218 | public | Checks whether a record shows edit indicators |
| `Get-RecordCameraIdentity` | 244 | public | Extracts camera identity from a record |
| `Test-CanAttemptRotationMatch` | 270 | public | Determines if rotation matching should be attempted |
| `Build-PHashBKTree` | 288 | public | Builds a BK-tree for perceptual hash search |
| `Add-RecordToBKTree` | 303 | public | Adds a record to the perceptual hash tree |
| `Search-PHashBKTree` | 322 | public | Searches the perceptual hash tree for matches |

---

## src/helpers/core/SidecarGeneration.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Write-JsonSidecars` | 26 | public | Writes JSON sidecar metadata files |
| `Write-XmpSidecars` | 139 | public | Writes XMP sidecar metadata files |
| `Write-ExifToolJsonSidecars` | 171 | public | Writes exiftool-compatible JSON sidecar files |

---

## src/helpers/orchestrators/InstagramProcessing.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Read-InstagramJsonFiles` | 25 | public | Reads Instagram JSON export files |
| `ConvertFrom-InstagramTimestamp` | 157 | public | Parses Instagram timestamps |
| `ConvertFrom-MojibakeText` | 181 | public | Converts mojibake text into cleaned strings |
| `script:Get-MojibakeScore` | 189 | private | Scores mojibake text quality |
| `Get-InstagramHashtags` | 234 | public | Extracts Instagram hashtags from text |
| `Get-InstagramExifData` | 263 | public | Builds EXIF metadata from Instagram export data |
| `Add-InstagramMediaMetadata` | 403 | public | Adds Instagram metadata to media records |

---

## src/helpers/orchestrators/PipelineUtilities.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-PipelineCapabilities` | 22 | public | Probes available tools and logs pipeline capability status |
| `Get-PipelineStepCount` | 74 | public | Computes the number of pipeline steps to run |
| `Invoke-OrchestratorStep` | 98 | public | Wraps an orchestrator step with logging and error handling |
| `Get-EstimatedProcessingBytes` | 160 | public | Estimates total bytes for a batch of records |
| `Get-EffectiveGalleryName` | 206 | public | Determines the effective gallery name from input path |
| `Get-RecordKey` | 231 | public | Computes a unique key for a batch record |
| `Get-RecordDateTime` | 245 | public | Extracts the record's effective datetime |
| `Get-FieldValue` | 253 | public | Reads a field value from a metadata record |
| `Get-RecordRichnessScore` | 290 | public | Scores how metadata-rich a record is |
| `Add-BackfilledField` | 308 | public | Adds a backfilled metadata field to a record |
| `Start-OrchestratorRun` | 321 | public | Starts orchestrator execution and progress handling |
| `Complete-OrchestratorRun` | 389 | public | Completes orchestrator cleanup and summary logging |
| `Test-GeneratedPipelineSidecar` | 434 | public | Validates generated pipeline sidecar output |
| `Save-TempFolderOnFailure` | 504 | public | Preserves temp folder on failure for debugging |
| `Copy-PipelineSourceFiles` | 590 | public | Copies source files for pipeline processing |
| `Move-ChunkFilesToSource` | 668 | public | Moves processed chunk files back to source location |
| `Invoke-MediaPipeline` | 854 | public | Runs the shared orchestrator media pipeline |
| `Resolve-PipelineParameters` | 1431 | public | Resolves and normalizes orchestrator parameters |
| `script:Resolve-BoolParam` | 1438 | private | Normalizes boolean parameter values |
| `script:Resolve-StringArrayParam` | 1456 | private | Normalizes string-array parameters |
| `script:Resolve-NullableStringParam` | 1469 | private | Normalizes nullable string parameters |
| `Get-EligibleBatchRecords` | 1504 | public | Filters batch records eligible for processing |
| `Resolve-FileCollision` | 1531 | public | Resolves filename collisions during write-back |

---

## src/helpers/orchestrators/SnapchatProcessing.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Parse-SnapLocation` | 14 | public | Parses Snapchat location metadata |
| `Merge-SnapchatJsonFiles` | 55 | public | Merges Snapchat JSON export files |
| `Expand-ZipEntriesToDest` | 114 | public | Extracts zip entries into a destination folder |
| `Split-ZipEntriesBySize` | 172 | public | Splits zip entries into balanced groups |
| `Start-ZipSectionExtraction` | 226 | public | Begins extracting a section of a zip archive |
| `Complete-ZipSectionExtraction` | 292 | public | Finalizes zip section extraction |
| `Find-FastLocalDrive` | 310 | public | Finds the fastest local drive for temp storage |
| `Expand-SnapchatExport` | 339 | public | Expands and processes a Snapchat export folder |
| `Set-MemoriesMetadata` | 452 | public | Sets metadata for Snapchat memories files |
| `Set-ChatMediaMetadata` | 544 | public | Sets metadata for Snapchat chat media files |
| `Set-PathInferredKeywords` | 624 | public | Infers keywords from Snapchat file paths |
| `Invoke-SnapPipeline` | 644 | public | Runs the Snapchat-specific media pipeline |

---

## src/helpers/orchestrators/TikTokProcessing.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `ConvertFrom-TikTokField` | 18 | public | Converts TikTok export field values to metadata |
| `Read-TikTokJson` | 39 | public | Reads TikTok JSON export data |
| `Get-TikTokVideoKeywords` | 141 | public | Extracts keywords from TikTok video metadata |
| `Invoke-TikTokFileDownload` | 178 | public | Downloads TikTok media files from CDN URLs |
| `Set-TikTokMediaMetadata` | 221 | public | Sets metadata for TikTok media records |

---

## src/helpers/system/ArchiveUtilities.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Measure-ZipUncompressedBytes` | 9 | public | Measures the uncompressed size of a zip archive |

---

## src/helpers/system/ArtClassificationModel.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-ArtModelAvailable` | 1 | public | Checks whether the art classification model is installed |
| `Get-ArtModelPath` | 23 | public | Returns the path to the art model files |
| `Invoke-ArtModelDownload` | 46 | public | Downloads the art classification model |

---

## src/helpers/system/CjxlWrapper.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-CjxlAvailable` | 14 | public | Checks whether cjxl is available on PATH |
| `Invoke-Cjxl` | 28 | public | Invokes the cjxl encoder |

---

## src/helpers/system/ContentModeration.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-ContentModerationSettings` | 11 | public | Reads content moderation configuration |
| `Get-ContentModerationResults` | 93 | public | Retrieves content moderation results |

---

## src/helpers/system/ErrorReports.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Initialize-ErrorReport` | 11 | public | Creates a new error report handle |
| `Set-ErrorReportBatchPath` | 131 | public | Sets the batch path in an error report |
| `Set-ErrorReportBatchDescription` | 144 | public | Sets the batch description in an error report |
| `Set-ErrorReportPipelineErrors` | 157 | public | Saves pipeline error details into a report |
| `Add-ErrorReportEntry` | 169 | public | Adds an error entry to the report |
| `Add-ErrorReportEntriesFromResult` | 248 | public | Adds multiple error entries from a result object |
| `Complete-ErrorReport` | 355 | public | Finalizes and writes the error report |
| `Add-LogErrorsToCollector` | 418 | public | Adds log-generated errors to a collector |

---

## src/helpers/system/FaceDetection.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-FaceDetectionAvailable` | 6 | public | Checks whether face detection dependencies are available |
| `Get-FaceDetectionResults` | 27 | public | Retrieves face detection results |
| `Write-FaceRegionsToExif` | 87 | public | Queues face region metadata for XMP-mwg-rs:Regions |

---

## src/helpers/system/FfmpegWrapper.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-FFmpegAvailable` | 17 | public | Checks whether ffmpeg is installed and accessible |
| `Invoke-FFmpeg` | 19 | public | Invokes ffmpeg and returns exit code/output |
| `Invoke-FFmpegWithFallback` | 47 | public | Invokes ffmpeg with fallback strategies for conversion |
| `Get-FFmpegFailureReason` | 194 | public | Parses ffmpeg error output for a human-readable reason |

---

## src/helpers/system/GlobalSettings.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `script:Get-LocalTimestamp` | 45 | private | Gets a local timestamp string for settings metadata |
| `script:Get-PipelineDestRoots` | 61 | private | Computes pipeline destination root directories |
| `script:Get-GlobalSettingsPath` | 99 | private | Resolves the global settings file path |
| `script:Get-PipelineLogFilePath` | 117 | private | Resolves the pipeline log file path |
| `script:Get-PipelineBatchDir` | 136 | private | Resolves batch directories from the pipeline context |
| `script:Get-PipelineBatchFilePath` | 153 | private | Resolves batch file paths from the pipeline context |
| `script:Get-PipelineSourceRoot` | 166 | private | Resolves the pipeline source root path |
| `script:Get-PipelineSubdir` | 183 | private | Returns the subdirectory for a pipeline in DestDir |
| `Get-OrchestratorEffectivePath` | 205 | public | Computes the effective write-back path for an orchestrator |
| `script:New-GlobalSettingsSkeleton` | 221 | private | Builds a new global settings skeleton object |
| `script:Ensure-GlobalSettingsDefaults` | 288 | private | Ensures default values exist in global settings |
| `script:Acquire-GlobalSettingsLock` | 542 | private | Acquires an advisory lock for settings access |
| `script:Release-GlobalSettingsLock` | 566 | private | Releases the advisory settings lock |
| `Read-GlobalSettings` | 586 | public | Reads the global settings file from disk |
| `Write-GlobalSettings` | 762 | public | Writes global settings atomically to disk |
| `Get-GlobalSettings` | 802 | public | Returns the current global settings object |
| `script:Merge-GpsCacheIntoSettings` | 826 | private | Merges GPS cache state into global settings |
| `Initialize-DestDir` | 893 | public | Initializes destination directories and settings |
| `Set-DestCtxUsername` | 1148 | public | Sets destination context username in settings |
| `script:Write-GlobalBatch` | 1195 | private | Writes global batch metadata to settings |
| `Invoke-PipelineFinalLayout` | 1299 | public | Applies the final output layout for a pipeline |
| `Complete-DestDir` | 1370 | public | Completes destination settings and cleanup |

---

## src/helpers/system/GpuDetection.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-PreferredVideoEncoder` | 29 | public | Detects the preferred hardware video encoder |
| `script:Set-GpuSettings` | 116 | private | Saves detected GPU settings for later use |

---

## src/helpers/system/ImageMagickWrapper.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-ImageMagickAvailable` | 17 | public | Checks whether ImageMagick is installed |
| `Invoke-ImageMagick` | 19 | public | Invokes the ImageMagick CLI |

---

## src/helpers/system/InstallMediaProcessing.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Install-MediaProcessing` | 57 | public | Installs required media processing dependencies |
| `Repair-MediaProcessing` | 153 | public | Repairs the media processing installation |

---

## src/helpers/system/LibVipsWrapper.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-WinGetLinkTargetDirectory` | 16 | public | Returns the WinGet link target directory |
| `Test-LibVipsAvailable` | 37 | public | Checks whether libvips is available |
| `Invoke-LibVipsThumbnail` | 93 | public | Generates thumbnails using libvips |

---

## src/helpers/system/LocalLlmWrapper.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `script:Get-BundledLlmModelPath` | 9 | private | Returns the path to bundled local LLM models |
| `Test-LocalLlmAvailable` | 19 | public | Checks if a local LLM runtime is available |
| `Invoke-LocalLlmCompletion` | 43 | public | Invokes local LLM completion for text tasks |
| `Invoke-LocalLlm` | 137 | public | Runs the local LLM inference pipeline |

---

## src/helpers/system/Logging.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `script:Normalize-LogLevel` | 36 | private | Normalizes log level strings |
| `script:Get-DefaultLogFilePath` | 50 | private | Computes the default log file path |
| `Get-DefaultLoggingConfig` | 71 | public | Returns default logging settings |
| `Resolve-LoggingConfigFromBatch` | 87 | public | Resolves logging config from batch metadata |
| `Initialize-ProcessingLogging` | 126 | public | Sets up logging for media processing runs |
| `script:Test-LogEnabledForThreshold` | 189 | private | Checks log threshold eligibility |
| `script:Format-HumanProcessingLogLine` | 201 | private | Formats a human-readable log line |
| `script:Supports-ColorizedInformation` | 297 | private | Detects ANSI color support in the terminal |
| `script:Colorize-ProcessingLogLine` | 306 | private | Applies color to log output |
| `Write-CleanMediaSummaryBlock` | 335 | public | Writes a clean media summary to logs |
| `Write-SnapchatSummaryBlock` | 378 | public | Writes a Snapchat import summary block |
| `Write-TikTokSummaryBlock` | 423 | public | Writes a TikTok import summary block |
| `Start-ProcessingPerfTrace` | 463 | public | Starts performance tracing for processing |
| `script:Format-PerfElapsed` | 484 | private | Formats processing elapsed time |
| `script:Get-PerfStepLabel` | 489 | private | Gets a performance step label |
| `script:Complete-ProcessingPerfStep` | 521 | private | Completes a perf trace step |
| `Stop-ProcessingPerfTrace` | 534 | public | Stops performance tracing |
| `Write-ProcessingPerfStep` | 550 | public | Writes a performance step record |
| `script:Persist-ProcessingPerfToBatch` | 572 | private | Persists perf trace data into batch JSON |
| `script:Write-ProcessingWarning` | 607 | private | Writes a processing warning log entry |
| `Write-ProcessingLog` | 621 | public | Writes a structured processing log entry |
| `script:Test-ProgressRenderEnabled` | 764 | private | Checks whether progress bars should render |
| `script:Get-TerminalHeight` | 778 | private | Gets terminal height for progress display |
| `script:Format-ProgressBar` | 786 | private | Formats a single progress bar string |
| `script:Get-BarDimensions` | 831 | private | Calculates progress bar dimensions |
| `script:Clear-ActiveProgressBars` | 840 | private | Clears active progress bars from the console |
| `script:Render-ActiveProgressBars` | 871 | private | Renders active progress bars in the terminal |
| `Initialize-OrchestratorProgressBar` | 942 | public | Initializes the orchestrator progress bar |
| `Advance-OrchestratorProgressBar` | 966 | public | Advances the orchestrator progress bar |
| `Initialize-StepProgressBar` | 980 | public | Initializes the per-step progress bar |
| `Update-StepProgressBar` | 995 | public | Updates the step progress bar value |
| `Complete-StepProgressBar` | 1010 | public | Completes the step progress bar |
| `Set-StepProgress` | 1028 | public | Sets the current step progress state |
| `Initialize-ChunkProgressBar` | 1053 | public | Initializes the chunk progress bar |
| `Advance-ChunkProgressBar` | 1067 | public | Advances the chunk progress bar |
| `Clear-AllProgressBars` | 1081 | public | Clears all active progress bars |
| `Register-ProcessingCancellationHandler` | 1112 | public | Registers Ctrl+C cancellation handling |
| `Unregister-ProcessingCancellationHandler` | 1144 | public | Unregisters cancellation handling |
| `Test-ProcessingCancellationRequested` | 1168 | public | Checks whether cancellation was requested |
| `Get-ProcessingCancellationSignal` | 1174 | public | Returns the current cancellation signal |

---

## src/helpers/system/MediaUpgrade.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Invoke-ExifTool` | 28 | public | Invokes exiftool for metadata operations |
| `exiftool` | 64 | public | Locates the exiftool executable |
| `Invoke-MediaConvert` | 73 | public | Converts media while preserving pending metadata |
| `Invoke-ImageConvert` | 186 | public | Converts still images while preserving pending metadata |

---

## src/helpers/system/MediaValidation.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-VideoIntegrity` | 10 | public | Checks video integrity via ffmpeg probes |
| `Test-ImageIntegrity` | 22 | public | Checks image integrity via file magic tests |

---

## src/helpers/system/MetadataStore.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Set-PendingMeta` | 21 | public | Queues pending metadata writes without disk I/O |
| `Get-PendingMeta` | 131 | public | Retrieves queued pending metadata |
| `Clear-PendingMeta` | 149 | public | Promotes pending metadata into updated metadata |

---

## src/helpers/system/MetadataWriter.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Write-PendingMeta` | 20 | public | Flushes queued metadata to disk via exiftool argfile |

---

## src/helpers/system/OnnxInference.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-OnnxRuntimeAvailable` | 6 | public | Checks whether ONNX runtime is available |
| `Invoke-OnnxInference` | 25 | public | Runs ONNX inference on input data |
| `Convert-ImageToOnnxTensor` | 162 | public | Converts an image to an ONNX tensor |
| `Convert-OnnxOutputToScore` | 198 | public | Converts ONNX output into a score value |

---

## src/helpers/system/ProcessingTemp.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-ImDiskBackingUsesPagefile` | 20 | public | Tests whether ImDisk backing uses pagefile storage |
| `Invoke-ImDisk` | 28 | public | Invokes the ImDisk CLI |
| `New-RamDiskForConvert` | 117 | public | Creates a RAM disk for conversion staging |
| `Remove-RamDiskForConvert` | 295 | public | Removes an ImDisk RAM disk used for conversion |
| `Remove-ProcessingTempFolder` | 378 | public | Cleans up temporary processing folders |
| `New-ProcessingTempFolder` | 494 | public | Creates temp folders with capacity checks |
| `Get-ProcessingTempAllocation` | 783 | public | Returns current processing temp allocation info |
| `Get-TempCapacityBytes` | 838 | public | Computes required temp capacity in bytes |
| `Suspend-FolderIndexing` | 876 | public | Suspends Windows folder indexing |
| `Resume-FolderIndexing` | 924 | public | Resumes Windows folder indexing |

---

## src/helpers/system/RawTherapeeWrapper.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Test-RawTherapeeAvailable` | 18 | public | Checks whether RawTherapee is available |
| `rawTherapee-cli` | 54 | public | Locates the RawTherapee CLI tool |
| `Invoke-RawTherapee` | 72 | public | Invokes RawTherapee for RAW processing |

---

## src/helpers/system/SecurityScan.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-MpCmdRunPath` | 26 | public | Finds the Windows Defender MpCmdRun path |
| `Test-DefenderAvailable` | 49 | public | Checks whether Defender scanning is available |
| `Invoke-DefenderScan` | 100 | public | Runs a Defender scan on a path |
| `Add-DefenderExclusion` | 241 | public | Adds a Defender exclusion path |
| `Remove-DefenderExclusion` | 285 | public | Removes a Defender exclusion path |
| `Get-ScanThreatRecordsForBatch` | 327 | public | Gets threat records from a batch scan |
| `Invoke-DefenderScanForBatch` | 397 | public | Scans a batch with Defender and returns results |
| `Add-VirusScanResultToBatch` | 421 | public | Adds Defender scan findings to a batch record |

---

## src/orchestrators/Repair-GalleryMedia.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Repair-GalleryMedia` | 2 | public | Orchestrates the full gallery media processing pipeline |

---

## src/orchestrators/Repair-SnapchatMetadata.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Repair-SnapchatMedia` | 95 | public | Orchestrates Snapchat export processing and media pipeline |

---

## src/orchestrators/Repair-TikTokMedia.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Repair-TikTokMedia` | 56 | public | Orchestrates TikTok export processing and media pipeline |

---

## src/orchestrators/Repair-InstagramMetadata.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Repair-InstagramMedia` | 68 | public | Orchestrates Instagram export processing and media pipeline |

---

## src/Repair-MediaFiles.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Repair-MediaFiles` | 1 | public | Top-level entrypoint for repair media file workflows |
| `Invoke-RepairMediaTimedStep` | 27 | public | Runs a timed repair step in the workflow |

---

## src/steps/AddEmbeddedThumbnail.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Add-EmbeddedThumbnail` | 35 | public | Embeds thumbnails into images and videos |

---

## src/steps/Check-Integrity.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Check-Integrity` | 32 | public | Verifies media file integrity |

---

## src/steps/ConvertMovToMp4.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Convert-MovToMp4` | 33 | public | Converts MOV files to MP4 with metadata preservation |

---

## src/steps/ConvertRawToDng.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Convert-RawToDng` | 46 | public | Converts RAW images to DNG |

---

## src/steps/ConvertStillMedia.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Convert-StillMedia` | 46 | public | Converts still images to target formats |

---

## src/steps/Detect-ArtMedia.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Detect-ArtMedia` | 5 | public | Detects art-style media in the pipeline |
| `Get-ArtImageFeatures` | 171 | public | Extracts art image features from media |
| `Update-ArtRecordFromOnnx` | 202 | public | Updates art metadata from ONNX output |
| `Invoke-ArtPhiFallback` | 233 | public | Invokes fallback art classification logic |
| `Search-ArtOverlayOriginal` | 269 | public | Searches for annotated art overlay originals |
| `Write-ArtPendingMeta` | 296 | public | Writes art metadata to pending writes |

---

## src/steps/Detect-BlurImages.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Detect-BlurImages` | 1 | public | Detects blurred images in a batch |
| `Get-RecordKeywords` | 32 | public | Gets keywords for blur detection records |
| `Should-SkipBlurDetection` | 68 | public | Determines whether blur detection should be skipped |

---

## src/steps/Detect-NsfwImages.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Detect-NsfwImages` | 12 | public | Detects NSFW images in a batch |

---

## src/steps/EnrichMediaMetadata.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Enrich-MediaMetadata` | 53 | public | Enriches media metadata from auxiliary sources |

---

## src/steps/Find-MediaDuplicates.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Find-MediaDuplicates` | 46 | public | Finds duplicate media files in a batch |

---

## src/steps/Find-NearDuplicates.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Find-NearDuplicates` | 4 | public | Finds near-duplicate media files |

---

## src/steps/Invoke-AiEnrichment.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Invoke-AiEnrichment` | 4 | public | Invokes the AI enrichment step |

---

## src/steps/Invoke-OutputLayout.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Invoke-OutputLayout` | 59 | public | Applies final output layout for processed files |

---

## src/steps/Invoke-SessionBackfill.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Invoke-SessionBackfill` | 4 | public | Runs session backfill operations |

---

## src/steps/InvokeUnzipMedia.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Invoke-UnzipMedia` | 4 | public | Extracts media from zip archives |

---

## src/steps/Rename-Files.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Rename-Videos` | 30 | public | Renames video files according to policy |
| `Rename-Photos` | 302 | public | Renames photo files according to policy |
| `Rename-Screenshots` | 563 | public | Renames screenshot files |
| `Rename-LivePhotos` | 721 | public | Renames Live Photo image/video pairs |

---

## src/steps/RepairExifMetadata.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Build-NeighborOffsetMap` | 19 | public | Builds an offset map used for EXIF date repair |
| `Repair-ExifMetadata` | 77 | public | Repairs EXIF metadata for media files |

---

## src/steps/RepairFileExtensions.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Repair-FileExtensions` | 18 | public | Repairs file extensions based on media type |

---

## src/steps/Sync-StackMetadata.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Sync-StackMetadata` | 4 | public | Synchronizes stack metadata across related files |

---

## src/steps/SyncFileDates.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Sync-FileDates` | 1 | public | Synchronizes filesystem timestamps with EXIF dates |

---

## src/steps/Write-MediaMetadata.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Write-MediaMetadata` | 39 | public | Writes pending metadata back to media files |

---

## src/tools/Ensure-LibVips.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-WinGetLinkTargetDirectory` | 4 | public | Returns the WinGet link target directory |
| `Get-KnownLibVipsDirectories` | 25 | public | Returns known libvips install directories |
| `Find-LibVipsBinDirectory` | 52 | public | Finds the libvips binary directory |
| `Add-DirectoryToPath` | 63 | public | Adds a directory to the PATH environment variable |
| `Ensure-LibVips` | 80 | public | Ensures libvips is installed and available |

---

## src/tools/install-content-moderation.ps1

| Function | Line | Scope | Purpose |
| --- | --- | --- | --- |
| `Get-PythonCommand` | 6 | public | Returns the Python executable command for moderation tools |

# Metadata Field Reference

> Authoritative field definitions live in `src/helpers/MetadataSchema.ps1` (`Get-MetadataFieldSchema`). Only pass field names from that schema to `Set-PendingMeta`. Field names are case-sensitive.

## Date fields (images + videos unless noted)

- `AllDates` — pseudo-tag: sets `DateTimeOriginal` + `CreateDate` + `MediaCreateDate` in one call
- `DateTimeOriginal` — primary capture date (images)
- `CreateDate` — fallback capture date
- `MediaCreateDate` — video creation date (videos only)
- `XMP:CreateDate`, `XMP:DateCreated`, `XMP-photoshop:DateCreated`
- `IPTC:DateCreated`, `IPTC:TimeCreated` — must be written as a pair
- `OffsetTime`, `OffsetTimeOriginal`, `OffsetTimeDigitized` — images only; never write to video files
- `SubSecDateTimeOriginal` — subsecond precision; images only
- `FileModifyDate`, `FileCreateDate`, `FileAccessDate` — filesystem timestamps

## Location fields

- `XMP-photoshop:City`, `XMP-iptcCore:City`, `IPTC:City`
- `XMP-photoshop:State`, `XMP-iptcCore:ProvinceState`, `IPTC:Province-State`
- `XMP-photoshop:Country`, `XMP-iptcCore:CountryName`, `IPTC:Country-PrimaryLocationName`
- `XMP-iptcCore:CountryCode`, `IPTC:Country-PrimaryLocationCode`

## Attribution fields

- `XMP:Creator`, `IPTC:By-line`, `EXIF:Artist`
- `XMP:Description`, `IPTC:Caption-Abstract`, `XMP-dc:Description`, `EXIF:ImageDescription`
- `XMP:Source`, `IPTC:Source`
- `XMP:Rights`, `EXIF:Copyright`
- `XMP:ImageUniqueID`, `XMP-dc:Identifier`

## Keywords & people (append-only via `-AppendKeywords` / `-AppendPeopleInImage`; never as raw Fields)

- `IPTC:Keywords`, `XMP:Subject` — keywords
- `XMP-iptcExt:PersonInImage` — people tags

## Rights / licensing (written by `Add-RightsFields`, not inline)

- `XMP-plus:DataMining#`, `XMP-xmpRights:Marked`, `XMP-plus:ImageFileConstraints`, `XMP-xmpRights:UsageTerms`

## Other

- `IPTC:CodedCharacterSet` — always `\x1b%G` (UTF-8)
- `XMP-crs:Temperature` — color temperature (integer Kelvin)
- `IPTCDigest=new` — set automatically by `Write-PendingMeta`; do not set manually

## Required value formats

- EXIF date: `YYYY:MM:DD HH:MM:SS` (colons in date part, space separator) — not ISO 8601, not dashes
- Timezone offset: `+HH:MM` or `-HH:MM` (must match `^[+-]\d{2}:\d{2}$`)
- IPTC date: `YYYYMMDD`; IPTC time: `HHMMSS+HHMM` or `HHMMSS-HHMM`

## Downstream consumer field requirements

### PhotoPrism
- `DateTimeOriginal` (EXIF) and `MediaCreateDate` (video) for timeline placement
- `GPSLatitude`/`GPSLongitude` for geo-clustering
- `XMP:Subject` / `IPTC:Keywords` for face and label tags
- Sidecar `.xmp` files must remain co-located with source files

### Microsoft Photos
- `DateTaken` (maps from `DateTimeOriginal`) for album grouping
- `FileModifyDate` / `FileCreateDate` for sort-order fallback
- `XMP-iptcExt:PersonInImage` for People tagging
- Filesystem timestamps must match EXIF dates (`Sync-FileDates` satisfies this)

### Adobe Lightroom
- `DateTimeOriginal` + `OffsetTimeOriginal` for capture time and timezone
- XMP sidecars (`.xmp`) for edits and ratings
- `IPTC:Keywords` / `XMP:Subject` for keyword panels
- `XMP:Rating` for star ratings
- `XMP:CreateDate` and `IPTC:DateCreated`+`IPTC:TimeCreated` must be consistent

## Guiding write rules

- Always write `DateTimeOriginal`, `CreateDate`, and `MediaCreateDate` together — use `AllDates` where applicable.
- Always write `OffsetTimeOriginal` alongside `DateTimeOriginal` when a timezone is known (images only).
- Always keep `FileModifyDate` in sync with `DateTimeOriginal` via `Sync-FileDates`.
- Never strip or overwrite existing XMP sidecar files unless explicitly replacing them.
- When writing GPS coordinates, always write `GPSLatitude`, `GPSLongitude`, `GPSLatitudeRef`, and `GPSLongitudeRef` together.

# Copilot Test Data Requirements

Purpose: document the required test fixtures and generation rules for EXIF and Live Photo coverage used by unit and integration tests.

Required file types
- Images: JPEG (.jpg/.jpeg), HEIC (.heic)
- Videos: MOV (.mov), MP4 (.mp4)

EXIF/XMP fields to exercise
- DateTimeOriginal
- CreateDate
- MediaCreateDate
- ModifyDate
- XMP:CreateDate
- XMP:DateCreated

Edge cases to include
- Invalid EXIF dates (e.g., `0000:00:00 00:00:00`)
- Missing fields (e.g., missing `XMP:CreateDate`)
- Inconsistent dates across fields (DateTimeOriginal != MediaCreateDate != CreateDate)
- Quoted dates and malformed strings (e.g., `"2020-10-07 01:48:19"`, `Captured 2020-10-07 01:48:19`)
- ISO 8601 timezone offsets (e.g., `+02:00`, `-05:00`)
- Milliseconds in timestamps (e.g., `2020-10-07 01:48:19.123`)
- Live Photo basename variants: canonical (`IMG_1234`), space suffix (`IMG_1234 (1)`), dash suffix (`IMG_1234-1`)
- MP4-specific MediaCreateDate coverage

Naming conventions
- `fixture_<issue>_<type>_<id>.<ext>` (e.g., `fixture_invalid0000_IMG_01.jpg`)

Test harness notes
- Fixtures are generated at test runtime by `tests/helpers/Generate-SystemFixtures.ps1` when `Reset-TestData -Target System` is used.
- A `fixtures.json` manifest is stored in `tests/test-data/system/` describing intended EXIF values for each fixture.
- Unit tests should use the manifest to assert expected behaviors without requiring `exiftool`.
- Integration tests that require real EXIF must ensure `exiftool` is available; tests skip gracefully otherwise.

CI guidance
- CI should run `Reset-TestData -Target System` before non-integration tests to ensure consistent fixtures.
- Keep a small curated set of fixtures to balance coverage and CI runtime.

Maintenance
- Update this document whenever new date-handling logic or Live Photo behavior is added.
- Contributors adding features that touch EXIF should add corresponding entries in `fixtures.json` and tests referencing them.

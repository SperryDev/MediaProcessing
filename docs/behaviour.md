# Behaviour of the PowerShell module

Source paths in this file and in `behaviour/` refer to the module, which is kept outside this repository.

The rules the C# version is checked against. Each rule in the files below is tagged `keep`, `change` or `bug`.

- [Core steps](behaviour/core-steps.md)
- [Metadata, repair, geocoding, hashing](behaviour/metadata.md)
- [Pipelines](behaviour/pipelines.md)
- [AI steps, tools, settings](behaviour/ai-and-tools.md)

The inventory was written from the source by reading it; a `bug` tag is a finding to confirm with a test before
relying on it. Camera profiles, colour profiles, lens lookup and `MediaUpgrade` are not covered yet and are
added by the units that port them.

## Intended changes

Each one also gets an entry in [allowed-differences.json](../src/Cli/tests/fixtures/allowed-differences.json) when a
comparison first shows it.

- A source file is removed only after its delivered output is verified, as the last step of a run.
- No output ever overwrites an existing file.
- Near duplicates and corrupt files are moved with a journal and can be restored.
- No Defender exclusions are added.
- No RAM disk is created.
- The language model never writes placeholder text.
- Borderline blur is reported as uncertain, not unrecoverable.
- Existing libraries are rescanned; old batch JSON is not imported.
- A file with no capture date takes its last-write time and is tagged `pipeline:date-estimated:filetime`. It no
  longer takes 2003-07-04 12:00, the old placeholder. Where the file is copied, that time is the copy time.
- A file with no extension is named by its content when the content is a still or video: JPEG, PNG, WebP, GIF,
  BMP, JPEG XL, HEIC/HEIF, AVIF, MOV, MP4, M4V, 3GP, AVI and MKV. TIFF-based raw files are not sniffed, because an
  extensionless raw file would be named `.tif`.

## Capturing

```powershell
pwsh -File tools/New-Fixtures.ps1 -OutputRoot D:\MediaProcessing\scratch\golden\fx
pwsh -File tools/Invoke-Capture.ps1 -FixturePath D:\MediaProcessing\scratch\golden\fx\gallery -WorkPath D:\MediaProcessing\scratch\golden\run -ModulePath <module>\src
pwsh -File tools/Export-Snapshot.ps1 -Path D:\MediaProcessing\scratch\golden\run\dest -SnapshotPath dest.json
```

The committed module stops at its first step (`Copy-ToTemp.ps1` flattens its summary rows), so the capture
runs a patched copy. `capture.json` records the patch, tool versions and time zone. Two runs gave identical
media output; only run state and logs differed, and those are left out of snapshots.

On the gallery fixtures only the Live Photo video reaches `media/library` (as MP4) with a sidecar, one file
goes to `Corrupt`, and the other stills stay in the source folder unprocessed.

## Fixture cases

Covered by the synthetic gallery fixtures: capture date, no date, duplicate with a `(1)` suffix, wrong
extension, Live Photo pair by name, standalone video.

Still needed, added with the unit that uses them: Apple `ContentIdentifier`, HEIC, RAW and DNG, maker notes,
GPS (with the network stubbed), Snapchat `Software` protobuf and export zips, Instagram and TikTok exports,
screenshots, burst names, corrupt video. Real exports are used only if supplied.

## Duplicate rules in the C# version

- Exact match: same pixels or streams; metadata is ignored.
- Near match: perceptual hash within 10 bits, histogram correlation at least 0.85 and the same aspect (0.02).
- Never a near match: burst shots, edited files, or two different `DateTimeOriginal` values.
- Keeper: most pixels, then format (RAW, TIFF, PNG, HEIC, JPEG, other), then size, then having a date, then name.
- A file already in the library wins over an incoming one, except that a sub-gallery file wins over the main
  library.
- The keeper takes any tags it lacks from the other file before that file moves. `restore-duplicates` puts them
  back.
- The PowerShell XMP sidecar is a text dump written by `exiftool -w! .xmp`, not XMP. The C# version writes real
  XMP and never overwrites an existing sidecar.

## Export pipelines in the C# version

- Export times are UTC and are written with their offset, or in the home time zone when one is set.
- Anything a file already records (date, position) wins over the export.
- Text is repaired only when it reads back as valid UTF-8.
- Instagram and Snapchat go to the library; TikTok goes to a gallery named after the user.

## Image analysis in the C# version

- NSFW uses NudeNet 320n. Each label group has its own threshold (explicit and topless 0.5, suggestive 0.65).
- Videos are judged on three frames (10, 50 and 90 percent), not the first one.
- Dedup: an exception from duplicate detection is logged in the run's errors and the run continues with no duplicates removed. PowerShell rethrows and stops the run.
- Scene input is raw RGB 0-255; the scene model normalises inside. Art input uses the CLIP mean and deviation. Outfit input is plain /255 scaling, with no mean or deviation (rule a30).
- Outfit: a file name or shape cannot lift a picture with no visible clothing over the threshold.
- Outfit: a picture without a detected face is scored too; the module skipped it.
- Blur between the two limits is `pipeline:quality:uncertain-blur`, not unrecoverable.
- A missing model skips that analysis with a warning; no substitute result is written.

## Captions from the local model

- Text only: the model sees the date, city, country, scene and people, never the picture.
- Eligible: no caption yet and at least two of city, country, scene and people.
- Threshold 0.7 (the model's own confidence), 2 minutes per file, 30 minutes per run.
- Nothing is written for an unreadable or unsure answer, a timeout or a missing model.

## Raw files ImageMagick cannot decode

- A `.dng` it refuses (JPEG XL tiles) is intact when every tile or strip lies inside the file.
- Analysis reads the file's embedded JPEG preview.
- A PNG whose only fault is an out-of-range timestamp is intact.

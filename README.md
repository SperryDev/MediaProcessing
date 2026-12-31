# MediaProcessing

Sorts, converts, renames and describes photos and videos, and imports Snapchat, Instagram and TikTok data exports.
It is the rewrite of an earlier PowerShell module, which is not part of this repository; keep it as the fallback until
this version has been tried on a real library.

## Package

One NuGet package, `MediaProcessing`, holds the libraries. The command-line program is separate.

| Assembly | Holds |
|---|---|
| `MediaProcessing.Core` | Pipeline, contracts, models, metadata, duplicates, renaming, repair, output |
| `MediaProcessing.Analysis` | Image analysis and captions with local models |
| `MediaProcessing.Conversion` | Format conversion and thumbnails |
| `MediaProcessing.Exports` | Snapchat, Instagram and TikTok export importers |

## How it works

Files are copied to a work folder and checked; duplicates are set aside; dates and names are repaired; the optional
analysis adds descriptions; formats are converted; and each result is verified after delivery. Originals are touched
only after that check. Core runs the pipeline through contracts, and the program supplies the other components.

## Install

```powershell
dotnet publish src/Cli/src -c Release -r win-x64 --self-contained -o <folder>
```

Then `MediaProcessing.Cli doctor` lists the external tools (ExifTool, FFmpeg, ImageMagick, Defender), and
`MediaProcessing.Cli install` installs the missing or old ones with winget.

## Use

```powershell
MediaProcessing.Cli <folder> --dest <output> --originals keep
```

The default is to delete each original after its copy is verified. Use `--originals keep` until you trust it.
`--help` lists the other options and commands.

## Settings

`%LOCALAPPDATA%\MediaProcessing\settings.json`, or the file named by `MEDIAPROCESSING_SETTINGS`.

| Key | Meaning | Default |
|---|---|---|
| `originals` | `delete`, `keep` or `move-aside` | `delete` |
| `tempRoot` | Work folder | system temp |
| `networkLookups` | Place names (OpenStreetMap: Nominatim, and Overpass for the venue within 50 m) and model downloads | `true` |
| `homeTimeZone` | Time zone for dates without one | none |
| `outputLayout` | `PhotoPrism`, `Flat`, `Lightroom`, `GooglePhotos`, `MicrosoftPhotos`, `ByMode`, `None` | `PhotoPrism` |
| `ai` | Any of `nsfw`, `face`, `scene`, `art`, `outfit`, `blur`, `llm` | `nsfw`, `art`, `blur`, `llm` |
| `modelPaths` | Model files by name; needed for `art` and `scene` only when the build embedded none (`docs/models.md`) | none |
| `videoEncoderPreference` | Encoders to try in order: `av1_nvenc`, `h264_nvenc`, `hevc_nvenc`, `h264_amf`, `hevc_amf`, `h264_qsv`, `hevc_qsv`, `libx264` | that order |
| `aiThresholds` | Scores a finding needs, by name: `explicit`, `topless`, `nudeBeach`, `suggestive`, `art`, `artBorderline`, `outfit` | 0.5, 0.5, 0.5, 0.65, 0.6, 0.45, 0.45 |
| `removeZipsUnattended` | Whether delivered source zips are removed when there is nobody to ask. At a console the run asks first | `false` |
| `jpegQuality` | Quality of converted pictures, 1 to 100 | 90 |
| `modelFolder` | Downloaded models | `%LOCALAPPDATA%\MediaProcessing\models` |

Models and their licences: [docs/models.md](docs/models.md). NudeNet is AGPL-3.0 and the outfit model is
non-commercial.

See also [docs/behaviour.md](docs/behaviour.md) and [docs/open-items.md](docs/open-items.md).

## Build and test

```powershell
dotnet build MediaProcessing.slnx
```

```powershell
dotnet test MediaProcessing.slnx
```

The tests need ExifTool, FFmpeg and ImageMagick.

## Branches

Work branches merge into `wip`, `wip` into `dev`, and `dev` into `main` by pull request. `main` is the released code.

## Publishing

CI builds, tests and packs every pull request. A push to `main` also publishes the package to GitHub Packages. The
version comes from `version.json`.

## Licence

AGPL-3.0. See [LICENSE](LICENSE).

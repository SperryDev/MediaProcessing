# MediaProcessing (C#)

The rewrite of the earlier PowerShell module. The module is not part of this repository; keep it as the fallback until
this version has been tried on a real library.

## Build and install

```powershell
dotnet test MediaProcessing.slnx
```

```powershell
dotnet publish src/MediaProcessing.Cli -c Release -r win-x64 --self-contained -o <folder>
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
| `networkLookups` | Place names and model downloads | `true` |
| `homeTimeZone` | Time zone for dates without one | none |
| `outputLayout` | `PhotoPrism`, `Flat`, `Lightroom`, `GooglePhotos`, `MicrosoftPhotos`, `ByMode`, `None` | `PhotoPrism` |
| `ai` | Any of `nsfw`, `face`, `scene`, `art`, `outfit`, `blur`, `llm` | `nsfw`, `art`, `blur`, `llm` |
| `modelPaths` | Model files by name; required for `art` and `scene` | none |
| `modelFolder` | Downloaded models | `%LOCALAPPDATA%\MediaProcessing\models` |

Models and their licences: [docs/models.md](docs/models.md). NudeNet is AGPL-3.0 and the outfit model is
non-commercial.

See also [docs/behaviour.md](docs/behaviour.md) and [docs/open-items.md](docs/open-items.md).

# Examples

This folder contains small example scripts showing how to use the `MediaProcessing` module in common scenarios.

Files:

- `Repair-GalleryMedia_example.ps1` — Full example: run the canonical `Import-MediaFiles -Perf` pipeline (EXIF repair, MOV→MP4 conversion, date sync, and renaming) using folder-based invocation.
- `Rename-Photos_example.ps1` — Small example showing `Import-MediaFiles -Perf -Step Rename` operating on a folder (`-Path`).
- `Rename-Screenshots_example.ps1` — Small example showing `Import-MediaFiles -Perf -Step Screenshots` operating on a folder (`-Path`).
- `Rename-Videos_example.ps1` — Small example showing `Import-MediaFiles -Perf -Step Rename` operating on a folder (`-Path`).
- `Rename-LivePhotos_example.ps1` — Small example showing `Import-MediaFiles -Perf -Step Rename` operating on a folder (`-Path`).
- `Convert-MovToMp4_example.ps1` — Example showing how to convert MOV to MP4 using `Import-MediaFiles -Perf -Step Convert` (checks `Test-FFmpegAvailable`).
- `Sync-FileDates_example.ps1` — Example showing how to run `Import-MediaFiles -Perf -Step Sync` to synchronize filesystem timestamps to EXIF dates.
- `Repair-ExifMetadata_example.ps1` — Example showing how to run `Import-MediaFiles -Perf -Step Repair`.

Usage snippets (quick reference):

- Run the full pipeline (EXIF repair, MOV→MP4 conversion, date sync, and renaming):

    .\Repair-GalleryMedia_example.ps1 -Path 'C:\MyPhotos'

- Convert MOVs and keep originals:

    .\Convert-MovToMp4_example.ps1 -Path 'C:\MyPhotos' -DeleteOriginal:$false

Usage snippets (quick reference):

- Run the full pipeline (EXIF repair, MOV→MP4 conversion, date sync, and renaming):

    .\Repair-GalleryMedia_example.ps1 -Path 'C:\MyPhotos'

- Convert MOVs and keep originals:

    .\Convert-MovToMp4_example.ps1 -Path 'C:\MyPhotos' -DeleteOriginal:$false

- Generate JSON batch and rename images:

    .\Rename-Photos_example.ps1 -Path 'C:\MyPhotos'

Notes:

- The examples assume you work from the repository root and import `src/MediaProcessing.psm1` directly. In production, install the module and import from a module path.

- `exiftool` is required for CSV generation and EXIF-dependent steps. `ffmpeg` is required for MOV->MP4 conversion.

- These scripts are intended to be non-interactive and CI-friendly. Review and test in a safe copy of your library before running on important data.

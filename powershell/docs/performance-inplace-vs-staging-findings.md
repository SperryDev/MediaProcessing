# Performance Findings: In-Place vs HDD->NVMe vs HDD->RAM

Date: 2026-05-17 (primitives); 2026-05-18 (full pipeline run)

## Scope
These findings compare three execution strategies for the media pipeline:

1. In-place on source HDD (E:)
2. Stage HDD -> NVMe, process on NVMe
3. Stage HDD -> RAM disk, process in RAM, write back to NVMe

The intent is to determine when staging is actually faster at large scale (up to 100K files).

Default assumption for decisions in this document: full pipeline execution (metadata + rename + MOV conversion where present), not metadata-only runs.

## Measured primitives (this machine)
- RAM disk init: 24.39 s
- RAM disk throughput: read 3894 MB/s, write 3639.7 MB/s
- NVMe throughput (F:): read 6141 MB/s, write 4195.2 MB/s
- HDD throughput (E:) cold read: 286.1 MB/s
- exiftool write cost:
  - NVMe: 11.79 ms/file (first run), 5.67 ms/file (second run)
  - HDD: 9.77 ms/file (first run), 5.34 ms/file (second run)

Important note: HDD values near 4-5 GB/s seen in one run are page-cache effects and not true disk throughput.

## Key interpretation
- exiftool behavior is mostly interpreter/CPU overhead, not disk-bound, for these per-file writes.
- For metadata-heavy pipelines, copy overhead dominates and staging usually loses.
- For conversion-heavy pipelines on HDD sources, staging can win because conversion I/O is large.

---

## Actual pipeline timing — measured run (2026-05-18)

**Conditions:**

- Source: E:\SampleSet (HDD), random sample of 500 files, 2,047 MB
- Strategy selected: stage-to-fast-local (HDD source + 14% MOV share → C:\MediaProcessingTemp)
- Temp allocation fell back to in-place (C:\ headroom check returned 2 GB cap); pipeline ran in-place on E:\
- Wall clock: 450.3 s for 500 files
- Scale factor to full SampleSet: 118,415 / 500 = 236.8×

**Per-step breakdown:**

| Step | Sample (s) | ms/file | At 118k files (min) |
|---|---:|---:|---:|
| Copy-ToTemp | 15.4 | 30.8 | 60.8 |
| Convert-RawToDng | 0.1 | 0.3 | 0.5 |
| Find-MediaDuplicates | 10.2 | 20.3 | 40.2 |
| Check-Integrity | 58.6 | 117.2 | 231.8 |
| Repair-ExifMetadata | 21.2 | 42.4 | 83.9 |
| Rename-Photos | 6.1 | 12.3 | 24.2 |
| Rename-Screenshots | 1.8 | 3.5 | 7.0 |
| Rename-Videos | 2.9 | 5.8 | 11.4 |
| Rename-LivePhotos | 0.5 | 1.0 | 1.9 |
| Find-NearDuplicates | 19.9 | 39.8 | 78.6 |
| Sync-StackMetadata | 1.1 | 2.3 | 4.5 |
| Invoke-AiEnrichment | 0.2 | 0.3 | 0.6 |
| Enrich-MediaMetadata | 2.6 | 5.2 | 10.2 |
| Write-MediaMetadata | 19.4 | 38.8 | 76.6 |
| Invoke-SessionBackfill | 3.1 | 6.2 | 12.4 |
| **Add-EmbeddedThumbnail** | **79.8** | **159.5** | **315.5** |
| Convert-MovToMp4 | 0.0 | 0.1 | 0.1 |
| **Detect-ArtMedia** | **104.9** | **209.8** | **414.9** |
| **Convert-StillMedia** | **34.9** | **69.9** | **138.2** |
| Detect-NsfwImages | 0.0 | 0.1 | 0.1 |
| Sync-FileDates | 5.4 | 10.8 | 21.4 |
| Copy-Back | 10.1 | 20.1 | 39.8 |
| CrossLibraryDedup | 17.1 | 34.3 | 67.8 |
| **TOTAL (sum of steps)** | **415.4** | | **1,638 min (27.3 h)** |
| **TOTAL (wall clock)** | **450.3** | | **1,778 min (29.6 h)** |

**Notes on this run:**

- Convert-MovToMp4 shows near-zero because the 70 MOVs in the sample were all Live Photo videos (got LIVE_ prefix from Rename-LivePhotos) and were skipped. A dataset with standalone MOV files would add significant time here.
- Convert-StillMedia (34.9 s) re-encoded 336 still images (JPEG/HEIC → JPEG). This is a CPU-bound step; time scales with number of images, not MOV count.
- Detect-ArtMedia (104.9 s for 405 images) is the single largest CPU bottleneck at scale.
- Add-EmbeddedThumbnail (79.8 s) is the second largest; scales with image + video count.
- Check-Integrity (58.6 s) is heavier than expected — runs a content hash on every file.
- Extrapolations assume linear scaling. Find-NearDuplicates and CrossLibraryDedup scale worse than linear as dataset grows.

**Top 5 bottlenecks at 118k-file scale:**

1. Detect-ArtMedia — 6.9 h
2. Add-EmbeddedThumbnail — 5.3 h
3. Convert-StillMedia — 2.3 h
4. Check-Integrity — 3.9 h
5. Write-MediaMetadata — 1.3 h

---

## Model-based projections (cold HDD, for reference)

These were computed from primitives before the full pipeline run above. Kept for comparison.

Assumptions:
- Avg file size: 5 MB
- Full-pipeline conversion mix: 15% MOV, avg MOV size 50 MB

| Dataset | Files | Metadata: HDD | Metadata: HDD->NVMe | Metadata: HDD->RAM | Conversion: HDD | Conversion: HDD->NVMe | Conversion: HDD->RAM |
|---|---:|---:|---:|---:|---:|---:|---:|
| 50 GB | 10,240 | 2.05 min | 4.74 min | 5.31 min | 11.00 min | 5.16 min | 6.13 min |
| 100 GB | 20,480 | 4.10 min | 9.48 min | 10.21 min | 21.99 min | 10.31 min | 11.85 min |
| 200 GB | 40,960 | 8.19 min | 18.96 min | 20.01 min | 43.98 min | 20.63 min | 23.30 min |
| 500 GB | 102,400 | 20.48 min | 47.41 min | 49.42 min | 109.96 min | 51.57 min | 57.64 min |

**Discrepancy with actual run:** The model projected ~110 min for 100k files on HDD. The actual measured wall clock extrapolates to ~1,778 min. The model only accounted for I/O (copy + exiftool write). It missed the CPU-bound steps entirely: Detect-ArtMedia, Add-EmbeddedThumbnail, Convert-StillMedia, and Check-Integrity together account for ~18 h of the 27 h total.

## 100K-file guidance (full pipeline default)
At about 100K files (roughly 500 GB at 5 MB avg):

- Metadata-only pipeline (reference only):
  - Best: in-place on HDD
  - HDD->NVMe and HDD->RAM are slower due to copy overhead

- Full pipeline with conversion mix (default decision case):
  - Best: HDD->NVMe staging
  - Second: HDD->RAM staging
  - Worst: in-place on HDD
  - **Actual measured total: ~28–30 h on HDD in-place for a mixed 500-file sample**

## Practical thresholds (full pipeline)
- HDD->NVMe beats HDD in-place when conversion load is meaningful (about >=5-6% MOV share under this model).
- HDD->RAM can beat HDD in-place for conversion-heavy workloads, but usually trails HDD->NVMe because of RAM init and extra staging overhead.
- On NVMe sources, in-place remains preferred in current measurements.
- CPU-bound steps (Detect-ArtMedia, Add-EmbeddedThumbnail, Convert-StillMedia) dominate total runtime at scale and are unaffected by storage strategy.

## Operational recommendation
Use strategy selection with full pipeline as the default:

1. HDD source + full pipeline: stage to NVMe when MOV share is >=5-6%.
2. HDD source + full pipeline but low conversion share: prefer in-place.
3. RAM disk: reserve for cases where NVMe scratch is unavailable and RAM headroom is high.
4. To reduce total runtime at 100k+ scale, focus on parallelizing or skipping the CPU-bound steps (Detect-ArtMedia, Add-EmbeddedThumbnail, Convert-StillMedia) — these matter far more than storage strategy.

## Repro artifacts

- research/Measure-PipelineTiming.ps1 — full pipeline timing script (run against SampleSet sample)
- research/Measure-InPlaceVsRamDiskCrossover.ps1
- research/PerfLog_Crossover_20260517_150538.csv
- research/PerfLog_Crossover_Primitives_20260517_150538.csv
- research/PerfLog_RamDiskVsInPlace_20260517_143859.csv
- research/PerfLog_RamDiskVsInPlace_20260517_144150.csv
- research/PerfLog_RamDiskVsInPlace_20260517_145203.csv

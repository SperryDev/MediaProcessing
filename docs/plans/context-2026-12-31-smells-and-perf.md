## goal 2026-12-31 22:18
Remove the code smells and performance problems found in the MediaProcessing review: dedup re-reads and unbounded parallelism, sync-over-async without cancellation, quadratic pairing and rename loops, and the 878-line GalleryPipeline. Each unit starts with a failing test and keeps existing behaviour unchanged.


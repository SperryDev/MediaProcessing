## goal 2026-12-31 22:18
Remove the code smells and performance problems found in the MediaProcessing review: dedup re-reads and unbounded parallelism, sync-over-async without cancellation, quadratic pairing and rename loops, and the 878-line GalleryPipeline. Each unit starts with a failing test and keeps existing behaviour unchanged.

## goal 2027-01-01 03:00
Remove smells and performance problems in MediaProcessing, and move the composition and environment reads out of Core so a service, GUI or MCP host can supply settings and folders. Unit 13 makes Core take a Settings instance and folder paths instead of reading the user profile.


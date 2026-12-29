using MediaProcessing.Core.Analysis;

namespace MediaProcessing.Core.Models;

/// <summary>A single pipeline step run on its own.</summary>
public enum StepKind { Repair, Rename, Convert, Enrich, Sync, Thumbnail, Integrity, Nsfw, Screenshots }

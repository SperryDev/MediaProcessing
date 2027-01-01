namespace MediaProcessing.Core.Models;

/// <summary>Command line choices for one run. A null <see cref="Originals"/> leaves the decision to the settings.</summary>
public sealed record RunOptions(
    string Source,
    string Destination,
    PipelineKind Pipeline,
    StepKind? Step,
    string? GalleryName,
    string? GalleryPath,
    OriginalsPolicy? Originals,
    bool Perf,
    bool DryRun,
    bool Force = false);

namespace MediaProcessing.Core;

/// <summary>Which export layout a run processes.</summary>
public enum PipelineKind { Gallery, SubGallery, Snapchat, Instagram, TikTok }

/// <summary>A single pipeline step run on its own.</summary>
public enum StepKind { Repair, Rename, Convert, Enrich, Sync, Thumbnail, Integrity, Nsfw, Screenshots }

/// <summary>
/// How delivered files are arranged and which sidecars they get. ByMode keeps the source's folders.
/// </summary>
public enum OutputLayout { PhotoPrism, Flat, Lightroom, GooglePhotos, MicrosoftPhotos, ByMode, None }

/// <summary>What happens to a source file once its output is verified.</summary>
public enum OriginalsPolicy { DeleteAfterVerify, Keep, MoveAside }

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
    bool DryRun);

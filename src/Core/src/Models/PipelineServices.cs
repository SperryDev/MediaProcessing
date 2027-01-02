using System.Globalization;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Models;

/// <summary>What the pipeline needs from outside. <see cref="Scan"/> returns false when a threat is found.</summary>
public sealed record PipelineServices(
    IProcessRunner Runner, ExifToolSession ExifTool, Geocoder Geocoder,
    Func<string, CancellationToken, Task<bool>> Scan)
{
    public long ChunkBytes { get; init; } = 2L * 1024 * 1024 * 1024;

    /// <summary>The runner for checks that run side by side (fingerprints, integrity). Null uses <see cref="Runner"/>.</summary>
    public IProcessRunner? ParallelRunner { get; init; }

    public IProcessRunner ConcurrentRunner => ParallelRunner ?? Runner;

    public required IReadOnlyList<IExportImporter> Importers { get; init; }

    public required Func<IMediaConverter> CreateConverter { get; init; }

    public required Func<IThumbnailer> CreateThumbnailer { get; init; }

    /// <summary>Asks whether delivered zips may be removed. Null means there is nobody to ask.</summary>
    public Func<IReadOnlyList<string>, OriginalsPolicy, bool?> AskAboutZips { get; init; } = (_, _) => null;

    /// <summary>Makes the fingerprinter for duplicate detection from the process runner; null uses <see cref="MediaFingerprinter"/>.</summary>
    public Func<IProcessRunner, IFileFingerprinter>? CreateFingerprinter { get; init; }

    /// <summary>Image analysis; null leaves it out.</summary>
    public IImageAnalyzer? Analyzer { get; init; }

    /// <summary>Caption writing; null leaves it out.</summary>
    public ICaptionWriter? Captions { get; init; }

    /// <summary>Told the name of each step as it starts.</summary>
    public Action<string> OnStep { get; init; } = _ => { };

    /// <summary>Typed events for a host; null sends none. Set with <see cref="WithEvents"/>.</summary>
    public IProgress<PipelineEvent>? Events { get; init; }

    /// <summary>Adds typed events: each step start is also reported as a <see cref="PipelineEventKind.StepStarted"/> event.</summary>
    public PipelineServices WithEvents(IProgress<PipelineEvent> events)
    {
        ArgumentNullException.ThrowIfNull(events);
        var onStep = OnStep;
        return this with
        {
            Events = events,
            OnStep = name =>
            {
                onStep(name);
                events.Report(new PipelineEvent(PipelineEventKind.StepStarted, name));
            },
        };
    }

    /// <summary>How TikTok files are fetched. Redirects must not be followed by the handler.</summary>
    public HttpMessageHandler? Downloads { get; init; }

    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = Task.Delay;
}

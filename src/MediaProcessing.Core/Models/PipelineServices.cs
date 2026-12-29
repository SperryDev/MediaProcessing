using System.Globalization;
using MediaProcessing.Core.Analysis;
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

    /// <summary>Told the name of each step as it starts.</summary>
    /// <summary>Image analysis; null leaves it out.</summary>
    public ImageAnalyzer? Analyzer { get; init; }

    /// <summary>Caption writing; null leaves it out.</summary>
    public LlmEnricher? Captions { get; init; }

    public Action<string> OnStep { get; init; } = _ => { };

    /// <summary>How TikTok files are fetched. Redirects must not be followed by the handler.</summary>
    public HttpMessageHandler? Downloads { get; init; }

    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = Task.Delay;
}

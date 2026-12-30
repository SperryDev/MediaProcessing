using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Conversion;

/// <summary>Picks the video encoder once, when the first video needs it. Shared by the converters of a run.</summary>
public sealed class VideoEncoderChoice(IProcessRunner runner, ConversionOptions options)
{
    private readonly Lock _gate = new();
    private Task<string>? _chosen;

    public Task<string> GetAsync(CancellationToken cancellation)
    {
        lock (_gate)
        {
            return _chosen ??= new Ffmpeg(runner, options.Ffmpeg)
                .SelectEncoderAsync(options.Encoders ?? [], cancellation);
        }
    }
}

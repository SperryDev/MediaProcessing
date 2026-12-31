using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Cli;

/// <summary>Composes the converters of one run from the settings.</summary>
internal static class ConversionServices
{
    public static Func<IMediaConverter> Converters(
        Settings settings, IProcessRunner runner, ExifToolSession exiftool, VideoEncoderChoice.IGpuProbe? gpu = null)
    {
        var options = new ConversionOptions(settings.VideoEncoderPreference, Quality: settings.JpegQuality)
        {
            VideoEncoder = settings.VideoEncoder,
        };
        var encoders = new VideoEncoderChoice(runner, options, gpu);
        return () => new MediaConverter(runner, exiftool, options, encoders);
    }
}

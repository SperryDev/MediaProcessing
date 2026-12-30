using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Cli;

/// <summary>Composes the converters of one run from the settings.</summary>
internal static class ConversionServices
{
    public static Func<IMediaConverter> Converters(Settings settings, IProcessRunner runner, ExifToolSession exiftool)
    {
        var options = new ConversionOptions(settings.VideoEncoderPreference, Quality: settings.JpegQuality);
        var encoders = new VideoEncoderChoice(runner, options);
        return () => new MediaConverter(runner, exiftool, options, encoders);
    }
}

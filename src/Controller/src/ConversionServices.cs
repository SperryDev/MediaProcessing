using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Controller;

/// <summary>Composes the converters of one run from the settings.</summary>
public static class ConversionServices
{
    public static Func<IMediaConverter> Converters(
        Settings settings, IProcessRunner runner, ExifToolSession exiftool, string profileFolder,
        VideoEncoderChoice.IGpuProbe? gpu = null)
    {
        var options = new ConversionOptions(settings.VideoEncoderPreference, Quality: settings.JpegQuality)
        {
            VideoEncoder = settings.VideoEncoder,
            ProfileFolder = profileFolder,
        };
        var encoders = new VideoEncoderChoice(runner, options, gpu);
        return () => new MediaConverter(runner, exiftool, options, encoders);
    }
}

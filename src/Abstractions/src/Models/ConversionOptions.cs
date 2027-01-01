using System.Globalization;

namespace MediaProcessing.Core.Models;

/// <summary><see cref="Encoders"/> are tried in order for video; without any, libx264 is used.</summary>
public sealed record ConversionOptions(
    IReadOnlyList<string>? Encoders = null, int Parallel = 4, int Quality = 90, string Ffmpeg = "ffmpeg",
    string Ffprobe = "ffprobe", string Magick = "magick", string RawTherapee = "rawtherapee-cli")
{
    /// <summary>The JPEG XL encoder used for JPEG and PNG stills.</summary>
    public string Cjxl { get; init; } = "cjxl";

    /// <summary>Tried before <see cref="Encoders"/> when it works; null when the settings name none.</summary>
    public string? VideoEncoder { get; init; }

    /// <summary>The colour profile Display P3 pictures are converted to; by default the one Windows ships.</summary>
    public string SrgbProfile { get; init; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.System), "spool", "drivers", "color",
        "sRGB Color Space Profile.icm");

    /// <summary>
    /// Where the RawTherapee profiles of the cameras are kept. Supplied by the host: Core does not read the user
    /// profile, so there is no default. A RAW conversion with no folder fails with a clear message.
    /// </summary>
    public string ProfileFolder { get; init; } = "";
}

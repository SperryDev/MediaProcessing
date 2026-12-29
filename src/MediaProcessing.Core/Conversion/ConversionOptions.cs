using System.Globalization;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Conversion;

public sealed record ConversionOptions(
    string Encoder = Ffmpeg.SoftwareEncoder, int Parallel = 4, int Quality = 90, string Ffmpeg = "ffmpeg",
    string Ffprobe = "ffprobe", string Magick = "magick", string RawTherapee = "rawtherapee-cli");

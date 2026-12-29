using System.Globalization;

namespace MediaProcessing.Core.Models;

/// <summary><see cref="Encoders"/> are tried in order for video; without any, libx264 is used.</summary>
public sealed record ConversionOptions(
    IReadOnlyList<string>? Encoders = null, int Parallel = 4, int Quality = 90, string Ffmpeg = "ffmpeg",
    string Ffprobe = "ffprobe", string Magick = "magick", string RawTherapee = "rawtherapee-cli");

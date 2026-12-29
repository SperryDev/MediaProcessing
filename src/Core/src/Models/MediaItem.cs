using System.Text.RegularExpressions;

namespace MediaProcessing.Core.Models;

public sealed record MediaItem(
    string Path, long Size, string? ContentId = null, DateTime? CaptureTime = null, bool HasStillImageTime = false);

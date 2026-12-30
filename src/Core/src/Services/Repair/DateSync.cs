using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Repair;

public static class DateSync
{
    /// <summary>Sets the file times to the capture instant. A date without an offset is this computer's local time.</summary>
    public static void Apply(string path, CaptureDate date)
    {
        ArgumentNullException.ThrowIfNull(date);
        var utc = date.Offset is { } offset
            ? new DateTimeOffset(date.Local, offset).UtcDateTime
            : TimeZoneInfo.ConvertTimeToUtc(date.Local);
        File.SetCreationTimeUtc(path, utc);
        File.SetLastWriteTimeUtc(path, utc);
        File.SetLastAccessTimeUtc(path, utc);
    }
}

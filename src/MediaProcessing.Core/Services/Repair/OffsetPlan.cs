using System.Globalization;
using GeoTimeZone;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Services.Repair;

/// <summary>Chooses a UTC offset for a still that has none. Video files never get one.</summary>
public static class OffsetPlan
{
    private static readonly string[] OffsetTags = ["OffsetTimeOriginal", "OffsetTime", "OffsetTimeDigitized"];
    private static readonly string[] SourcesThatDropTheZone =
        ["Instagram", "TikTok", "Facebook", "Snapchat", "Ring", "Chime", "CapCut"];

    /// <summary>The offset to write, or null when one exists already or none can be trusted.</summary>
    public static string? Missing(
        MediaTags tags, DateTime local, string source, IReadOnlyCollection<string> neighbours, string? homeTimeZone)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(neighbours);
        if (OffsetTags
            .Any(n => CaptureDate.ParseOffset(tags.Find(n)) is not null))
        {
            return null;
        }

        if (Coordinate(tags, "GPSLatitude", 'S') is { } latitude && Coordinate(tags, "GPSLongitude", 'W') is { } longitude)
        {
            return Format(TimeZoneLookup.GetTimeZone(latitude, longitude).Result, local);
        }

        if (neighbours.Count > 0)
        {
            return neighbours.Distinct().Count() == 1 ? neighbours.First() : null;
        }

        return homeTimeZone is not null && SourcesThatDropTheZone.Contains(source) ? Format(homeTimeZone, local) : null;
    }

    public static double? Coordinate(MediaTags tags, string name, char negative)
    {
        ArgumentNullException.ThrowIfNull(tags);
        if (!double.TryParse(tags.Find(name), CultureInfo.InvariantCulture, out var value))
        {
            return null;
        }

        var reference = tags.Find(name + "Ref");
        return value > 0 && reference?.StartsWith(negative) == true ? -value : value;
    }

    private static string Format(string zone, DateTime local)
    {
        var offset = TimeZoneInfo.FindSystemTimeZoneById(zone)
            .GetUtcOffset(DateTime.SpecifyKind(local, DateTimeKind.Unspecified));
        return (offset < TimeSpan.Zero ? "-" : "+") + offset.ToString(@"hh\:mm", CultureInfo.InvariantCulture);
    }
}

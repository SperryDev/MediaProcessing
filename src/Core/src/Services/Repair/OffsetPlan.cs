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

    /// <summary>
    /// The offset to write to all three offset tags, or null when they already agree or none can be trusted.
    /// GPS wins, then the offsets the file has, then the nearest neighbour, then the home zone for the source.
    /// </summary>
    public static string? Missing(
        MediaTags tags, DateTime local, string source, string? neighbour, string? homeTimeZone)
    {
        ArgumentNullException.ThrowIfNull(tags);
        var present = OffsetTags.Select(tags.Find).Where(v => CaptureDate.ParseOffset(v) is not null)
            .Select(v => v!).ToList();
        if (present.Count == OffsetTags.Length && present.Distinct().Count() == 1)
        {
            return null;
        }

        if (Coordinate(tags, "GPSLatitude", 'S') is { } latitude && Coordinate(tags, "GPSLongitude", 'W') is { } longitude)
        {
            return Format(TimeZoneLookup.GetTimeZone(latitude, longitude).Result, local);
        }

        var counts = present.GroupBy(v => v).OrderByDescending(g => g.Count()).ToList();
        if (present.Count == 1 || (counts.Count > 0 && counts[0].Count() >= 2))
        {
            return counts[0].Key;
        }

        return neighbour
            ?? (homeTimeZone is not null && SourcesThatDropTheZone.Contains(source) ? Format(homeTimeZone, local) : null);
    }

    /// <summary>True when the offset can only come from the home zone: no GPS, offset tag or neighbour.</summary>
    public static bool IsGuess(MediaTags tags, string? neighbour)
    {
        ArgumentNullException.ThrowIfNull(tags);
        return neighbour is null
            && OffsetTags.All(n => CaptureDate.ParseOffset(tags.Find(n)) is null)
            && (Coordinate(tags, "GPSLatitude", 'S') is null || Coordinate(tags, "GPSLongitude", 'W') is null);
    }

    /// <summary>
    /// For each file without an offset, that of the nearest file by name in the same folder that has one.
    /// </summary>
    public static IReadOnlyDictionary<string, string> Neighbours(IEnumerable<(string Path, MediaTags Tags)> files)
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var folder in files.GroupBy(f => System.IO.Path.GetDirectoryName(f.Path), StringComparer.OrdinalIgnoreCase))
        {
            var sorted = folder.OrderBy(f => System.IO.Path.GetFileName(f.Path), StringComparer.OrdinalIgnoreCase)
                .Select(f => (f.Path, Offset: f.Tags.Find("OffsetTimeOriginal")))
                .ToList();
            var donors = Enumerable.Range(0, sorted.Count)
                .Where(i => CaptureDate.ParseOffset(sorted[i].Offset) is not null).ToList();
            for (var i = 0; i < sorted.Count && donors.Count > 0; i++)
            {
                if (CaptureDate.ParseOffset(sorted[i].Offset) is null)
                {
                    map[sorted[i].Path] = sorted[donors.MinBy(d => Math.Abs(d - i))].Offset!;
                }
            }
        }

        return map;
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

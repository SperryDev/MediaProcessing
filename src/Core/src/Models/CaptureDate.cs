using System.Globalization;
using System.Text.RegularExpressions;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Models;

/// <summary>A wall clock time and, when known, its offset from UTC. A null offset means local to the camera.</summary>
public sealed partial record CaptureDate(DateTime Local, TimeSpan? Offset)
{
    // The date older runs stamped on files that had none. It counts as no date.
    private static readonly DateTime NoDateSentinel = new(2003, 7, 4);
    private static readonly string[] VideoExtensions = [".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv"];

    [GeneratedRegex(@"^\s*[""']?(\d{4})[:-](\d{2})[:-](\d{2})[ T](\d{2}):(\d{2}):(\d{2})(\.\d+)?\s*(Z|UTC|[+-]\d{2}:?\d{2})?")]
    private static partial Regex Pattern();

    public static CaptureDate? Parse(string? text)
    {
        var match = text is null ? null : Pattern().Match(text);
        if (match is not { Success: true })
        {
            return null;
        }

        var parts = new int[6];
        for (var i = 0; i < parts.Length; i++)
        {
            parts[i] = int.Parse(match.Groups[i + 1].ValueSpan, CultureInfo.InvariantCulture);
        }

        if (parts[0] == 0 || parts[1] is < 1 or > 12 || parts[2] < 1 || parts[2] > DateTime.DaysInMonth(parts[0], parts[1])
            || parts[3] > 23 || parts[4] > 59 || parts[5] > 59)
        {
            return null;
        }

        var local = new DateTime(parts[0], parts[1], parts[2], parts[3], parts[4], parts[5]);
        if (match.Groups[7].Success)
        {
            var fraction = double.Parse(match.Groups[7].ValueSpan, CultureInfo.InvariantCulture);
            local = local.AddMilliseconds(Math.Floor(fraction * 1000));
        }

        return local == NoDateSentinel ? null : new CaptureDate(local, ParseOffset(match.Groups[8].Value));
    }

    public static TimeSpan? ParseOffset(string? text)
    {
        if (text is "Z" or "UTC")
        {
            return TimeSpan.Zero;
        }

        if (text is not { Length: >= 5 } || text[0] is not ('+' or '-'))
        {
            return null;
        }

        var digits = text[1..].Replace(":", "", StringComparison.Ordinal);
        if (digits.Length != 4 || !int.TryParse(digits, NumberStyles.None, CultureInfo.InvariantCulture, out var value))
        {
            return null;
        }

        var offset = new TimeSpan(value / 100, value % 100, 0);
        return text[0] == '-' ? -offset : offset;
    }

    /// <summary>
    /// The most trustworthy capture date among the tags of a file. A date taken from the file name stands in for a
    /// missing DateTimeOriginal, so it ranks above CreateDate.
    /// </summary>
    public static CaptureDate? Best(MediaTags tags, string extension, CaptureDate? named = null)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(extension);
        var lower = extension.ToUpperInvariant();

        if (lower is ".JPG" or ".JPEG" or ".HEIC")
        {
            var subsecond = Parse(tags.Find("SubSecDateTimeOriginal"));
            if (subsecond is { Offset: not null })
            {
                return subsecond;
            }
        }

        // QuickTime stores these in UTC.
        if (lower == ".MOV" && Parse(tags.Find("TrackCreateDate")) is { } track)
        {
            return track with { Offset = track.Offset ?? TimeSpan.Zero };
        }

        var isVideo = VideoExtensions.Contains(extension, StringComparer.OrdinalIgnoreCase);
        string[] order = isVideo
            ? ["MediaCreateDate", "TrackCreateDate", "DateTimeOriginal", "CreateDate", "DateCreated"]
            : ["DateTimeOriginal", "CreateDate", "MediaCreateDate", "DateCreated"];
        foreach (var name in order)
        {
            if (Parse(tags.Find(name)) is { } date)
            {
                return date.Offset is null && !isVideo
                    ? date with { Offset = ParseOffset(tags.Find("OffsetTimeOriginal")) }
                    : date;
            }

            if (name == "DateTimeOriginal" && named is not null)
            {
                return named;
            }
        }

        return named;
    }

    /// <summary>The same instant in another zone. A date without an offset is returned unchanged.</summary>
    public CaptureDate In(TimeZoneInfo zone)
    {
        ArgumentNullException.ThrowIfNull(zone);
        if (Offset is not { } offset)
        {
            return this;
        }

        var converted = TimeZoneInfo.ConvertTime(new DateTimeOffset(Local, offset), zone);
        return new CaptureDate(converted.DateTime, converted.Offset);
    }
}

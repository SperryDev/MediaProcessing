using System.Globalization;
using MediaProcessing.Core.Metadata;
using MediaProcessing.Core.Repair;

namespace MediaProcessing.Core.Output;

public sealed record SessionItem(string Folder, string Name, MediaTags Tags, DateTime? Date, PendingMetadata Pending);

/// <summary>
/// Fills gaps from other files of the same session: same folder and camera, no more than six hours apart.
/// </summary>
public static class SessionBackfill
{
    private static readonly TimeSpan Window = TimeSpan.FromHours(6);
    private static readonly TimeSpan GpsSpan = TimeSpan.FromMinutes(60);
    private const double GpsMetres = 5000;

    public static void Apply(IEnumerable<SessionItem> items)
    {
        ArgumentNullException.ThrowIfNull(items);
        var sessions = new List<List<SessionItem>>();
        foreach (var item in items.OrderBy(i => i.Folder, StringComparer.OrdinalIgnoreCase)
            .ThenBy(Camera, StringComparer.OrdinalIgnoreCase)
            .ThenBy(i => i.Date)
            .ThenBy(i => i.Name, StringComparer.OrdinalIgnoreCase))
        {
            var last = sessions.Count > 0 ? sessions[^1][^1] : null;
            if (last is null || !last.Folder.Equals(item.Folder, StringComparison.OrdinalIgnoreCase)
                || !Camera(last).Equals(Camera(item), StringComparison.OrdinalIgnoreCase)
                || item.Date - last.Date > Window)
            {
                sessions.Add([]);
            }

            sessions[^1].Add(item);
        }

        foreach (var session in sessions.Where(s => s.Count > 1))
        {
            Fill(session);
            Interpolate(session);
        }
    }

    private static string Camera(SessionItem item) => $"{item.Tags.Find("Make")}|{item.Tags.Find("Model")}";

    // One donor per tag for the whole session; a file that lacks the tag is never its own donor.
    private static void Fill(List<SessionItem> session)
    {
        string? Donor(string tag) =>
            session.Select(o => o.Tags.Find(tag)).FirstOrDefault(v => !string.IsNullOrWhiteSpace(v));

        var offset = Donor("OffsetTimeOriginal");
        var lens = Donor("LensModel");
        var focal = Donor("FocalLengthIn35mmFormat");
        var creator = Donor("Creator");
        foreach (var item in session)
        {
            bool Copy(string field, string tag, string? value)
            {
                if (value is null || Value(item, field, tag) is not null)
                {
                    return false;
                }

                item.Pending.Set(field, value);
                item.Pending.AddKeyword("pipeline:backfill");
                return true;
            }

            Copy("OffsetTimeOriginal", "OffsetTimeOriginal", offset);
            Copy("EXIF:LensModel", "LensModel", lens);
            Copy("EXIF:FocalLengthIn35mmFormat", "FocalLengthIn35mmFormat", focal);
            if (Copy("XMP:Creator", "Creator", creator))
            {
                item.Pending.Set("IPTC:By-line", creator!);
            }
        }
    }

    private static string? Value(SessionItem item, string field, string tag) =>
        item.Pending.Values.TryGetValue(field, out var pending) ? pending : item.Tags.Find(tag);

    // A file between two located neighbours gets a position in proportion to its time.
    private static void Interpolate(List<SessionItem> session)
    {
        for (var i = 1; i < session.Count - 1; i++)
        {
            var (before, target, after) = (session[i - 1], session[i], session[i + 1]);
            if (Position(target) is not null || Position(before) is not { } from || Position(after) is not { } to
                || before.Date is not { } start || target.Date is not { } at || after.Date is not { } end
                || end - start > GpsSpan || Distance(from, to) > GpsMetres)
            {
                continue;
            }

            var weight = end == start ? 0.5 : Math.Clamp((at - start) / (end - start), 0, 1);
            var latitude = from.Latitude + ((to.Latitude - from.Latitude) * weight);
            var longitude = from.Longitude + ((to.Longitude - from.Longitude) * weight);
            Set(target.Pending, "GPSLatitude", "GPSLatitudeRef", latitude, "N", "S");
            Set(target.Pending, "GPSLongitude", "GPSLongitudeRef", longitude, "E", "W");
            target.Pending.AddKeyword("pipeline:gps-estimated:interpolated");
            target.Pending.AddKeyword("pipeline:backfill");
        }
    }

    private static void Set(
        PendingMetadata pending, string field, string reference, double value, string positive, string negative)
    {
        pending.Set(field, Math.Abs(value).ToString("0.0000000", CultureInfo.InvariantCulture));
        pending.Set(reference, value >= 0 ? positive : negative);
    }

    private static (double Latitude, double Longitude)? Position(SessionItem item) =>
        OffsetPlan.Coordinate(item.Tags, "GPSLatitude", 'S') is { } latitude
        && OffsetPlan.Coordinate(item.Tags, "GPSLongitude", 'W') is { } longitude
            ? (latitude, longitude)
            : null;

    private static double Distance((double Latitude, double Longitude) a, (double Latitude, double Longitude) b)
    {
        static double Radians(double degrees) => degrees * Math.PI / 180;
        var h = Math.Pow(Math.Sin(Radians(b.Latitude - a.Latitude) / 2), 2)
            + (Math.Cos(Radians(a.Latitude)) * Math.Cos(Radians(b.Latitude))
                * Math.Pow(Math.Sin(Radians(b.Longitude - a.Longitude) / 2), 2));
        return 2 * 6371000 * Math.Asin(Math.Sqrt(h));
    }
}

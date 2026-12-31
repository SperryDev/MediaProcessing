using System.Globalization;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Services.Repair;

/// <summary>Writes the fixes for EXIF findings into the pending metadata, and reports the rest as keywords.</summary>
public static class ExifRepair
{
    public static void Apply(MediaTags tags, PendingMetadata pending)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(pending);
        foreach (var issue in ExifCheck.Check(tags))
        {
            if (issue.Kind == ExifIssueKind.RefConflict && issue.Field == "GPSLatitude")
            {
                FixAxis(tags, pending, "GPSLatitude", "GPSLatitudeRef", "S");
            }
            else if (issue.Kind == ExifIssueKind.RefConflict && issue.Field == "GPSLongitude")
            {
                FixAxis(tags, pending, "GPSLongitude", "GPSLongitudeRef", "W");
            }
            else
            {
                pending.AddKeyword($"pipeline:exif-check:{issue.Field}");
            }
        }
    }

    // A negative value with a positive reference: keep the magnitude and make the reference negative.
    private static void FixAxis(MediaTags tags, PendingMetadata pending, string field, string refField, string negative)
    {
        var value = double.Parse(tags.Find(field)!, CultureInfo.InvariantCulture);
        pending.Set(field, Math.Abs(value).ToString(CultureInfo.InvariantCulture));
        pending.Set(refField, negative);
    }
}


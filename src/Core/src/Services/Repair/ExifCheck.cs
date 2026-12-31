using System.Globalization;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Services.Repair;

/// <summary>Reports EXIF date, offset and GPS tags that are wrong, missing or disagree with each other.</summary>
public static class ExifCheck
{
    public static IReadOnlyList<ExifIssue> Check(MediaTags tags)
    {
        ArgumentNullException.ThrowIfNull(tags);
        var issues = new List<ExifIssue>();
        CheckDates(tags, issues);
        CheckOffsets(tags, issues);
        CheckGps(tags, issues);
        return issues;
    }

    private static readonly TimeSpan DateTolerance = TimeSpan.FromMinutes(1);
    private static readonly string[] OffsetFields = ["OffsetTimeOriginal", "OffsetTime", "OffsetTimeDigitized"];

    // Only the capture dates count. ModifyDate changes whenever a file is edited, so it says nothing about the capture.
    private static void CheckDates(MediaTags tags, List<ExifIssue> issues)
    {
        var original = ReadDate(tags, "DateTimeOriginal", issues);
        var created = ReadDate(tags, "CreateDate", issues);
        if (original is null || created is null)
        {
            return;
        }

        if (!SameInstant(original, created))
        {
            issues.Add(new ExifIssue("CreateDate", ExifIssueKind.DateDisagrees,
                $"CreateDate {created.Local:yyyy-MM-dd HH:mm:ss} differs from DateTimeOriginal {original.Local:yyyy-MM-dd HH:mm:ss}."));
        }
    }

    private static CaptureDate? ReadDate(MediaTags tags, string field, List<ExifIssue> issues)
    {
        var text = tags.Find(field);
        if (string.IsNullOrEmpty(text))
        {
            return null;
        }

        var date = CaptureDate.Parse(text);
        if (date is null)
        {
            issues.Add(new ExifIssue(field, ExifIssueKind.Unparseable, $"'{text}' is not a valid date."));
        }

        return date;
    }

    // Two dates with offsets are compared as instants; otherwise as wall clock times.
    private static bool SameInstant(CaptureDate a, CaptureDate b)
    {
        var difference = a.Offset is { } offsetA && b.Offset is { } offsetB
            ? new DateTimeOffset(a.Local, offsetA) - new DateTimeOffset(b.Local, offsetB)
            : a.Local - b.Local;
        return difference.Duration() <= DateTolerance;
    }

    private static void CheckOffsets(MediaTags tags, List<ExifIssue> issues)
    {
        var values = new Dictionary<string, TimeSpan?>();
        foreach (var field in OffsetFields)
        {
            var text = tags.Find(field);
            if (string.IsNullOrEmpty(text))
            {
                values[field] = null;
                continue;
            }

            values[field] = CaptureDate.ParseOffset(text);
            if (values[field] is null)
            {
                issues.Add(new ExifIssue(field, ExifIssueKind.Unparseable, $"'{text}' is not a valid UTC offset."));
            }
        }

        var reference = values["OffsetTimeOriginal"] ?? values.Values.FirstOrDefault(v => v is not null);
        if (reference is null)
        {
            issues.Add(new ExifIssue("OffsetTimeOriginal", ExifIssueKind.Missing, "No offset tag is set."));
            return;
        }

        foreach (var field in OffsetFields)
        {
            if (values[field] is null)
            {
                if (string.IsNullOrEmpty(tags.Find(field)))
                {
                    issues.Add(new ExifIssue(field, ExifIssueKind.Missing, $"{field} is not set."));
                }

                continue;
            }

            if (values[field] != reference)
            {
                issues.Add(new ExifIssue(field, ExifIssueKind.OffsetDisagrees,
                    $"{field} {FormatOffset(values[field]!.Value)} differs from {FormatOffset(reference.Value)}."));
            }
        }
    }

    private static void CheckGps(MediaTags tags, List<ExifIssue> issues)
    {
        var hasLatitude = !string.IsNullOrEmpty(tags.Find("GPSLatitude"));
        var hasLongitude = !string.IsNullOrEmpty(tags.Find("GPSLongitude"));
        if (!hasLatitude && !hasLongitude)
        {
            return;
        }

        if (!hasLatitude)
        {
            issues.Add(new ExifIssue("GPSLatitude", ExifIssueKind.Incomplete, "GPSLongitude is set without GPSLatitude."));
        }

        if (!hasLongitude)
        {
            issues.Add(new ExifIssue("GPSLongitude", ExifIssueKind.Incomplete, "GPSLatitude is set without GPSLongitude."));
        }

        if (hasLatitude)
        {
            CheckAxis(tags, "GPSLatitude", "GPSLatitudeRef", 90, "N", "S", issues);
        }

        if (hasLongitude)
        {
            CheckAxis(tags, "GPSLongitude", "GPSLongitudeRef", 180, "E", "W", issues);
        }
    }

    // The value is the magnitude and the reference gives the hemisphere, so a negative value with a positive reference contradicts itself.
    // A positive value with a negative reference is a common form and is not reported.
    private static void CheckAxis(
        MediaTags tags, string field, string refField, double limit, string positive, string negative, List<ExifIssue> issues)
    {
        var text = tags.Find(field);
        if (!double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var value))
        {
            issues.Add(new ExifIssue(field, ExifIssueKind.Unparseable, $"'{text}' is not a number."));
            return;
        }

        if (Math.Abs(value) > limit)
        {
            issues.Add(new ExifIssue(field, ExifIssueKind.OutOfRange, $"{value.ToString(CultureInfo.InvariantCulture)} is outside ±{limit}."));
        }

        var reference = tags.Find(refField);
        if (string.IsNullOrEmpty(reference))
        {
            issues.Add(new ExifIssue(refField, ExifIssueKind.Missing, $"{refField} is not set."));
            return;
        }

        if (reference != positive && reference != negative)
        {
            issues.Add(new ExifIssue(refField, ExifIssueKind.Unparseable, $"'{reference}' is not {positive} or {negative}."));
            return;
        }

        if (value < 0 && reference == positive)
        {
            issues.Add(new ExifIssue(field, ExifIssueKind.RefConflict, $"Negative value with {refField} {positive}."));
        }
    }

    private static string FormatOffset(TimeSpan offset) =>
        (offset < TimeSpan.Zero ? "-" : "+") + offset.Duration().ToString(@"hh\:mm", CultureInfo.InvariantCulture);
}


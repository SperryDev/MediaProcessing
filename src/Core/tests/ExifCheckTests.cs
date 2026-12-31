using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Repair;

namespace MediaProcessing.Core.Tests;

public sealed class ExifCheckTests
{
    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => "X:" + t.Name, t => t.Value));

    private static readonly (string, string)[] Offsets =
        [("OffsetTimeOriginal", "-07:00"), ("OffsetTime", "-07:00"), ("OffsetTimeDigitized", "-07:00")];

    private static (string, string)[] With(params (string, string)[] extra) => [.. Offsets, .. extra];

    [Fact]
    public void A_consistent_still_has_no_issues() =>
        Assert.Empty(ExifCheck.Check(Tags(With(
            ("DateTimeOriginal", "2021:06:15 10:20:30"), ("CreateDate", "2021:06:15 10:20:30"),
            ("GPSLatitude", "34.05"), ("GPSLatitudeRef", "N"), ("GPSLongitude", "118.24"), ("GPSLongitudeRef", "W")))));

    [Fact]
    public void An_unparseable_date_is_reported() =>
        Assert.Contains(ExifCheck.Check(Tags(With(("DateTimeOriginal", "2021:13:45 99:00:00")))),
            i => i.Field == "DateTimeOriginal" && i.Kind == ExifIssueKind.Unparseable);

    [Fact]
    public void A_capture_date_that_disagrees_is_reported() =>
        Assert.Contains(ExifCheck.Check(Tags(With(
            ("DateTimeOriginal", "2021:06:15 10:20:30"), ("CreateDate", "2019:01:01 00:00:00")))),
            i => i.Field == "CreateDate" && i.Kind == ExifIssueKind.DateDisagrees);

    [Fact]
    public void Modify_date_is_not_a_capture_date() =>
        Assert.Empty(ExifCheck.Check(Tags(With(
            ("DateTimeOriginal", "2021:06:15 10:20:30"), ("ModifyDate", "2024:02:02 08:00:00")))));

    [Fact]
    public void A_clock_difference_under_a_minute_is_ignored() =>
        Assert.Empty(ExifCheck.Check(Tags(With(
            ("DateTimeOriginal", "2021:06:15 10:20:30"), ("CreateDate", "2021:06:15 10:21:00")))));

    [Fact]
    public void Offset_tags_that_disagree_are_reported() =>
        Assert.Contains(ExifCheck.Check(Tags(
            ("DateTimeOriginal", "2021:06:15 10:20:30"),
            ("OffsetTimeOriginal", "-07:00"), ("OffsetTime", "-08:00"), ("OffsetTimeDigitized", "-07:00"))),
            i => i.Field == "OffsetTime" && i.Kind == ExifIssueKind.OffsetDisagrees);

    [Fact]
    public void Missing_offset_tags_are_reported() =>
        Assert.Contains(ExifCheck.Check(Tags(("DateTimeOriginal", "2021:06:15 10:20:30"))),
            i => i.Field == "OffsetTimeOriginal" && i.Kind == ExifIssueKind.Missing);

    [Fact]
    public void A_latitude_out_of_range_is_reported() =>
        Assert.Contains(ExifCheck.Check(Tags(With(("GPSLatitude", "95"), ("GPSLatitudeRef", "N"),
            ("GPSLongitude", "118.24"), ("GPSLongitudeRef", "W")))),
            i => i.Field == "GPSLatitude" && i.Kind == ExifIssueKind.OutOfRange);

    [Fact]
    public void A_negative_value_with_a_positive_ref_is_reported() =>
        Assert.Contains(ExifCheck.Check(Tags(With(("GPSLatitude", "-34.05"), ("GPSLatitudeRef", "N"),
            ("GPSLongitude", "118.24"), ("GPSLongitudeRef", "W")))),
            i => i.Field == "GPSLatitude" && i.Kind == ExifIssueKind.RefConflict);

    [Fact]
    public void A_positive_value_with_a_south_ref_is_read_as_south_and_not_reported() =>
        Assert.Empty(ExifCheck.Check(Tags(With(("GPSLatitude", "34.05"), ("GPSLatitudeRef", "S"),
            ("GPSLongitude", "118.24"), ("GPSLongitudeRef", "W")))));

    [Fact]
    public void Half_a_coordinate_is_reported() =>
        Assert.Contains(ExifCheck.Check(Tags(With(("GPSLatitude", "34.05"), ("GPSLatitudeRef", "N")))),
            i => i.Field == "GPSLongitude" && i.Kind == ExifIssueKind.Incomplete);
}


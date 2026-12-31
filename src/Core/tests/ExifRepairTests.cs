using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Repair;

namespace MediaProcessing.Core.Tests;

public sealed class ExifRepairTests
{
    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => "X:" + t.Name, t => t.Value));

    private static readonly (string, string)[] Offsets =
        [("OffsetTimeOriginal", "-07:00"), ("OffsetTime", "-07:00"), ("OffsetTimeDigitized", "-07:00")];

    private static (string, string)[] With(params (string, string)[] extra) => [.. Offsets, .. extra];

    [Fact]
    public void A_negative_latitude_with_a_north_ref_is_rewritten_as_south()
    {
        var pending = new PendingMetadata();

        ExifRepair.Apply(Tags(With(("DateTimeOriginal", "2021:06:15 10:20:30"),
            ("GPSLatitude", "-34.05"), ("GPSLatitudeRef", "N"), ("GPSLongitude", "118.24"), ("GPSLongitudeRef", "W"))),
            pending);

        Assert.Equal(("34.05", "S"), (pending.Values["GPSLatitude"], pending.Values["GPSLatitudeRef"]));
        Assert.DoesNotContain(pending.Keywords, k => k.StartsWith("pipeline:exif-check", StringComparison.Ordinal));
    }

    [Fact]
    public void Findings_that_cannot_be_fixed_are_reported_as_keywords()
    {
        var pending = new PendingMetadata();

        ExifRepair.Apply(Tags(With(("DateTimeOriginal", "2021:06:15 10:20:30"), ("CreateDate", "2019:01:01 00:00:00"))),
            pending);

        Assert.Contains("pipeline:exif-check:CreateDate", pending.Keywords);
        Assert.Empty(pending.Values);
    }

    [Fact]
    public void A_clean_file_gets_no_changes_and_no_keywords()
    {
        var pending = new PendingMetadata();

        ExifRepair.Apply(Tags(With(("DateTimeOriginal", "2021:06:15 10:20:30"), ("CreateDate", "2021:06:15 10:20:30"),
            ("GPSLatitude", "34.05"), ("GPSLatitudeRef", "N"), ("GPSLongitude", "118.24"), ("GPSLongitudeRef", "W"))),
            pending);

        Assert.Empty(pending.Values);
        Assert.Empty(pending.Keywords);
    }
}


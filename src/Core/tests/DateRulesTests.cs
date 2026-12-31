using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Repair;

namespace MediaProcessing.Core.Tests;

public sealed class DateRulesTests
{
    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => t.Name, t => t.Value));

    [Fact]
    public void The_sentinel_date_from_a_camera_is_accepted_as_a_real_date() =>
        Assert.Equal(DateOrigin.Tags,
            DatePlan.For(Tags(("DateTimeOriginal", "2003:07:04 12:00:00")), "a.jpg").Origin);

    [Fact]
    public void A_file_with_no_date_takes_its_file_time_not_the_sentinel()
    {
        var when = new DateTime(2022, 3, 9, 14, 5, 0);

        var plan = DatePlan.For(Tags(), "a.jpg", when);

        Assert.Equal((when, DateOrigin.FileTime), (plan.Date.Local, plan.Origin));
    }

    [Fact]
    public void A_file_time_is_a_wall_clock_time_with_no_kind_so_it_can_take_an_offset()
    {
        using var temp = new TempFolder();
        var path = temp.File("a.jpg");

        Assert.Equal(DateTimeKind.Unspecified, DatePlan.FileTime(path)!.Value.Kind);
    }

    [Fact]
    public void A_naive_camera_time_is_local_and_has_no_offset()
    {
        var plan = DatePlan.For(Tags(("DateTimeOriginal", "2021:06:15 10:30:00")), "a.jpg");

        Assert.Equal(new DateTime(2021, 6, 15, 10, 30, 0), plan.Date.Local);
        Assert.Null(plan.Date.Offset);
    }

    [Fact]
    public void A_file_without_an_offset_takes_its_nearest_neighbours_offset()
    {
        var files = new (string, MediaTags)[]
        {
            (@"C:\f\a.jpg", Tags(("OffsetTimeOriginal", "+02:00"))),
            (@"C:\f\b.jpg", Tags()),
            (@"C:\f\c.jpg", Tags()),
            (@"C:\f\d.jpg", Tags(("OffsetTimeOriginal", "-05:00"))),
        };

        var map = OffsetPlan.Neighbours(files);

        Assert.Equal("+02:00", map[@"C:\f\b.jpg"]);
        Assert.Equal("-05:00", map[@"C:\f\c.jpg"]);
        Assert.False(map.ContainsKey(@"C:\f\a.jpg"));
    }
}

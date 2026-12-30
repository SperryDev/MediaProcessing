using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Output;

namespace MediaProcessing.Core.Tests;

public sealed class BackfillTests
{
    private static SessionItem Item(
        string name, int minutes, string? latitude = null, string folder = "", string model = "X", string? lens = null)
    {
        var tags = new Dictionary<string, string> { ["Make"] = "M", ["Model"] = model };
        if (latitude is not null)
        {
            tags["GPSLatitude"] = latitude;
            tags["GPSLongitude"] = "10";
        }

        if (lens is not null)
        {
            tags["LensModel"] = lens;
        }

        return new SessionItem(folder, name, new MediaTags(tags), new DateTime(2021, 6, 15, 10, 0, 0).AddMinutes(minutes), new());
    }

    [Fact]
    public void A_session_shares_the_lens_and_places_the_file_between_two_others()
    {
        var items = new[] { Item("a", 0, "50.000"), Item("b", 10, lens: "L"), Item("c", 20, "50.002") };

        SessionBackfill.Apply(items);

        Assert.Equal("L", items[0].Pending.Values["EXIF:LensModel"]);
        Assert.Equal("50.0010000", items[1].Pending.Values["GPSLatitude"]);
        Assert.Equal("N", items[1].Pending.Values["GPSLatitudeRef"]);
        Assert.Contains("pipeline:gps-estimated:interpolated", items[1].Pending.Keywords);
    }

    [Theory]
    [InlineData("other", "X", 10)]
    [InlineData("", "Y", 10)]
    [InlineData("", "X", 600)]
    public void Another_folder_camera_or_day_is_another_session(string folder, string model, int minutes)
    {
        var items = new[] { Item("a", 0, lens: "L"), Item("b", minutes, folder: folder, model: model) };

        SessionBackfill.Apply(items);

        Assert.Empty(items[1].Pending.Values);
    }

    [Fact]
    public void A_file_that_names_its_author_in_IPTC_keeps_it()
    {
        var items = new[]
        {
            new SessionItem("", "a", new MediaTags(new Dictionary<string, string> { ["Creator"] = "Ann" }), null, new()),
            new SessionItem("", "b", new MediaTags(new Dictionary<string, string> { ["By-line"] = "Bo" }), null, new()),
        };

        SessionBackfill.Apply(items);

        Assert.Empty(items[1].Pending.Values);
    }

    [Fact]
    public void A_copied_creator_is_written_to_both_fields()
    {
        var items = new[]
        {
            new SessionItem("", "a", new MediaTags(new Dictionary<string, string> { ["Creator"] = "Ann" }), null, new()),
            new SessionItem("", "b", new MediaTags(new Dictionary<string, string>()), null, new()),
        };

        SessionBackfill.Apply(items);

        Assert.Equal(["Ann", "Ann"], [items[1].Pending.Values["XMP:Creator"], items[1].Pending.Values["IPTC:By-line"]]);
    }

    [Fact]
    public void Far_apart_neighbours_place_nothing()
    {
        var items = new[] { Item("a", 0, "50"), Item("b", 10), Item("c", 20, "51") };

        SessionBackfill.Apply(items);

        Assert.False(items[1].Pending.Values.ContainsKey("GPSLatitude"));
    }
}

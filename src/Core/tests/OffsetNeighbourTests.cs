using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Repair;

namespace MediaProcessing.Core.Tests;

public sealed class OffsetNeighbourTests
{
    private static readonly string Folder = Path.Combine("photos", "a");

    [Fact]
    public void An_equidistant_pair_of_donors_gives_the_earlier_one()
    {
        var map = OffsetPlan.Neighbours(
        [
            File("01.jpg", null), File("02.jpg", "+01:00"), File("03.jpg", null),
            File("04.jpg", "+02:00"),
        ]);

        Assert.Equal("+01:00", map[Path.Combine(Folder, "03.jpg")]);
    }

    [Fact]
    public void A_donor_only_before_is_used_for_every_later_file()
    {
        var map = OffsetPlan.Neighbours([File("01.jpg", "+01:00"), File("02.jpg", null), File("03.jpg", null)]);

        Assert.Equal("+01:00", map[Path.Combine(Folder, "02.jpg")]);
        Assert.Equal("+01:00", map[Path.Combine(Folder, "03.jpg")]);
    }

    [Fact]
    public void A_donor_only_after_is_used_for_every_earlier_file()
    {
        var map = OffsetPlan.Neighbours([File("01.jpg", null), File("02.jpg", null), File("03.jpg", "+03:00")]);

        Assert.Equal("+03:00", map[Path.Combine(Folder, "01.jpg")]);
        Assert.Equal("+03:00", map[Path.Combine(Folder, "02.jpg")]);
    }

    [Fact]
    public void A_single_donor_serves_the_whole_folder()
    {
        var map = OffsetPlan.Neighbours([File("01.jpg", null), File("02.jpg", "-05:00"), File("03.jpg", null)]);

        Assert.Equal(2, map.Count);
        Assert.All(map.Values, value => Assert.Equal("-05:00", value));
    }

    [Fact]
    public void A_folder_with_no_donors_gets_nothing()
    {
        var map = OffsetPlan.Neighbours([File("01.jpg", null), File("02.jpg", null)]);

        Assert.Empty(map);
    }

    [Fact]
    public void Folders_do_not_donate_to_each_other()
    {
        var other = Path.Combine("photos", "b");
        var map = OffsetPlan.Neighbours(
        [
            File("01.jpg", "+01:00"), File("02.jpg", null),
            (Path.Combine(other, "01.jpg"), Tags(null)),
        ]);

        Assert.Equal("+01:00", map[Path.Combine(Folder, "02.jpg")]);
        Assert.False(map.ContainsKey(Path.Combine(other, "01.jpg")));
    }

    private static (string Path, MediaTags Tags) File(string name, string? offset) =>
        (Path.Combine(Folder, name), Tags(offset));

    private static MediaTags Tags(string? offset) =>
        new(offset is null ? new Dictionary<string, string>() : new Dictionary<string, string> { ["OffsetTimeOriginal"] = offset });
}

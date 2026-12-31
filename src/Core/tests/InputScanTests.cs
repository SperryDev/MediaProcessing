using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Tests;

public sealed class InputScanTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    [Fact]
    public void Files_are_sorted_into_media_archives_and_the_rest()
    {
        _temp.File(@"a\p.JPG");
        _temp.File(@"a\v.mov");
        _temp.File("notes.txt");
        _temp.File("one.zip");
        _temp.File(@".mediaprocessing\library.db");

        var input = InputScan.Scan(_temp.Path);

        Assert.Equal(["p.JPG", "v.mov"], input.Media.Select(Path.GetFileName));
        Assert.Equal(["one.zip"], input.Archives.Select(Path.GetFileName));
        Assert.Equal(["notes.txt"], input.Others.Select(Path.GetFileName));
    }

    [Fact]
    public void Archives_are_found_in_subfolders()
    {
        _temp.File(@"a\b\deep.ZIP");

        Assert.Equal(["deep.ZIP"], InputScan.Scan(_temp.Path).Archives.Select(Path.GetFileName));
    }

    [Fact]
    public void JPEG_XL_stills_are_media()
    {
        _temp.File("still.jxl");

        Assert.Equal(["still.jxl"], InputScan.Scan(_temp.Path).Media.Select(Path.GetFileName));
    }

    [Theory]
    [InlineData(2, null, "trip,work")]
    [InlineData(1, null, "")]
    [InlineData(2, "named", "named,named")]
    [InlineData(1, "named", "named")]
    public void Several_archives_each_become_a_gallery(int count, string? galleryName, string expected)
    {
        string[] archives = count == 1 ? ["trip.zip"] : ["trip.zip", "work.zip"];

        var galleries = InputScan.GalleryNames(archives, galleryName);

        Assert.Equal(expected, string.Join(',', galleries.Select(g => g ?? "")));
    }
}

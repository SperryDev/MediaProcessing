using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class DedupTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();
    private readonly ProcessRunner _runner = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    private string Source => Path.Combine(_temp.Path, "work");
    private string Dest => Path.Combine(_temp.Path, "dest");

    private void Run(string tool, params string[] arguments)
    {
        var result = _runner.RunAsync(tool, arguments, TimeSpan.FromMinutes(1), CancellationToken.None)
            .GetAwaiter().GetResult();
        Assert.True(result.ExitCode == 0, result.Errors);
    }

    private string Image(string name, int width = 256, string content = "gradient:red-blue")
    {
        var path = Path.Combine(Source, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        Run("magick", "-size", $"{width}x{width}", content, "-quality", "92", path);
        return path;
    }

    private string Picture(string name, int width = 256) => Image(name, width, "plasma:fractal");

    private string CopyOf(string from, string name, params string[] magick)
    {
        var path = Path.Combine(Source, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        Run("magick", [from, .. magick, path]);
        return path;
    }

    private void Tag(string path, params string[] tags) =>
        _exiftool.Execute(["-overwrite_original", .. tags, path]);

    private MediaFingerprinter Fingerprinter => new(_runner);

    private DedupResult Dedup(LibraryStore store, IReadOnlyList<string> files, bool subGallery = false) =>
        new Deduplicator(store, Dest, Fingerprinter, new ExifToolMetadataReader(_exiftool), _exiftool)
            .Run(files, Source, subGallery);

    [Theory]
    [InlineData("a.jpg")]
    [InlineData("a.mov")]
    public void Metadata_alone_does_not_change_the_content_hash(string name)
    {
        string Make(string file, string color)
        {
            var path = Path.Combine(_temp.Path, file);
            if (name.EndsWith(".mov", StringComparison.Ordinal))
            {
                Run("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", $"color={color}:s=64x64:d=0.5", "-pix_fmt", "yuv420p", path);
                return path;
            }

            Run("magick", "-size", "32x32", "xc:" + color, path);
            return path;
        }

        var first = Make("1" + name, "red");
        var tagged = Path.Combine(_temp.Path, "2" + name);
        File.Copy(first, tagged);
        Tag(tagged, "-XMP:Description=changed");
        var other = Make("3" + name, "blue");

        var hash = Fingerprinter.Fingerprint(first, TestContext.Current.CancellationToken).ContentHash;

        Assert.NotEqual(File.ReadAllBytes(first), File.ReadAllBytes(tagged));
        Assert.Equal(hash, Fingerprinter.Fingerprint(tagged, TestContext.Current.CancellationToken).ContentHash);
        Assert.NotEqual(hash, Fingerprinter.Fingerprint(other, TestContext.Current.CancellationToken).ContentHash);
    }

    [Fact]
    public void The_bk_tree_finds_what_brute_force_finds()
    {
        var random = new Random(7);
        var values = Enumerable.Range(0, 2000).Select(_ => (ulong)random.NextInt64() & 0xFFFFF).ToList();
        var tree = new BkTree<int>();
        for (var i = 0; i < values.Count; i++)
        {
            tree.Add(values[i], i);
        }

        foreach (var probe in values.Take(50))
        {
            var expected = values.Select((v, i) => (v, i)).Where(x => Hamming.Distance(x.v, probe) <= 4).Select(x => x.i);
            Assert.Equal(expected.Order(), tree.Find(probe, 4).Order());
        }
    }

    [Fact]
    public void An_edit_is_kept_beside_its_original_and_both_are_named()
    {
        var original = Picture("a.jpg");
        var edit = CopyOf(original, "b.jpg", "-modulate", "103");
        Tag(edit, "-Software=Adobe Photoshop");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, edit]);

        Assert.Empty(result.Moved);
        Assert.Equal(new RelatedFile(edit, original, "edit"), Assert.Single(result.Related));
    }

    [Theory]
    [InlineData("rotation", new[] { "-rotate", "90" })]
    [InlineData("crop", new[] { "-gravity", "center", "-crop", "100%x92%+0+0", "+repage" })]
    public void A_turned_or_cropped_copy_is_kept_and_recognised(string role, string[] change)
    {
        var original = Image("a.jpg", 512, "plasma:fractal");
        Tag(original, "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:00:00");
        var copy = CopyOf(original, "b.jpg", change);
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, copy]);

        Assert.Empty(result.Moved);
        Assert.Equal(role, Assert.Single(result.Related).Role);
    }

    private string Landscape(string name, int width, int height)
    {
        var path = Path.Combine(Source, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        Run("magick", "-size", $"{width}x{height}", "plasma:fractal", "-quality", "92", path);
        return path;
    }

    [Fact]
    public void A_rotated_copy_with_transposed_dimensions_is_recognised()
    {
        var original = Landscape("a.jpg", 512, 256);
        Tag(original, "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:00:00");
        var copy = CopyOf(original, "b.jpg", "-rotate", "90");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, copy]);

        Assert.Empty(result.Moved);
        Assert.Equal("rotation", Assert.Single(result.Related).Role);
    }

    [Fact]
    public void A_rotated_copy_whose_dimensions_do_not_transpose_is_not_recognised_as_a_rotation()
    {
        var original = Landscape("a.jpg", 512, 256);
        Tag(original, "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:00:00");
        var copy = CopyOf(original, "b.jpg", "-rotate", "90", "-resize", "256x400!");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, copy]);

        Assert.DoesNotContain(result.Related, r => r.Role == "rotation");
    }

    [Fact]
    public void A_rotated_copy_shares_a_group_and_is_recorded_as_a_rotation()
    {
        var original = Image("a.jpg", 512, "plasma:fractal");
        Tag(original, "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:00:00");
        var copy = CopyOf(original, "b.jpg", "-rotate", "90");
        using var store = LibraryStore.Open(Dest);

        var related = Assert.Single(Dedup(store, [original, copy]).Related);

        Assert.Equal("rotation", related.Role);
        Assert.False(string.IsNullOrEmpty(related.Group));
    }

    [Fact]
    public void A_crop_is_recognised_when_only_the_width_changes_by_more_than_five_percent()
    {
        var original = Image("a.jpg", 512, "plasma:fractal");
        var copy = CopyOf(original, "b.jpg", "-gravity", "center", "-crop", "92%x100%+0+0", "+repage");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, copy]);

        Assert.Empty(result.Moved);
        Assert.Equal("crop", Assert.Single(result.Related).Role);
    }

    [Fact]
    public void A_stretched_copy_with_full_coverage_is_not_recognised_as_a_crop()
    {
        var original = Image("a.jpg", 512, "plasma:fractal");
        var copy = CopyOf(original, "b.jpg", "-resize", "500x540!");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, copy]);

        Assert.DoesNotContain(result.Related, r => r.Role == "crop");
    }

    [Fact]
    public void A_near_duplicate_that_is_moved_records_the_near_duplicate_role()
    {
        var original = Picture("a.jpg");
        var smaller = CopyOf(original, "c.jpg", "-resize", "128x128", "-quality", "70");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, smaller]);

        Assert.Equal("near-duplicate", Assert.Single(result.Moved, m => m.From == smaller).Role);
    }

    [Fact]
    public void Pictures_of_the_same_shape_but_different_tones_are_both_kept()
    {
        var original = Picture("a.jpg");
        var toned = CopyOf(original, "b.jpg", "-level", "0%,45%");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, toned]);

        Assert.Empty(result.Moved);
    }

    [Fact]
    public void A_file_moved_as_a_duplicate_is_not_kept_for_the_batch()
    {
        var original = Picture("a.jpg");
        var copy = CopyOf(original, "b.jpg");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [original, copy]);

        var moved = Assert.Single(result.Moved);
        Assert.DoesNotContain(moved.From, result.Kept);
    }

    [Fact]
    public void Exact_and_near_duplicates_move_and_can_be_restored()
    {
        var original = Picture("a.jpg");
        var exact = Path.Combine(Source, "sub", "b.jpg");
        Directory.CreateDirectory(Path.GetDirectoryName(exact)!);
        File.Copy(original, exact);
        var smaller = CopyOf(original, "c.jpg", "-resize", "128x128", "-quality", "70");
        var different = Image("d.jpg");
        using var store = LibraryStore.Open(Dest);

        var deduplicator = new Deduplicator(
            store, Dest, Fingerprinter, new ExifToolMetadataReader(_exiftool), _exiftool);
        var result = deduplicator.Run([original, exact, smaller, different], Source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        Assert.Equal([original, different], result.Kept.Order(StringComparer.OrdinalIgnoreCase));
        Assert.Equal(2, result.Moved.Count);
        Assert.True(File.Exists(Path.Combine(Source, "Duplicates", "sub", "b.jpg")));

        deduplicator.Restore();

        Assert.True(File.Exists(exact));
        Assert.True(File.Exists(smaller));
    }

    [Theory]
    [InlineData("-DateTimeOriginal=2021:01:01 10:00:00", "-DateTimeOriginal=2021:01:01 10:00:01")]
    [InlineData("-XMP-GCamera:BurstID=x", "-XMP-GCamera:BurstID=x")]
    [InlineData("-Software=Adobe Photoshop", "")]
    public void Burst_shots_and_edits_are_not_moved(string firstTag, string secondTag)
    {
        var first = Picture("a.jpg");
        var second = CopyOf(first, "b.jpg", "-resize", "200x200");
        Tag(first, firstTag);
        if (secondTag.Length > 0)
        {
            Tag(second, secondTag);
        }

        using var store = LibraryStore.Open(Dest);

        Assert.Empty(Dedup(store, [first, second]).Moved);
    }

    [Fact]
    public void Look_alikes_from_different_cameras_are_not_moved()
    {
        var first = Picture("a.jpg");
        var second = CopyOf(first, "b.jpg", "-resize", "200x200");
        foreach (var (path, model) in new[] { (first, "One"), (second, "Two") })
        {
            Tag(path, "-Make=Maker");
            Tag(path, "-Model=" + model);
        }

        using var store = LibraryStore.Open(Dest);

        Assert.Empty(Dedup(store, [first, second]).Moved);
    }

    [Fact]
    public void A_duplicate_that_cannot_be_moved_is_kept_and_reported()
    {
        var original = Picture("a.jpg");
        var copy = Path.Combine(Source, "b.jpg");
        File.Copy(original, copy);
        using var store = LibraryStore.Open(Dest);
        using var held = new FileStream(copy, FileMode.Open, FileAccess.Read, FileShare.Read);

        var result = Dedup(store, [original, copy]);

        Assert.Equal([original, copy], result.Kept.Order(StringComparer.OrdinalIgnoreCase));
        Assert.Equal(copy, Assert.Single(result.Failed).Path);
    }

    private string Delivered(LibraryStore store, string from, string relative)
    {
        var path = Path.Combine(Dest, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.Copy(from, path);
        store.Add(relative, Fingerprinter.Fingerprint(path));
        return path;
    }

    [Fact]
    public void A_file_already_in_the_library_wins_and_gains_the_newer_metadata()
    {
        var picture = Picture("a.jpg");
        using var store = LibraryStore.Open(Dest);
        var kept = Delivered(store, picture, "library/a.jpg");
        var larger = CopyOf(picture, "bigger.jpg", "-resize", "300x300");
        Tag(larger, "-DateTimeOriginal=2021:01:01 10:00:00");

        var result = Dedup(store, [larger]);

        Assert.Empty(result.Kept);
        Assert.False(File.Exists(larger));
        Assert.Equal("2021:01:01 10:00:00", new ExifToolMetadataReader(_exiftool).Read(kept).Find("DateTimeOriginal"));
    }

    [Fact]
    public void A_sub_gallery_wins_over_the_main_library()
    {
        var picture = Picture("a.jpg");
        using var store = LibraryStore.Open(Dest);
        var main = Delivered(store, picture, "library/a.jpg");

        var result = Dedup(store, [picture], subGallery: true);

        Assert.Equal([picture], result.Kept);
        Assert.False(File.Exists(main));
        Assert.Empty(store.Entries());
        Assert.True(File.Exists(Path.Combine(Dest, "Duplicates", "library", "a.jpg")));
    }

    [Fact]
    public void A_crash_after_the_metadata_transfer_is_finished_by_the_next_run()
    {
        var keeper = Picture("a.jpg");
        var loser = Path.Combine(Source, "b.jpg");
        File.Copy(keeper, loser);
        Tag(loser, "-DateTimeOriginal=2021:01:01 10:00:00");
        // The state a crash leaves: the keeper already has the metadata, the other file has not moved.
        Tag(keeper, "-DateTimeOriginal=2021:01:01 10:00:00");
        using var store = LibraryStore.Open(Dest);

        var result = Dedup(store, [keeper, loser]);

        Assert.Single(result.Moved);
        Assert.False(File.Exists(loser));
    }

    [Fact]
    public async Task Truncated_files_are_corrupt_and_take_their_pair()
    {
        var still = Picture("IMG.jpg");
        var video = Path.Combine(Source, "IMG.mov");
        Run("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1", "-pix_fmt", "yuv420p", video);
        var bytes = File.ReadAllBytes(video);
        File.WriteAllBytes(video, bytes[..(bytes.Length / 2)]);
        var broken = Picture("broken.jpg");
        var half = File.ReadAllBytes(broken);
        File.WriteAllBytes(broken, half[..(half.Length / 2)]);
        var empty = Path.Combine(Source, "empty.png");
        File.WriteAllBytes(empty, []);
        var good = Picture("good.jpg");
        var checker = new IntegrityChecker(_runner);

        var moved = await checker.QuarantineAsync(
            [[still, video], [broken], [empty], [good]], Source, Path.Combine(Dest, "j.jsonl"), CancellationToken.None);

        Assert.Equal(4, moved.Count);
        Assert.True(File.Exists(good));
        Assert.True(File.Exists(Path.Combine(Source, "Corrupt", "IMG.jpg")));
    }

    private sealed class Used : IProcessRunner
    {
        public string Tool { get; private set; } = "";

        public Task<ToolResult> RunAsync(
            string tool, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            Tool = tool;
            return Task.FromResult(new ToolResult(0, "", ""));
        }
    }

    [Theory]
    [InlineData(new byte[] { 0x1A, 0x45, 0xDF, 0xA3 }, "a.webm", "ffmpeg")]
    [InlineData(new byte[] { 0xFF, 0xD8, 0xFF, 0xE0 }, "a.mov", "magick")]
    [InlineData(new byte[] { 0x49, 0x49, 0x2A, 0x00 }, "a.mp4", "magick")]
    [InlineData(new byte[] { 0x4D, 0x4D, 0x00, 0x2A }, "a.avi", "magick")]
    [InlineData(new byte[] { 0x00, 0x00, 0x00, 0x18 }, "a.mp4", "ffmpeg")]
    public async Task The_first_bytes_decide_how_a_file_is_checked(byte[] head, string name, string tool)
    {
        Directory.CreateDirectory(Source);
        var path = Path.Combine(Source, name);
        File.WriteAllBytes(path, head);
        var runner = new Used();

        await new IntegrityChecker(runner).IsIntactAsync(path, CancellationToken.None);

        Assert.Equal(tool, runner.Tool);
    }

    // libpng warns about a timestamp out of range; the picture itself is complete.
    [Fact]
    public async Task A_png_with_a_bad_timestamp_is_not_corrupt()
    {
        var path = Path.Combine(Source, "shot.png");
        Directory.CreateDirectory(Source);
        Run("magick", "-size", "64x64", "gradient:red-blue", "-define", "png:exclude-chunk=time,date", path);
        var png = File.ReadAllBytes(path).ToList();
        byte[] time = [.. "tIME"u8, 0x07, 0xE5, 6, 15, 99, 0, 0];
        var crc = uint.MaxValue;
        foreach (var b in time)
        {
            crc ^= b;
            for (var bit = 0; bit < 8; bit++)
            {
                crc = (crc >> 1) ^ (0xEDB88320u * (crc & 1));
            }
        }

        crc = ~crc;
        // After the signature and the header chunk.
        png.InsertRange(33, [0, 0, 0, 7, .. time, (byte)(crc >> 24), (byte)(crc >> 16), (byte)(crc >> 8), (byte)crc]);
        File.WriteAllBytes(path, [.. png]);

        Assert.True(await new IntegrityChecker(_runner).IsIntactAsync(path, CancellationToken.None));
    }

    // Phones write DNG with JPEG XL tiles, which ImageMagick cannot decode. A TIFF under that name is refused
    // by its raw reader in the same way.
    [Fact]
    public async Task A_raw_file_the_decoder_refuses_is_judged_by_its_layout()
    {
        Directory.CreateDirectory(Source);
        var tiff = Path.Combine(Source, "a.tif");
        Run("magick", "-size", "256x256", "plasma:fractal", "-compress", "none", tiff);
        var whole = Path.Combine(Source, "whole.dng");
        File.Copy(tiff, whole);
        var cut = Path.Combine(Source, "cut.dng");
        var bytes = File.ReadAllBytes(tiff);
        File.WriteAllBytes(cut, bytes[..(bytes.Length / 2)]);
        var checker = new IntegrityChecker(_runner);

        Assert.True(await checker.IsIntactAsync(whole, CancellationToken.None));
        Assert.False(await checker.IsIntactAsync(cut, CancellationToken.None));
    }
}

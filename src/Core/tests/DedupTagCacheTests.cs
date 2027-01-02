using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class DedupTagCacheTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    [Fact]
    public void A_library_file_is_read_once_however_many_incoming_files_compare_with_it()
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var library = Path.Combine(dest, "lib.jpg");
        File.WriteAllBytes(library, [1, 2, 3]);
        var first = Path.Combine(source, "a.jpg");
        var second = Path.Combine(source, "b.jpg");
        File.WriteAllBytes(first, [4, 5, 6]);
        File.WriteAllBytes(second, [7, 8, 9]);

        var fingerprinter = new SameFingerprinter();
        using var store = LibraryStore.Open(dest);
        store.Rescan(fingerprinter, TestContext.Current.CancellationToken);
        var reader = new CountingReader();

        new Deduplicator(store, dest, fingerprinter, reader, _exiftool)
            .Run([first, second], source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        Assert.Equal(1, reader.ReadsOf(library));
    }

    // Every picture looks alike but has its own bytes, so each incoming file reaches SamePhoto through the near match.
    [Fact]
    public async Task A_keeper_that_gains_a_date_is_read_again_before_the_next_comparison()
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var library = Path.Combine(dest, "lib.jpg");
        var dated = Path.Combine(source, "a.jpg");
        var undated = Path.Combine(source, "b.jpg");
        var runner = new ProcessRunner();
        var result = await runner.RunAsync("magick",
            ["-size", "64x64", "plasma:fractal", "-quality", "92", library],
            TimeSpan.FromMinutes(1), TestContext.Current.CancellationToken);
        Assert.Equal(0, result.ExitCode);
        File.Copy(library, undated);
        File.Copy(library, dated);

        // Tagging adds bytes, so the dated copy is the larger one and is compared first, as the test needs.
        _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=2020:01:02 03:04:05", dated]);

        var fingerprinter = new SameFingerprinter();
        using var store = LibraryStore.Open(dest);
        store.Rescan(fingerprinter, TestContext.Current.CancellationToken);
        var reader = new CountingReader(new ExifToolMetadataReader(_exiftool));

        new Deduplicator(store, dest, fingerprinter, reader, _exiftool)
            .Run([dated, undated], source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        // Compared once with the undated keeper, transferred (and read to check), then compared again.
        Assert.Equal(3, reader.ReadsOf(library));
    }

    // The undated keeper takes the 2020 date from the first duplicate. A later look-alike dated 2021 must then be kept,
    // because the keeper's new date conflicts with it; with the stale undated tags it would have been moved.
    [Fact]
    public void An_incoming_keeper_that_gains_a_date_keeps_a_later_look_alike_of_another_date()
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var runner = new ProcessRunner();
        var keeper = Path.Combine(source, "k.jpg");
        var dated2020 = Path.Combine(source, "d1.jpg");
        var dated2021 = Path.Combine(source, "d2.jpg");
        Magick(runner, "-size", "512x512", "plasma:fractal", "-quality", "92", keeper);
        Magick(runner, "-size", "256x256", "plasma:fractal", "-quality", "92", dated2020);
        Magick(runner, "-size", "128x128", "plasma:fractal", "-quality", "92", dated2021);
        _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=2020:01:02 03:04:05", dated2020]);
        _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=2021:01:02 03:04:05", dated2021]);

        var fingerprinter = new SameFingerprinter();
        using var store = LibraryStore.Open(dest);
        var reader = new ExifToolMetadataReader(_exiftool);

        var result = new Deduplicator(store, dest, fingerprinter, reader, _exiftool)
            .Run([keeper, dated2020, dated2021], source, isSubGallery: false,
                cancellation: TestContext.Current.CancellationToken);

        Assert.Equal(dated2020, Assert.Single(result.Moved).From);
        Assert.Contains(dated2021, result.Kept);
        Assert.DoesNotContain(result.Moved, m => m.From == dated2021);
    }

    // The library original is the only file compared with the incoming copy, so its read count is the cache's work.
    [Theory]
    [InlineData("edit", new[] { "-modulate", "103" }, "-Software=Adobe Photoshop")]
    [InlineData("crop", new[] { "-gravity", "center", "-crop", "100%x92%+0+0", "+repage" }, null)]
    [InlineData("rotation", new[] { "-rotate", "90" }, null)]
    public void A_library_original_is_read_once_when_an_incoming_edit_crop_or_turned_copy_is_related(
        string role, string[] change, string? tag)
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var runner = new ProcessRunner();
        var library = Path.Combine(dest, "lib.jpg");
        Magick(runner, "-size", "512x512", "plasma:fractal", "-quality", "92", library);
        _exiftool.Execute(["-overwrite_original", "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:00:00", library]);
        var incoming = Path.Combine(source, "b.jpg");
        Magick(runner, [library, .. change, incoming]);
        _exiftool.Execute(["-overwrite_original", "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:00:00", incoming]);
        if (tag is not null)
        {
            _exiftool.Execute(["-overwrite_original", tag, incoming]);
        }

        var fingerprinter = new MediaFingerprinter(runner);
        using var store = LibraryStore.Open(dest);
        store.Add("lib.jpg", fingerprinter.Fingerprint(library, TestContext.Current.CancellationToken));
        var reader = new CountingReader(new ExifToolMetadataReader(_exiftool));

        var result = new Deduplicator(store, dest, fingerprinter, reader, _exiftool)
            .Run([incoming], source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        Assert.Empty(result.Moved);
        Assert.Equal(role, Assert.Single(result.Related).Role);
        Assert.Equal(1, reader.ReadsOf(library));
    }

    // A library file whose picture is not alike is never compared, so it is never read.
    [Fact]
    public void A_library_file_that_is_not_compared_is_never_read()
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var runner = new ProcessRunner();
        var unrelated = Path.Combine(dest, "other.jpg");
        Magick(runner, "-size", "256x256", "gradient:red-blue", unrelated);
        var incoming = Path.Combine(source, "a.jpg");
        Magick(runner, "-size", "256x256", "plasma:fractal", incoming);

        var fingerprinter = new MediaFingerprinter(runner);
        using var store = LibraryStore.Open(dest);
        store.Add("other.jpg", fingerprinter.Fingerprint(unrelated, TestContext.Current.CancellationToken));
        var reader = new CountingReader(new ExifToolMetadataReader(_exiftool));

        new Deduplicator(store, dest, fingerprinter, reader, _exiftool)
            .Run([incoming], source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        Assert.Equal(0, reader.ReadsOf(unrelated));
    }

    private static void Magick(ProcessRunner runner, params string[] arguments)
    {
        var result = runner.RunAsync("magick", arguments, TimeSpan.FromMinutes(1), TestContext.Current.CancellationToken)
            .GetAwaiter().GetResult();
        Assert.Equal(0, result.ExitCode);
    }

    private sealed class SameFingerprinter : IFileFingerprinter
    {
        public Fingerprint Fingerprint(string path, CancellationToken cancellation) =>
            new(Path.GetFileName(path), 1UL, [1f]);
    }

    private sealed class CountingReader(IMetadataReader? inner = null) : IMetadataReader
    {
        private readonly Dictionary<string, int> _reads = new(StringComparer.OrdinalIgnoreCase);

        public MediaTags Read(string path)
        {
            _reads[path] = ReadsOf(path) + 1;
            return inner?.Read(path) ?? new MediaTags(new Dictionary<string, string>());
        }

        public int ReadsOf(string path) => _reads.GetValueOrDefault(path);
    }
}

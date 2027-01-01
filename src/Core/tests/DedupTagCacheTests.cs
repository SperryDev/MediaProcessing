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
    private sealed class SameFingerprinter : IFileFingerprinter
    {
        public Fingerprint Fingerprint(string path, CancellationToken cancellation) =>
            new(Path.GetFileName(path), 1UL, [1f]);
    }

    private sealed class CountingReader : IMetadataReader
    {
        private readonly Dictionary<string, int> _reads = new(StringComparer.OrdinalIgnoreCase);

        public MediaTags Read(string path)
        {
            _reads[path] = ReadsOf(path) + 1;
            return new MediaTags(new Dictionary<string, string>());
        }

        public int ReadsOf(string path) => _reads.GetValueOrDefault(path);
    }
}

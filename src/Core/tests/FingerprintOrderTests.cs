using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class FingerprintOrderTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    // Fingerprints finish in reverse order, so the last file is ready first. The kept file must still be the first
    // one in the incoming order, because that is the order the duplicates are decided in.
    [Fact]
    public void Out_of_order_fingerprints_keep_the_first_incoming_file_as_the_keeper()
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var files = Enumerable.Range(0, 5).Select(i =>
        {
            var path = Path.Combine(source, $"a{i}.jpg");
            File.WriteAllBytes(path, [(byte)i]);
            return path;
        }).ToList();

        using var store = LibraryStore.Open(dest);
        var result = new Deduplicator(store, dest, new ReverseDelay(), new NoTags(), _exiftool)
            .Run(files, source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        var kept = Assert.Single(result.Kept);
        Assert.EndsWith("a0.jpg", kept, StringComparison.Ordinal);
        Assert.Equal(4, result.Moved.Count);
    }

    private sealed class ReverseDelay : IFileFingerprinter
    {
        public Fingerprint Fingerprint(string path, CancellationToken cancellation)
        {
            var index = path[^5] - '0';
            Thread.Sleep(10 * (5 - index));
            return new Fingerprint("same");
        }
    }

    private sealed class NoTags : IMetadataReader
    {
        public MediaTags Read(string path) => new(new Dictionary<string, string>());
    }
}

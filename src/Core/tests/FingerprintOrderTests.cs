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

    // a0 finishes last: it waits until the other three are done. Hashes pair a0 with a2 and a1 with a3, so a pairing
    // that follows completion order instead of incoming order decides different keepers and moves.
    [Fact]
    public void Out_of_order_fingerprints_keep_each_file_paired_with_its_own_print()
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var files = Enumerable.Range(0, 4).Select(i =>
        {
            var path = Path.Combine(source, $"a{i}.jpg");
            File.WriteAllBytes(path, [(byte)i]);
            return path;
        }).ToList();

        using var store = LibraryStore.Open(dest);
        var result = new Deduplicator(store, dest, new LastFirst(), new NoTags(), _exiftool)
        {
            ParallelLimit = 4,
        }.Run(files, source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        Assert.Equal(["a0.jpg", "a1.jpg"], result.Kept.Select(Path.GetFileName).Order());
        Assert.Equal(
            [("a2.jpg", "a0.jpg"), ("a3.jpg", "a1.jpg")],
            result.Moved.Select(m => (Path.GetFileName(m.From), Path.GetFileName(m.DuplicateOf))).Order());
    }

    private sealed class LastFirst : IFileFingerprinter
    {
        private static readonly string[] Hashes = ["x", "y", "x", "y"];
        private readonly TaskCompletionSource _others = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private int _finished;

        public Fingerprint Fingerprint(string path, CancellationToken cancellation)
        {
            var index = path[^5] - '0';
            if (index == 0)
            {
                _others.Task.Wait(TimeSpan.FromSeconds(10), cancellation);
            }
            else if (Interlocked.Increment(ref _finished) == 3)
            {
                _others.TrySetResult();
            }

            return new Fingerprint(Hashes[index]);
        }
    }

    private sealed class NoTags : IMetadataReader
    {
        public MediaTags Read(string path) => new(new Dictionary<string, string>());
    }
}

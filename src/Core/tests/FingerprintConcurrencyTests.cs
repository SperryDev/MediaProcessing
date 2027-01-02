using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class FingerprintConcurrencyTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    [Fact]
    public void Fingerprinting_never_runs_more_tools_at_once_than_the_cap()
    {
        var dest = Path.Combine(_temp.Path, "dest");
        var source = Path.Combine(_temp.Path, "work");
        Directory.CreateDirectory(dest);
        Directory.CreateDirectory(source);
        var files = Enumerable.Range(0, 40).Select(i =>
        {
            var path = Path.Combine(source, $"f{i:D2}.jpg");
            File.WriteAllBytes(path, [(byte)i]);
            return path;
        }).ToList();

        var fingerprinter = new OverlapMeter();
        using var store = LibraryStore.Open(dest);

        // A lower limit than the processor count, so the cap shows on any machine.
        const int limit = 2;
        new Deduplicator(store, dest, fingerprinter, new NoTags(), _exiftool) { ParallelLimit = limit }
            .Run(files, source, isSubGallery: false, cancellation: TestContext.Current.CancellationToken);

        // The meter waits until the limit is full, so the peak equals the limit only if the cap is honoured.
        Assert.Equal(limit, fingerprinter.Peak);
    }

    [Fact]
    public void Default_limit_is_the_smaller_of_four_and_the_processor_count()
    {
        Assert.Equal(Math.Min(4, Environment.ProcessorCount), Deduplicator.DefaultParallelLimit);
    }

    private sealed class OverlapMeter : IFileFingerprinter
    {
        private int _running;
        private int _peak;
        private readonly TaskCompletionSource _full = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public int Peak => _peak;

        // The first calls wait until the cap is full, so the peak reaches the cap unless the cap is not honoured.
        public Fingerprint Fingerprint(string path, CancellationToken cancellation)
        {
            var now = Interlocked.Increment(ref _running);
            InterlockedMax(ref _peak, now);
            if (now >= 2)
            {
                _full.TrySetResult();
            }

            _full.Task.Wait(TimeSpan.FromSeconds(10), cancellation);
            Thread.Sleep(5);
            Interlocked.Decrement(ref _running);
            return new Fingerprint(Path.GetFileName(path));
        }

        private static void InterlockedMax(ref int target, int value)
        {
            int seen;
            do
            {
                seen = target;
                if (value <= seen)
                {
                    return;
                }
            }
            while (Interlocked.CompareExchange(ref target, value, seen) != seen);
        }
    }

    private sealed class NoTags : IMetadataReader
    {
        public MediaTags Read(string path) => new(new Dictionary<string, string>());
    }
}

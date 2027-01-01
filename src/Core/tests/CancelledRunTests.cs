using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class CancelledRunTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    [Fact]
    public void A_cancelled_rescan_keeps_the_old_rows()
    {
        _temp.File("a.jpg", "a");
        _temp.File("b.jpg", "b");
        using var store = LibraryStore.Open(_temp.Path);
        store.Add("old.jpg", new Fingerprint("old"));
        using var cancel = new CancellationTokenSource();

        Assert.ThrowsAny<OperationCanceledException>(() =>
            store.Rescan(new CancelsOnSecondCall(cancel), cancel.Token));

        Assert.NotNull(store.GetFingerprint("old.jpg"));
    }

    [Fact]
    public void A_cancelled_dedup_run_throws_the_cancellation_itself_not_an_aggregate()
    {
        var first = _temp.File("a.jpg", "a");
        var second = _temp.File("b.jpg", "b");
        using var exiftool = new ExifToolSession();
        using var store = LibraryStore.Open(_temp.Path);
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();
        var deduplicator = new Deduplicator(
            store, _temp.Path, new FileHashFingerprinter(), new ExifToolMetadataReader(exiftool), exiftool);

        Assert.ThrowsAny<OperationCanceledException>(() =>
            deduplicator.Run([first, second], _temp.Path, isSubGallery: false, cancellation: cancel.Token));
    }

    /// <summary>Returns a fingerprint the first time, then cancels and refuses.</summary>
    private sealed class CancelsOnSecondCall(CancellationTokenSource cancel) : IFileFingerprinter
    {
        private int _calls;

        public Fingerprint Fingerprint(string path, CancellationToken cancellation)
        {
            if (++_calls > 1)
            {
                cancel.Cancel();
                cancellation.ThrowIfCancellationRequested();
            }

            return new Fingerprint("new");
        }
    }
}

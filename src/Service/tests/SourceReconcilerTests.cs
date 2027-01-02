using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Service.Tests;

public sealed class SourceReconcilerTests : IDisposable
{
    private readonly TempFolder _temp = new();

    private string Source => Path.Combine(_temp.Path, "in");

    private string Destination => Path.Combine(_temp.Path, "out");

    public SourceReconcilerTests()
    {
        Directory.CreateDirectory(Source);
        Directory.CreateDirectory(Destination);
    }

    public void Dispose() => _temp.Dispose();

    // A file the watcher missed: present in the source, absent from the files table, so one run is queued for it.
    [Fact]
    public void A_source_file_missing_from_the_files_table_is_queued()
    {
        var file = Path.Combine(Source, "IMG_9.jpg");
        File.WriteAllBytes(file, [7]);

        var queued = SourceReconciler.Enqueue(Destination, Source, OriginalsPolicy.Keep);

        Assert.Equal(1, queued);
        using var store = LibraryStore.Open(Destination);
        Assert.Single(store.Jobs());
    }

    // A file the library already tracks is not queued again.
    [Fact]
    public void A_tracked_source_file_is_not_queued_again()
    {
        var file = Path.Combine(Source, "IMG_9.jpg");
        File.WriteAllBytes(file, [7]);
        using (var store = LibraryStore.Open(Destination))
        {
            store.Track(file, 1, DateTime.UtcNow);
        }

        Assert.Equal(0, SourceReconciler.Enqueue(Destination, Source, OriginalsPolicy.Keep));
        using var after = LibraryStore.Open(Destination);
        Assert.Empty(after.Jobs());
    }
}

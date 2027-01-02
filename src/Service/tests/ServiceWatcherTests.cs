using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Service.Tests;

public sealed class ServiceWatcherTests : IDisposable
{
    private readonly TempFolder _temp = new();

    private string Source => Path.Combine(_temp.Path, "in");

    private string Destination => Path.Combine(_temp.Path, "out");

    public ServiceWatcherTests()
    {
        Directory.CreateDirectory(Source);
        Directory.CreateDirectory(Destination);
    }

    public void Dispose() => _temp.Dispose();

    // Real folder: a picture dropped in is queued once it has settled, and the queued run names the watched folder.
    [Fact]
    public async Task A_file_dropped_into_a_watched_folder_is_queued_once_it_settles()
    {
        await using var watcher = ServiceWatcher.Start(Destination, Source, TimeSpan.FromMilliseconds(200));
        await File.WriteAllBytesAsync(Path.Combine(Source, "IMG_1.jpg"), [1, 2, 3], TestContext.Current.CancellationToken);

        var jobs = await WaitForJobs(TestContext.Current.CancellationToken);

        var job = Assert.Single(jobs);
        Assert.Equal("queued", job.State);
        var options = System.Text.Json.JsonSerializer.Deserialize<RunOptions>(job.Payload)!;
        Assert.Equal(Source, options.Source);
    }

    private async Task<IReadOnlyList<JobRecord>> WaitForJobs(CancellationToken cancellation)
    {
        var deadline = DateTimeOffset.UtcNow + TimeSpan.FromSeconds(15);
        while (DateTimeOffset.UtcNow < deadline)
        {
            try
            {
                using var store = LibraryStore.Open(Destination);
                var jobs = store.Jobs();
                if (jobs.Count > 0)
                {
                    return jobs;
                }
            }
            catch (DestinationLockedException)
            {
                // The watcher is writing the queue at this moment; look again.
            }

            await Task.Delay(100, cancellation);
        }

        return [];
    }
}

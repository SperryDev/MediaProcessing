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

    // A file that was already in the folder before the watcher started, and that no event reported, is queued by the
    // periodic reconcile.
    [Fact]
    public async Task A_file_the_watcher_never_saw_is_queued_by_the_periodic_reconcile()
    {
        File.WriteAllBytes(Path.Combine(Source, "IMG_0.jpg"), [9]);

        await using var watcher = ServiceWatcher.Start(Destination, Source, TimeSpan.FromMilliseconds(200),
            reconcileEvery: TimeSpan.FromMilliseconds(300));

        var jobs = await WaitForJobs(TestContext.Current.CancellationToken);

        var options = System.Text.Json.JsonSerializer.Deserialize<RunOptions>(Assert.Single(jobs).Payload)!;
        Assert.Equal(OriginalsPolicy.Keep, options.Originals);
    }

    // With unattended removal switched on, the queued run takes the configured policy (null: the run's own setting).
    [Fact]
    public async Task A_watcher_with_unattended_removal_on_queues_the_configured_policy()
    {
        await using var watcher = ServiceWatcher.Start(Destination, Source, TimeSpan.FromMilliseconds(200),
            removeOriginals: true);
        await File.WriteAllBytesAsync(Path.Combine(Source, "IMG_2.jpg"), [4, 5, 6], TestContext.Current.CancellationToken);

        var job = Assert.Single(await WaitForJobs(TestContext.Current.CancellationToken));
        Assert.Null(System.Text.Json.JsonSerializer.Deserialize<RunOptions>(job.Payload)!.Originals);
    }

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
        Assert.Equal(OriginalsPolicy.Keep, options.Originals);
    }

    // Paused while a run is active: the file settles, but nothing is queued until the watcher is resumed.
    [Fact]
    public async Task A_paused_watcher_queues_nothing_until_it_is_resumed()
    {
        await using var watcher = ServiceWatcher.Start(Destination, Source, TimeSpan.FromMilliseconds(200));
        watcher.Paused = true;
        await File.WriteAllBytesAsync(Path.Combine(Source, "IMG_2.jpg"), [4, 5, 6], TestContext.Current.CancellationToken);

        await Task.Delay(TimeSpan.FromSeconds(2), TestContext.Current.CancellationToken);
        Assert.Empty(await WaitForJobs(TimeSpan.FromMilliseconds(300), TestContext.Current.CancellationToken));

        watcher.Paused = false;
        Assert.Single(await WaitForJobs(TestContext.Current.CancellationToken));
    }

    private Task<IReadOnlyList<JobRecord>> WaitForJobs(CancellationToken cancellation) =>
        WaitForJobs(TimeSpan.FromSeconds(15), cancellation);

    private async Task<IReadOnlyList<JobRecord>> WaitForJobs(TimeSpan limit, CancellationToken cancellation)
    {
        var deadline = DateTimeOffset.UtcNow + limit;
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

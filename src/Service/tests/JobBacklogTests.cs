using MediaProcessing.Controller;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Service.Tests;

public sealed class JobBacklogTests : IDisposable
{
    private readonly TempFolder _temp = new();

    private string Destination => Path.Combine(_temp.Path, "out");

    public JobBacklogTests()
    {
        Directory.CreateDirectory(Path.Combine(_temp.Path, "a"));
        Directory.CreateDirectory(Path.Combine(_temp.Path, "b"));
    }

    public void Dispose() => _temp.Dispose();

    [Fact]
    public async Task Two_jobs_survive_a_restart_and_each_runs_once_in_order()
    {
        var cancellation = TestContext.Current.CancellationToken;
        new JobBacklog(Destination, cancellation).Enqueue(Options("a"));
        new JobBacklog(Destination, cancellation).Enqueue(Options("b"));

        // A restarted host has no memory of the first queue: everything comes back from the library.
        var restarted = new JobBacklog(Destination, cancellation);
        var ran = await restarted.RunPendingAsync();

        Assert.Equal(new long[] { 1, 2 }, ran);
        Assert.Empty(await restarted.RunPendingAsync());
        Assert.All(restarted.Jobs(), job => Assert.Equal("done", job.State));
    }

    private RunOptions Options(string source) =>
        new(Path.Combine(_temp.Path, source), Destination, PipelineKind.Gallery, null, null, null, null, false, false);
}

using System.Text.Json;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Controller;

/// <summary>
/// Runs a destination's queued runs one at a time, in the order they were added. The queue lives in the library, so a
/// restarted host carries on from where it stopped. The library is opened only for each step, never during a run,
/// because a run takes the library for itself.
/// </summary>
public sealed class JobBacklog(string destination, CancellationToken cancellation)
{
    public long Enqueue(RunOptions options)
    {
        using var store = LibraryStore.Open(destination);
        return store.EnqueueJob(JsonSerializer.Serialize(options));
    }

    /// <summary>Runs every queued job once. Returns the ids run, in order.</summary>
    public async Task<IReadOnlyList<long>> RunPendingAsync()
    {
        using (var store = LibraryStore.Open(destination))
        {
            store.ResetRunningJobs();
        }

        var ran = new List<long>();
        while (NextQueued() is { } job)
        {
            SetState(job.Id, "running");
            var succeeded = await RunJobAsync(JsonSerializer.Deserialize<RunOptions>(job.Payload)!);
            SetState(job.Id, succeeded ? "done" : "failed");
            ran.Add(job.Id);
        }

        return ran;
    }

    public IReadOnlyList<JobRecord> Jobs()
    {
        using var store = LibraryStore.Open(destination);
        return store.Jobs();
    }

    private JobRecord? NextQueued() => Jobs().FirstOrDefault(job => job.State == "queued");

    private void SetState(long id, string state)
    {
        using var store = LibraryStore.Open(destination);
        store.SetJobState(id, state);
    }

    private async Task<bool> RunJobAsync(RunOptions options)
    {
        try
        {
            var controller = new PipelineController(new ControllerOutput(_ => { }, _ => { }), cancellation);
            return await controller.Run(options) == ExitCodes.Success;
        }
        catch (FatalRunException)
        {
            return false;
        }
    }
}

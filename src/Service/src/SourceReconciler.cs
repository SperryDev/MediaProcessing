using MediaProcessing.Controller;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Service;

/// <summary>
/// Finds the files in a source folder that the library has never tracked, which the watcher missed, and queues one
/// run for them. Called on a timer by the watcher.
/// </summary>
public static class SourceReconciler
{
    /// <returns>The number of files that were not tracked; zero means nothing was queued.</returns>
    public static int Enqueue(string destination, string source, OriginalsPolicy? originals)
    {
        int missing;
        bool queued;
        using (var store = LibraryStore.Open(destination))
        {
            var tracked = store.TrackedSources();
            missing = Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories)
                .Count(path => !tracked.Contains(path));
            // A run already waiting or running will pick the missing files up, so no second job is added.
            queued = store.Jobs().Any(job => job.State is "queued" or "running");
        }

        if (missing > 0 && !queued)
        {
            new JobBacklog(destination, CancellationToken.None).Enqueue(
                new RunOptions(source, destination, PipelineKind.Gallery, null, null, null, originals, false, false));
        }

        return missing;
    }
}

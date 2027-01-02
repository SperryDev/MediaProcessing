using MediaProcessing.Controller;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Service;

/// <summary>
/// Watches one source folder and queues a run of it once the new files have settled. While <see cref="Paused"/> is
/// set nothing is queued; the files stay tracked and are queued after the pause. An overflow queues a run at once.
/// </summary>
public sealed class ServiceWatcher : IAsyncDisposable
{
    private static readonly TimeSpan Tick = TimeSpan.FromMilliseconds(250);
    private readonly string _destination;
    private readonly string _source;
    private readonly WatchTracker _tracker;
    private readonly FileSystemWatcher _watch;
    private readonly CancellationTokenSource _stop = new();
    private readonly Task _loop;
    private volatile bool _paused;
    private readonly OriginalsPolicy? _originals;
    private bool _pending;
    private readonly TimeSpan _reconcileEvery;
    private DateTimeOffset _nextReconcile;

    private ServiceWatcher(string destination, string source, TimeSpan settle, bool removeOriginals, TimeSpan reconcileEvery)
    {
        _destination = destination;
        _source = source;
        _reconcileEvery = reconcileEvery;
        // The first reconcile comes one interval after start, so it cannot race with a pause set right after start.
        _nextReconcile = DateTimeOffset.UtcNow + reconcileEvery;
        // Unattended runs keep the originals unless the config says otherwise (UnattendedRemoveOriginals, default off).
        _originals = removeOriginals ? null : OriginalsPolicy.Keep;
        _tracker = new WatchTracker(settle, () => DateTimeOffset.UtcNow, IsComplete);
        _watch = new FileSystemWatcher(source)
        {
            IncludeSubdirectories = true,
            NotifyFilter = NotifyFilters.FileName | NotifyFilters.Size | NotifyFilters.LastWrite,
        };
        _watch.Created += (_, e) => Observe(e.FullPath);
        _watch.Changed += (_, e) => Observe(e.FullPath);
        _watch.Renamed += (_, e) => Observe(e.FullPath);
        _watch.Error += (_, _) => _tracker.Overflow();
        _watch.EnableRaisingEvents = true;
        _loop = Run(_stop.Token);
    }

    /// <summary>True while queueing is paused, for example during a run.</summary>
    public bool Paused
    {
        get => _paused;
        set => _paused = value;
    }

    public static ServiceWatcher Start(string destination, string source, TimeSpan settle, bool removeOriginals = false,
        TimeSpan? reconcileEvery = null) =>
        new(destination, source, settle, removeOriginals, reconcileEvery ?? TimeSpan.FromMinutes(10));

    public async ValueTask DisposeAsync()
    {
        _watch.Dispose();
        await _stop.CancelAsync();
        await _loop;
        _stop.Dispose();
    }

    private void Observe(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                _tracker.Observe(path, new FileInfo(path).Length);
            }
        }
        catch (IOException)
        {
            // The file went away while it was being seen; the next event or the reconcile picks it up.
        }
    }

    private async Task Run(CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                await Task.Delay(Tick, stop);
            }
            catch (OperationCanceledException)
            {
                return;
            }

            if (_paused)
            {
                continue;
            }

            if (DateTimeOffset.UtcNow >= _nextReconcile)
            {
                _nextReconcile = DateTimeOffset.UtcNow + _reconcileEvery;
                ReconcileQuietly();
            }

            var rescan = _tracker.TakeRescanRequest();
            var settled = _tracker.TakeSettledGroups();
            _pending |= rescan || settled.Count > 0;
            if (_pending)
            {
                _pending = !TryEnqueue();
            }
        }
    }

    // A busy library skips this pass; the next timer tick tries again.
    private void ReconcileQuietly()
    {
        try
        {
            SourceReconciler.Enqueue(_destination, _source, _originals);
        }
        catch (DestinationLockedException)
        {
        }
    }

    // The library is busy for a moment during a run or another write; the queue is tried again on the next tick.
    private bool TryEnqueue()
    {
        try
        {
            new JobBacklog(_destination, CancellationToken.None).Enqueue(
                new RunOptions(_source, _destination, PipelineKind.Gallery, null, null, null, _originals, false, false));
            return true;
        }
        catch (DestinationLockedException)
        {
            return false;
        }
    }

    // A file still open for writing is not complete; a file that has gone is complete, so its group can settle.
    private static bool IsComplete(string path)
    {
        if (!File.Exists(path))
        {
            return true;
        }

        try
        {
            using var _ = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.None);
            return true;
        }
        catch (IOException)
        {
            return false;
        }
    }
}

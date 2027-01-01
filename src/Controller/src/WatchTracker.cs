namespace MediaProcessing.Controller;

/// <summary>
/// Groups watched files into units ready to process. Files that share a name stem (a live photo's still and movie)
/// settle together. A file is settled once it has been quiet for the settle time and the caller reports it complete.
/// A watcher overflow requests one full rescan.
/// </summary>
public sealed class WatchTracker
{
    private readonly TimeSpan _settle;
    private readonly Func<DateTimeOffset> _now;
    private readonly Func<string, bool> _complete;
    private readonly Dictionary<string, Entry> _files = new(StringComparer.OrdinalIgnoreCase);
    private readonly object _sync = new();
    private bool _rescan;

    private sealed record Entry(string FilePath, long Size, DateTimeOffset LastActivity);

    public WatchTracker(TimeSpan settle, Func<DateTimeOffset> now, Func<string, bool> complete)
    {
        _settle = settle;
        _now = now;
        _complete = complete;
    }

    /// <summary>A change of size, or a file not seen before, counts as activity. Same-size events do not extend the wait.</summary>
    public void Observe(string path, long size)
    {
        lock (_sync)
        {
            var now = _now();
            var last = _files.TryGetValue(path, out var known) && known.Size == size ? known.LastActivity : now;
            _files[path] = new Entry(path, size, last);
        }
    }

    public void Overflow()
    {
        lock (_sync)
        {
            _rescan = true;
        }
    }

    /// <summary>Removes and returns the groups whose every file is quiet and complete. Each group lists its paths in order.</summary>
    public IReadOnlyList<IReadOnlyList<string>> TakeSettledGroups()
    {
        lock (_sync)
        {
            var now = _now();
            var settled = new List<IReadOnlyList<string>>();
            foreach (var group in _files.Values.GroupBy(entry => GroupKey(entry.FilePath)).ToList())
            {
                if (!group.All(entry => now - entry.LastActivity >= _settle && _complete(entry.FilePath)))
                {
                    continue;
                }

                settled.Add(group.Select(entry => entry.FilePath).OrderBy(p => p, StringComparer.Ordinal).ToList());
                foreach (var entry in group)
                {
                    _files.Remove(entry.FilePath);
                }
            }

            return settled;
        }
    }

    /// <summary>True once after an overflow, then false until the next one.</summary>
    public bool TakeRescanRequest()
    {
        lock (_sync)
        {
            var requested = _rescan;
            _rescan = false;
            return requested;
        }
    }

    private static string GroupKey(string path) =>
        Path.Combine(Path.GetDirectoryName(path) ?? string.Empty, Path.GetFileNameWithoutExtension(path));
}

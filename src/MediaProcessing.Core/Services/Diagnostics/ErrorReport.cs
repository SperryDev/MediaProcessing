using System.Collections.Concurrent;
using System.Text.Json;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Diagnostics;

/// <summary>The files that failed during a run. Safe to add to from several threads.</summary>
public sealed class ErrorReport
{
    private static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web) { WriteIndented = true };
    private readonly ConcurrentQueue<ErrorEntry> _entries = new();

    public IReadOnlyCollection<ErrorEntry> Entries => _entries;

    public void Add(string item, string step, Exception exception)
    {
        ArgumentNullException.ThrowIfNull(exception);
        _entries.Enqueue(new ErrorEntry(item, step, exception.Message));
    }

    public void Write(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        // Moved into place, so a reader never sees half a report.
        var part = path + ".part";
        File.WriteAllText(part, JsonSerializer.Serialize(_entries, Options));
        File.Move(part, path, overwrite: true);
    }
}

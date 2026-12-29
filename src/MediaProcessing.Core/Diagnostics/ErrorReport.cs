using System.Collections.Concurrent;
using System.Text.Json;

namespace MediaProcessing.Core.Diagnostics;

public sealed record ErrorEntry(string Item, string Step, string Message);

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
        File.WriteAllText(path, JsonSerializer.Serialize(_entries, Options));
    }
}

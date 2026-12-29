using System.Text.Json;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Cli.Tests.Golden;

public sealed record SnapshotFile(string Path, string ContentHash, IReadOnlyDictionary<string, string> Fields);

/// <summary>An output tree as written by tools/Export-Snapshot.ps1.</summary>
public sealed record Snapshot(IReadOnlyList<SnapshotFile> Files)
{
    private static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web);

    public static Snapshot Parse(string json)
    {
        var snapshot = JsonSerializer.Deserialize<Snapshot>(json, Options);
        if (snapshot?.Files is null || snapshot.Files.Any(f => f.Path is null || f.ContentHash is null || f.Fields is null))
        {
            throw new FormatException("A snapshot needs files, each with a path, contentHash and fields.");
        }

        return snapshot;
    }
}

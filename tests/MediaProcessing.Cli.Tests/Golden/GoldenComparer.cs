using System.Text.Json;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Cli.Tests.Golden;


public sealed record Difference(string Path, string Field, string? Expected, string? Actual);

/// <summary>An intended change. A path of "*" covers every file of the fixture.</summary>
public sealed record AllowedDifference(string Fixture, string Path, string Field, string Reason);

public sealed record AllowList(IReadOnlyList<AllowedDifference> Allowed, IReadOnlyList<string> VolatileFields)
{
    private static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web);

    public static AllowList Parse(string json)
    {
        var list = JsonSerializer.Deserialize<AllowList>(json, Options) ?? throw new FormatException("Empty allow list.");
        var allowed = list.Allowed ?? [];
        if (allowed.Any(a => string.IsNullOrWhiteSpace(a.Fixture) || string.IsNullOrWhiteSpace(a.Path)
            || string.IsNullOrWhiteSpace(a.Field) || string.IsNullOrWhiteSpace(a.Reason)))
        {
            throw new FormatException("Every allowed difference needs a fixture, path, field and reason.");
        }

        return new AllowList(allowed, list.VolatileFields ?? []);
    }

    public bool Allows(string fixture, Difference difference) =>
        Allowed.Any(a => a.Fixture == fixture && (a.Path == "*" || a.Path == difference.Path) && a.Field == difference.Field);
}

/// <summary>Compares an output tree with the captured one and returns the differences nobody listed.</summary>
public static class GoldenComparer
{
    public const string Missing = "$missing";
    public const string Extra = "$extra";
    public const string Moved = "$moved";

    public static IReadOnlyList<Difference> Compare(string fixture, Snapshot expected, Snapshot actual, AllowList allowList)
    {
        var actualByPath = actual.Files.ToDictionary(f => f.Path, StringComparer.Ordinal);
        var expectedPaths = expected.Files.Select(f => f.Path).ToHashSet(StringComparer.Ordinal);
        var unclaimed = actual.Files.Where(f => !expectedPaths.Contains(f.Path)).ToList();
        var differences = new List<Difference>();

        foreach (var file in expected.Files)
        {
            if (actualByPath.TryGetValue(file.Path, out var match))
            {
                CompareFields(file, match, allowList.VolatileFields, differences);
                continue;
            }

            var moved = unclaimed.Find(f => f.ContentHash == file.ContentHash);
            if (moved is null)
            {
                differences.Add(new Difference(file.Path, Missing, file.Path, null));
                continue;
            }

            unclaimed.Remove(moved);
            differences.Add(new Difference(file.Path, Moved, file.Path, moved.Path));
            CompareFields(file, moved, allowList.VolatileFields, differences);
        }

        differences.AddRange(unclaimed.Select(f => new Difference(f.Path, Extra, null, f.Path)));
        return differences.Where(d => !allowList.Allows(fixture, d)).ToList();
    }

    private static void CompareFields(
        SnapshotFile expected, SnapshotFile actual, IReadOnlyList<string> volatileFields, List<Difference> differences)
    {
        foreach (var field in expected.Fields.Keys.Union(actual.Fields.Keys).Except(volatileFields).Order(StringComparer.Ordinal))
        {
            var before = expected.Fields.GetValueOrDefault(field);
            var after = actual.Fields.GetValueOrDefault(field);
            if (before != after)
            {
                differences.Add(new Difference(expected.Path, field, before, after));
            }
        }
    }
}

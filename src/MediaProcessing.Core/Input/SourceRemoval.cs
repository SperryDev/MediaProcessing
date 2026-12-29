using MediaProcessing.Core.Storage;

namespace MediaProcessing.Core.Input;

/// <summary>What happened to one source file: the staged output that was checked, and what was delivered.</summary>
public sealed record SourceOutcome(
    string Source, string Delivered, long StagedSize, string StagedHash, bool AllStepsSucceeded, bool Committed);

/// <summary>
/// The only place a source file is removed. Call it as the last action of a run. Files without an outcome
/// (unsupported, unreferenced, duplicate or corrupt) are never touched.
/// </summary>
public static class SourceRemoval
{
    public static IReadOnlyList<string> Apply(
        IEnumerable<SourceOutcome> outcomes, OriginalsPolicy policy, string? moveAsideRoot, string? sourceRoot)
    {
        ArgumentNullException.ThrowIfNull(outcomes);
        var removed = new List<string>();
        if (policy == OriginalsPolicy.Keep)
        {
            return removed;
        }

        var fingerprinter = new FileHashFingerprinter();
        var names = new NameReservations();
        // A source with several outputs must have every one of them verified.
        foreach (var source in outcomes.GroupBy(o => o.Source, StringComparer.OrdinalIgnoreCase))
        {
            if (!File.Exists(source.Key) || !source.All(o => Verified(o, fingerprinter)))
            {
                continue;
            }

            if (policy == OriginalsPolicy.MoveAside)
            {
                ArgumentException.ThrowIfNullOrEmpty(moveAsideRoot);
                var relative = sourceRoot is null ? Path.GetFileName(source.Key) : Path.GetRelativePath(sourceRoot, source.Key);
                var folder = Path.Combine(moveAsideRoot, Path.GetDirectoryName(relative) ?? "");
                SafeFile.Move(source.Key, names.Reserve(folder, Path.GetFileName(relative)));
            }
            else
            {
                File.Delete(source.Key);
            }

            removed.Add(source.Key);
        }

        return removed;
    }

    private static bool Verified(SourceOutcome outcome, FileHashFingerprinter fingerprinter)
    {
        var delivered = new FileInfo(outcome.Delivered);
        return outcome.AllStepsSucceeded && outcome.Committed && delivered.Exists
            && !string.Equals(delivered.FullName, Path.GetFullPath(outcome.Source), StringComparison.OrdinalIgnoreCase)
            && delivered.Length == outcome.StagedSize
            && fingerprinter.Fingerprint(delivered.FullName).ContentHash == outcome.StagedHash;
    }
}

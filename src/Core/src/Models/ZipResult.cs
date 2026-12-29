using System.Text.RegularExpressions;

namespace MediaProcessing.Core.Models;

public sealed record ZipResult(IReadOnlyList<string> Files, IReadOnlyList<string> Problems)
{
    /// <summary>True only when every entry was extracted and every extracted file is accounted for.</summary>
    public bool CanRemoveArchive(IEnumerable<string> accountedFor)
    {
        var accounted = new HashSet<string>(accountedFor, StringComparer.OrdinalIgnoreCase);
        return Problems.Count == 0 && Files.All(accounted.Contains);
    }
}

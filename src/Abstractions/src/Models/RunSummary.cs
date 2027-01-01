using System.Globalization;

namespace MediaProcessing.Core.Models;

public sealed record RunSummary(
    int Delivered, int Duplicates, int Corrupt, int Removed, IReadOnlyCollection<ErrorEntry> Errors,
    IReadOnlyList<string> Planned);

namespace MediaProcessing.Core.Models;

public sealed record DedupResult(
    IReadOnlyList<string> Kept, IReadOnlyList<DuplicateMove> Moved, IReadOnlyList<DuplicateFailure> Failed);

namespace MediaProcessing.Core.Models;

/// <summary>A duplicate that stayed where it was, and why.</summary>
public sealed record DuplicateFailure(string Path, Exception Error);

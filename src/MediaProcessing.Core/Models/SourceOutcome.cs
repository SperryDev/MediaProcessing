namespace MediaProcessing.Core.Models;

/// <summary>What happened to one source file: the staged output that was checked, and what was delivered.</summary>
public sealed record SourceOutcome(
    string Source, string Delivered, long StagedSize, string StagedHash, bool AllStepsSucceeded, bool Committed);

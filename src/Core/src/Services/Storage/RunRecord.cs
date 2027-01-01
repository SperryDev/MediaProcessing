namespace MediaProcessing.Core.Services.Storage;

/// <summary>One run in a destination's library. Status is running, done, or replaced.</summary>
public sealed record RunRecord(long Id, string OptionsHash, string Status);

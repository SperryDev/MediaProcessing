namespace MediaProcessing.Core.Services.Storage;

/// <summary>A queued job in a destination's library. State is queued, running, done or failed.</summary>
public sealed record JobRecord(long Id, string Payload, string State);

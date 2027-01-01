using MediaProcessing.Core.Models;

namespace MediaProcessing.Service;

/// <summary>One request to a running service: a command name and, for a run, its options.</summary>
public sealed record ServiceRequest(string Command, RunOptions? Options = null);

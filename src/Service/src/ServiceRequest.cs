using MediaProcessing.Core.Models;

namespace MediaProcessing.Service;

/// <summary>
/// One request to a running service: a command name, the options of a run, and the destination for the other commands.
/// </summary>
public sealed record ServiceRequest(string Command, RunOptions? Options = null, string? Destination = null);

namespace MediaProcessing.Service;

/// <summary>What the controller reported for a request, and its exit code.</summary>
public sealed record ServiceResponse(int ExitCode, IReadOnlyList<string> Lines, IReadOnlyList<string> ErrorLines);

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>
/// Where the host finds its own files. The scanner is the Defender command line tool. <paramref name="Scan"/>, when
/// given, replaces it; tests use it to scan without Defender.
/// </summary>
public sealed record HostPaths(string ScannerPath, Func<string, CancellationToken, Task<bool>>? Scan = null);

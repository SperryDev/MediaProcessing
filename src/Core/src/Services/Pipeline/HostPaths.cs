namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>Where the host finds its own files. The scanner is the Defender command line tool.</summary>
public sealed record HostPaths(string ScannerPath);

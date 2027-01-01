using MediaProcessing.Core.Contracts;

namespace MediaProcessing.Core.Services.Tools;

/// <summary>
/// The process runner and ExifTool session a host uses outside a pipeline run (doctor, install, rescan, sync dates).
/// A host asks for these here, so it does not build the tools itself.
/// </summary>
public sealed class HostTools : IDisposable
{
    private readonly ExifToolSession _exiftool = new();

    public IProcessRunner Runner { get; } = new ProcessRunner();

    public ExifToolSession ExifTool => _exiftool;

    public void Dispose() => _exiftool.Dispose();
}

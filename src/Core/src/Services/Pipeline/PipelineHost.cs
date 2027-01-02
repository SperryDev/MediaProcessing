using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>
/// Owns the process runner, ExifTool session, HTTP clients and scanner for one run, and exposes the
/// <see cref="PipelineServices"/> that <see cref="GalleryPipeline"/> needs. Dispose it when the run ends.
/// </summary>
public sealed class PipelineHost : IDisposable
{
    private readonly IPipelineComponents _components;
    private readonly ExifToolSession _exiftool;
    private readonly HttpClient _http;
    private readonly HttpClientHandler _downloads;

    private PipelineHost(
        PipelineServices services, IPipelineComponents components, ExifToolSession exiftool,
        HttpClient http, HttpClientHandler downloads)
    {
        Services = services;
        _components = components;
        _exiftool = exiftool;
        _http = http;
        _downloads = downloads;
    }

    public PipelineServices Services { get; }

    public static PipelineHost Create(Settings settings, HostPaths paths, PipelineComponentsFactory components)
    {
        ArgumentNullException.ThrowIfNull(settings);
        ArgumentNullException.ThrowIfNull(paths);
        ArgumentNullException.ThrowIfNull(components);

        var runner = new ProcessRunner();
        var exiftool = new ExifToolSession();
        var http = new HttpClient();
        var downloads = new HttpClientHandler
        {
            AllowAutoRedirect = false,
            AutomaticDecompression = System.Net.DecompressionMethods.All,
        };
        var parts = components(settings, runner, exiftool);
        var services = new PipelineServices(
            runner, exiftool, new Geocoder(http, settings.NetworkLookups), Scanner(runner, paths))
        {
            ParallelRunner = new ProcessRunner(limitMagickThreads: true),
            Importers = parts.Importers,
            CreateConverter = parts.CreateConverter,
            CreateThumbnailer = parts.CreateThumbnailer,
            Analyzer = parts.Analyzer,
            Captions = parts.Captions,
            Downloads = downloads,
        };
        return new PipelineHost(services, parts, exiftool, http, downloads);
    }

    public void Dispose()
    {
        _components.Dispose();
        _downloads.Dispose();
        _http.Dispose();
        _exiftool.Dispose();
    }

    // Without a scanner nothing may be processed.
    private static Func<string, CancellationToken, Task<bool>> Scanner(IProcessRunner runner, HostPaths paths) =>
        paths.Scan
            ?? (File.Exists(paths.ScannerPath)
                ? new DefenderScanner(runner, paths.ScannerPath).IsCleanAsync
                : (_, _) => throw new FatalRunException("Microsoft Defender was not found, so files cannot be scanned."));
}

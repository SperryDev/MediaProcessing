using MediaProcessing.Analysis;
using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Controller;

/// <summary>Builds the parts that come from the component projects, for the pipeline host in Core.</summary>
public sealed class CliComponents : IPipelineComponents
{
    private readonly HttpClient _modelClient = new() { Timeout = Timeout.InfiniteTimeSpan };
    private readonly AiServices _ai;

    public CliComponents(Settings settings, IProcessRunner runner, ExifToolSession exiftool, Action<string> writeError, string appFolder)
    {
        _ai = new AiServices(
            settings, runner, Path.Combine(appFolder, "models"), settings.NetworkLookups ? _modelClient : null,
            writeError);
        Importers = ExportImporters.All();
        // Conversions run side by side, so their magick processes get the single-thread limit.
        CreateConverter = ConversionServices.Converters(
            settings, new ProcessRunner(limitMagickThreads: true), exiftool,
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MediaProcessing", "camera-profiles"));
        CreateThumbnailer = () => new Thumbnailer(runner, exiftool);
    }

    public IReadOnlyList<IExportImporter> Importers { get; }

    public Func<IMediaConverter> CreateConverter { get; }

    public Func<IThumbnailer> CreateThumbnailer { get; }

    public IImageAnalyzer? Analyzer => _ai.Analyzer;

    public ICaptionWriter? Captions => _ai.Captions;

    public void Dispose()
    {
        _ai.Dispose();
        _modelClient.Dispose();
    }
}

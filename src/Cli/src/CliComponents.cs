using MediaProcessing.Analysis;
using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli;

/// <summary>Builds the parts that come from the component projects, for the pipeline host in Core.</summary>
internal sealed class CliComponents : IPipelineComponents
{
    private readonly HttpClient _modelClient = new() { Timeout = Timeout.InfiniteTimeSpan };
    private readonly AiServices _ai;

    public CliComponents(Settings settings, IProcessRunner runner, ExifToolSession exiftool, TextWriter error, string appFolder)
    {
        _ai = new AiServices(
            settings, runner, Path.Combine(appFolder, "models"), settings.NetworkLookups ? _modelClient : null,
            error.WriteLine);
        Importers = ExportImporters.All();
        CreateConverter = ConversionServices.Converters(
            settings, runner, exiftool,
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

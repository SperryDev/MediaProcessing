using MediaProcessing.Core.Contracts;

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>The parts a host builds from the component projects, which Core cannot reference.</summary>
public interface IPipelineComponents : IDisposable
{
    IReadOnlyList<IExportImporter> Importers { get; }

    Func<IMediaConverter> CreateConverter { get; }

    Func<IThumbnailer> CreateThumbnailer { get; }

    IImageAnalyzer? Analyzer { get; }

    ICaptionWriter? Captions { get; }
}

using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Pipeline;

namespace MediaProcessing.Core.Tests;

public sealed class PipelineHostTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    [Fact]
    public async Task A_host_made_from_supplied_components_runs_the_pipeline_on_an_empty_folder()
    {
        var source = Path.Combine(_temp.Path, "in");
        var dest = Path.Combine(_temp.Path, "out");
        Directory.CreateDirectory(source);
        var components = new FakeComponents();
        var paths = new HostPaths(ScannerPath: Path.Combine(_temp.Path, "MpCmdRun.exe"));

        using var host = PipelineHost.Create(Settings.Default, paths, (_, _, _) => components);

        Assert.Same(components.Importers, host.Services.Importers);
        Assert.NotNull(host.Services.Runner);
        Assert.NotNull(host.Services.ExifTool);

        var options = new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, null, false, false);
        var summary = await new GalleryPipeline(host.Services, Settings.Default)
            .RunAsync(options, TestContext.Current.CancellationToken);

        Assert.Equal(0, summary.Delivered);
        Assert.Empty(summary.Errors);
    }

    private sealed class FakeComponents : IPipelineComponents
    {
        public IReadOnlyList<IExportImporter> Importers { get; } = [];
        public Func<IMediaConverter> CreateConverter => () => throw new InvalidOperationException("No converter in this test.");
        public Func<IThumbnailer> CreateThumbnailer => () => throw new InvalidOperationException("No thumbnailer in this test.");
        public IImageAnalyzer? Analyzer => null;
        public ICaptionWriter? Captions => null;
        public void Dispose() { }
    }
}

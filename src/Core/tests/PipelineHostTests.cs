using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;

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

    [Fact]
    public async Task A_host_from_fake_components_delivers_a_picture_from_a_fixture_folder()
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ImageMagick from an install; skipped on CI.");
        var source = Path.Combine(_temp.Path, "in");
        var dest = Path.Combine(_temp.Path, "out");
        Directory.CreateDirectory(source);
        var made = await new ProcessRunner().RunAsync(
            "magick", ["-size", "96x96", "plasma:fractal", Path.Combine(source, "IMG_1.jpg")],
            TimeSpan.FromMinutes(1), TestContext.Current.CancellationToken);
        Assert.Equal(0, made.ExitCode);
        var settings = Settings.Default with { TempRoot = Path.Combine(_temp.Path, "tmp"), OutputLayout = OutputLayout.None };
        var paths = new HostPaths(ScannerPath: "unused", Scan: (_, _) => Task.FromResult(true));

        using var host = PipelineHost.Create(settings, paths, (_, _, _) => new FakeComponents());
        var options = new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, OriginalsPolicy.Keep, false, false);
        var summary = await new GalleryPipeline(host.Services, settings).RunAsync(options, TestContext.Current.CancellationToken);

        Assert.Empty(summary.Errors);
        Assert.Equal(1, summary.Delivered);
        Assert.Single(Directory.GetFiles(Path.Combine(dest, "library")));
        Assert.Single(Directory.GetFiles(source));
    }

    private sealed class FakeComponents : IPipelineComponents
    {
        public IReadOnlyList<IExportImporter> Importers { get; } = [];
        public Func<IMediaConverter> CreateConverter => () => new KeepConverter();
        public Func<IThumbnailer> CreateThumbnailer => () => new KeepThumbnailer();
        public IImageAnalyzer? Analyzer => null;
        public ICaptionWriter? Captions => null;
        public void Dispose() { }
    }

    // Converts nothing: every file is left as it is.
    private sealed class KeepConverter : IMediaConverter
    {
        public Task<IReadOnlyList<ConversionResult>> ConvertAllAsync(
            IReadOnlyList<(string Source, MediaTags Tags)> files, CancellationToken cancellation) =>
            Task.FromResult<IReadOnlyList<ConversionResult>>(
                [.. files.Select(f => new ConversionResult(f.Source, f.Source, ConversionOutcome.Unchanged))]);

        public void Dispose() { }
    }

    private sealed class KeepThumbnailer : IThumbnailer
    {
        public Task<bool> EmbedAsync(string path, CancellationToken cancellation) => Task.FromResult(true);
    }
}

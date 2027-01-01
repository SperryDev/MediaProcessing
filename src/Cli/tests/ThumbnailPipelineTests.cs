using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli.Tests;

public sealed class ThumbnailPipelineTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();
    private readonly ProcessRunner _runner = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    [Fact]
    public async Task A_run_converts_the_video_and_embeds_previews()
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ffmpeg and ImageMagick from an install; skipped on CI.");
        var source = Path.Combine(_temp.Path, "source");
        var dest = Path.Combine(_temp.Path, "dest");
        Directory.CreateDirectory(source);
        await Tool("magick", "-size", "96x96", "plasma:fractal", Path.Combine(source, "a.jpg"));
        await Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p",
            Path.Combine(source, "clip.mov"));
        var services = new PipelineServices(
            _runner, _exiftool, new Geocoder(new HttpClient(), enabled: false), (_, _) => Task.FromResult(true))
        {
            Importers = ExportImporters.All(),
            CreateConverter = () => new MediaConverter(new CjxlStub(_runner), _exiftool, new ConversionOptions()),
            CreateThumbnailer = () => new Thumbnailer(_runner, _exiftool),
        };
        var settings = Settings.Default with { TempRoot = Path.Combine(_temp.Path, "tmp"), OutputLayout = OutputLayout.None };

        var summary = await new GalleryPipeline(services, settings).RunAsync(
            new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, OriginalsPolicy.Keep, false, false),
            CancellationToken.None);

        Assert.Empty(summary.Errors);
        var delivered = Directory.GetFiles(Path.Combine(dest, "library"));
        Assert.True(HasTag(delivered.Single(f => f.EndsWith(".JXL", StringComparison.Ordinal)), "ThumbnailImage"));
        Assert.True(HasTag(delivered.Single(f => f.EndsWith(".MP4", StringComparison.Ordinal)), "CoverArt"));
    }

    private sealed class NoPreview : IThumbnailer
    {
        public Task<bool> EmbedAsync(string path, CancellationToken cancellation) => Task.FromResult(false);
    }

    [Fact]
    public async Task A_preview_that_cannot_be_embedded_is_reported_and_the_file_still_delivered()
    {
        var source = Path.Combine(_temp.Path, "source");
        var dest = Path.Combine(_temp.Path, "dest");
        Directory.CreateDirectory(source);
        await Tool("magick", "-size", "96x96", "plasma:fractal", Path.Combine(source, "a.jpg"));
        var services = new PipelineServices(
            _runner, _exiftool, new Geocoder(new HttpClient(), enabled: false), (_, _) => Task.FromResult(true))
        {
            Importers = ExportImporters.All(),
            CreateConverter = () => new MediaConverter(new CjxlStub(_runner), _exiftool, new ConversionOptions()),
            CreateThumbnailer = () => new NoPreview(),
        };
        var settings = Settings.Default with { TempRoot = Path.Combine(_temp.Path, "tmp"), OutputLayout = OutputLayout.None };

        var summary = await new GalleryPipeline(services, settings).RunAsync(
            new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, OriginalsPolicy.Keep, false, false),
            CancellationToken.None);

        Assert.Equal("thumbnail", Assert.Single(summary.Errors).Step);
        Assert.Equal(1, summary.Delivered);
    }

    private bool HasTag(string path, string tag) => _exiftool.Execute(["-s3", "-" + tag, path]).Output.Trim().Length > 0;

    private async Task Tool(string tool, params string[] arguments) =>
        Assert.Equal(0, (await _runner.RunAsync(tool, arguments, TimeSpan.FromMinutes(1), CancellationToken.None)).ExitCode);
}

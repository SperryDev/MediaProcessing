using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli.Tests;

public sealed class ParityDedupRuleTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();
    private readonly ProcessRunner _runner = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    // c197 and c198: an exception from duplicate detection is recorded, and the run continues (decided 2026-12-31:
    // log and continue, not the PowerShell rethrow). Recorded as a documented difference in docs/behaviour.md.
    [Fact]
    public async Task A_dedup_exception_is_recorded_and_the_run_continues()
    {
        var source = Path.Combine(_temp.Path, "source");
        var dest = Path.Combine(_temp.Path, "dest");
        Directory.CreateDirectory(source);
        var made = await _runner.RunAsync(
            "magick", ["-size", "96x96", "plasma:fractal", Path.Combine(source, "a.jpg")],
            TimeSpan.FromMinutes(1), CancellationToken.None);
        Assert.Equal(0, made.ExitCode);
        var services = new PipelineServices(
            _runner, _exiftool, new Geocoder(new HttpClient(), enabled: false), (_, _) => Task.FromResult(true))
        {
            Importers = ExportImporters.All(),
            CreateConverter = () => new MediaConverter(new CjxlStub(_runner), _exiftool, new ConversionOptions()),
            CreateThumbnailer = () => new Thumbnailer(_runner, _exiftool),
            CreateFingerprinter = _ => new ThrowingFingerprinter(),
        };
        var settings = Settings.Default with { TempRoot = Path.Combine(_temp.Path, "tmp"), OutputLayout = OutputLayout.None };

        var summary = await new GalleryPipeline(services, settings).RunAsync(
            new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, OriginalsPolicy.Keep, false, false),
            CancellationToken.None);

        Assert.Equal(1, summary.Delivered);
        Assert.Equal("dedup", Assert.Single(summary.Errors).Step);
    }

    private sealed class ThrowingFingerprinter : IFileFingerprinter
    {
        public Fingerprint Fingerprint(string path, CancellationToken cancellation) => throw new InvalidOperationException("fingerprint failed");
    }
}

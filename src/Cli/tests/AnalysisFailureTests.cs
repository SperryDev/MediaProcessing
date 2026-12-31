using System.Reflection;
using MediaProcessing.Analysis;
using MediaProcessing.Conversion;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;
using OnnxRuntimeException = Microsoft.ML.OnnxRuntime.OnnxRuntimeException;

namespace MediaProcessing.Cli.Tests;

public sealed class AnalysisFailureTests : IDisposable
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
    public async Task A_model_that_fails_leaves_the_file_delivered_and_records_the_error()
    {
        var source = Path.Combine(_temp.Path, "source");
        var dest = Path.Combine(_temp.Path, "dest");
        Directory.CreateDirectory(source);
        var made = await _runner.RunAsync(
            "magick", ["-size", "96x96", "plasma:fractal", Path.Combine(source, "a.jpg")],
            TimeSpan.FromMinutes(1), CancellationToken.None);
        Assert.Equal(0, made.ExitCode);
        using var analyzer = new ImageAnalyzer(
            _runner, ["nsfw"], (_, _) => Task.FromResult<IModel>(new FailingModel()), _ => { });
        var services = new PipelineServices(
            _runner, _exiftool, new Geocoder(new HttpClient(), enabled: false), (_, _) => Task.FromResult(true))
        {
            Importers = ExportImporters.All(),
            CreateConverter = () => new MediaConverter(new CjxlStub(_runner), _exiftool, new ConversionOptions()),
            CreateThumbnailer = () => new Thumbnailer(_runner, _exiftool),
            Analyzer = analyzer,
        };
        var settings = Settings.Default with { TempRoot = Path.Combine(_temp.Path, "tmp"), OutputLayout = OutputLayout.None };

        var summary = await new GalleryPipeline(services, settings).RunAsync(
            new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, OriginalsPolicy.Keep, false, false),
            CancellationToken.None);

        Assert.Equal(1, summary.Delivered);
        Assert.Equal("analysis", Assert.Single(summary.Errors).Step);
    }

    private sealed class FailingModel : IModel
    {
        public IReadOnlyList<Tensor> Run(float[] data, int[] shape) => throw RuntimeFailure();

        public void Dispose()
        {
        }

        // The runtime keeps its constructor to itself.
        private static Exception RuntimeFailure()
        {
            var constructor = typeof(OnnxRuntimeException)
                .GetConstructors(BindingFlags.Instance | BindingFlags.NonPublic).Single(c => c.GetParameters().Length == 2);
            var code = Enum.ToObject(constructor.GetParameters()[0].ParameterType, 1);
            return (Exception)constructor.Invoke([code, "the model failed"]);
        }
    }
}

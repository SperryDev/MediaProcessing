using MediaProcessing.Conversion;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli.Tests;

// Runs the whole gallery pipeline over one test set copied from the archive. Each set is its own test.
public sealed class IntegrationPipelineTests(IntegrationFiles files)
{
    [Theory]
    [Trait("Category", "Integration")]
    [InlineData("insta_test")]
    [InlineData("snap_test")]
    [InlineData("main_gallery_test")]
    [InlineData("gallary_test")]
    [InlineData("tiktok_test")]
    public async Task The_whole_pipeline_runs_over_each_test_set(string set)
    {
        files.RequireData();
        var source = files.FreshCopy(set);
        var run = Path.GetDirectoryName(source)!;
        var dest = Path.Combine(run, set + "-out");

        using var exiftool = new ExifToolSession();
        var runner = new ProcessRunner();
        var services = new PipelineServices(
            runner, exiftool, new Geocoder(new HttpClient(), enabled: false), (_, _) => Task.FromResult(true))
        {
            Importers = ExportImporters.All(),
            CreateConverter = () => new MediaConverter(runner, exiftool, new ConversionOptions()),
            CreateThumbnailer = () => new Thumbnailer(runner, exiftool),
        };
        var settings = Settings.Default with { TempRoot = Path.Combine(run, "tmp") };

        await new GalleryPipeline(services, settings).RunAsync(
            new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, OriginalsPolicy.Keep, false, false),
            CancellationToken.None);

        Assert.True(Directory.Exists(dest));
    }
}

using MediaProcessing.Cli;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Cli.Tests;

public sealed class ConversionServicesTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    /// <summary>Every test encode works except NVIDIA's; every real conversion fails.</summary>
    private sealed class Recorder : IProcessRunner
    {
        private readonly Lock _gate = new();

        public List<string> Calls { get; } = [];

        public Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            var line = string.Join(' ', arguments);
            lock (_gate) { Calls.Add(line); }
            var works = line.Contains("lavfi") && !line.Contains("nvenc");
            return Task.FromResult(new ToolResult(works ? 0 : 1, "", works ? "" : "failed"));
        }
    }

    [Fact]
    public async Task Stills_are_written_at_the_quality_in_the_settings()
    {
        var runner = new Recorder();
        using var converter = ConversionServices.Converters(Settings.Parse("""{"jpegQuality":75}"""), runner, _exiftool)();

        await converter.ConvertAllAsync(
            [(_temp.File("a.bmp"), new MediaProcessing.Core.Services.Metadata.MediaTags(new Dictionary<string, string>()))],
            CancellationToken.None);

        Assert.Contains(runner.Calls, c => c.Contains("-quality 75", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Videos_use_the_first_preferred_encoder_that_works_and_it_is_probed_once()
    {
        var runner = new Recorder();
        var settings = Settings.Default with { VideoEncoderPreference = ["h264_nvenc", "h264_qsv", "libx264"] };
        var create = ConversionServices.Converters(settings, runner, _exiftool);
        var tags = new MediaProcessing.Core.Services.Metadata.MediaTags(new Dictionary<string, string>());

        foreach (var name in new[] { "a.mov", "b.mov" })
        {
            using var converter = create();
            await converter.ConvertAllAsync([(_temp.File(name), tags)], CancellationToken.None);
        }

        Assert.Equal(2, runner.Calls.Count(c => c.Contains("-c:v h264_qsv") && c.Contains("-movflags")));
        Assert.Equal(2, runner.Calls.Count(c => c.Contains("lavfi")));
    }
}

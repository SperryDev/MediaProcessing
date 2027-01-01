using MediaProcessing.Controller;
using MediaProcessing.Cli;
using MediaProcessing.Conversion;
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
        using var converter = ConversionServices.Converters(Settings.Parse("""{"jpegQuality":75}"""), runner, _exiftool, "profiles")();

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
        var create = ConversionServices.Converters(settings, runner, _exiftool, "profiles");
        var tags = new MediaProcessing.Core.Services.Metadata.MediaTags(new Dictionary<string, string>());

        foreach (var name in new[] { "a.mov", "b.mov" })
        {
            using var converter = create();
            await converter.ConvertAllAsync([(_temp.File(name), tags)], CancellationToken.None);
        }

        Assert.Equal(2, runner.Calls.Count(c => c.Contains("-c:v h264_qsv") && c.Contains("-movflags")));
        Assert.Equal(2, runner.Calls.Count(c => c.Contains("lavfi")));
    }

    /// <summary>A probe works when its encoder is listed; real conversions always fail, so the first encode try shows the choice.</summary>
    private sealed class ProbeRunner(params string[] working) : IProcessRunner
    {
        public List<string> Calls { get; } = [];

        public Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            lock (Calls) { Calls.Add(string.Join(' ', arguments)); }
            var works = arguments.Contains("lavfi") && arguments.Any(a => working.Contains(a));
            return Task.FromResult(new ToolResult(works ? 0 : 1, "", works ? "" : "failed"));
        }
    }

    /// <summary>Answers the GPU queries: nvidia-smi (null means it fails) and the Windows video controller names.</summary>
    private sealed class GpuRunner(string? smi, string controllers) : IProcessRunner
    {
        public Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation) =>
            Task.FromResult(fileName switch
            {
                "nvidia-smi" => smi is null ? new ToolResult(1, "", "no driver") : new ToolResult(0, smi, ""),
                _ => new ToolResult(0, controllers, ""),
            });
    }

    private sealed record FixedGpu(VideoEncoderChoice.GpuInfo Info) : VideoEncoderChoice.IGpuProbe
    {
        public Task<VideoEncoderChoice.GpuInfo> DetectAsync(CancellationToken cancellation) => Task.FromResult(Info);
    }

    private static FixedGpu Gpu(VideoEncoderChoice.GpuVendor? vendor, double? compute = null) =>
        new FixedGpu(new VideoEncoderChoice.GpuInfo(vendor, compute));

    private async Task<string> ChosenEncoderAsync(Settings settings, ProbeRunner runner, VideoEncoderChoice.IGpuProbe gpu)
    {
        using var converter = ConversionServices.Converters(settings, runner, _exiftool, "profiles", gpu)();
        var tags = new MediaProcessing.Core.Services.Metadata.MediaTags(new Dictionary<string, string>());
        await converter.ConvertAllAsync([(_temp.File("clip.mov"), tags)], CancellationToken.None);

        var parts = runner.Calls.First(c => c.Contains("-movflags", StringComparison.Ordinal)).Split(' ');
        return parts[Array.IndexOf(parts, "-c:v") + 1];
    }

    [Fact]
    public async Task A_video_encoder_setting_is_tried_first_when_it_works()
    {
        var runner = new ProbeRunner("hevc_nvenc", "h264_nvenc");
        var settings = Settings.Parse("""{"videoEncoder":"hevc_nvenc"}""");

        Assert.Equal("hevc_nvenc", await ChosenEncoderAsync(settings, runner, Gpu(VideoEncoderChoice.GpuVendor.Nvidia, 8.6)));
    }

    [Fact]
    public async Task A_video_encoder_setting_that_fails_its_probe_is_skipped()
    {
        var runner = new ProbeRunner("h264_nvenc");
        var settings = Settings.Parse("""{"videoEncoder":"hevc_nvenc"}""");

        Assert.Equal("h264_nvenc", await ChosenEncoderAsync(settings, runner, Gpu(VideoEncoderChoice.GpuVendor.Nvidia, 8.6)));
    }

    [Fact]
    public void An_unknown_video_encoder_setting_is_an_error()
    {
        Assert.Throws<FormatException>(() => Settings.Parse("""{"videoEncoder":"h265_magic"}"""));
    }

    [Theory]
    [InlineData(VideoEncoderChoice.GpuVendor.Nvidia, "h264_qsv", "h264_qsv")]
    [InlineData(VideoEncoderChoice.GpuVendor.Amd, "h264_amf", "h264_amf")]
    [InlineData(VideoEncoderChoice.GpuVendor.Intel, "hevc_qsv", "hevc_qsv")]
    public async Task Each_gpu_vendor_has_its_own_encoder_list(VideoEncoderChoice.GpuVendor vendor, string working, string expected)
    {
        var runner = new ProbeRunner(working);

        Assert.Equal(expected, await ChosenEncoderAsync(Settings.Default, runner, Gpu(vendor, 8.6)));
    }

    [Fact]
    public async Task The_amd_list_has_no_qsv_encoder()
    {
        var runner = new ProbeRunner("h264_qsv", "hevc_qsv");

        Assert.Equal("libx264", await ChosenEncoderAsync(Settings.Default, runner, Gpu(VideoEncoderChoice.GpuVendor.Amd, 8.6)));
        Assert.DoesNotContain(runner.Calls, c => c.Contains("lavfi", StringComparison.Ordinal) && c.Contains("_qsv", StringComparison.Ordinal));
    }

    [Fact]
    public async Task A_gpu_vendor_without_a_list_falls_back_to_libx264()
    {
        var runner = new ProbeRunner("h264_nvenc");

        Assert.Equal("libx264", await ChosenEncoderAsync(Settings.Default, runner, Gpu(VideoEncoderChoice.GpuVendor.Other)));
    }

    [Fact]
    public async Task An_unknown_gpu_keeps_the_preference_order()
    {
        var runner = new ProbeRunner("h264_qsv");
        var settings = Settings.Parse("""{"videoEncoderPreference":["h264_nvenc","h264_qsv","libx264"]}""");

        Assert.Equal("h264_qsv", await ChosenEncoderAsync(settings, runner, Gpu(null)));
    }

    [Fact]
    public async Task Av1_nvenc_is_not_tried_on_a_non_ada_nvidia_card()
    {
        var runner = new ProbeRunner("av1_nvenc", "h264_nvenc");

        Assert.Equal("h264_nvenc", await ChosenEncoderAsync(Settings.Default, runner, Gpu(VideoEncoderChoice.GpuVendor.Nvidia, 8.6)));
        Assert.DoesNotContain(runner.Calls, c => c.Contains("av1_nvenc", StringComparison.Ordinal));
    }

    [Fact]
    public async Task Av1_nvenc_is_not_tried_when_the_gpu_is_unknown()
    {
        var runner = new ProbeRunner("av1_nvenc");

        Assert.Equal("libx264", await ChosenEncoderAsync(Settings.Default, runner, Gpu(null)));
    }

    [Fact]
    public async Task Av1_nvenc_is_tried_first_on_an_ada_nvidia_card()
    {
        var runner = new ProbeRunner("av1_nvenc", "h264_nvenc");

        Assert.Equal("av1_nvenc", await ChosenEncoderAsync(Settings.Default, runner, Gpu(VideoEncoderChoice.GpuVendor.Nvidia, 8.9)));
    }

    [Fact]
    public async Task Compute_capability_is_read_from_nvidia_smi()
    {
        var info = await new VideoEncoderChoice.RunnerGpuProbe(new GpuRunner("NVIDIA GeForce RTX 4090, 8.9\n", ""))
            .DetectAsync(CancellationToken.None);

        Assert.Equal(new VideoEncoderChoice.GpuInfo(VideoEncoderChoice.GpuVendor.Nvidia, 8.9), info);
    }

    [Fact]
    public async Task An_amd_card_is_found_by_its_windows_name()
    {
        var info = await new VideoEncoderChoice.RunnerGpuProbe(new GpuRunner(null, "Microsoft Basic Display\nAMD Radeon RX 7800 XT\n"))
            .DetectAsync(CancellationToken.None);

        Assert.Equal(new VideoEncoderChoice.GpuInfo(VideoEncoderChoice.GpuVendor.Amd, null), info);
    }
}

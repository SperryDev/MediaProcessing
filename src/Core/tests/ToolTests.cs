using System.Diagnostics;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class ToolTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private sealed class FakeRunner(Func<IReadOnlyList<string>, int> exitCode, bool writeOutput = true) : IProcessRunner
    {
        public List<string[]> Calls { get; } = [];

        public Task<ToolResult> RunAsync(string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            Calls.Add([.. arguments]);
            var code = exitCode(arguments);
            if (writeOutput && arguments[^1] != "-") { File.WriteAllText(arguments[^1], code == 0 ? "video" : "partial"); }
            return Task.FromResult(new ToolResult(code, "", code == 0 ? "" : "failed"));
        }
    }

    private const string Prefix = "-hide_banner -loglevel error -i in.mov";
    private const string Suffix = "-c:a aac -map_metadata 0 -movflags +faststart -y out.mp4";

    [Theory]
    [InlineData("h264_nvenc", "-c:v h264_nvenc -preset p7 -cq 19 -b:v 0")]
    [InlineData("hevc_nvenc", "-c:v hevc_nvenc -preset p7 -cq 19 -b:v 0")]
    [InlineData("av1_nvenc", "-c:v av1_nvenc -preset p7 -cq 28 -b:v 0")]
    [InlineData("h264_amf", "-c:v h264_amf -quality quality -rc cqp -qp_i 18 -qp_p 20")]
    [InlineData("hevc_amf", "-c:v hevc_amf -quality quality -rc cqp -qp_i 20 -qp_p 22")]
    [InlineData("h264_qsv", "-c:v h264_qsv -preset p1 -b:v 4M")]
    [InlineData("hevc_qsv", "-c:v hevc_qsv -preset p1 -b:v 4M")]
    [InlineData("libx264", "-c:v libx264 -preset slow -crf 18")]
    public void Each_encoder_has_its_full_argument_list(string encoder, string expected) =>
        Assert.Equal($"{Prefix} {expected} {Suffix}", string.Join(' ', Ffmpeg.ConvertArguments("in.mov", "out.mp4", encoder)));

    [Fact]
    public async Task The_first_encoder_that_can_encode_is_chosen()
    {
        var runner = new FakeRunner(args => args.Contains("h264_qsv") ? 0 : 1, writeOutput: false);
        var ffmpeg = new Ffmpeg(runner, "ffmpeg");

        var encoder = await ffmpeg.SelectEncoderAsync(["h264_nvenc", "h264_qsv", "libx264"], CancellationToken.None);

        Assert.Equal("h264_qsv", encoder);
        Assert.Equal(2, runner.Calls.Count);
    }

    [Fact]
    public async Task No_working_hardware_encoder_means_libx264()
    {
        var ffmpeg = new Ffmpeg(new FakeRunner(_ => 1, writeOutput: false), "ffmpeg");

        Assert.Equal("libx264", await ffmpeg.SelectEncoderAsync(["h264_nvenc"], CancellationToken.None));
    }

    [Fact]
    public async Task A_failed_conversion_falls_back_in_order_and_leaves_no_partial_output()
    {
        var runner = new FakeRunner(_ => 1);
        var output = Path.Combine(_temp.Path, "out.mp4");

        await Assert.ThrowsAsync<ToolFailedException>(() =>
            new Ffmpeg(runner, "ffmpeg").ConvertAsync("in.mov", output, "h264_nvenc", CancellationToken.None));

        Assert.Equal(4, runner.Calls.Count);
        Assert.Contains("h264_nvenc", runner.Calls[0]);
        Assert.Contains("superfast", runner.Calls[1]);
        Assert.DoesNotContain("-an", runner.Calls[1]);
        Assert.Contains("-an", runner.Calls[2]);
        Assert.Contains("+genpts", runner.Calls[3]);
        Assert.False(File.Exists(output));
    }

    [Fact]
    public async Task Exit_code_zero_without_output_is_a_failure()
    {
        var runner = new FakeRunner(_ => 0, writeOutput: false);

        await Assert.ThrowsAsync<ToolFailedException>(() => new Ffmpeg(runner, "ffmpeg")
            .ConvertAsync("in.mov", Path.Combine(_temp.Path, "out.mp4"), "libx264", CancellationToken.None));
    }

    [Theory]
    [InlineData(0, true)]
    public async Task Defender_exit_code_zero_means_clean(int code, bool clean)
    {
        var scanner = new DefenderScanner(new FakeRunner(_ => code, writeOutput: false), "MpCmdRun.exe");

        Assert.Equal(clean, await scanner.IsCleanAsync(_temp.Path, CancellationToken.None));
    }

    // MpCmdRun exits 2 for a threat and for a scan error alike, so only its own text tells them apart.
    [Fact]
    public async Task Defender_exit_code_two_stops_the_run_with_the_scanner_text()
    {
        var scanner = new DefenderScanner(new FakeRunner(_ => 2, writeOutput: false), "MpCmdRun.exe");

        var error = await Assert.ThrowsAsync<FatalRunException>(
            () => scanner.IsCleanAsync(_temp.Path, CancellationToken.None));

        Assert.Contains("could not scan", error.Message, StringComparison.Ordinal);
        Assert.Contains("failed", error.Message.Split('\n')[^1], StringComparison.Ordinal);
    }

    // MpCmdRun.exe is present even where the Defender service is not, such as Windows Sandbox.
    [Theory]
    [InlineData(0, false)]
    [InlineData(2, true)]
    public async Task Defender_is_only_working_when_it_can_scan(int code, bool problem)
    {
        var scanner = new DefenderScanner(new FakeRunner(_ => code, writeOutput: false), "MpCmdRun.exe");

        Assert.Equal(problem, await scanner.ProblemAsync(CancellationToken.None) is not null);
    }

    [Fact]
    public async Task A_scan_that_fails_is_fatal()
    {
        var scanner = new DefenderScanner(new FakeRunner(_ => 5, writeOutput: false), "MpCmdRun.exe");

        await Assert.ThrowsAsync<FatalRunException>(() => scanner.IsCleanAsync(_temp.Path, CancellationToken.None));
    }

    [Fact]
    public async Task Cancelling_stops_the_child_process()
    {
        using var cancellation = new CancellationTokenSource(TimeSpan.FromMilliseconds(500));
        var watch = Stopwatch.StartNew();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => new ProcessRunner().RunAsync(
            "pwsh", ["-NoProfile", "-Command", "Start-Sleep 30"], TimeSpan.FromMinutes(1), cancellation.Token));

        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(10));
    }

    // The tests below use the real tools and fail, rather than skip, when one is missing.

    [Fact]
    public async Task Exiftool_round_trips_non_ascii_names_and_multi_line_values()
    {
        var image = Path.Combine(_temp.Path, "façade ☃.jpg");
        await new ProcessRunner().RunAsync(
            "ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "color=red:s=16x16", "-frames:v", "1", image],
            TimeSpan.FromMinutes(1), CancellationToken.None);
        using var session = new ExifToolSession();

        var write = session.Execute(["-overwrite_original", "-XMP:Description=line one\nline two \\ café", image]);
        var read = session.Execute(["-b", "-XMP:Description", image]);

        Assert.Equal("", write.Errors);
        Assert.Equal("line one\nline two \\ café", read.Output.ReplaceLineEndings("\n").TrimEnd('\n'));
    }

    [Fact]
    public void Exiftool_errors_are_returned_with_the_command_that_caused_them()
    {
        using var session = new ExifToolSession();

        var missing = session.Execute([Path.Combine(_temp.Path, "missing.jpg")]);
        var next = session.Execute(["-ver"]);

        Assert.Contains("missing.jpg", missing.Errors, StringComparison.Ordinal);
        Assert.Equal("", next.Errors);
        Assert.NotEqual("", next.Output.Trim());
    }

    [Fact]
    public void Exiftool_is_restarted_after_it_dies()
    {
        using var session = new ExifToolSession();
        session.Execute(["-ver"]);
        using (var process = Process.GetProcessById(session.ProcessId))
        {
            process.Kill();
            process.WaitForExit();
        }

        Assert.NotEqual("", session.Execute(["-ver"]).Output.Trim());
    }

    [Fact]
    public void A_hung_exiftool_times_out_and_is_stopped()
    {
        using var session = new ExifToolSession(
            "pwsh", ["-NoProfile", "-Command", "Start-Sleep 30"], TimeSpan.FromSeconds(2));

        Assert.Throws<TimeoutException>(() => session.Execute(["-ver"]));
    }

    [Fact]
    public async Task Ffmpeg_converts_a_real_clip()
    {
        var runner = new ProcessRunner();
        var input = Path.Combine(_temp.Path, "in.mov");
        await runner.RunAsync(
            "ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=64x64:duration=1", input],
            TimeSpan.FromMinutes(1), CancellationToken.None);
        var output = Path.Combine(_temp.Path, "out.mp4");

        await new Ffmpeg(runner, "ffmpeg").ConvertAsync(input, output, "libx264", CancellationToken.None);

        Assert.True(new FileInfo(output).Length > 0);
    }
}

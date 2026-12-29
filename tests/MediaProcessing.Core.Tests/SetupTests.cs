using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Setup;

namespace MediaProcessing.Core.Tests;

public sealed class SetupTests
{
    private sealed class Versions(Dictionary<string, string> outputs) : IProcessRunner
    {
        public List<string> Calls { get; } = [];

        public Task<ToolResult> RunAsync(string tool, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            Calls.Add(tool + " " + string.Join(' ', arguments));
            return outputs.TryGetValue(tool, out var text)
                ? Task.FromResult(new ToolResult(0, text, ""))
                : throw new System.ComponentModel.Win32Exception(2);
        }
    }

    private static Dictionary<string, string> Good => new()
    {
        ["exiftool"] = "13.59\n",
        ["ffmpeg"] = "ffmpeg version 9.1-full_build-www.gyan.dev Copyright",
        ["ffprobe"] = "ffprobe version 9.1-full_build-www.gyan.dev Copyright",
        ["magick"] = "Version: ImageMagick 7.1.2-38 Q8 x64",
    };

    [Fact]
    public async Task Doctor_reports_missing_and_old_tools()
    {
        var outputs = Good;
        outputs.Remove("ffprobe");
        outputs["exiftool"] = "12.10";

        var report = await Toolchain.CheckAsync(new Versions(outputs), CancellationToken.None);

        Assert.Equal(
            [("exiftool", ToolState.TooOld), ("ffmpeg", ToolState.Ready), ("ffprobe", ToolState.Missing), ("magick", ToolState.Ready)],
            report.Select(r => (r.Name, r.State)));
    }

    [Fact]
    public async Task Install_asks_winget_only_for_what_is_wrong_with_pinned_versions()
    {
        var outputs = Good;
        outputs.Remove("ffmpeg");
        outputs.Remove("ffprobe");
        outputs["winget"] = "";
        var runner = new Versions(outputs);

        var failed = await Toolchain.InstallAsync(runner, _ => { }, CancellationToken.None);

        Assert.Empty(failed);
        var call = Assert.Single(runner.Calls, c => c.StartsWith("winget", StringComparison.Ordinal));
        Assert.Contains("--id Gyan.FFmpeg", call, StringComparison.Ordinal);
        Assert.Contains("--version 9.1", call, StringComparison.Ordinal);
    }
}

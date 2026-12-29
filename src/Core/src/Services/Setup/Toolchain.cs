using System.Text.RegularExpressions;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Setup;

/// <summary>The external tools, the versions this was built against, and how winget installs them.</summary>
public static partial class Toolchain
{
    private static readonly (string Name, string Argument, string Minimum, string Package, string Pinned)[] Tools =
    [
        ("exiftool", "-ver", "13.59", "OliverBetz.ExifTool", "13.59"),
        ("ffmpeg", "-version", "9.0", "Gyan.FFmpeg", "9.1"),
        ("ffprobe", "-version", "9.0", "Gyan.FFmpeg", "9.1"),
        ("magick", "-version", "7.1", "ImageMagick.ImageMagick", "7.1.2.38"),
    ];

    [GeneratedRegex(@"\d+\.\d+")]
    private static partial Regex Number();

    public static async Task<IReadOnlyList<ToolCheck>> CheckAsync(IProcessRunner runner, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(runner);
        var checks = new List<ToolCheck>();
        foreach (var tool in Tools)
        {
            var (state, found) = (ToolState.Missing, "");
            try
            {
                var result = await runner.RunAsync(tool.Name, [tool.Argument], TimeSpan.FromSeconds(30), cancellation)
                    .ConfigureAwait(false);
                found = Number().Match(result.Output).Value;
                state = Version.TryParse(found, out var version) && version >= Version.Parse(tool.Minimum)
                    ? ToolState.Ready
                    : ToolState.TooOld;
            }
            catch (System.ComponentModel.Win32Exception)
            {
            }

            checks.Add(new ToolCheck(tool.Name, state, found, tool.Minimum));
        }

        return checks;
    }

    /// <summary>Why no run can start, or null. ExifTool is required, and one of ImageMagick and ffmpeg.</summary>
    public static string? Blocker(IReadOnlyList<ToolCheck> checks)
    {
        ArgumentNullException.ThrowIfNull(checks);
        bool Missing(string name) => checks.Any(c => c.Name == name && c.State == ToolState.Missing);
        if (Missing("exiftool"))
        {
            return "ExifTool is not installed. Run the install command.";
        }

        return Missing("magick") && Missing("ffmpeg")
            ? "Neither ImageMagick nor ffmpeg is installed. Run the install command."
            : null;
    }

    /// <summary>Installs what is missing or old. winget raises its own elevation prompt where one is needed.</summary>
    /// <returns>The packages that could not be installed.</returns>
    public static async Task<IReadOnlyList<string>> InstallAsync(
        IProcessRunner runner, Action<string> report, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(report);
        var wrong = (await CheckAsync(runner, cancellation).ConfigureAwait(false))
            .Where(c => c.State != ToolState.Ready).Select(c => c.Name).ToHashSet();
        var failed = new List<string>();
        foreach (var (package, version) in Tools.Where(t => wrong.Contains(t.Name)).Select(t => (t.Package, t.Pinned)).Distinct())
        {
            report($"Installing {package} {version}");
            try
            {
                var result = await runner.RunAsync(
                    "winget",
                    ["install", "--id", package, "--exact", "--version", version, "--accept-source-agreements",
                        "--accept-package-agreements", "--disable-interactivity"],
                    TimeSpan.FromMinutes(15), cancellation).ConfigureAwait(false);
                if (result.ExitCode != 0)
                {
                    failed.Add(package);
                }
            }
            catch (System.ComponentModel.Win32Exception)
            {
                failed.Add(package);
            }
        }

        return failed;
    }
}

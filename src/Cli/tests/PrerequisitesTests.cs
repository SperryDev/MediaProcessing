using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli.Tests;

public sealed class PrerequisitesTests
{
    // Answers a command with its exit code when it is listed; a command that is not listed does not start.
    private sealed class Machine(params (string File, string Argument, int Exit)[] commands) : IProcessRunner
    {
        public Task<ToolResult> RunAsync(string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            foreach (var (file, argument, exit) in commands)
            {
                if (file == fileName && arguments.Count > 0 && arguments[^1] == argument)
                {
                    return Task.FromResult(new ToolResult(exit, "", ""));
                }
            }

            throw new System.ComponentModel.Win32Exception(2, $"{fileName} was not found");
        }
    }

    private static readonly (string File, string Argument, int Exit)[] Everything =
    [
        ("winget", "--version", 0),
        ("pwsh", "--version", 0),
        ("py", "--version", 0),
    ];

    [Fact]
    public async Task Nothing_is_missing_when_every_prerequisite_runs()
    {
        var missing = await Prerequisites.MissingAsync(new Machine(Everything), needsBuilds: true, CancellationToken.None);

        Assert.Empty(missing);
    }

    [Fact]
    public async Task A_missing_pwsh_is_reported_when_the_models_are_built()
    {
        var missing = await Prerequisites.MissingAsync(new Machine(Everything[0], Everything[2]), needsBuilds: true, CancellationToken.None);

        Assert.Equal(["pwsh"], missing.Select(m => m.Tool));
        Assert.Contains("PowerShell 7", missing[0].Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Python_313_is_checked_through_the_py_launcher()
    {
        var missing = await Prerequisites.MissingAsync(
            new Machine(Everything[0], Everything[1]), needsBuilds: true, CancellationToken.None);

        Assert.Equal(["py"], missing.Select(m => m.Tool));
        Assert.Contains("Python 3.13", missing[0].Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task A_nonzero_exit_counts_as_missing()
    {
        var missing = await Prerequisites.MissingAsync(
            new Machine(Everything[0], ("pwsh", "--version", 1), Everything[2]), needsBuilds: true, CancellationToken.None);

        Assert.Equal(["pwsh"], missing.Select(m => m.Tool));
    }

    [Fact]
    public async Task Without_builds_only_winget_is_checked()
    {
        var missing = await Prerequisites.MissingAsync(new Machine(Everything[0]), needsBuilds: false, CancellationToken.None);

        Assert.Empty(missing);
    }

    [Fact]
    public async Task A_missing_winget_is_reported_even_without_builds()
    {
        var missing = await Prerequisites.MissingAsync(new Machine(), needsBuilds: false, CancellationToken.None);

        Assert.Equal(["winget"], missing.Select(m => m.Tool));
    }
}

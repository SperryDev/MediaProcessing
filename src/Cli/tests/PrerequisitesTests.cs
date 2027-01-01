using MediaProcessing.Controller;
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

    [Fact]
    public async Task Nothing_is_missing_when_winget_runs()
    {
        var missing = await Prerequisites.MissingAsync(new Machine(("winget", "--version", 0)), CancellationToken.None);

        Assert.Empty(missing);
    }

    [Fact]
    public async Task A_missing_winget_is_reported()
    {
        var missing = await Prerequisites.MissingAsync(new Machine(), CancellationToken.None);

        Assert.Equal(["winget"], missing.Select(m => m.Tool));
    }

    [Fact]
    public async Task A_nonzero_winget_exit_counts_as_missing()
    {
        var missing = await Prerequisites.MissingAsync(new Machine(("winget", "--version", 1)), CancellationToken.None);

        Assert.Equal(["winget"], missing.Select(m => m.Tool));
    }
}

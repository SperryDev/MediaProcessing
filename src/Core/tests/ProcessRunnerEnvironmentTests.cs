using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class ProcessRunnerEnvironmentTests
{
    [Fact]
    public async Task Child_processes_are_told_to_use_one_magick_thread()
    {
        var runner = new ProcessRunner();

        var result = await runner.RunAsync(
            "cmd", ["/d", "/c", "echo %MAGICK_THREAD_LIMIT%"], TimeSpan.FromSeconds(30), TestContext.Current.CancellationToken);

        Assert.Equal(0, result.ExitCode);
        Assert.Equal("1", result.Output.Trim());
    }
}

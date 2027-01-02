using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class ProcessRunnerEnvironmentTests
{
    private const string Name = "MAGICK_THREAD_LIMIT";

    [Fact]
    public async Task A_limited_runner_tells_child_processes_to_use_one_magick_thread()
    {
        var saved = Environment.GetEnvironmentVariable(Name);
        try
        {
            Environment.SetEnvironmentVariable(Name, null);
            var result = await new ProcessRunner(limitMagickThreads: true).RunAsync(
                "cmd", ["/d", "/c", "echo %MAGICK_THREAD_LIMIT%"], TimeSpan.FromSeconds(30), TestContext.Current.CancellationToken);

            Assert.Equal("1", result.Output.Trim());
        }
        finally
        {
            Environment.SetEnvironmentVariable(Name, saved);
        }
    }

    [Fact]
    public async Task An_unlimited_runner_leaves_magick_threads_alone()
    {
        var saved = Environment.GetEnvironmentVariable(Name);
        try
        {
            Environment.SetEnvironmentVariable(Name, null);
            var result = await new ProcessRunner().RunAsync(
                "cmd", ["/d", "/c", "echo %MAGICK_THREAD_LIMIT%"], TimeSpan.FromSeconds(30), TestContext.Current.CancellationToken);

            Assert.Equal("%MAGICK_THREAD_LIMIT%", result.Output.Trim());
        }
        finally
        {
            Environment.SetEnvironmentVariable(Name, saved);
        }
    }

    [Fact]
    public async Task A_limit_the_user_set_is_kept()
    {
        var saved = Environment.GetEnvironmentVariable(Name);
        try
        {
            Environment.SetEnvironmentVariable(Name, "8");
            var result = await new ProcessRunner(limitMagickThreads: true).RunAsync(
                "cmd", ["/d", "/c", "echo %MAGICK_THREAD_LIMIT%"], TimeSpan.FromSeconds(30), TestContext.Current.CancellationToken);

            Assert.Equal("8", result.Output.Trim());
        }
        finally
        {
            Environment.SetEnvironmentVariable(Name, saved);
        }
    }
}

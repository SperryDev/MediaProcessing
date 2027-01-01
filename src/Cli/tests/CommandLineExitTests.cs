using MediaProcessing.Controller;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli.Tests;

public sealed class CommandLineExitTests
{
    [Theory]
    [InlineData(typeof(FatalRunException), ExitCodes.Failed)]
    [InlineData(typeof(OperationCanceledException), ExitCodes.Cancelled)]
    public async Task The_command_line_turns_an_aborted_run_into_an_exit_code(Type exception, int expected)
    {
        using var error = new StringWriter();
        var handler = new ThrowingHandler((Exception)Activator.CreateInstance(exception)!);

        var code = await CliApp.InvokeAsync(["in"], handler, TextWriter.Null, error);

        Assert.Equal(expected, code);
        Assert.NotEqual("", error.ToString());
    }

    private sealed class ThrowingHandler(Exception exception) : ICliHandler
    {
        public Task<int> Run(RunOptions options) => throw exception;
        public Task<int> UndoRename(string destination) => throw exception;
        public Task<int> RestoreDuplicates(string destination) => throw exception;
        public Task<int> Rescan(string destination) => throw exception;
        public Task<int> SyncDates(string destination) => throw exception;
        public Task<int> Doctor() => throw exception;
        public Task<int> Install() => throw exception;
    }
}

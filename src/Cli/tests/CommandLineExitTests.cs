using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli.Tests;

public sealed class CommandLineExitTests
{
    [Theory]
    [InlineData(typeof(FatalRunException), ExitCodes.Failed)]
    [InlineData(typeof(OperationCanceledException), ExitCodes.Cancelled)]
    public void The_command_line_turns_an_aborted_run_into_an_exit_code(Type exception, int expected)
    {
        using var error = new StringWriter();
        var handler = new ThrowingHandler((Exception)Activator.CreateInstance(exception)!);

        var code = CliApp.Invoke(["in"], handler, TextWriter.Null, error);

        Assert.Equal(expected, code);
        Assert.NotEqual("", error.ToString());
    }

    private sealed class ThrowingHandler(Exception exception) : ICliHandler
    {
        public int Run(RunOptions options) => throw exception;
        public int UndoRename(string destination) => throw exception;
        public int RestoreDuplicates(string destination) => throw exception;
        public int Rescan(string destination) => throw exception;
        public int SyncDates(string destination) => throw exception;
        public int Doctor() => throw exception;
        public int Install() => throw exception;
    }
}

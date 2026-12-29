using MediaProcessing.Cli;
using MediaProcessing.Core.Diagnostics;
using Microsoft.Extensions.Logging;

namespace MediaProcessing.Core.Tests;

public sealed class DiagnosticsTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    [Fact]
    public void A_recoverable_failure_is_recorded_and_the_rest_still_run()
    {
        var report = new ErrorReport();
        var done = new List<string>();

        ItemRunner.Run(["a", "bad", "c"], "repair", item =>
        {
            if (item == "bad") { throw new InvalidDataException("broken"); }
            done.Add(item);
        }, report, CancellationToken.None);

        Assert.Equal(["a", "c"], done);
        var entry = Assert.Single(report.Entries);
        Assert.Equal(("bad", "repair", "broken"), (entry.Item, entry.Step, entry.Message));
    }

    [Fact]
    public void A_fatal_failure_stops_the_run()
    {
        var report = new ErrorReport();
        var done = new List<string>();

        Assert.Throws<FatalRunException>(() => ItemRunner.Run(["a", "b", "c"], "scan", item =>
        {
            if (item == "b") { throw new FatalRunException("scan failed"); }
            done.Add(item);
        }, report, CancellationToken.None));

        Assert.Equal(["a"], done);
    }

    [Fact]
    public void Cancellation_stops_before_the_next_item_and_is_not_an_error()
    {
        using var cancellation = new CancellationTokenSource();
        var report = new ErrorReport();
        var done = new List<string>();

        Assert.Throws<OperationCanceledException>(() => ItemRunner.Run(["a", "b"], "repair", item =>
        {
            done.Add(item);
            cancellation.Cancel();
        }, report, cancellation.Token));

        Assert.Equal(["a"], done);
        Assert.Empty(report.Entries);
    }

    [Fact]
    public void The_report_is_written_as_json()
    {
        var report = new ErrorReport();
        report.Add("a.jpg", "repair", new InvalidDataException("broken"));
        var path = Path.Combine(_temp.Path, "logs", "errors.json");

        report.Write(path);

        Assert.Contains("\"item\": \"a.jpg\"", File.ReadAllText(path), StringComparison.Ordinal);
    }

    [Fact]
    public void Parallel_logging_keeps_every_line_whole()
    {
        var path = Path.Combine(_temp.Path, "run.log");
        using (var provider = new FileLoggerProvider(path))
        {
            var logger = provider.CreateLogger("t");
            var write = LoggerMessage.Define<int>(LogLevel.Information, default, "item {Number} end");
            Parallel.For(0, 2000, i => write(logger, i, null));
        }

        var lines = File.ReadAllLines(path);

        Assert.Equal(2000, lines.Length);
        Assert.All(lines, line => Assert.EndsWith(" end", line, StringComparison.Ordinal));
    }

    [Fact]
    public void Redirected_progress_writes_plain_lines_at_intervals()
    {
        using var output = new StringWriter();
        var progress = new ConsoleProgress(output, redirected: true);

        for (var i = 1; i <= 200; i++)
        {
            progress.Report(new StepProgress("repair", i, 200));
        }

        var lines = output.ToString().Split(Environment.NewLine, StringSplitOptions.RemoveEmptyEntries);
        Assert.Equal(10, lines.Length);
        Assert.Equal("repair: 200/200", lines[^1]);
        Assert.DoesNotContain('\r', lines[0]);
    }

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
        public int Doctor() => throw exception;
        public int Install() => throw exception;
    }
}

using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli.Tests;

public sealed class ConsoleProgressTests
{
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
}

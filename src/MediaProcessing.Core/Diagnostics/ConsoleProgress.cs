namespace MediaProcessing.Core.Diagnostics;

public sealed record StepProgress(string Step, int Done, int Total);

/// <summary>
/// Redraws one line on a console. When redirected it writes a line at every tenth of the way instead.
/// </summary>
public sealed class ConsoleProgress(TextWriter output, bool redirected) : IProgress<StepProgress>
{
    private readonly Lock _gate = new();

    public void Report(StepProgress value)
    {
        ArgumentNullException.ThrowIfNull(value);
        var text = $"{value.Step}: {value.Done}/{value.Total}";
        lock (_gate)
        {
            if (!redirected)
            {
                output.Write($"\r{text}");
                if (value.Done >= value.Total)
                {
                    output.WriteLine();
                }
            }
            else if (value.Done >= value.Total || value.Done % Math.Max(1, value.Total / 10) == 0)
            {
                output.WriteLine(text);
            }
        }
    }
}

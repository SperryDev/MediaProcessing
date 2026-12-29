using System.Diagnostics;
using System.Text;

namespace MediaProcessing.Core.Tools;

public sealed record ToolResult(int ExitCode, string Output, string Errors);

public sealed class ToolFailedException : Exception
{
    public ToolFailedException() : base("An external tool failed.") { }
    public ToolFailedException(string message) : base(message) { }
    public ToolFailedException(string message, Exception inner) : base(message, inner) { }
}

public interface IProcessRunner
{
    Task<ToolResult> RunAsync(string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation);
}

/// <summary>Runs one external program. Arguments are passed as a list, so paths need no quoting.</summary>
public sealed class ProcessRunner : IProcessRunner
{
    public async Task<ToolResult> RunAsync(
        string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(arguments);
        var start = new ProcessStartInfo(fileName)
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (var argument in arguments)
        {
            start.ArgumentList.Add(argument);
        }

        using var process = Process.Start(start) ?? throw new ToolFailedException($"Could not start '{fileName}'.");
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        limit.CancelAfter(timeout);
        var output = process.StandardOutput.ReadToEndAsync(CancellationToken.None);
        var errors = process.StandardError.ReadToEndAsync(CancellationToken.None);
        try
        {
            await process.WaitForExitAsync(limit.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            process.Kill(entireProcessTree: true);
            await process.WaitForExitAsync(CancellationToken.None).ConfigureAwait(false);
            cancellation.ThrowIfCancellationRequested();
            throw new TimeoutException($"'{fileName}' did not finish within {timeout}.");
        }

        return new ToolResult(process.ExitCode, await output.ConfigureAwait(false), await errors.ConfigureAwait(false));
    }
}

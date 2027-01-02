using System.Diagnostics;
using System.Text;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Tools;

/// <summary>Runs one external program. Arguments are passed as a list, so paths need no quoting.</summary>
public sealed class ProcessRunner : IProcessRunner
{
    private const string MagickThreadLimit = "1";
    private readonly bool _limitMagickThreads;

    /// <param name="limitMagickThreads">
    /// For runners whose processes run side by side. Each magick gets one thread, unless the user already set
    /// MAGICK_THREAD_LIMIT for this process.
    /// </param>
    public ProcessRunner(bool limitMagickThreads = false) => _limitMagickThreads = limitMagickThreads;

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

        // Several of these run at once; each multithreaded magick would otherwise take every core.
        if (_limitMagickThreads && Environment.GetEnvironmentVariable("MAGICK_THREAD_LIMIT") is null)
        {
            start.Environment["MAGICK_THREAD_LIMIT"] = MagickThreadLimit;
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

using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli.Tests;

/// <summary>
/// Base tests do not need a real JPEG XL encoder: cjxl calls copy the source to the output, which ImageMagick
/// still reads by its content. Every other tool runs for real. Integration tests use the real cjxl.
/// </summary>
public sealed class CjxlStub(IProcessRunner inner) : IProcessRunner
{
    public Task<ToolResult> RunAsync(
        string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
    {
        if (fileName != "cjxl")
        {
            return inner.RunAsync(fileName, arguments, timeout, cancellation);
        }

        File.Copy(arguments[0], arguments[1], overwrite: true);
        return Task.FromResult(new ToolResult(0, string.Empty, string.Empty));
    }
}

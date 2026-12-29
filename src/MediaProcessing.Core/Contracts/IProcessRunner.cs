using System.Diagnostics;
using System.Text;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Contracts;

public interface IProcessRunner
{
    Task<ToolResult> RunAsync(string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation);
}

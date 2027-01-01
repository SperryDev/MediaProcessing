using System.Diagnostics;
using System.Text;

namespace MediaProcessing.Core.Models;

public sealed record ToolResult(int ExitCode, string Output, string Errors);

using System.Diagnostics;
using System.Text;

namespace MediaProcessing.Core.Models;

public sealed class ToolFailedException : Exception
{
    public ToolFailedException() : base("An external tool failed.") { }
    public ToolFailedException(string message) : base(message) { }
    public ToolFailedException(string message, Exception inner) : base(message, inner) { }
}

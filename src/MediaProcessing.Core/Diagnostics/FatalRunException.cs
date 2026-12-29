namespace MediaProcessing.Core.Diagnostics;

/// <summary>A failure that makes continuing unsafe, such as a lost temp drive or a failed virus scan.</summary>
public sealed class FatalRunException : Exception
{
    public FatalRunException() : base("The run cannot continue.") { }
    public FatalRunException(string message) : base(message) { }
    public FatalRunException(string message, Exception inner) : base(message, inner) { }
}

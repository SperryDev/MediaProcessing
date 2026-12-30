namespace MediaProcessing.Core.Models;

/// <summary>A model ran and failed. The file is still delivered without what the model would have added.</summary>
public sealed class AnalysisFailedException(string message, Exception inner) : Exception(message, inner);

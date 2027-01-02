namespace MediaProcessing.Core.Models;

/// <summary>A typed progress report from a run: a step starting, an item done, a warning, an error or the finish.</summary>
public sealed record PipelineEvent(PipelineEventKind Kind, string Step, string? Detail = null);

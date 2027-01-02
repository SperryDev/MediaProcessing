namespace MediaProcessing.Core.Models;

/// <summary>What a <see cref="PipelineEvent"/> reports.</summary>
public enum PipelineEventKind
{
    StepStarted,
    ItemDone,
    Warning,
    Error,
    Finished,
}

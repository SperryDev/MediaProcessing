using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>Turns a run's outcomes and errors into the events a host sees. A problem on a delivered file is a warning; on any other file it is an error.</summary>
public static class PipelineEvents
{
    public static IEnumerable<PipelineEvent> ForRun(IEnumerable<SourceOutcome> outcomes, IEnumerable<ErrorEntry> errors)
    {
        var delivered = outcomes.Where(o => o.Committed).ToList();
        var deliveredSources = delivered.Select(o => o.Source).ToHashSet(StringComparer.Ordinal);
        foreach (var outcome in delivered)
        {
            yield return new PipelineEvent(PipelineEventKind.ItemDone, "deliver", outcome.Source);
        }

        foreach (var error in errors)
        {
            var kind = deliveredSources.Contains(error.Item) ? PipelineEventKind.Warning : PipelineEventKind.Error;
            yield return new PipelineEvent(kind, error.Step, $"{error.Item}: {error.Message}");
        }
    }
}

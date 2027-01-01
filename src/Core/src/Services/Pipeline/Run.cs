using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Diagnostics;
using MediaProcessing.Core.Services.Input;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>The state of one pipeline run: its options, its library store, and what has happened so far.</summary>
internal sealed class Run(RunOptions options, LibraryStore store)
{
    public RunOptions Options { get; } = options;
    public LibraryStore Store { get; } = store;
    public ErrorReport Errors { get; } = new();
    public List<SourceOutcome> Outcomes { get; } = [];
    public NameReservations Names { get; } = new();
    public int Delivered { get; set; }
    public int Duplicates { get; set; }
    public int Corrupt { get; set; }
    public Dictionary<string, ImportInfo> Imports { get; } = new(StringComparer.OrdinalIgnoreCase);

    public string Marker => Options.Step is { } step ? $"delivered:{step}" : "delivered";
    public bool Does(StepKind step) => Options.Step is null || Options.Step == step;
}

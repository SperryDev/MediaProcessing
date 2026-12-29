using System.Diagnostics;
using System.Text.Json;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Analysis;

public sealed record LlmLimits(double MinimumConfidence, TimeSpan PerFile, TimeSpan PerRun)
{
    public static LlmLimits Default { get; } = new(0.7, TimeSpan.FromMinutes(2), TimeSpan.FromMinutes(30));
}

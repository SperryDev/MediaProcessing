using MediaProcessing.Analysis;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Controller;

/// <summary>
/// What the install does for the models: downloads and checks every shipped model except the language model (it stays
/// a download on first use). Nothing is built.
/// </summary>
public sealed record ModelInstallPlan(IReadOnlyList<string> Downloads)
{
    private const string OnFirstUse = "llm";

    public static ModelInstallPlan For(IReadOnlyList<ModelEntry> manifest)
    {
        return new(manifest.Select(m => m.Name).Where(n => n != OnFirstUse).ToList());
    }
}

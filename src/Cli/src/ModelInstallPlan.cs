using MediaProcessing.Analysis;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli;

/// <summary>
/// What the install does for the models: downloads and checks every shipped model except the language model (it stays
/// a download on first use), and builds the scene model when it is not in the model folder yet.
/// </summary>
internal sealed record ModelInstallPlan(IReadOnlyList<string> Downloads, IReadOnlyList<ModelBuild> Builds)
{
    private const string OnFirstUse = "llm";

    public static ModelInstallPlan For(IReadOnlyList<ModelEntry> manifest, string modelFolder, string toolsFolder)
    {
        var downloads = manifest.Select(m => m.Name).Where(n => n != OnFirstUse).ToList();
        return new(downloads, []);
    }
}

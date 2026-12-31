using MediaProcessing.Analysis;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli;

/// <summary>
/// What the install does for the models: downloads and checks every shipped model except the language model (it stays
/// a download on first use), and builds the art and scene models that are not in the model folder yet.
/// </summary>
internal sealed record ModelInstallPlan(IReadOnlyList<string> Downloads, IReadOnlyList<ModelBuild> Builds)
{
    private const string OnFirstUse = "llm";

    private static readonly (string Name, string Script)[] BuildSteps =
    [
        ("art", "New-ArtModel.ps1"),
        ("scene", "New-SceneModel.ps1"),
    ];

    public static ModelInstallPlan For(IReadOnlyList<ModelEntry> manifest, string modelFolder, string toolsFolder)
    {
        var downloads = manifest.Select(m => m.Name).Where(n => n != OnFirstUse).ToList();
        var builds = BuildSteps
            .Where(step => !File.Exists(Path.Combine(modelFolder, ModelStore.BuiltFileName(step.Name)!)))
            .Select(step => new ModelBuild(step.Name, Path.Combine(toolsFolder, step.Script), modelFolder))
            .ToList();
        return new(downloads, builds);
    }
}

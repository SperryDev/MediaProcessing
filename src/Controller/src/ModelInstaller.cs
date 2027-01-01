using MediaProcessing.Analysis;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Controller;

public static class ModelInstaller
{
    /// <summary>Runs the plan. Returns the names of the models that could not be installed.</summary>
    public static async Task<IReadOnlyList<string>> RunAsync(
        ModelInstallPlan plan, IReadOnlyList<ModelEntry> manifest, string modelFolder, HttpClient http,
        IProcessRunner runner, Action<string> output, Action<string> error, CancellationToken cancellation)
    {
        var store = new ModelStore(manifest, modelFolder, new Dictionary<string, string>(), http);
        var failed = new List<string>();

        foreach (var name in plan.Downloads)
        {
            output($"Downloading {name}");
            try
            {
                await store.ResolveAsync(name, cancellation).ConfigureAwait(false);
            }
            catch (ModelUnavailableException ex)
            {
                error(ex.Message);
                failed.Add(name);
            }
        }

        return failed;
    }
}

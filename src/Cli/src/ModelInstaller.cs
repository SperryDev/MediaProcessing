using MediaProcessing.Analysis;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli;

internal static class ModelInstaller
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

        foreach (var build in plan.Builds)
        {
            output($"Building {build.Name} (needs Python 3.13 and about 1.5 GB of downloads)");
            var result = await runner.RunAsync(
                "pwsh",
                ["-NoProfile", "-NonInteractive", "-File", build.Script, "-OutputRoot", build.OutputRoot],
                TimeSpan.FromHours(2), cancellation).ConfigureAwait(false);
            if (result.ExitCode != 0)
            {
                error($"The {build.Name} model could not be built (exit code {result.ExitCode}): {result.Errors}");
                failed.Add(build.Name);
            }
        }

        return failed;
    }
}

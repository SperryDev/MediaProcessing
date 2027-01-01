using MediaProcessing.Core.Contracts;

namespace MediaProcessing.Controller;

/// <summary>
/// The programs the install runs by name. Each is checked by running it, so a program that is on PATH but broken counts as missing.
/// winget installs the tools. Nothing else is needed: the models are downloaded.
/// </summary>
public static class Prerequisites
{
    public static async Task<IReadOnlyList<MissingPrerequisite>> MissingAsync(
        IProcessRunner runner, CancellationToken cancellation)
    {
        var missing = new List<MissingPrerequisite>();
        if (!await Runs(runner, "winget", ["--version"], cancellation))
        {
            missing.Add(new("winget", "winget is not installed. Install App Installer from the Microsoft Store, then run the install again."));
        }

        return missing;
    }

    private static async Task<bool> Runs(IProcessRunner runner, string file, IReadOnlyList<string> arguments, CancellationToken cancellation)
    {
        try
        {
            var result = await runner.RunAsync(file, arguments, TimeSpan.FromSeconds(30), cancellation).ConfigureAwait(false);
            return result.ExitCode == 0;
        }
        catch (System.ComponentModel.Win32Exception)
        {
            return false;
        }
    }
}

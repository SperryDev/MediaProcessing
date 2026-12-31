using MediaProcessing.Core.Contracts;

namespace MediaProcessing.Cli;

/// <summary>
/// The programs the install runs by name. Each is checked by running it, so a program that is on PATH but broken counts as missing.
/// winget installs the tools; PowerShell 7 and the py launcher with Python 3.13 build the art and scene models.
/// </summary>
internal static class Prerequisites
{
    public static async Task<IReadOnlyList<MissingPrerequisite>> MissingAsync(
        IProcessRunner runner, bool needsBuilds, CancellationToken cancellation)
    {
        var missing = new List<MissingPrerequisite>();
        if (!await Runs(runner, "winget", ["--version"], cancellation))
        {
            missing.Add(new("winget", "winget is not installed. Install App Installer from the Microsoft Store, then run the install again."));
        }

        if (needsBuilds)
        {
            if (!await Runs(runner, "pwsh", ["--version"], cancellation))
            {
                missing.Add(new("pwsh", "PowerShell 7 (pwsh) is not on PATH. Install it with winget (Microsoft.PowerShell), open a new terminal, then run the install again."));
            }

            if (!await Runs(runner, "py", ["-3.13", "--version"], cancellation))
            {
                missing.Add(new("py", "Python 3.13 with the py launcher is not installed. Install Python 3.13 with winget (Python.Python.3.13), open a new terminal, then run the install again."));
            }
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

using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Tools;

/// <summary>Scans a folder with MpCmdRun. Remediation is off and no exclusions are added.</summary>
public sealed class DefenderScanner(IProcessRunner runner, string fileName)
{
    // MpCmdRun uses 2 for a threat found and for a scanning error alike.
    private const int ThreatOrScanError = 2;

    /// <summary>Scans an empty folder, to tell whether the scanner can scan at all.</summary>
    /// <returns>Why it cannot, or null when it can.</returns>
    public async Task<string?> ProblemAsync(CancellationToken cancellation)
    {
        var folder = Directory.CreateTempSubdirectory("mp-scan-");
        try
        {
            await IsCleanAsync(folder.FullName, cancellation).ConfigureAwait(false);
            return null;
        }
        catch (FatalRunException e)
        {
            return e.Message;
        }
        finally
        {
            folder.Delete(recursive: true);
        }
    }

    public async Task<bool> IsCleanAsync(string folder, CancellationToken cancellation)
    {
        var result = await runner.RunAsync(
            fileName, ["-Scan", "-ScanType", "3", "-File", folder, "-DisableRemediation"],
            TimeSpan.FromHours(2), cancellation).ConfigureAwait(false);
        return result.ExitCode switch
        {
            0 => true,
            ThreatOrScanError => throw new FatalRunException(
                $"Defender reported a threat or could not scan '{folder}'. Nothing was delivered or removed. Defender said:\n"
                + $"{result.Output}\n{result.Errors}".Trim()),
            _ => throw new FatalRunException($"Defender scan failed with exit code {result.ExitCode}: {result.Output.Trim()}"),
        };
    }
}

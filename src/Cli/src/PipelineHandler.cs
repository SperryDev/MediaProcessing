using MediaProcessing.Analysis;
using MediaProcessing.Conversion;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Repair;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Rename;
using MediaProcessing.Core.Services.Setup;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli;

/// <summary>Carries out the commands.</summary>
internal sealed class PipelineHandler(
    TextWriter output, TextWriter error, CancellationToken cancellation, TextReader? input = null) : ICliHandler
{
    internal static bool Confirm(
        TextReader input, TextWriter output, IReadOnlyList<string> zips, OriginalsPolicy policy)
    {
        foreach (var zip in zips)
        {
            output.WriteLine(zip);
        }

        var action = policy == OriginalsPolicy.MoveAside ? "Move" : "Delete";
        output.Write($"{action} the {zips.Count} delivered zip file(s) above? [y/N] ");
        var reply = input.ReadLine()?.Trim();
        return reply is not null && (reply.Equals("y", StringComparison.OrdinalIgnoreCase)
            || reply.Equals("yes", StringComparison.OrdinalIgnoreCase));
    }

    public int Run(RunOptions options)
    {
        var runner = new ProcessRunner();
        var tools = Toolchain.CheckAsync(runner, cancellation).GetAwaiter().GetResult();
        if (Toolchain.Blocker(tools) is { } blocker)
        {
            throw new FatalRunException(blocker);
        }

        foreach (var tool in tools.Where(t => t.State == ToolState.Missing))
        {
            error.WriteLine($"{tool.Name} is not installed; what needs it is left out.");
        }

        using var exiftool = new ExifToolSession();
        using var http = new HttpClient();
        using var downloads = new HttpClientHandler { AllowAutoRedirect = false, AutomaticDecompression = System.Net.DecompressionMethods.All };
        var settings = LoadSettings();
        var last = "";
        using var modelClient = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        using var ai = new AiServices(
            settings, runner, Path.Combine(AppFolder, "models"), settings.NetworkLookups ? modelClient : null,
            error.WriteLine);
        var services = new PipelineServices(runner, exiftool, new Geocoder(http, settings.NetworkLookups), Scanner(runner))
        {
            Importers = ExportImporters.All(),
            CreateConverter = ConversionServices.Converters(settings, runner, exiftool),
            CreateThumbnailer = () => new Thumbnailer(runner, exiftool),
            Downloads = downloads,
            AskAboutZips = (zips, policy) => input is null ? null : Confirm(input, output, zips, policy),
            Analyzer = ai.Analyzer,
            Captions = ai.Captions,
            OnStep = step =>
            {
                if (step != last)
                {
                    output.WriteLine(last = step);
                }
            },
        };

        try
        {
            var summary = new GalleryPipeline(services, settings).RunAsync(options, cancellation).GetAwaiter().GetResult();
            foreach (var line in summary.Planned)
            {
                output.WriteLine(line);
            }

            output.WriteLine($"Delivered {summary.Delivered}, duplicates {summary.Duplicates}, corrupt {summary.Corrupt}, "
                + $"originals removed {summary.Removed}, errors {summary.Errors.Count}.");
            foreach (var entry in summary.Errors)
            {
                error.WriteLine($"{entry.Step}: {entry.Item}: {entry.Message}");
            }

            return summary.Errors.Count == 0 ? ExitCodes.Success : ExitCodes.Failed;
        }
        catch (DestinationLockedException ex)
        {
            throw new FatalRunException(ex.Message, ex);
        }
    }

    public int UndoRename(string destination) => Undo(destination, "renames.jsonl");

    public int RestoreDuplicates(string destination) => Undo(destination, "duplicates.jsonl");

    public int Rescan(string destination)
    {
        using var store = LibraryStore.Open(destination);
        var count = store.Rescan(new MediaFingerprinter(new ProcessRunner()));
        output.WriteLine($"Recorded {count} files.");
        return ExitCodes.Success;
    }

    public int SyncDates(string destination)
    {
        using var exiftool = new ExifToolSession();
        var reader = new ExifToolMetadataReader(exiftool);
        var count = 0;
        foreach (var file in InputScan.Scan(destination).Media)
        {
            cancellation.ThrowIfCancellationRequested();
            if (CaptureDate.Best(reader.Read(file), Path.GetExtension(file)) is { } date)
            {
                DateSync.Apply(file, date);
                count++;
            }
        }

        output.WriteLine($"Set the dates of {count} files.");
        return ExitCodes.Success;
    }

    public int Doctor()
    {
        var checks = Toolchain.CheckAsync(new ProcessRunner(), cancellation).GetAwaiter().GetResult();
        foreach (var check in checks)
        {
            output.WriteLine(check.State switch
            {
                ToolState.Ready => $"{check.Name}: {check.Found}",
                ToolState.TooOld => $"{check.Name}: {check.Found} is older than {check.Needed}",
                _ => $"{check.Name}: missing",
            });
        }

        var found = File.Exists(DefenderPath);
        var problem = found
            ? new DefenderScanner(new ProcessRunner(), DefenderPath).ProblemAsync(cancellation).GetAwaiter().GetResult()
            : null;
        var defender = found && problem is null;
        output.WriteLine($"Defender: {(defender ? "ready" : found ? "cannot scan" : "missing")}");
        if (problem is not null)
        {
            error.WriteLine(problem);
        }

        return defender && checks.All(c => c.State == ToolState.Ready) ? ExitCodes.Success : ExitCodes.Failed;
    }

    public int Install()
    {
        var failed = Toolchain.InstallAsync(new ProcessRunner(), output.WriteLine, cancellation).GetAwaiter().GetResult();
        foreach (var package in failed)
        {
            error.WriteLine($"{package} could not be installed. Install it with winget, then run 'doctor'.");
        }

        var modelFolder = Path.Combine(AppFolder, "models");
        var plan = ModelInstallPlan.For(ModelManifest.Shipped(), modelFolder, Path.Combine(AppContext.BaseDirectory, "models-tools"));
        var prerequisites = Prerequisites.MissingAsync(new ProcessRunner(), plan.Builds.Count > 0, cancellation).GetAwaiter().GetResult();
        foreach (var missing in prerequisites)
        {
            error.WriteLine(missing.Message);
        }

        // The art and scene builds need PowerShell 7 and Python 3.13. Without them the downloads still run.
        var buildsBlocked = prerequisites.Any(p => p.Tool is "pwsh" or "py");
        var blockedModels = buildsBlocked ? plan.Builds.Select(b => b.Name).ToList() : [];
        if (buildsBlocked)
        {
            plan = plan with { Builds = [] };
        }

        using var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        var modelsFailed = ModelInstaller.RunAsync(
            plan, ModelManifest.Shipped(), modelFolder, http, new ProcessRunner(), output.WriteLine, error.WriteLine, cancellation).GetAwaiter().GetResult();
        modelsFailed = [.. modelsFailed, .. blockedModels];
        foreach (var model in modelsFailed)
        {
            error.WriteLine($"{model} could not be installed. Fix the problem above, then run 'install' again.");
        }

        output.WriteLine("Open a new terminal so that new tools are found.");
        return failed.Count == 0 && modelsFailed.Count == 0 ? ExitCodes.Success : ExitCodes.Failed;
    }

    private static string AppFolder => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MediaProcessing");

    private static string DefenderPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Windows Defender", "MpCmdRun.exe");

    // Without a scanner nothing may be processed.
    private static Func<string, CancellationToken, Task<bool>> Scanner(ProcessRunner runner) =>
        File.Exists(DefenderPath)
            ? new DefenderScanner(runner, DefenderPath).IsCleanAsync
            : (_, _) => throw new FatalRunException("Microsoft Defender was not found, so files cannot be scanned.");

    private static Settings LoadSettings()
    {
        // The variable points a run at another settings file, for trials and tests.
        var path = Environment.GetEnvironmentVariable("MEDIAPROCESSING_SETTINGS") ?? Path.Combine(AppFolder, "settings.json");
        try
        {
            return File.Exists(path) ? Settings.Parse(File.ReadAllText(path)) : Settings.Default;
        }
        catch (Exception ex) when (ex is FormatException or System.Text.Json.JsonException)
        {
            throw new FatalRunException($"'{path}': {ex.Message}", ex);
        }
    }

    private int Undo(string destination, string journal)
    {
        var path = Path.Combine(destination, ".mediaprocessing", journal);
        if (!File.Exists(path))
        {
            output.WriteLine("Nothing to restore.");
            return ExitCodes.Success;
        }

        using var store = LibraryStore.Open(destination);
        var result = new RenameJournal(path).Undo();
        store.Rescan(new MediaFingerprinter(new ProcessRunner()));
        output.WriteLine($"Restored {result.Restored} files.");
        foreach (var move in result.Refused)
        {
            error.WriteLine($"Left in place because both names exist: {move.From} and {move.To}");
        }

        return result.Refused.Count == 0 ? ExitCodes.Success : ExitCodes.Failed;
    }
}

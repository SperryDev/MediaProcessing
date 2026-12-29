using MediaProcessing.Core;
using MediaProcessing.Core.Analysis;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Dedup;
using MediaProcessing.Core.Diagnostics;
using MediaProcessing.Core.Geo;
using MediaProcessing.Core.Pipeline;
using MediaProcessing.Core.Rename;
using MediaProcessing.Core.Setup;
using MediaProcessing.Core.Storage;
using MediaProcessing.Core.Tools;

namespace MediaProcessing.Cli;

/// <summary>Carries out the commands.</summary>
internal sealed class PipelineHandler(TextWriter output, TextWriter error, CancellationToken cancellation) : ICliHandler
{
    public int Run(RunOptions options)
    {
        var runner = new ProcessRunner();
        using var exiftool = new ExifToolSession();
        using var http = new HttpClient();
        using var downloads = new HttpClientHandler { AllowAutoRedirect = false, AutomaticDecompression = System.Net.DecompressionMethods.All };
        var settings = LoadSettings();
        var last = "";
        var models = Path.Combine(AppFolder, "models");
        using var modelClient = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        var store = new ModelStore(
            ModelManifest.Shipped(), settings.ModelFolder ?? models, FileNames(settings),
            settings.NetworkLookups ? modelClient : null);
        using var captions = new LlmEnricher(
            async token => LlamaModel.Load(await store.ResolveAsync("llm", token).ConfigureAwait(false)),
            error.WriteLine, LlmLimits.Default);
        // Art and scene have no download, so without a path they are simply not asked for.
        var wanted = settings.Ai.Where(a => a is not ("art" or "scene") || settings.ModelPaths.ContainsKey(a)).ToList();
        using var analyzer = new ImageAnalyzer(
            runner, wanted,
            async (name, token) => OnnxModel.Load(
                await store.ResolveAsync(name == "face" ? "face-detection" : name, token).ConfigureAwait(false),
                OnnxModel.DirectMl, error.WriteLine),
            error.WriteLine);
        var services = new PipelineServices(runner, exiftool, new Geocoder(http, settings.NetworkLookups), Scanner(runner))
        {
            Downloads = downloads,
            Analyzer = wanted.Count > 0 ? analyzer : null,
            Captions = settings.Ai.Contains("llm") ? captions : null,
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

        output.WriteLine("Open a new terminal so that new tools are found. Models download when first used.");
        return failed.Count == 0 ? ExitCodes.Success : ExitCodes.Failed;
    }

    private static string AppFolder => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MediaProcessing");

    private static Dictionary<string, string> FileNames(Settings settings) => settings.ModelPaths.ToDictionary(
        p => p.Key == "face" ? "face-detection" : p.Key, p => p.Value);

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

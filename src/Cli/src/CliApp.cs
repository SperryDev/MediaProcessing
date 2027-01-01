using MediaProcessing.Controller;
    using System.CommandLine;
using System.CommandLine.Parsing;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli;

/// <summary>Defines the command line and passes parsed values to an <see cref="ICliHandler"/>.</summary>
public static class CliApp
{
    public static string DefaultDestination { get; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "MediaProcessing");

    private static readonly Dictionary<string, PipelineKind> Pipelines = new(StringComparer.OrdinalIgnoreCase)
    {
        ["gallery"] = PipelineKind.Gallery,
        ["subgallery"] = PipelineKind.SubGallery,
        ["snapchat"] = PipelineKind.Snapchat,
        ["instagram"] = PipelineKind.Instagram,
        ["tiktok"] = PipelineKind.TikTok,
    };

    private static readonly Dictionary<string, StepKind> Steps =
        Enum.GetValues<StepKind>().ToDictionary(step => step.ToString(), StringComparer.OrdinalIgnoreCase);

    private static readonly Dictionary<string, OriginalsPolicy> Policies = new(StringComparer.OrdinalIgnoreCase)
    {
        ["delete"] = OriginalsPolicy.DeleteAfterVerify,
        ["keep"] = OriginalsPolicy.Keep,
        ["move-aside"] = OriginalsPolicy.MoveAside,
    };

    public static async Task<int> InvokeAsync(string[] args, ICliHandler handler, TextWriter output, TextWriter error)
    {
        ArgumentNullException.ThrowIfNull(handler);

        var parseResult = Build(handler).Parse(args);
        if (parseResult.Errors.Count > 0)
        {
            foreach (var parseError in parseResult.Errors)
            {
                error.WriteLine(parseError.Message);
            }

            return ExitCodes.Usage;
        }

        try
        {
            var configuration = new InvocationConfiguration
            {
                Output = output,
                Error = error,
                EnableDefaultExceptionHandler = false,
            };
            return await parseResult.InvokeAsync(configuration);
        }
        catch (OperationCanceledException)
        {
            error.WriteLine("Cancelled.");
            return ExitCodes.Cancelled;
        }
        catch (FatalRunException ex)
        {
            error.WriteLine(ex.Message);
            return ExitCodes.Failed;
        }
    }

    private static RootCommand Build(ICliHandler handler)
    {
        var source = new Argument<string>("source")
        {
            Description = "Folder or export to process.",
            DefaultValueFactory = _ => ".",
        };
        var destination = new Option<string>("--dest")
        {
            Description = "Output root.",
            DefaultValueFactory = _ => DefaultDestination,
            Recursive = true,
        };
        var pipeline = Choice("--pipeline", "Kind of export.", Pipelines);
        var step = Choice("--step", "Run one step only.", Steps);
        var originals = Choice("--originals", "What to do with verified originals.", Policies);
        var galleryName = new Option<string?>("--gallery-name") { Description = "Sub-gallery name." };
        var galleryPath = new Option<string?>("--gallery-path") { Description = "Snapchat gallery folder." };
        var perf = new Option<bool>("--perf") { Description = "Report step timings." };
        var dryRun = new Option<bool>("--dry-run") { Description = "Report changes without making them." };
        var force = new Option<bool>("--force") { Description = "Replace an interrupted run that used other options." };

        var root = new RootCommand("Normalizes photo and video libraries.")
        {
            source, destination, pipeline, step, originals, galleryName, galleryPath, perf, dryRun, force,
        };
        root.SetAction((result, _) => handler.Run(new RunOptions(
            result.GetValue(source)!,
            result.GetValue(destination)!,
            Lookup(result, pipeline, Pipelines) ?? PipelineKind.Gallery,
            Lookup(result, step, Steps),
            result.GetValue(galleryName),
            result.GetValue(galleryPath),
            Lookup(result, originals, Policies),
            result.GetValue(perf),
            result.GetValue(dryRun),
            result.GetValue(force))));

        AddCommand(root, "undo-rename", "Restore names from the rename journal.",
            result => handler.UndoRename(result.GetValue(destination)!));
        AddCommand(root, "restore-duplicates", "Move duplicates back.",
            result => handler.RestoreDuplicates(result.GetValue(destination)!));
        AddCommand(root, "rescan", "Rebuild the library store from the output folder.",
            result => handler.Rescan(result.GetValue(destination)!));
        AddCommand(root, "sync-dates", "Set file dates from capture dates, for everything in the output folder.",
            result => handler.SyncDates(result.GetValue(destination)!));
        AddCommand(root, "doctor", "Check the external tools.", _ => handler.Doctor());
        AddCommand(root, "install", "Install missing external tools.", _ => handler.Install());

        return root;
    }

    private static void AddCommand(RootCommand root, string name, string description, Func<ParseResult, Task<int>> action)
    {
        var command = new Command(name, description);
        command.SetAction((result, _) => action(result));
        root.Subcommands.Add(command);
    }

    // Names are matched against a table so that numeric enum values are rejected.
    private static Option<string?> Choice<T>(string name, string description, Dictionary<string, T> values)
    {
        var option = new Option<string?>(name)
        {
            Description = $"{description} One of: {string.Join(", ", values.Keys).ToLowerInvariant()}.",
        };
        option.Validators.Add((OptionResult result) =>
        {
            var value = result.GetValueOrDefault<string?>();
            if (value is not null && !values.ContainsKey(value))
            {
                result.AddError($"Unknown value '{value}' for {name}.");
            }
        });
        return option;
    }

    private static T? Lookup<T>(ParseResult result, Option<string?> option, Dictionary<string, T> values)
        where T : struct =>
        result.GetValue(option) is { } name ? values[name] : null;
}

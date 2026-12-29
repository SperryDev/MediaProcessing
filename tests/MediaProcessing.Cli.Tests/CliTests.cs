using MediaProcessing.Analysis;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli.Tests;

public sealed class CliTests
{
    private sealed class RecordingHandler : ICliHandler
    {
        public string? Command { get; private set; }
        public RunOptions? Options { get; private set; }
        public string? Destination { get; private set; }

        public int Run(RunOptions options) { Command = "run"; Options = options; return ExitCodes.Success; }
        public int UndoRename(string destination) => Record("undo-rename", destination);
        public int RestoreDuplicates(string destination) => Record("restore-duplicates", destination);
        public int Rescan(string destination) => Record("rescan", destination);
        public int SyncDates(string destination) => Record("sync-dates", destination);
        public int Doctor() { Command = "doctor"; return ExitCodes.Success; }
        public int Install() { Command = "install"; return ExitCodes.Success; }

        private int Record(string command, string destination)
        {
            Command = command;
            Destination = destination;
            return ExitCodes.Success;
        }
    }

    private static (int Code, RecordingHandler Handler) Invoke(params string[] args)
    {
        var handler = new RecordingHandler();
        var code = CliApp.Invoke(args, handler, TextWriter.Null, TextWriter.Null);
        return (code, handler);
    }

    [Theory]
    [InlineData("gallery", PipelineKind.Gallery)]
    [InlineData("subgallery", PipelineKind.SubGallery)]
    [InlineData("snapchat", PipelineKind.Snapchat)]
    [InlineData("instagram", PipelineKind.Instagram)]
    [InlineData("tiktok", PipelineKind.TikTok)]
    public void Pipeline_names_reach_the_handler(string name, PipelineKind expected)
    {
        var (code, handler) = Invoke("in", "--pipeline", name);

        Assert.Equal(ExitCodes.Success, code);
        Assert.Equal(expected, handler.Options!.Pipeline);
    }

    [Theory]
    [InlineData("repair", StepKind.Repair)]
    [InlineData("rename", StepKind.Rename)]
    [InlineData("convert", StepKind.Convert)]
    [InlineData("enrich", StepKind.Enrich)]
    [InlineData("sync", StepKind.Sync)]
    [InlineData("thumbnail", StepKind.Thumbnail)]
    [InlineData("integrity", StepKind.Integrity)]
    [InlineData("nsfw", StepKind.Nsfw)]
    [InlineData("screenshots", StepKind.Screenshots)]
    public void Step_names_reach_the_handler(string name, StepKind expected)
    {
        var (code, handler) = Invoke("in", "--step", name);

        Assert.Equal(ExitCodes.Success, code);
        Assert.Equal(expected, handler.Options!.Step);
    }

    [Theory]
    [InlineData("delete", OriginalsPolicy.DeleteAfterVerify)]
    [InlineData("keep", OriginalsPolicy.Keep)]
    [InlineData("move-aside", OriginalsPolicy.MoveAside)]
    public void Originals_names_reach_the_handler(string name, OriginalsPolicy expected)
    {
        var (_, handler) = Invoke("in", "--originals", name);

        Assert.Equal(expected, handler.Options!.Originals);
    }

    [Fact]
    public void Defaults_apply_when_nothing_is_given()
    {
        var (_, handler) = Invoke();

        var options = handler.Options!;
        Assert.Equal(".", options.Source);
        Assert.Equal(CliApp.DefaultDestination, options.Destination);
        Assert.Equal(PipelineKind.Gallery, options.Pipeline);
        Assert.Null(options.Step);
        Assert.Null(options.Originals);
        Assert.False(options.Perf);
        Assert.False(options.DryRun);
    }

    [Fact]
    public void All_values_and_flags_reach_the_handler()
    {
        var (_, handler) = Invoke("in", "--dest", "out", "--gallery-name", "n", "--gallery-path", "p", "--perf", "--dry-run");

        var options = handler.Options!;
        Assert.Equal(("in", "out", "n", "p"), (options.Source, options.Destination, options.GalleryName, options.GalleryPath));
        Assert.True(options.Perf);
        Assert.True(options.DryRun);
    }

    [Theory]
    [InlineData("undo-rename")]
    [InlineData("restore-duplicates")]
    [InlineData("rescan")]
    [InlineData("sync-dates")]
    public void Destination_commands_reach_the_handler(string command)
    {
        var (code, handler) = Invoke(command, "--dest", "out");

        Assert.Equal(ExitCodes.Success, code);
        Assert.Equal((command, "out"), (handler.Command, handler.Destination));
    }

    [Theory]
    [InlineData("doctor")]
    [InlineData("install")]
    public void Tool_commands_reach_the_handler(string command)
    {
        var (code, handler) = Invoke(command);

        Assert.Equal(ExitCodes.Success, code);
        Assert.Equal(command, handler.Command);
    }

    [Theory]
    [InlineData("--pipeline", "facebook")]
    [InlineData("--pipeline", "1")]
    [InlineData("--step", "shred")]
    [InlineData("--originals", "burn")]
    [InlineData("--unknown", "x")]
    public void Unknown_names_are_a_usage_error(string option, string value)
    {
        var (code, handler) = Invoke("in", option, value);

        Assert.Equal(ExitCodes.Usage, code);
        Assert.Null(handler.Command);
    }
}

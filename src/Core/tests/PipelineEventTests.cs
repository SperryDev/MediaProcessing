using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Pipeline;

namespace MediaProcessing.Core.Tests;

public sealed class PipelineEventTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    [Fact]
    public async Task A_run_emits_step_starts_in_the_order_of_the_steps_then_finishes()
    {
        var source = Path.Combine(_temp.Path, "in");
        var dest = Path.Combine(_temp.Path, "out");
        Directory.CreateDirectory(source);
        var names = new List<string>();
        var events = new List<PipelineEvent>();
        using var host = PipelineHost.Create(Settings.Default, new HostPaths(ScannerPath: "unused"), (_, _, _) => new EmptyComponents());
        var services = (host.Services with { OnStep = names.Add }).WithEvents(new Sink(events));
        var options = new RunOptions(source, dest, PipelineKind.Gallery, null, null, null, null, false, false);

        await new GalleryPipeline(services, Settings.Default).RunAsync(options, TestContext.Current.CancellationToken);

        var started = events.Where(e => e.Kind == PipelineEventKind.StepStarted).Select(e => e.Step).ToList();
        Assert.Equal(names, started);
        Assert.Equal(PipelineEventKind.Finished, events[^1].Kind);
    }

    [Fact]
    public async Task A_failed_run_reports_the_error_then_finishes()
    {
        var events = new List<PipelineEvent>();
        using var host = PipelineHost.Create(Settings.Default, new HostPaths(ScannerPath: "unused"), (_, _, _) => new EmptyComponents());
        var services = host.Services.WithEvents(new Sink(events));
        var options = new RunOptions(
            Path.Combine(_temp.Path, "missing"), Path.Combine(_temp.Path, "out"), PipelineKind.Gallery, null, null, null, null, false, false);

        await Assert.ThrowsAsync<FatalRunException>(() =>
            new GalleryPipeline(services, Settings.Default).RunAsync(options, TestContext.Current.CancellationToken));

        Assert.Equal(PipelineEventKind.Error, events[^2].Kind);
        Assert.Equal(PipelineEventKind.Finished, events[^1].Kind);
    }

    [Fact]
    public void Delivered_items_report_done_and_problems_report_a_warning_or_an_error()
    {
        var outcomes = new[] { new SourceOutcome("a.jpg", "out/a.jpg", 1, "h", AllStepsSucceeded: true, Committed: true) };
        var errors = new[] { new ErrorEntry("a.jpg", "rename", "late"), new ErrorEntry("b.jpg", "unzip", "broken") };

        var events = PipelineEvents.ForRun(outcomes, errors).ToList();

        Assert.Equal(
            new[]
            {
                new PipelineEvent(PipelineEventKind.ItemDone, "deliver", "a.jpg"),
                new PipelineEvent(PipelineEventKind.Warning, "rename", "a.jpg: late"),
                new PipelineEvent(PipelineEventKind.Error, "unzip", "b.jpg: broken"),
            },
            events);
    }

    private sealed class Sink(List<PipelineEvent> events) : IProgress<PipelineEvent>
    {
        public void Report(PipelineEvent value) => events.Add(value);
    }

    private sealed class EmptyComponents : IPipelineComponents
    {
        public IReadOnlyList<IExportImporter> Importers { get; } = [];
        public Func<IMediaConverter> CreateConverter => () => new NoConverter();
        public Func<IThumbnailer> CreateThumbnailer => () => new NoThumbnailer();
        public IImageAnalyzer? Analyzer => null;
        public ICaptionWriter? Captions => null;
        public void Dispose() { }
    }

    private sealed class NoConverter : IMediaConverter
    {
        public Task<IReadOnlyList<ConversionResult>> ConvertAllAsync(
            IReadOnlyList<(string Source, MediaTags Tags)> files, CancellationToken cancellation) =>
            Task.FromResult<IReadOnlyList<ConversionResult>>(
                [.. files.Select(f => new ConversionResult(f.Source, f.Source, ConversionOutcome.Unchanged))]);

        public void Dispose() { }
    }

    private sealed class NoThumbnailer : IThumbnailer
    {
        public Task<bool> EmbedAsync(string path, CancellationToken cancellation) => Task.FromResult(true);
    }
}

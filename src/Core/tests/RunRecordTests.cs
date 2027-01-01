using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Core.Tests;

public sealed class RunRecordTests : IDisposable
{
    private readonly TempFolder _temp = new();

    private string Source => Path.Combine(_temp.Path, "in");

    private string Destination => Path.Combine(_temp.Path, "out");

    public RunRecordTests() => Directory.CreateDirectory(Source);

    public void Dispose() => _temp.Dispose();

    [Fact]
    public async Task A_cancelled_run_resumes_under_the_same_run_when_restarted_with_the_same_options()
    {
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => RunAsync(Options(), cancel.Token));
        var interrupted = Assert.Single(Runs());
        Assert.Equal("running", interrupted.Status);

        await RunAsync(Options(), TestContext.Current.CancellationToken);

        var resumed = Assert.Single(Runs());
        Assert.Equal(interrupted.Id, resumed.Id);
        Assert.Equal("done", resumed.Status);
    }

    [Fact]
    public async Task A_restart_with_changed_options_is_refused_unless_forced()
    {
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => RunAsync(Options(), cancel.Token));
        var changed = Options() with { Originals = OriginalsPolicy.MoveAside };

        var refused = await Assert.ThrowsAsync<FatalRunException>(
            () => RunAsync(changed, TestContext.Current.CancellationToken));

        Assert.Contains("--force", refused.Message, StringComparison.Ordinal);
        Assert.Equal("running", Assert.Single(Runs()).Status);

        await RunAsync(changed with { Force = true }, TestContext.Current.CancellationToken);

        Assert.Equal(["done", "replaced"], Runs().Select(r => r.Status).Order());
    }

    private RunOptions Options() =>
        new(Source, Destination, PipelineKind.Gallery, null, null, null, OriginalsPolicy.Keep, false, false);

    private IReadOnlyList<RunRecord> Runs()
    {
        using var store = LibraryStore.Open(Destination);
        return store.Runs();
    }

    private async Task<RunSummary> RunAsync(RunOptions options, CancellationToken cancellation)
    {
        var settings = Settings.Default with { TempRoot = Path.Combine(_temp.Path, "tmp") };
        using var host = PipelineHost.Create(
            settings, new HostPaths("unused", (_, _) => Task.FromResult(true)), (_, _, _) => new EmptyComponents());
        return await new GalleryPipeline(host.Services, settings).RunAsync(options, cancellation);
    }

    private sealed class EmptyComponents : IPipelineComponents
    {
        public IReadOnlyList<IExportImporter> Importers { get; } = [];
        public Func<IMediaConverter> CreateConverter => () => throw new InvalidOperationException("No files in this test.");
        public Func<IThumbnailer> CreateThumbnailer => () => throw new InvalidOperationException("No files in this test.");
        public IImageAnalyzer? Analyzer => null;
        public ICaptionWriter? Captions => null;
        public void Dispose() { }
    }
}

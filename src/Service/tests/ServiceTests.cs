using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Service.Tests;

public sealed class ServiceTests : IDisposable
{
    private readonly TempFolder _temp = new();

    private string Source => Path.Combine(_temp.Path, "in");

    private string Destination => Path.Combine(_temp.Path, "out");

    public ServiceTests() => Directory.CreateDirectory(Source);

    public void Dispose() => _temp.Dispose();

    [Fact]
    public async Task A_client_finds_a_running_service_for_its_destination()
    {
        await using var server = ServiceServer.Start(Destination);

        Assert.True(ServiceClient.IsRunning(Destination));
    }

    [Fact]
    public async Task A_run_sent_to_the_service_completes_there()
    {
        await using var server = ServiceServer.Start(Destination);
        var options = new RunOptions(Source, Destination, PipelineKind.Gallery, null, null, null, null, false, false);

        var response = await ServiceClient.RunAsync(Destination, options, TestContext.Current.CancellationToken);

        Assert.Equal(0, response.ExitCode);
        Assert.Equal(1, server.Served);
        using var store = LibraryStore.Open(Destination);
        Assert.Equal("done", Assert.Single(store.Runs()).Status);
    }

    [Fact]
    public async Task A_status_sent_to_the_service_lists_its_runs()
    {
        await using var server = ServiceServer.Start(Destination);
        var options = new RunOptions(Source, Destination, PipelineKind.Gallery, null, null, null, null, false, false);
        await ServiceClient.RunAsync(Destination, options, TestContext.Current.CancellationToken);

        var response = await ServiceClient.SendAsync(
            Destination, new ServiceRequest("status", Destination: Destination), TestContext.Current.CancellationToken);

        Assert.Equal(0, response.ExitCode);
        Assert.Contains(response.Lines, line => line.EndsWith("done", StringComparison.Ordinal));
    }

    [Fact]
    public async Task A_restore_sent_to_the_service_runs_the_undo_there()
    {
        await using var server = ServiceServer.Start(Destination);

        var response = await ServiceClient.SendAsync(
            Destination, new ServiceRequest("undo-rename", Destination: Destination), TestContext.Current.CancellationToken);

        Assert.Equal(0, response.ExitCode);
        Assert.Contains("Nothing to restore.", response.Lines);
    }

    [Fact]
    public async Task A_job_sent_to_the_service_is_queued_in_the_library()
    {
        await using var server = ServiceServer.Start(Destination);
        var options = new RunOptions(Source, Destination, PipelineKind.Gallery, null, null, null, null, false, false);

        var response = await ServiceClient.SendAsync(
            Destination, new ServiceRequest("enqueue", Destination: Destination, Options: options), TestContext.Current.CancellationToken);

        Assert.Equal(0, response.ExitCode);
        using var store = LibraryStore.Open(Destination);
        Assert.Equal("queued", Assert.Single(store.Jobs()).State);
    }
}

using MediaProcessing.Controller;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Service;

namespace MediaProcessing.Cli.Tests;

public sealed class ServiceForwardingTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    [Fact]
    public async Task A_run_while_a_service_holds_the_destination_is_forwarded_to_it()
    {
        var source = Path.Combine(_temp.Path, "in");
        var destination = Path.Combine(_temp.Path, "out");
        Directory.CreateDirectory(source);
        await using var server = ServiceServer.Start(destination);
        using var output = new StringWriter();
        var handler = new PipelineHandler(output, TextWriter.Null, TestContext.Current.CancellationToken);

        var exit = await handler.Run(new RunOptions(source, destination, PipelineKind.Gallery, null, null, null, null, false, false));

        Assert.Equal(ExitCodes.Success, exit);
        Assert.Equal(1, server.Served);
        Assert.Contains("Delivered", output.ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task A_restore_while_a_service_holds_the_destination_is_forwarded_to_it()
    {
        var destination = Path.Combine(_temp.Path, "out");
        await using var server = ServiceServer.Start(destination);
        var handler = new PipelineHandler(TextWriter.Null, TextWriter.Null, TestContext.Current.CancellationToken);

        var exit = await handler.UndoRename(destination);

        Assert.Equal(ExitCodes.Success, exit);
        Assert.Equal(1, server.Served);
    }
}

using MediaProcessing.Controller;
using MediaProcessing.Core.Models;
using MediaProcessing.Service;

namespace MediaProcessing.Cli;

/// <summary>The console view: it prints what the controller reports and asks what the controller must ask.</summary>
internal sealed class PipelineHandler(
    TextWriter output, TextWriter error, CancellationToken cancellation, TextReader? input = null) : ICliHandler
{
    private readonly PipelineController _controller = new(
        new ControllerOutput(
            line => output.WriteLine(line),
            line => error.WriteLine(line),
            input is null ? null : (zips, policy) => Confirm(input, output, zips, policy)),
        cancellation);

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

    /// <summary>A destination with a running service is run there, so its lock is taken once, by the service.</summary>
    public Task<int> Run(RunOptions options) =>
        Forward(options.Destination, new ServiceRequest("run", options), () => _controller.Run(options));

    public Task<int> UndoRename(string destination) =>
        Forward(destination, new ServiceRequest("undo-rename", Destination: destination), () => _controller.UndoRename(destination));

    public Task<int> RestoreDuplicates(string destination) =>
        Forward(destination, new ServiceRequest("restore-duplicates", Destination: destination), () => _controller.RestoreDuplicates(destination));

    /// <summary>Sends the request to a running service for the destination; with no service to reach, carries it out here.</summary>
    private async Task<int> Forward(string destination, ServiceRequest request, Func<Task<int>> local)
    {
        var response = await ServiceClient.TrySendAsync(destination, request, cancellation);
        if (response is null)
        {
            return await local();
        }

        foreach (var line in response.Lines)
        {
            output.WriteLine(line);
        }

        foreach (var line in response.ErrorLines)
        {
            error.WriteLine(line);
        }

        return response.ExitCode;
    }

    public Task<int> Rescan(string destination) => _controller.Rescan(destination);

    public Task<int> SyncDates(string destination) => _controller.SyncDates(destination);

    public Task<int> Doctor() => _controller.Doctor();

    public Task<int> Install() => _controller.Install();
}

using MediaProcessing.Controller;
using MediaProcessing.Core.Models;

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

    public Task<int> Run(RunOptions options) => _controller.Run(options);

    public Task<int> UndoRename(string destination) => _controller.UndoRename(destination);

    public Task<int> RestoreDuplicates(string destination) => _controller.RestoreDuplicates(destination);

    public Task<int> Rescan(string destination) => _controller.Rescan(destination);

    public Task<int> SyncDates(string destination) => _controller.SyncDates(destination);

    public Task<int> Doctor() => _controller.Doctor();

    public Task<int> Install() => _controller.Install();
}

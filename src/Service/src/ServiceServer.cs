using System.IO.Pipes;
using System.Text.Json;
using MediaProcessing.Controller;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Service;

/// <summary>
/// Listens on a destination's pipe and answers one request at a time. Each request is carried out by a
/// <see cref="PipelineController"/>, so the service holds the destination's lock for a run and nothing else does.
/// </summary>
public sealed class ServiceServer : IAsyncDisposable
{
    private readonly CancellationTokenSource _stop = new();
    private readonly Task _loop;

    private ServiceServer(string pipeName) =>
        _loop = Listen(pipeName, CreatePipe(pipeName), _stop.Token);

    public static ServiceServer Start(string destination) => new(ServiceEndpoint.PipeName(destination));

    /// <summary>Requests answered so far.</summary>
    private int _served;

    public int Served => _served;

    public async ValueTask DisposeAsync()
    {
        await _stop.CancelAsync();
        await _loop;
        _stop.Dispose();
    }

    private static NamedPipeServerStream CreatePipe(string name) =>
        new(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);

    private async Task Listen(string name, NamedPipeServerStream pipe, CancellationToken stop)
    {
        while (true)
        {
            try
            {
                await pipe.WaitForConnectionAsync(stop);
                await Serve(pipe, stop);
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested)
            {
                await pipe.DisposeAsync();
                return;
            }
            catch (Exception ex) when (ex is IOException or JsonException)
            {
                // A client that dropped or sent bad input must not stop the service.
            }

            await pipe.DisposeAsync();
            pipe = CreatePipe(name);
        }
    }

    private async Task Serve(NamedPipeServerStream pipe, CancellationToken stop)
    {
        using var reader = new StreamReader(pipe, leaveOpen: true);
        using var writer = new StreamWriter(pipe, leaveOpen: true) { AutoFlush = true };
        var line = await reader.ReadLineAsync(stop);
        if (line is null)
        {
            return;
        }

        var response = await Handle(JsonSerializer.Deserialize<ServiceRequest>(line)!, stop);
        Interlocked.Increment(ref _served);
        await writer.WriteLineAsync(JsonSerializer.Serialize(response));
    }

    private static int Enqueue(RunOptions options, string destination, List<string> lines, CancellationToken stop)
    {
        var id = new JobBacklog(destination, stop).Enqueue(options);
        lines.Add($"Queued job {id}.");
        return ExitCodes.Success;
    }

    private static async Task<ServiceResponse> Handle(ServiceRequest request, CancellationToken stop)
    {
        var lines = new List<string>();
        var errors = new List<string>();
        var controller = new PipelineController(new ControllerOutput(lines.Add, errors.Add), stop);
        try
        {
            var destination = request.Destination ?? request.Options?.Destination ?? string.Empty;
            var exit = request.Command switch
            {
                "run" => await controller.Run(request.Options ?? throw new ArgumentException("A run needs options.")),
                "status" => await controller.Status(destination),
                "undo-rename" => await controller.UndoRename(destination),
                "restore-duplicates" => await controller.RestoreDuplicates(destination),
                "enqueue" => Enqueue(request.Options ?? throw new ArgumentException("A job needs options."), destination, lines, stop),
                _ => throw new ArgumentException($"Unknown command '{request.Command}'."),
            };
            return new ServiceResponse(exit, lines, errors);
        }
        catch (Exception ex) when (ex is FatalRunException or ArgumentException)
        {
            errors.Add(ex.Message);
            return new ServiceResponse(ExitCodes.Failed, lines, errors);
        }
    }
}

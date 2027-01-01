using System.IO.Pipes;
using System.Text.Json;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Service;

/// <summary>Sends requests to a destination's service. A view calls this instead of opening the destination itself.</summary>
public static class ServiceClient
{
    private const int ProbeMilliseconds = 500;

    /// <summary>True when a service answers on the destination's pipe.</summary>
    public static bool IsRunning(string destination)
    {
        using var pipe = new NamedPipeClientStream(".", ServiceEndpoint.PipeName(destination), PipeDirection.InOut);
        try
        {
            pipe.Connect(ProbeMilliseconds);
            return true;
        }
        catch (TimeoutException)
        {
            return false;
        }
        catch (IOException)
        {
            return false;
        }
    }

    public static async Task<ServiceResponse> RunAsync(string destination, RunOptions options, CancellationToken cancellation)
    {
        using var pipe = new NamedPipeClientStream(".", ServiceEndpoint.PipeName(destination), PipeDirection.InOut, PipeOptions.Asynchronous);
        await pipe.ConnectAsync(cancellation);
        using var writer = new StreamWriter(pipe, leaveOpen: true) { AutoFlush = true };
        using var reader = new StreamReader(pipe, leaveOpen: true);
        await writer.WriteLineAsync(JsonSerializer.Serialize(new ServiceRequest("run", options)));
        var line = await reader.ReadLineAsync(cancellation) ?? throw new IOException("The service closed the connection.");
        return JsonSerializer.Deserialize<ServiceResponse>(line)!;
    }
}

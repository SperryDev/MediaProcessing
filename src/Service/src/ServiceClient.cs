using System.IO.Pipes;
using System.Text.Json;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Service;

/// <summary>Sends requests to a destination's service. A view calls this instead of opening the destination itself.</summary>
public static class ServiceClient
{
    private const int ProbeMilliseconds = 500;
    private const int ProbeAttempts = 5;
    private const int ProbeGapMilliseconds = 50;
    private const int ConnectMilliseconds = 2000;

    /// <summary>
    /// True when a service answers on the destination's pipe. The service recreates its pipe after each request, so a
    /// probe that lands in that gap is retried briefly before the answer is no.
    /// </summary>
    public static bool IsRunning(string destination)
    {
        for (var attempt = 0; attempt < ProbeAttempts; attempt++)
        {
            using var pipe = new NamedPipeClientStream(".", ServiceEndpoint.PipeName(destination), PipeDirection.InOut);
            try
            {
                pipe.Connect(ProbeMilliseconds);
                return true;
            }
            catch (Exception ex) when (ex is TimeoutException or IOException)
            {
                Thread.Sleep(ProbeGapMilliseconds);
            }
        }

        return false;
    }

    public static Task<ServiceResponse> RunAsync(string destination, RunOptions options, CancellationToken cancellation) =>
        SendAsync(destination, new ServiceRequest("run", options), cancellation);

    /// <summary>
    /// Sends the request if a service accepts the connection within the connect timeout; returns null when none does,
    /// so the caller carries the request out itself. Once connected, the answer is awaited without a timeout.
    /// </summary>
    public static async Task<ServiceResponse?> TrySendAsync(string destination, ServiceRequest request, CancellationToken cancellation)
    {
        using var pipe = new NamedPipeClientStream(".", ServiceEndpoint.PipeName(destination), PipeDirection.InOut, PipeOptions.Asynchronous);
        using var connectTimeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        connectTimeout.CancelAfter(ConnectMilliseconds);
        try
        {
            await pipe.ConnectAsync(connectTimeout.Token);
        }
        catch (Exception ex) when (ex is TimeoutException or IOException or OperationCanceledException)
        {
            cancellation.ThrowIfCancellationRequested();
            return null;
        }

        using var writer = new StreamWriter(pipe, leaveOpen: true) { AutoFlush = true };
        using var reader = new StreamReader(pipe, leaveOpen: true);
        await writer.WriteLineAsync(JsonSerializer.Serialize(request));
        var line = await reader.ReadLineAsync(cancellation) ?? throw new IOException("The service closed the connection.");
        return JsonSerializer.Deserialize<ServiceResponse>(line)!;
    }

    public static async Task<ServiceResponse> SendAsync(string destination, ServiceRequest request, CancellationToken cancellation)
    {
        using var pipe = new NamedPipeClientStream(".", ServiceEndpoint.PipeName(destination), PipeDirection.InOut, PipeOptions.Asynchronous);
        await pipe.ConnectAsync(cancellation);
        using var writer = new StreamWriter(pipe, leaveOpen: true) { AutoFlush = true };
        using var reader = new StreamReader(pipe, leaveOpen: true);
        await writer.WriteLineAsync(JsonSerializer.Serialize(request));
        var line = await reader.ReadLineAsync(cancellation) ?? throw new IOException("The service closed the connection.");
        return JsonSerializer.Deserialize<ServiceResponse>(line)!;
    }
}

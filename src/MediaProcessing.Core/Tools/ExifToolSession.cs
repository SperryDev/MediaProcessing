using System.Diagnostics;
using System.Globalization;
using System.Text;

namespace MediaProcessing.Core.Tools;

public sealed record ExifToolReply(string Output, string Errors);

/// <summary>
/// One exiftool process kept open (-stay_open) and fed commands, which avoids a process start per file.
/// Not thread safe: use one session per thread.
/// </summary>
public sealed class ExifToolSession : IDisposable
{
    private static readonly string[] StayOpen = ["-stay_open", "True", "-@", "-"];
    private static readonly TimeSpan ShutdownWait = TimeSpan.FromSeconds(3);
    private readonly string _fileName;
    private readonly IReadOnlyList<string> _arguments;
    private readonly TimeSpan _timeout;
    private Process? _process;
    private int _sequence;

    public ExifToolSession() : this("exiftool", StayOpen, TimeSpan.FromMinutes(2)) { }

    public ExifToolSession(string fileName, IReadOnlyList<string> arguments, TimeSpan timeout)
    {
        _fileName = fileName;
        _arguments = arguments;
        _timeout = timeout;
    }

    public int ProcessId => _process?.Id ?? throw new InvalidOperationException("exiftool is not running.");

    public ExifToolReply Execute(IReadOnlyList<string> arguments)
    {
        ArgumentNullException.ThrowIfNull(arguments);
        var process = Running();
        var number = (++_sequence).ToString(CultureInfo.InvariantCulture);
        var errorEnd = $"{{error-end{number}}}";

        var command = new StringBuilder();
        foreach (var argument in (string[])["-charset", "filename=utf8", .. arguments, "-echo4", errorEnd])
        {
            command.Append(Encode(argument)).Append('\n');
        }

        command.Append("-execute").Append(number).Append('\n');
        process.StandardInput.Write(command.ToString());
        process.StandardInput.Flush();

        var output = ReadUntilAsync(process.StandardOutput, $"{{ready{number}}}");
        var errors = ReadUntilAsync(process.StandardError, errorEnd);
        if (!Task.WhenAll(output, errors).Wait(_timeout))
        {
            Stop();
            throw new TimeoutException($"exiftool did not answer within {_timeout}.");
        }

        return new ExifToolReply(output.Result, errors.Result.Trim());
    }

    public void Dispose() => Stop();

    // Argument files take one argument per line, so line breaks need the C string form.
    private static string Encode(string argument) =>
        argument.AsSpan().IndexOfAny('\r', '\n') < 0
            ? argument
            : "#[CSTR]" + argument.Replace("\\", "\\\\", StringComparison.Ordinal)
                .Replace("\r", "\\r", StringComparison.Ordinal)
                .Replace("\n", "\\n", StringComparison.Ordinal);

    private static async Task<string> ReadUntilAsync(StreamReader reader, string marker)
    {
        var text = new StringBuilder();
        while (await reader.ReadLineAsync().ConfigureAwait(false) is { } line)
        {
            // Binary output (-b) has no final line break, so the marker can follow it on the same line.
            if (line.EndsWith(marker, StringComparison.Ordinal))
            {
                return text.Append(line.AsSpan(0, line.Length - marker.Length)).ToString();
            }

            text.Append(line).Append('\n');
        }

        throw new ToolFailedException("exiftool stopped before answering.");
    }

    private Process Running()
    {
        if (_process is { HasExited: false })
        {
            return _process;
        }

        Stop();
        var start = new ProcessStartInfo(_fileName)
        {
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false),
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (var argument in _arguments)
        {
            start.ArgumentList.Add(argument);
        }

        return _process = Process.Start(start) ?? throw new ToolFailedException("Could not start exiftool.");
    }

    private void Stop()
    {
        if (_process is null)
        {
            return;
        }

        // Ask exiftool to leave first. The launcher may be a shim (Chocolatey): if it has died, the real
        // process still reads this input and would otherwise live on, holding the output pipes open.
        try
        {
            _process.StandardInput.Write("-stay_open\nFalse\n");
            _process.StandardInput.Close();
        }
        catch (IOException)
        {
            // Nothing is reading any more.
        }

        if (!_process.WaitForExit(ShutdownWait))
        {
            _process.Kill(entireProcessTree: true);
            _process.WaitForExit();
        }

        _process.Dispose();
        _process = null;
    }
}

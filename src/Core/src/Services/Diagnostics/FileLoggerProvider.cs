using System.Globalization;
using Microsoft.Extensions.Logging;

namespace MediaProcessing.Core.Services.Diagnostics;

/// <summary>Appends one line per entry to a log file.</summary>
public sealed class FileLoggerProvider : ILoggerProvider
{
    private readonly StreamWriter _writer;
    private readonly Lock _gate = new();

    public FileLoggerProvider(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        _writer = new StreamWriter(path, append: true) { AutoFlush = true };
    }

    public ILogger CreateLogger(string categoryName) => new FileLogger(this, categoryName);

    public void Dispose() => _writer.Dispose();

    private void Write(string line)
    {
        lock (_gate)
        {
            _writer.WriteLine(line);
        }
    }

    private sealed class FileLogger(FileLoggerProvider provider, string category) : ILogger
    {
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;

        public bool IsEnabled(LogLevel logLevel) => logLevel != LogLevel.None;

        public void Log<TState>(
            LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            if (!IsEnabled(logLevel))
            {
                return;
            }

            // Line breaks are removed so that each entry stays one line.
            var text = exception is null ? formatter(state, exception) : $"{formatter(state, exception)} | {exception}";
            var line = string.Create(
                CultureInfo.InvariantCulture,
                $"{DateTime.UtcNow:O} {logLevel} {category} {text.ReplaceLineEndings(" ")}");
            provider.Write(line);
        }
    }
}

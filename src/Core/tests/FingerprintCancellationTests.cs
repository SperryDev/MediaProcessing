using System.Diagnostics;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;

namespace MediaProcessing.Core.Tests;

public sealed class FingerprintCancellationTests
{
    [Fact]
    public async Task Cancelling_during_a_long_tool_call_returns_promptly()
    {
        using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(100));
        var fingerprinter = new MediaFingerprinter(new Hangs());
        var clock = Stopwatch.StartNew();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            Task.Run(() => fingerprinter.Fingerprint("photo.jpg", cancel.Token)));

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(10), $"took {clock.Elapsed}");
    }

    /// <summary>A tool that runs for 30 seconds unless it is cancelled.</summary>
    private sealed class Hangs : IProcessRunner
    {
        public async Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            await Task.Delay(TimeSpan.FromSeconds(30), cancellation);
            return new ToolResult(0, "", "");
        }
    }
}

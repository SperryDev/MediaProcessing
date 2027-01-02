using System.Diagnostics;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class ExifToolSessionCancellationTests
{
    // A stand-in for exiftool that reads its input and never answers.
    private static ExifToolSession Hanging(TimeSpan timeout) =>
        new("powershell.exe", ["-NoProfile", "-Command", "Start-Sleep -Seconds 60"], timeout);

    [Fact]
    public async Task Cancelling_a_read_kills_the_process_within_a_bound()
    {
        using var session = Hanging(TimeSpan.FromMinutes(1));
        using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(300));
        var clock = Stopwatch.StartNew();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            Task.Run(() => session.ExecuteCancellable(["-ver"], cancel.Token), TestContext.Current.CancellationToken));

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(2), $"took {clock.Elapsed}");
    }

    [Fact]
    public void A_cancelled_token_sends_nothing_and_starts_nothing()
    {
        using var session = Hanging(TimeSpan.FromMinutes(1));
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();

        Assert.Throws<OperationCanceledException>(() => session.ExecuteCancellable(["-ver"], cancel.Token));
        Assert.Throws<InvalidOperationException>(() => session.ProcessId);
    }

    [Fact]
    public async Task A_session_starts_a_new_process_after_a_cancelled_read()
    {
        using var session = Hanging(TimeSpan.FromMilliseconds(300));
        using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(200));
        var first = Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            Task.Run(() => session.ExecuteCancellable(["-ver"], cancel.Token), TestContext.Current.CancellationToken));
        await first;

        // A cancelled read leaves no process running, and the next command starts a fresh one.
        Assert.Throws<InvalidOperationException>(() => session.ProcessId);
        Assert.Throws<TimeoutException>(() => session.Execute(["-ver"]));
    }

    [Fact]
    public void A_timeout_still_throws_a_timeout()
    {
        using var session = Hanging(TimeSpan.FromMilliseconds(300));

        Assert.Throws<TimeoutException>(() => session.Execute(["-ver"]));
    }
}

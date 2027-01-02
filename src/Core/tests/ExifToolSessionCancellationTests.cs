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
    public async Task A_scope_cancels_the_reads_made_inside_it()
    {
        using var session = Hanging(TimeSpan.FromMinutes(1));
        using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(300));
        var clock = Stopwatch.StartNew();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            Task.Run(() =>
            {
                using var scope = session.CancelWith(cancel.Token);
                session.Execute(["-ver"]);
            }, TestContext.Current.CancellationToken));

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(2), $"took {clock.Elapsed}");
    }

    [Fact]
    public void A_read_made_after_the_scope_ends_is_not_cancelled()
    {
        using var session = Hanging(TimeSpan.FromSeconds(3));
        using var cancel = new CancellationTokenSource();
        using (session.CancelWith(cancel.Token))
        {
        }

        cancel.Cancel();

        Assert.Throws<TimeoutException>(() => session.Execute(["-ver"]));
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
        // The timeout is longer than process start-up, so the cancel is what ends the first read.
        using var session = Hanging(TimeSpan.FromSeconds(2));
        using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(200));
        var first = Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            Task.Run(() => session.ExecuteCancellable(["-ver"], cancel.Token), TestContext.Current.CancellationToken));
        await first;

        // A cancelled read leaves no process running, and the next command starts a fresh one.
        Assert.Throws<InvalidOperationException>(() => session.ProcessId);
        Assert.Throws<TimeoutException>(() => session.Execute(["-ver"]));
    }

    [Fact]
    public void A_write_with_overwrite_is_not_cancelled_part_way()
    {
        using var session = Hanging(TimeSpan.FromMilliseconds(600));
        using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(100));

        // The write runs to its own timeout: cancelling it would risk a damaged file or temporary copy.
        Assert.Throws<TimeoutException>(() =>
            session.ExecuteCancellable(["-overwrite_original", "-ver"], cancel.Token));
    }

    [Fact]
    public async Task A_cancelled_read_leaves_no_unobserved_fault()
    {
        var unobserved = false;
        void Watch(object? sender, UnobservedTaskExceptionEventArgs args)
        {
            unobserved = true;
            args.SetObserved();
        }

        TaskScheduler.UnobservedTaskException += Watch;
        try
        {
            using var session = Hanging(TimeSpan.FromMinutes(1));
            using var cancel = new CancellationTokenSource(TimeSpan.FromMilliseconds(200));
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
                Task.Run(() => session.ExecuteCancellable(["-ver"], cancel.Token), TestContext.Current.CancellationToken));

            for (var i = 0; i < 3; i++)
            {
                GC.Collect();
                GC.WaitForPendingFinalizers();
                await Task.Delay(50, TestContext.Current.CancellationToken);
            }
        }
        finally
        {
            TaskScheduler.UnobservedTaskException -= Watch;
        }

        Assert.False(unobserved);
    }

    [Fact]
    public void A_timeout_still_throws_a_timeout()
    {
        using var session = Hanging(TimeSpan.FromMilliseconds(300));

        Assert.Throws<TimeoutException>(() => session.Execute(["-ver"]));
    }
}
